enum ReaderPageLayout: String, CaseIterable, Identifiable, Codable {
    case auto, single, double

    static let `default` = Self.auto

    var id: Self { self }

    var name: String {
        switch self {
        case .auto: "自动"
        case .single: "单栏"
        case .double: "双栏"
        }
    }

    var cssValue: String {
        switch self {
        case .auto: "auto"
        case .single: "1"
        case .double: "2"
        }
    }
}
