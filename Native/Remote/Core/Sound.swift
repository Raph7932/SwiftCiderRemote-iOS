import Foundation

struct SoundState: Decodable {
    let ticket: String
    let values: [String: String]

    enum Field: String {
        case listening, atmos, output, crossfade, smoothSkip, duration, automix, vocalGuard, tempoAlign
    }

    struct Change: Encodable {
        let ticket, field, value, previous: String
        enum CodingKeys: String, CodingKey { case ticket, field, value }
    }

    func change(_ field: Field, to value: String) -> Change? {
        guard ticket.utf8.count == 64, ticket.allSatisfy(\.isHexDigit),
              let old = values[field.rawValue], old != value else { return nil }
        switch field {
        case .listening:
            guard values["listeningAvailable"] == "on",
                  ["off", "game", "antifatigue", "cozy"].contains(value) else { return nil }
        case .atmos:
            guard ["off", "standard", "binaural"].contains(value) else { return nil }
        case .output:
            guard ["off", "capture", "exclusive"].contains(value) else { return nil }
        case .duration:
            guard let seconds = Int(value), (0...30).contains(seconds), String(seconds) == value else { return nil }
        default:
            guard ["on", "off"].contains(value) else { return nil }
        }
        return Change(ticket: ticket, field: field.rawValue, value: value, previous: old)
    }
}
