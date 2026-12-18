import SwiftUI

extension View {
    func floatingSurface(_ background: some ShapeStyle, radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        return clipShape(shape)
            .background {
                shape.fill(background)
                    .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
            }
    }
}
