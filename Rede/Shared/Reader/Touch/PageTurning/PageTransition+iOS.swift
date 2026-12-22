#if os(iOS)
extension PageTransition {
    func makeTurner(reader: Reader) -> any PageTurner {
        switch self {
        case .none: InstantTurner(reader: reader)
        case .curl: PageCurl(reader: reader)
        }
    }
}
#endif
