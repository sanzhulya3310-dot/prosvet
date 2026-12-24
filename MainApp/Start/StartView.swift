import SwiftUI

struct StartView: View {
    @State var model: StartViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .leading) {
            DoorLight(isOpen: model.isDoorOpen)

            VStack(alignment: .leading, spacing: 0) {
                Spacer()

                Text(model.title)
                    .font(.system(size: 92, weight: .heavy).width(.compressed))
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .foregroundStyle(Color(.milk))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("app-name")
                    .appearing(model.isDoorOpen, after: 0.35)

                Text("Короткие видео для своих")
                    .font(.title3)
                    .foregroundStyle(Color(.milk).opacity(0.85))
                    .appearing(model.isDoorOpen, after: 0.45)

                Spacer()

                Text(model.versionLine)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Color(.haze))
                    .accessibilityIdentifier("version")
                    .appearing(model.isDoorOpen, after: 0.6)
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 12)
        }
        .preferredColorScheme(.dark)
        .onAppear {
            if reduceMotion {
                withTransaction(\.disablesAnimations, true) { model.openDoor() }
            } else {
                model.openDoor()
            }
        }
    }
}

private extension View {
    /// Текст проступает на своём месте, без выезда: в тёмной комнате предметы не двигаются, их освещают.
    func appearing(_ isVisible: Bool, after delay: Double) -> some View {
        opacity(isVisible ? 1 : 0)
            .animation(.easeOut(duration: 0.6).delay(delay), value: isVisible)
    }
}
