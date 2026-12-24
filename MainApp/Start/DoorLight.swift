import SwiftUI

/// Проём двери: вертикаль на двух третях ширины и косое пятно света на полу.
struct DoorLight: View {
    let isOpen: Bool

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let floorY = size.height * 0.66
            let hinge = size.width * 0.70

            ZStack(alignment: .topLeading) {
                Color(.ink)

                // Стена вокруг проёма чуть светлее пола.
                Rectangle()
                    .fill(Color(.slate).opacity(0.45))
                    .frame(height: floorY)

                FloorLight(aperture: isOpen ? 1 : 0.03, hinge: hinge, floorY: floorY)
                    .fill(LinearGradient(
                        colors: [Color(.apricot).opacity(0.85), Color(.apricot).opacity(0)],
                        startPoint: UnitPoint(x: 0.5, y: floorY / max(size.height, 1)),
                        endPoint: .bottom
                    ))
                    .animation(.smooth(duration: 1.1).delay(0.12), value: isOpen)

                Gap(aperture: isOpen ? 1 : 0.03, hinge: hinge, floorY: floorY)
                    .fill(LinearGradient(
                        colors: [Color(.milk), Color(.apricot)],
                        startPoint: .top,
                        endPoint: UnitPoint(x: 0.5, y: floorY / max(size.height, 1))
                    ))
                    .animation(.smooth(duration: 0.9), value: isOpen)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

private struct Gap: Shape {
    var aperture: CGFloat
    let hinge: CGFloat
    let floorY: CGFloat

    var animatableData: CGFloat {
        get { aperture }
        set { aperture = newValue }
    }

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: hinge, y: 0, width: rect.width * 0.13 * aperture, height: floorY))
    }
}

private struct FloorLight: Shape {
    var aperture: CGFloat
    let hinge: CGFloat
    let floorY: CGFloat

    var animatableData: CGFloat {
        get { aperture }
        set { aperture = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let width = rect.width * 0.13 * aperture
        var path = Path()
        path.move(to: CGPoint(x: hinge, y: floorY))
        path.addLine(to: CGPoint(x: hinge + width, y: floorY))
        path.addLine(to: CGPoint(x: hinge - rect.width * 0.16 + width * 2.1, y: rect.maxY))
        path.addLine(to: CGPoint(x: hinge - rect.width * 0.16 - width * 0.9, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
