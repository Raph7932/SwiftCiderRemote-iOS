import SwiftUI
import Network
import UIKit

@MainActor @Observable
final class Remote {
    let meter = MusicEnvelope()
    let systemPlayer = SystemPlayer()
    var playlistUsage = PlaylistUsage()
    private(set) var selecting: String?
    private(set) var lastStarted: String?
    private(set) var state: Snapshot?
    private(set) var cover: CoverArt?
    private var coverContext: String?
    var artwork: UIImage? {
        if let coverContext, coverContext == state?.context { return cover?.image }
        return state?.currentCover.flatMap { thumbnails[$0] }
    }
    private(set) var preview: QueuePage.Row?
    // Visual feedback only. Commands, playback timing, handoff and the
    // Lock Screen continue to use the last confirmed Cider snapshot.
    private(set) var pendingPlayback: Bool?
    private var awaitingTrack = false
    private(set) var thumbnails: [String:UIImage] = [:]
    private(set) var lastPage: QueuePage?
    private(set) var route = "Checking"
    private(set) var routeChanges = 0
    private var pathMonitor: NWPathMonitor?
    private var routeTask: Task<Void, Never>?
    private var decodeTask: Task<Void, Never>?
    private var waitingSince: ContinuousClock.Instant?
    private var decoding: String?
    private var queueAttempts = 0
    var changingTrack: Bool {
        guard let writing else { return awaitingTrack }
        return ["next", "previous", "jump"].contains(writing)
    }
    private(set) var connecting = false
    private(set) var paired = false
    private(set) var live = false
    private(set) var offline = false
    private(set) var writing: String?
    private(set) var checkedAt: Date?
    private(set) var eventID = 0
    private(set) var lastReadMS: Int?
    var notice: String?

    private var bridge: Bridge?
    private var generation = 0
    private var clock = PlaybackClock()
    private var resetClock = false
    private(set) var lastControlMS: Int?
    var clockLocked: Bool { !offline && clock.locked(ProcessInfo.processInfo.systemUptime) }
    private var anchor = ProcessInfo.processInfo.systemUptime
    private var active = true
    private var offset: Int?
    private var dirty = false
    private var failures = 0
    @ObservationIgnored private var tailscale = TailscaleLaunch()
    private var expires = ContinuousClock.now
    private var stream: Task<Void, Never>?
    private var streamID = 0
    @ObservationIgnored private var requestedBands = false
    private var refresh: Task<Void, Never>?
    private var wake: Task<Void, Never>?
    private var write: Task<Void, Never>?
    private var deadline: Task<Void, Never>?

    var status: String {
        if offline { return "Reconnecting" }
        if state == nil { return "Syncing" }
        return live ? "Live · Socket.IO" : "Periodic updates"
    }

    var position: Double? {
        guard let state else { return nil }
        if offline { return state.time }
        return clock.position(at: ProcessInfo.processInfo.systemUptime, duration: state.duration) ?? state.time
    }

    var remembered: Bool { bridge?.saved != nil }
    // Only local display data can be used before the first live snapshot.
    var previewLink: Bridge? { paired && remembered && !denied ? bridge : nil }
    private(set) var libraryRevision = 0
    func libraryChanged() { libraryRevision &+= 1 }
    private(set) var storageIssue = false
    private(set) var denied = false

    func restore() {
        guard active, !paired, !connecting, bridge == nil else { return }
        do {
            guard let pc = try PCKeychain.load() else { return }
            storageIssue = false
            notice = nil
            bridge = Bridge(pc.endpoint, saved: pc)
            paired = true
            resume()
        } catch {
            storageIssue = true
            notice = "Can’t read the saved PC. Unlock the phone and retry."
        }
    }

