#if os(iOS)
extension PageTransition {
    func makeTurner(reader: Reader) -> any PageTurner {
        switch self {
        case .none: InstantTurner(reader: reader)
        case .slide: SlideTurner(reader: reader)
        case .curl: PageCurl(reader: reader)
        }
    }
}

extension PageTurner {
    var coversDecor: Bool { false }
    var isTransitioning: Bool { false }
    func cancelTurn() {}
}
#endif
