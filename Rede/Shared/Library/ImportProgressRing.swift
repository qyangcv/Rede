import SwiftUI

struct ImportProgressRing: View {
    private let fraction: Double?
    private let animationValue: Double
    private let size: CGFloat
    private let lineWidth: CGFloat

    init(progress: ImportProgress) {
        fraction = progress.total > 1 ? max(Double(progress.completed) / Double(progress.total), 0.08) : nil
        animationValue = Double(progress.completed)
        size = 15
        lineWidth = 2
    }

    init(fraction: Double, size: CGFloat = 15, lineWidth: CGFloat = 2) {
        let clamped = min(max(fraction, 0), 1)
        self.fraction = max(clamped, 0.06)
        animationValue = clamped
        self.size = size
        self.lineWidth = lineWidth
    }

    var body: some View {
        if let fraction {
            ZStack {
                Circle()
                    .stroke(.quaternary, lineWidth: lineWidth)
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(.tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.2), value: animationValue)
            }
            .frame(width: size, height: size)
        } else {
            ProgressView()
                .controlSize(.small)
        }
    }
}