    func checkTailscaleOnOpen() {
        guard active, paired, remembered, !connecting, !denied else { return }
        tailscale.begin(at: ProcessInfo.processInfo.systemUptime)
        let defaults = UserDefaults.standard
        let last = defaults.object(forKey: TailscaleLaunch.lastRunKey) as? Date
        if TailscaleLaunch.shouldConnectImmediately(
            enabled: defaults.bool(forKey: TailscaleLaunch.enabledKey),
            fallbackOnly: defaults.bool(forKey: TailscaleLaunch.fallbackKey),
            secondsSinceRun: last.map { Date().timeIntervalSince($0) }
        ) {
            runTailscaleShortcut()
        }
    }

    func runTailscaleShortcut() {
        guard active, UIApplication.shared.applicationState == .active,
              remembered, !connecting, writing == nil else { return }
        tailscale.finish()
        UserDefaults.standard.set(Date(), forKey: TailscaleLaunch.lastRunKey)
        UIApplication.shared.open(TailscaleLaunch.shortcut, options: [:]) { [weak self] opened in
            if !opened { self?.notice = "Couldn’t open Shortcuts. Check that it’s installed." }
        }
    }

    private func tailscaleRetry(after error: Error) -> Bool {
        guard active, remembered, !live, !denied, writing == nil else { return false }
        let defaults = UserDefaults.standard
        let last = defaults.object(forKey: TailscaleLaunch.lastRunKey) as? Date
        let action = tailscale.failed((error as? URLError)?.code,
                                      now: ProcessInfo.processInfo.systemUptime,
                                      online: route != "Offline",
                                      allowShortcut: defaults.bool(forKey: TailscaleLaunch.enabledKey),
                                      secondsSinceRun: last.map { Date().timeIntervalSince($0) })
        if action == .runShortcut { runTailscaleShortcut() }
        return action == .retrySoon
    }

    func forget() {
        do {
            try PCKeychain.remove()
            storageIssue = false
            disconnect()
        } catch { notice = "Couldn’t remove the pairing from Keychain. Try again after unlocking." }
    }

    func connect(_ code: Pairing) {
        disconnect()
        connecting = true
        let link = Bridge(code)
        bridge = link
        let id = generation
        refresh = Task {
            do {
                try await link.claim()
                guard generation == id else { return }
                refresh = nil
                connecting = false
                paired = true
                expires = .now.advanced(by: .seconds(600))
                resume()
            } catch LinkError.storage {
                guard generation == id else { return }
                storageIssue = true
                disconnect("Couldn’t save this pairing in Keychain. Check LiveContainer and use Pair device on the PC to retry.")
            } catch LinkError.denied {
                if generation == id { disconnect("The PC rejected this code or device. Check the Tailscale account and choose Pair device for a fresh code.") }
            } catch let error as URLError {
                guard generation == id else { return }
                switch error.code {
                case .cannotFindHost, .dnsLookupFailed:
                    disconnect("Cannot find the PC. Check Tailscale and MagicDNS on this device.")
                case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate:
                    disconnect("Cannot verify the PC certificate. Check the clock and Tailscale HTTPS on your PC.")
                default:
                    disconnect("Cannot reach the PC (\(error.errorCode)). Check the helper and Tailscale on both devices.")
                }
            } catch {
                if generation == id { disconnect("Pairing failed. Check Tailscale and scan a fresh code.") }
            }
        }
    }

    func disconnect(_ reason: String? = nil) {
        tailscale.finish()
        systemPlayer.stop()
        pause()
        bridge?.close()
        bridge = nil
        paired = false
        denied = false
        routeChanges = 0
        connecting = false
        offset = nil
        offline = false
        failures = 0
        notice = reason
    }

    func foreground(_ visible: Bool) {
        guard active != visible else { return }
        active = visible
        if visible {
            if paired { resume() } else { restore() }
        }
        else if connecting { disconnect("Pairing interrupted. Check the code on your PC.") }
        else {
            pause(keepDisplay: systemPlayer.enabled)
            // Background metadata polling also covers a lost feed.
            if systemPlayer.keeping { scheduleLockedRead() }
        }
    }

    private var needsLockedLevels: Bool {
        #if PRIVATE_PLAYER
        return !active && paired && remembered && !offline && !denied && systemPlayer.receivingPeaks
        #else
        return false
        #endif
    }

