import SwiftUI

struct QueueView: View {
    let remote: Remote
    let state: Snapshot
    let visible: Bool
    var embedded = false
    @State private var move: Move?
    @State private var visibleRows: [Int] = []
    @Environment(\.accessibilityReduceMotion) private var reduce

    private struct Move: Identifiable {
        let id = UUID()
        let before: Snapshot
        let item: QueuePage.Row
        let to: Int
    }

    private var coverIDs: [String] {
        guard visible, !remote.offline, let page = state.assets?.queue else { return [] }
        return page.items.filter { visibleRows.contains($0.index) && $0.index != page.position }
            .compactMap(\.cover)
    }

    var body: some View {
        if let page = state.assets?.queue ?? remote.lastPage {
            let pending = state.queuePending == true || remote.changingTrack
            VStack(alignment: .leading, spacing: 8) {
                if embedded {
                    HStack(spacing: 8) {
                        Text("Continue Playing").font(.headline)
                        if pending { ProgressView().controlSize(.small) }
                        if page.mode != "off" || state.moveBlocked {
                            Image(systemName: "sparkles").foregroundStyle(.secondary)
                                .accessibilityLabel("Queue moves unavailable")
                        }
                        Spacer()
                        Menu {
                            Button("Earlier") { remote.page(max(0, page.offset - 16)) }.disabled(page.offset == 0)
                            Button("Current") { remote.page(nil) }
                            Button("Later") { remote.page(page.offset + 16) }
                                .disabled(page.items.count < 16 || page.offset + page.items.count >= (page.total ?? Int.max))
                        } label: {
                            HStack(spacing: 5) {
                                if let count = page.total { Text("\(count) songs") }
                                Image(systemName: "ellipsis.circle")
                            }.font(.subheadline).frame(minWidth: 44, minHeight: 44)
                        }.accessibilityLabel("Queue pages")
                    }
                } else {
                HStack {
                    Text("Queue").font(.largeTitle.bold())
                    Spacer()
                    if pending { ProgressView().accessibilityLabel("Updating queue") }
                    else if let count = page.total { Text("\(count) songs").foregroundStyle(.secondary) }
                }
                HStack {
                    Button("Earlier") { remote.page(max(0, page.offset - 16)) }.disabled(page.offset == 0)
                    Spacer()
                    Button("Current") { remote.page(nil) }
                    Spacer()
                    Button("Later") { remote.page(page.offset + 16) }
                        .disabled(page.items.count < 16 || page.offset + page.items.count >= (page.total ?? Int.max))
                }.buttonStyle(.glass).font(.subheadline)
                Group {
                    if pending { Text("Updating queue…") }
                    else if state.moveBlocked { Text("Order didn’t settle. Moves paused for this session.") }
                    else if page.mode == "off" { Text("Use the menu on an upcoming track to move it.") }
                    else if page.mode == "unknown" { Text("Smart Queue status unknown. Moves paused.") }
                    else { Label("Smart Queue controls the order", systemImage: "sparkles") }
                }.font(.footnote).foregroundStyle(.secondary).frame(minHeight: 22)
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(page.items) { row in
                                VStack(alignment: .leading, spacing: 6) {
                                    if embedded {
                                        if row.index == page.position && row.index != page.items.last?.index {
                                            EmptyView()
                                        } else {
                                            entry(row, page: page)
                                        }
                                    } else {
                                    if row.index == page.position {
                                        Text("Now Playing").font(.title3.bold()).padding(.top, 10)
                                    } else if row.index == max(page.position + 1, page.offset) {
                                        Text("Up Next").font(.title3.bold()).padding(.top, 16)
                                    } else if row.index == page.offset && row.index < page.position {
                                        Text("History").font(.headline).foregroundStyle(.secondary)
                                    }
                                    entry(row, page: page)
                                    }
                                }.id(row.index)
                            }
                        }.scrollTargetLayout()
                        if page.items.isEmpty { Text("No tracks on this page.") }
                    }
                    .scrollIndicators(embedded ? .hidden : .automatic)
                    .mask {
                        LinearGradient(colors: [.black, .black, embedded ? .clear : .black],
                                       startPoint: UnitPoint(x: 0.5, y: 0.71), endPoint: .bottom)
                    }
                    .onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.06) { visibleRows = $0.sorted() }
                    .onChange(of: [page.offset, page.position], initial: true) { old, new in
                        let desired = embedded && page.items.contains(where: { $0.index == page.position + 1 })
                            ? page.position + 1 : page.position
                        let target = page.items.contains { $0.index == desired } ? desired : page.offset
                        withAnimation(reduce || old == new ? nil : .smooth(duration: 0.38)) {
                            proxy.scrollTo(target, anchor: .top)
                        }
                    }
                }
                .opacity(state.queuePending == true ? 0.62 : 1)
                .animation(reduce ? nil : .easeInOut(duration: 0.23), value: pending)
            }
            .padding(.horizontal, embedded ? 0 : 20)
            .disabled(pending || remote.writing != nil)
            .task(id: coverIDs) {
                let ids = coverIDs
                guard !ids.isEmpty else { return }
                do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
                await remote.loadVisibleCovers(ids)
            }
            .alert(item: $move) { proposed in
                Alert(title: Text("Move on the PC?"),
                      message: Text("Move “\(proposed.item.title)” one place \(proposed.to > proposed.item.index ? "down" : "up")?"),
                      primaryButton: .default(Text("Move")) {
                          remote.send("move", .move(proposed.item.index, proposed.to), from: proposed.before)
                      }, secondaryButton: .cancel())
            }
        } else if state.queuePending == true {
            ContentUnavailableView("Updating queue", systemImage: "arrow.triangle.2.circlepath",
                                   description: Text("Waiting for a consistent order from Cider."))
        } else {
            ContentUnavailableView("Queue unavailable", systemImage: "list.bullet",
                                   description: Text("Check Queue access in Cider and refresh."))
        }
    }

    private func entry(_ row: QueuePage.Row, page: QueuePage) -> some View {
        let current = row.index == page.position
        let up = page.canMove(row.index, to: row.index - 1, in: state)
        let down = page.canMove(row.index, to: row.index + 1, in: state)
        let thumb = row.cover.flatMap { remote.thumbnails[$0] }
        return HStack {
            Button { remote.send("jump", .number(row.index), from: state) } label: {
                HStack(spacing: 13) {
                    Sleeve(image: current && state.queuePending != true ? (remote.artwork ?? thumb) : thumb, radius: 7)
                        .frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: row.title.isEmpty ? "Untitled" : row.title)
                            .font(.body.weight(.medium)).foregroundStyle(current ? Color.pink : Color.primary)
                        Text(verbatim: row.artist).font(.subheadline).foregroundStyle(.secondary)
                    }.lineLimit(1)
                    Spacer(minLength: 0)
                    if current {
                        Group {
                            if state.state == .playing {
                                PlaybackWave(meter: remote.meter, playing: visible && !remote.offline)
                            } else { Image(systemName: "pause.fill") }
                        }
                        .foregroundStyle(.pink).padding(.trailing, 10)
                    }
                }.frame(maxWidth: .infinity, minHeight: 52, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(current || !row.selectable || state.tickets["jump"] == nil)
            if remote.preview?.index == row.index {
                ProgressView().controlSize(.small).padding(.trailing, 8)
            } else if up || down {
                Menu {
                    if up { Button("Move up", systemImage: "arrow.up") {
                        move = Move(before: state, item: row, to: row.index - 1)
                    } }
                    if down { Button("Move down", systemImage: "arrow.down") {
                        move = Move(before: state, item: row, to: row.index + 1)
                    } }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44)
                }.accessibilityLabel("Move \(row.title)")
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(.white.opacity(current ? 0.09 : 0), in: .rect(cornerRadius: 10))
    }
}

