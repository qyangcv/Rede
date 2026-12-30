import Foundation

nonisolated struct EntryID: Hashable, Codable, Sendable, Identifiable, CustomStringConvertible {
    let rawValue: UUID

    var id: UUID { rawValue }
    var uuidString: String { rawValue.uuidString }
    var description: String { rawValue.uuidString }

    init(_ rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }

    init?(uuidString: String) {
        guard let uuid = UUID(uuidString: uuidString) else { return nil }
        self.rawValue = uuid
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let uuid = UUID(uuidString: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid EntryID UUID string")
        }
        self.rawValue = uuid
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue.uuidString)
    }
}