    private func resetLevels() {
        meter.reset()
        #if PRIVATE_PLAYER
        systemPlayer.resetPeaks()
        #endif
    }

    private func closeFeed() {
        streamID &+= 1
        stream?.cancel()
        stream = nil
        live = false
        eventID = 0
        resetLevels()
    }

    func systemPlaybackEnded() {
        if active { updateBandSubscription(); return }
        closeFeed()
        wake?.cancel()
        wake = nil
    }

    private func pause(keepDisplay: Bool = false) {
        if !keepDisplay || !needsLockedLevels { closeFeed() }
        pathMonitor?.cancel()
        pathMonitor = nil
        routeTask?.cancel()
        routeTask = nil
        decodeTask?.cancel()
        decodeTask = nil
        decoding = nil
        route = "Checking"
        queueAttempts = 0
        waitingSince = nil
        generation += 1
        for task in [refresh, wake, write, deadline] { task?.cancel() }
        refresh = nil
        wake = nil
        write = nil
        deadline = nil
        if writing != nil { notice = "Command interrupted. Check Cider before trying again." }
        writing = nil
        pendingPlayback = nil
        selecting = nil
        preview = nil
        awaitingTrack = false
        if !keepDisplay {
            state = nil
            cover = nil
            coverContext = nil
            thumbnails.removeAll()
            lastPage = nil
        }
        checkedAt = nil
        lastReadMS = nil
        lastControlMS = nil
        clock = PlaybackClock()
        resetClock = true
        dirty = false
    }

    private func resume() {
        guard active, paired, let link = bridge else { return }
        guard remembered || ContinuousClock.now < expires else { endSession(); return }
        denied = false
        let id = generation
        monitorPath(id)
        if !remembered {
            deadline = Task {
                try? await Task.sleep(until: expires, clock: .continuous)
                if generation == id { endSession() }
            }
        }
        reload()
        openFeed(link)
    }

    private var wantsBands: Bool {
        #if PRIVATE_PLAYER
        return remembered && systemPlayer.receivingPeaks
        #else
        return false
        #endif
    }

    // The subscription is negotiated once per connection. Replace it only
    // when a muted output starts or stops, never on an ordinary scene change.
    func updateBandSubscription() {
        guard stream != nil, requestedBands != wantsBands, let link = bridge else { return }
        closeFeed()
        if paired && !denied { openFeed(link) }
    }

    private func openFeed(_ link: Bridge) {
        // The helper permits one event stream per device. Keep the same feed
        // across scene changes while invalidating foreground-only operations.
        guard stream == nil, active || needsLockedLevels else { return }
        let withBands = wantsBands
        requestedBands = withBands
        streamID &+= 1
        let token = streamID
        stream = Task {
            var retry = 0
            while streamID == token && !Task.isCancelled {
                do {
                    try await link.watch(wantsBands: withBands, level: { sample in
                        guard self.streamID == token, !self.offline, self.state?.state == .playing else { return }
                        self.meter.accept(sample, at: ProcessInfo.processInfo.systemUptime)
                        #if PRIVATE_PLAYER
                        self.systemPlayer.acceptPeak(sample)
                        #endif
                    }, bands: { frame in
                        #if PRIVATE_PLAYER
                        guard self.streamID == token, self.wantsBands, !self.offline,
                              self.state?.state == .playing else { return }
                        self.meter.acceptBands(frame, at: ProcessInfo.processInfo.systemUptime)
                        self.systemPlayer.acceptBands(frame)
                        #endif
                    }, sync: { point in
                        guard self.streamID == token, self.active, !self.offline,
                              self.writing == nil, !self.resetClock else { return }
                        self.clock.tick(point, now: ProcessInfo.processInfo.systemUptime)
                    }) { hint in
                        guard self.streamID == token else { return }
                        self.tailscale.finish()
                        retry = 0
                        self.eventID = hint.id
                        self.live = hint.online
                        self.reload()
                    }
                } catch LinkError.denied {
                    if streamID == token { endSession() }
                    return
                } catch {}
                guard streamID == token, !Task.isCancelled else { return }
                resetLevels()
                if live { live = false; reload() }
                retry = min(4, retry + 1)
                try? await Task.sleep(for: .milliseconds(backoff(retry)))
            }
        }
    }