struct LyricTimingControls: View {
    @AppStorage("swiftCider.lyricLeadMS") private var lead = 0.0
    private var label: String {
        if lead == 0 { return "Automatic" }
        return "\(Int(abs(lead))) ms " + (lead > 0 ? "earlier" : "later")
    }

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Text(label).font(.subheadline.bold()).monospacedDigit()
                Spacer()
                Button("Reset") { lead = 0 }.disabled(lead == 0)
            }
            HStack(spacing: 12) {
                Button("Later") { lead = max(-1000, lead - 25) }.frame(minHeight: 44)
                Slider(value: $lead, in: -1000...1000, step: 25)
                    .accessibilityLabel("Lyric timing").accessibilityValue(label)
                Button("Earlier") { lead = min(1000, lead + 25) }.frame(minHeight: 44)
            }
        }
        .font(.subheadline.weight(.medium))
        .padding(.horizontal, 18).padding(.vertical, 9)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }
}

struct LyricsView: View {
    @AppStorage("swiftCider.lyricLeadMS") private var lead = 0.0
    private var lyricTime: Double? {
        PlaybackClock.lyricTime(remote.position, offsetMS: lead, rate: remote.state?.rate ?? 1)
    }
    let remote: Remote
    let lyrics: Lyrics?
    let visible: Bool
    var immersive = false
    var embedded = false
    var padSize: CGFloat? = nil
    @State private var focusLine: Int?
    @State private var viewport: CGFloat = 500
    private var anchor: UnitPoint {
        if padSize != nil { return .center }
        return UnitPoint(x: 0.5, y: embedded ? min(0.42, 77 / max(1, viewport - 70)) : 0.32)
    }
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var follow = true
    @State private var selectedLines: IndexSet?
    private var lyricFont: Font {
        if let padSize { return .system(size: padSize, weight: .bold) }
        return immersive && !embedded ? .title.bold() : .largeTitle.weight(.bold)
    }
    private var stopped: Bool { !visible || remote.state?.state != .playing || remote.offline }