    private func monitorPath(_ id: Int) {
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let name: String
            if path.status != .satisfied { name = "Offline" }
            else if path.usesInterfaceType(.wifi) { name = "Wi-Fi" }
            else if path.usesInterfaceType(.cellular) { name = "Mobile data" }
            else { name = path.isExpensive ? "Metered" : "Other / VPN" }
            Task { @MainActor [weak self] in
                guard let self, self.generation == id, self.route != name else { return }
                let first = self.route == "Checking"
                self.route = name
                if first {
                    if name == "Offline" { self.offline = true; self.live = false }
                    return
                }
                self.offline = true
                self.live = false
                self.routeTask?.cancel()
                self.routeTask = Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled, self.generation == id else { return }
                    self.routeChanges += 1
                    self.pause(keepDisplay: true)
                    self.offline = true
                    self.resume()
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "SwiftCider.path"))
    }

    private func updateCover(_ snapshot: Snapshot) {
        if decoding == snapshot.context && decoding != nil { return }
        let context = snapshot.context
        let id = generation
        guard let data = snapshot.assets?.imageData else {
            // Let the previous palette fade out only if no replacement arrives.
            // Never label that old sleeve as the new song.
            if decoding == nil && snapshot.context == state?.context && decodeTask != nil { return }
            decodeTask?.cancel()
            decoding = nil
            coverContext = nil
            decodeTask = Task {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard generation == id, state?.context == context else { return }
                cover = nil
            }
            return
        }
        decodeTask?.cancel()
        decoding = context
        decodeTask = Task {
            let result = await Task.detached(priority: .userInitiated) { CoverArt.decode(data) }.value
            guard !Task.isCancelled, generation == id, state?.context == context else { return }
            cover = result
            coverContext = context
            publishSystemState()
        }
    }

    func loadVisibleCovers(_ ids: [String]) async {
        guard let link = bridge, active, paired, !offline else { return }
        let id = generation
        var missing = Array(Set(ids)).filter { thumbnails[$0] == nil }
        while !missing.isEmpty {
            let batch = Array(missing.prefix(12))
            missing.removeFirst(batch.count)
            for attempt in 0..<2 {
                guard id == generation, !Task.isCancelled, !offline else { return }
                do {
                    let found = try await link.thumbnails(batch)
                    guard id == generation, !Task.isCancelled else { return }
                    let decoded = await Task.detached(priority: .userInitiated) {
                        found.compactMapValues { CoverArt.thumbnail($0) }
                    }.value
                    guard id == generation, !Task.isCancelled, active, paired else { return }
                    thumbnails.merge(decoded) { _, newer in newer }
                    break
                } catch LinkError.denied {
                    if id == generation && !Task.isCancelled { endSession() }
                    return
                } catch {
                    if attempt == 0 { try? await Task.sleep(for: .milliseconds(550)) }
                }
            }
        }
    }

    private func endSession() {
        tailscale.finish()
        systemPlayer.stop("Access ended")
        if remembered {
            pause()
            denied = true
            offline = true
            return
        }
        disconnect("Session ended. Check access on the PC and start a new trial.")
    }

    private func backoff(_ count: Int) -> Int {
        min(remembered ? 5000 : 15000, 900 << min(4, count)) + Int.random(in: 0...350)
    }

    func page(_ index: Int?) {
        guard writing == nil, !offline else { return }
        offset = index
        reload()
    }

    private var missingCoverReads = 0
    private func scheduleLockedRead() {
        guard !active, systemPlayer.keeping, paired, remembered, !offline, !denied else { return }
        if needsLockedLevels, let bridge { openFeed(bridge) }
        let id = generation
        let session = systemPlayer.session
        let missing = state?.context == nil || (state?.currentCover != nil && state?.assets?.artwork == nil)
        missingCoverReads = missing ? min(missingCoverReads + 1, 5) : 0
        let delay = missing && missingCoverReads < 4 ? 1 : (state?.state == .playing ? 4 : 12)
        wake?.cancel()
        wake = Task {
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard id == generation, session == systemPlayer.session, !active, systemPlayer.keeping else { return }
            #if PRIVATE_PLAYER
            guard systemPlayer.loopRunning else { systemPlayer.stop("Audio stopped"); return }
            #endif
            reload()
        }
    }

    private var retryLyricsContext: String?

    func retryLyrics() {
        guard !offline, !changingTrack, let state, state.lyricsPending != true,
              state.assets?.lyrics?.lines.isEmpty != false, let context = state.context else { return }
        retryLyricsContext = context
        reload()
    }

    // Each successful GET replaces all tickets. Serialize snapshots and writes.
    func reload() {
        guard active || systemPlayer.keeping, paired, let link = bridge else { return }
        if denied { resume(); return }
        wake?.cancel()
        if refresh != nil || writing != nil { dirty = true; return }
        dirty = false
        let id = generation
        let page = active ? offset : nil
        let retryLyrics = retryLyricsContext
        retryLyricsContext = nil
        refresh = Task {
            let start = ProcessInfo.processInfo.systemUptime
            var waitingForVPN = false
            do {
                let reading = try await link.playerSnapshot(previous: state, offset: page, event: eventID, waitForCover: !active && missingCoverReads < 2, retryLyrics: retryLyrics)
                let fresh = reading.value
                guard generation == id else { return }
                tailscale.finish()
                anchor = ProcessInfo.processInfo.systemUptime
                lastReadMS = Int((anchor - start) * 1000)
                clock.snapshot(fresh, now: anchor, roundTrip: anchor - start, workMS: reading.workMS,
                               sampleMS: reading.sampleMS, event: reading.event, reset: resetClock || offline)
                resetClock = false
                checkedAt = Date()
                failures = 0
                offline = route == "Offline" || routeTask != nil
                if fresh.context != state?.context || fresh.revision != state?.revision || decoding == nil {
                    updateCover(fresh)
                }
                if fresh.queuePending == true {
                    queueAttempts += 1
                    if waitingSince == nil { waitingSince = .now }
                    if let waitingSince, waitingSince.duration(to: .now) > .seconds(3) { lastPage = nil }
                } else {
                    queueAttempts = 0
                    waitingSince = nil
                    lastPage = fresh.assets?.queue
                    let keys = Set(lastPage?.items.compactMap(\.cover) ?? [])
                    if thumbnails.count > 32 { thumbnails = thumbnails.filter { keys.contains($0.key) } }
                }
                if fresh.state != .playing || fresh.context != state?.context { resetLevels() }
                state = fresh
                if writing == nil {
                    awaitingTrack = false
                    preview = nil
                    pendingPlayback = nil
                }
                #if PRIVATE_PLAYER
                if active && !systemPlayer.enabled {
                    systemPlayer.startIfReady(self)
                } else {
                    publishSystemState()
                }
                #else
                publishSystemState()
                #endif
            } catch LinkError.denied {
                if generation == id { endSession() }
                return
            } catch {
                guard generation == id else { return }
                offline = true
                systemPlayer.stop("PC unavailable")
                pendingPlayback = nil
                awaitingTrack = false
                preview = nil
                failures += 1
                waitingForVPN = tailscaleRetry(after: error)
            }
            refresh = nil
            guard writing == nil else { return }
            if !active { scheduleLockedRead(); return }
            let playing = state?.state == .playing
            let poll = live ? (playing ? 7000 : 12000) : (playing ? 2500 : 4500)
            let recover = queueAttempts > 0 && queueAttempts <= 5 ? 450 : poll
            let delay = waitingForVPN ? 700 : (offline ? backoff(failures) : (dirty ? 90 : recover))
            wake = Task {
                try? await Task.sleep(for: .milliseconds(delay))
                if !Task.isCancelled && generation == id { reload() }
            }
        }
    }

    func publishSystemState() {
        guard systemPlayer.enabled, let state, !offline else { return }
        // Publish the new image in the same update as its title, even when
        // palette sampling hasn't returned yet. Never reuse another track's art.
        let picture = artwork ?? state.assets?.imageData.flatMap { UIImage(data: $0) }
        systemPlayer.publish(state, position: position, cover: picture)
    }

    // Foreground polling stops at lock. A native command gets a single
    // bounded transaction using the existing paired session in memory.
    func receiveSystemCommand(_ input: SystemTransport,
                              allowed: @escaping @MainActor () -> Bool = { true }) {
        guard systemPlayer.enabled, paired, remembered, !denied, !offline,
              let link = bridge, let shown = state, writing == nil, !awaitingTrack else {
            systemPlayer.result("Busy or disconnected")
            return
        }
        let id = generation
        let pending = refresh
        let start = ProcessInfo.processInfo.systemUptime
        let playerSession = systemPlayer.session
        let operation = input.isVolume ? "systemVolume" : "system"
        writing = operation
        systemPlayer.result("Checking Cider")
        wake?.cancel()
        write = Task {
            let background = UIApplication.shared.beginBackgroundTask(withName: "Cider control") { [weak self] in
                guard let self, self.generation == id, self.writing == operation else { return }
                self.write?.cancel()
            }
            defer {
                if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
                if generation == id {
                    writing = nil
                    write = nil
                    if !input.isVolume { resetClock = true }
                    if active { reload() } else { scheduleLockedRead() }
                }
            }
            @MainActor func valid() -> Bool {
                !Task.isCancelled && generation == id && systemPlayer.enabled && systemPlayer.session == playerSession && bridge === link && !offline
            }
            await pending?.value
            guard valid() else { return }
            guard allowed() else { systemPlayer.result("Change cancelled"); return }
            do {
                let check = try await link.snapshot(previous: state, offset: nil, event: eventID)
                guard valid() else { return }
                var fresh = check.value
                if allowed(), let command = input.command(shown: shown, fresh: fresh),
                   ProcessInfo.processInfo.systemUptime - start < 5 {
                    let reply = try await link.send(command)
                    guard valid() else { return }
                    systemPlayer.result(reply.result == "confirmed" ? "Confirmed by PC" : "Check playback")
                    if !input.isVolume { offset = nil }
                    let read = try await link.playerSnapshot(previous: fresh, offset: offset, event: eventID, waitForCover: !input.isVolume)
                    guard valid() else { return }
                    fresh = read.value
                } else {
                    systemPlayer.result("Refreshed · tap again")
                }
                anchor = ProcessInfo.processInfo.systemUptime
                checkedAt = Date()
                if !input.isVolume || fresh.context != state?.context { clock = PlaybackClock() }
                updateCover(fresh)
                if fresh.state != .playing || fresh.context != state?.context { resetLevels() }
                state = fresh
                publishSystemState()
            } catch LinkError.denied {
                if generation == id { endSession() }
            } catch {
                if generation == id && systemPlayer.session == playerSession { systemPlayer.stop("Check connection") }
            }
        }
    }

    var pairedLink: Bridge? {
        active && paired && remembered && !offline && !denied && state != nil ? bridge : nil
    }

    func continueOnPhone(_ phone: PhoneMusic, from before: Snapshot,
                         to destination: PhoneMusic.Destination) async throws -> SongTransfer {
        let changed = PhoneHandoffError("Cider changed. Check the song and try again.")
        let interrupted = PhoneHandoffError("Connection interrupted. Check both players before trying again.")
        guard writing == nil, !awaitingTrack, let link = pairedLink,
              let shown = DesktopTransfer(before) else { throw changed }
        let id = generation
        writing = "handoff"
        wake?.cancel()
        notice = nil
        defer {
            if generation == id {
                writing = nil
                resetClock = true
                reload()
            }
        }
        func valid() -> Bool {
            !Task.isCancelled && id == generation && pairedLink === link &&
                UIApplication.shared.applicationState == .active
        }
        await refresh?.value
        guard valid() else { throw interrupted }
        do {
            let fresh = try await link.snapshot(previous: state, offset: offset, event: eventID).value
            guard valid(), let source = DesktopTransfer(fresh), source.canStart(from: shown) else { throw changed }
            phone.sample()
            guard phone.destination == destination else { throw PhoneHandoffError("Check the current song in Apple Music.") }
            if source.playing {
                guard fresh.permits("pause", from: before), let ticket = fresh.tickets["pause"] else { throw changed }
                let reply = try await link.send(Command(action: "pause", ticket: ticket, value: nil))
                guard valid(), reply.result == "confirmed" else { throw changed }
            }
            var previous = source
            var last = fresh
            for _ in 0..<6 {
                try await Task.sleep(for: .milliseconds(120))
                guard valid() else { throw interrupted }
                last = try await link.snapshot(previous: last, offset: offset, event: eventID).value
                guard valid(), let current = DesktopTransfer(last), current.sameRecording(as: source),
                      !current.playing, abs(current.song.ms - source.song.ms) <= (source.playing ? 4500 : 80)
                else { throw changed }
                if let point = current.pausedPosition(after: previous) {
                    phone.sample()
                    guard phone.destination == destination else { throw PhoneHandoffError("Apple Music changed. Cider is paused.") }
                    state = last
                    resetLevels()
                    systemPlayer.yieldToMusic()
                    try await phone.receive(point, from: destination, valid: valid)
                    return point
                }
                previous = current
            }
            throw PhoneHandoffError("Cider’s pause position didn’t settle. Check the PC before trying again.")
        } catch LinkError.denied {
            if generation == id { endSession() }
            throw PhoneHandoffError("Access denied. Check the Windows helper.")
        } catch let error as PhoneHandoffError {
            throw error
        } catch {
            throw interrupted
        }
    }

    // Serialize handoff with playback controls. Refresh the ticket before
    // pausing the phone, then make a single, non-replayed command.
    func continueOnPC(_ source: PhoneMusic, from before: Snapshot) async -> String? {
        guard writing == nil, !awaitingTrack, let link = pairedLink,
              let expected = source.transfer, let action = before.transferAction(expected) else { return "Check both players and try again." }
        let id = generation
        let row = source.song?.row
        let start = ProcessInfo.processInfo.systemUptime
        writing = "handoff"
        notice = nil
        wake?.cancel()
        defer {
            if id == generation {
                writing = nil
                offset = nil
                resetClock = true
                reload()
            }
        }
        func valid() -> Bool {
            !Task.isCancelled && id == generation && pairedLink === link
        }
        await refresh?.value
        guard valid() else { return "Connection changed. Check both players." }
        do {
            let latest = try await link.snapshot(previous: state, offset: offset, event: eventID)
            guard valid(), latest.value.transferAction(expected) == action, latest.value.permits(action, from: before),
                  let ticket = latest.value.tickets[action],
                  ProcessInfo.processInfo.systemUptime - start < 4 else {
                return "Cider changed or took too long. Check the PC and try again."
            }
            guard let song = await source.freeze(expected, row: row), valid(), latest.value.transferAction(song) == action else {
                return "Couldn’t confirm the paused song. Check Apple Music before trying again."
            }
            let reply = try await link.send(Command(action: action, ticket: ticket, value: .handoff(song)))
            guard valid() else { return "Connection changed. Check both players." }
            switch reply.result {
            case "confirmed": return nil
            case "stale": return "The PC changed. Check both players before trying again."
            case "queued": return "Cider couldn’t confirm the queue order. Check Up Next before trying again."
            case "order": return "The song started, but the following queue order couldn’t be verified. Check Cider."
            case "loading": return "Cider switched tracks but couldn’t verify the new song in time. Check the PC before resuming."
            case "position": return "Cider couldn’t hold the phone position. If the same song is paused on the PC, tap Continue to seek without adding it again."
            default: return "Transfer unconfirmed. Check both players before trying again."
            }
        } catch LinkError.denied {
            if id == generation { endSession() }
            return "Access denied. Check the Windows helper."
        } catch {
            return "Connection interrupted. Check both players before trying again."
        }
    }

    func send(_ action: String, _ value: Command.Value? = nil, from before: Snapshot, playlist: String? = nil) {
        guard writing == nil, !awaitingTrack, active, paired, !offline, let link = bridge else { return }
        let id = generation
        let tapped = ProcessInfo.processInfo.systemUptime
        let pending = refresh
        writing = action
        if action == "play" || action == "pause" { pendingPlayback = action == "play" }
        let starting = ["startSelection", "shuffleSelection"].contains(action)
        if starting, case .library(let key)? = value { selecting = key }
        preview = before.preview(for: action, value: value)
        notice = nil
        wake?.cancel()
        write = Task {
            await pending?.value
            guard id == generation else { return }
            defer {
                if generation == id {
                    selecting = nil
                    awaitingTrack = changingTrack && notice == nil && !offline
                    if !awaitingTrack { preview = nil }
                    if notice != nil || offline { pendingPlayback = nil }
                    writing = nil
                    reload()
                }
            }
            guard !offline, let state, state.permits(action, from: before), let ticket = state.tickets[action],
                  ProcessInfo.processInfo.systemUptime - anchor < 20, remembered || ContinuousClock.now < expires else {
                notice = "Playback changed. Check the latest state and try again."
                return
            }
            if starting || ["jump","next","previous"].contains(action) { offset = nil }
            do {
                let reply = try await link.send(Command(action: action, ticket: ticket, value: value))
                if id == generation {
                    notice = reply.message
                    if action == "favourite" { libraryChanged() }
                    if starting {
                        resetClock = true
                        if reply.result == "started" {
                            lastStarted = selecting
                            if let playlist { playlistUsage.used(playlist) }
                        }
                    }
                    if ["collectionGrew", "addedNext", "addedLast", "playlistAddedNext", "playlistAddedLast"].contains(reply.result) {
                        if let playlist { playlistUsage.used(playlist) }
                        let confirmation = notice
                        Task {
                            try? await Task.sleep(for: .seconds(2))
                            if id == generation, notice == confirmation, writing == nil { notice = nil }
                        }
                    }
                    lastControlMS = Int((ProcessInfo.processInfo.systemUptime - tapped) * 1000)
                    if ["seek","play","pause","next","previous","jump","rate"].contains(action) { resetClock = true }
                }
            } catch LinkError.denied {
                if id == generation { endSession() }
            } catch {
                if id == generation { notice = "Result uncertain. Check Cider before trying again." }
            }
        }
    }
}

#if DEBUG
// Static Xcode canvas sample. No transport, credentials or simulated command results.
extension Remote {
    static func canvas() -> Remote {
        let sample = Remote()
        let rows = ["Glass Tides", "Coast Road", "Night Drive", "Soft Focus"].enumerated().map {
            QueuePage.Row(index: $0.offset, title: $0.element, artist: "North Pier", selectable: false)
        }
        let page = QueuePage(offset: 0, position: 0, total: rows.count, mode: "unknown", items: rows)
        let lyrics = Lyrics(timed: false, wordLines: 0, spanLines: 0, lines: [
            .init(text: "We left before the morning", start: nil, words: nil),
            .init(text: "And watched the harbour turn to gold", start: nil, words: nil)
        ])
        sample.state = Snapshot(state: .paused, title: "Glass Tides", artist: "North Pier", album: "Offshore",
                                time: 71, duration: 209, volume: 0.4, rate: 1, shuffle: false, autoplay: false,
                                repeat: "none", tickets: [:], revision: nil, context: nil, moveBlocked: false,
                                assets: Assets(queue: page, lyrics: lyrics, artwork: nil))
        return sample
    }
}
#endif