    var body: some View {
        if let lyrics, !lyrics.lines.isEmpty {
            let active = selectedLines ?? lyrics.activeLines(at: lyricTime)
            let current = active.first
            let focus = focusLine ?? current
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: padSize.map { $0 * 0.67 } ?? (immersive ? 19 : 25)) {
                        ForEach(lyrics.lines.indices, id: \.self) { index in
                            let line = lyrics.lines[index]
                            let selected = active.contains(index)
                            let distance = selected ? 0 : abs(index - (focus ?? index))
                            selectableLine(line, selected: selected, row: index, proxy: proxy)
                                .font(lyricFont)
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .scaleEffect(distance == 0 || reduce || !lyrics.timed ? 1 : 0.965, anchor: .leading)
                                .opacity(!lyrics.timed || selected || !line.spans.isEmpty ? 1 : follow ? 0.40 : 0.76)
                                .blur(radius: reduce || !follow || !lyrics.timed ? 0 : min(3.4, Double(distance) * 1.45))
                                .animation(reduce ? nil : .smooth(duration: 0.36), value: focus)
                                .animation(reduce ? nil : .smooth(duration: selected ? 0.16 : 0.38), value: selected)
                                .accessibilityAddTraits(selected ? .isSelected : [])
                                .id(index)
                        }
                    }
                    .padding(.horizontal, immersive ? 12 : 28)
                    .padding(.top, padSize != nil && lyrics.timed ? viewport / 2 : (embedded ? 76 : 48))
                    .padding(.bottom, padSize != nil ? viewport / 2 : max(270, viewport - 94))
                }
                .scrollIndicators(.hidden)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewport = $0 }
                .onChange(of: viewport) { _, _ in
                    if padSize != nil, follow, let focus, !voiceOver { proxy.scrollTo(focus, anchor: .center) }
                }
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting { follow = false }
                }
                .onChange(of: focus, initial: true) { previous, row in
                    guard follow, let row, !voiceOver else { return }
                    if previous == row {
                        proxy.scrollTo(row, anchor: anchor)
                    } else { scroll(proxy, row) }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !follow, lyrics.timed {
                        Button("Follow lyrics", systemImage: "arrow.up.and.down") {
                            follow = true
                            if let current { scroll(proxy, current) }
                        }.buttonStyle(.glass).padding()
                    }
                }
            }
            .background {
                // Only invalidate the scrolling view on a line boundary.
                // Each active line runs its own display-linked word sweep.
                TimelineView(.animation(paused: stopped || !lyrics.timed)) { _ in
                    let time = lyricTime
                    let rows = lyrics.activeLines(at: time)
                    // Start moving the page ahead of the next vocal. Only
                    // the real playback clock drives the word highlight.
                    let focus = embedded && !stopped && !reduce
                        ? lyrics.current(at: time.map { $0 + 0.38 }) : rows.first
                    Color.clear
                        .onChange(of: rows, initial: true) { _, next in selectedLines = next }
                        .onChange(of: focus, initial: true) { _, next in focusLine = next }
                }
            }
        } else if remote.state?.lyricsPending == true {
            ProgressView("Loading lyrics…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 10) {
                Text("No lyrics yet").font(.headline)
                Button("Try Again") { remote.retryLyrics() }
                    .buttonStyle(.glass)
                    .disabled(remote.offline || remote.changingTrack)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, _ row: Int) {
        withAnimation(reduce ? nil : .spring(duration: 0.51, bounce: 0.025)) {
            proxy.scrollTo(row, anchor: anchor)
        }
    }

    @ViewBuilder private func selectableLine(_ line: Lyrics.Line, selected: Bool, row: Int,
                                             proxy: ScrollViewProxy) -> some View {
        if lyrics?.timed == true, let state = remote.state, state.tickets["seek"] != nil,
           let target = line.seekTarget(duration: state.duration) {
            Button {
                guard visible, !remote.offline, remote.writing == nil else { return }
                follow = true
                if !voiceOver { scroll(proxy, row) }
                remote.send("seek", .seconds(target), from: state)
            } label: {
                lineView(line, selected: selected)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(line.text)
            .accessibilityHint("Seek to " + clock(target))
        } else {
            lineView(line, selected: selected)
                .accessibilityElement(children: .ignore).accessibilityLabel(line.text)
        }
    }

    @ViewBuilder private func lineView(_ line: Lyrics.Line, selected: Bool) -> some View {
        // Keep the same shaped Text when a line gains or loses focus. Only
        // the active rows request display ticks or read the playback clock.
        if lyrics?.timed == true, !line.spans.isEmpty {
            let text = timedText(line)
            TimelineView(.animation(paused: stopped || !selected)) { _ in
                text.textRenderer(WordSweep(time: selected ? (lyricTime ?? -1) : .infinity,
                                            reduce: reduce, emphasis: selected ? 1 : 0,
                                            dim: follow ? 0.40 : 0.76))
            }
        } else {
            Text(verbatim: line.text)
        }
    }

    private func timedText(_ line: Lyrics.Line) -> Text {
        var next = line.text.startIndex
        var output = Text(verbatim: "")
        for (word, range) in line.spans {
            let gap = Text(verbatim: String(line.text[next..<range.lowerBound]))
            let timed = Text(verbatim: String(line.text[range])).customAttribute(Interval(id: word.index, start: word.start, end: word.end))
            output = Text("\(output)\(gap)\(timed)")
            next = range.upperBound
        }
        let tail = Text(verbatim: String(line.text[next...]))
        return Text("\(output)\(tail)")
    }
}

private struct Interval: TextAttribute {
    let id: Int
    let start, end: Double
}

private struct WordSweep: TextRenderer {
    let time: Double
    let reduce: Bool
    var emphasis: Double
    var dim: Double

    // Only the row's focus animates implicitly. Syllable progress follows
    // the display clock directly, including when seeking backwards.
    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(emphasis, dim) }
        set { emphasis = newValue.first; dim = newValue.second }
    }

    var displayPadding: EdgeInsets {
        EdgeInsets(top: 18, leading: 14, bottom: 14, trailing: 14)
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        if emphasis <= 0 {
            var idle = context
            idle.opacity *= dim
            for line in layout { idle.draw(line) }
            return
        }
        let bright = dim + (1 - dim) * emphasis
        // The same syllable can span multiple runs after shaping or wrapping.
        // Measure only the ones currently being sung.
        var widths: [Int: CGFloat] = [:]
        if !reduce {
            for line in layout {
                for run in line {
                    if let word = run[Interval.self], time > word.start, time < word.end {
                        widths[word.id, default: 0] += run.typographicBounds.rect.width
                    }
                }
            }
        }
        var offsets: [Int: CGFloat] = [:]
        for line in layout {
            for run in line {
                var layer = context
                guard let word = run[Interval.self] else {
                    layer.opacity *= bright
                    layer.draw(run)
                    continue
                }
                let effect = LyricSweep(time: time, start: word.start, end: word.end, reduceMotion: reduce)
                guard effect.progress > 0, effect.progress < 1, let width = widths[word.id], width > 0 else {
                    layer.opacity *= effect.progress >= 1 ? bright : dim
                    layer.draw(run)
                    continue
                }
                let box = run.typographicBounds.rect
                let mask = effect.mask(bounds: box, total: width, offset: offsets[word.id, default: 0],
                                       rtl: run.layoutDirection == .rightToLeft)
                offsets[word.id, default: 0] += box.width
                let rise = box.height * CGFloat(effect.lift * emphasis)
                let scale = 1 + CGFloat((effect.scale - 1) * emphasis)
                layer.translateBy(x: box.midX, y: box.midY - rise)
                layer.scaleBy(x: scale, y: scale)
                layer.translateBy(x: -box.midX, y: -box.midY)
                // Draw a single moving glyph layer. Its alpha passes smoothly
                // from the lit text to the dim text without a second baseline.
                layer.clipToLayer { alpha in
                    let ramp = Gradient(colors: [.white.opacity(bright), .white.opacity(dim)])
                    alpha.fill(Path(box.insetBy(dx: -16, dy: -16)),
                               with: .linearGradient(ramp, startPoint: mask.from, endPoint: mask.to))
                }
                layer.addFilter(.shadow(color: .white.opacity(effect.glow * emphasis),
                                        radius: min(8, box.height * 0.15)))
                layer.draw(run, options: .disablesSubpixelQuantization)
            }
        }
    }
}
