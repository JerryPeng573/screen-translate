import SwiftUI

/// 仿 Android Circle to Search 的全屏边缘彩色呼吸流光边框
/// 节能设计：仅在 `isActive == true` 时挂载动画视图，翻译完成后立即卸载以彻底停止 60/120Hz 帧刷新
struct GlowBorderView: View {
    let isActive: Bool

    var body: some View {
        ZStack {
            if isActive {
                AnimatedGlowRing()
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.30), value: isActive)
    }
}

private struct AnimatedGlowRing: View {
    @State private var rotationAngle: Double = 0

    private let gradientColors: [Color] = [
        Color(red: 0.26, green: 0.52, blue: 0.96), // Blue
        Color(red: 0.18, green: 0.78, blue: 0.85), // Cyan
        Color(red: 0.20, green: 0.76, blue: 0.45), // Green
        Color(red: 0.98, green: 0.74, blue: 0.18), // Yellow
        Color(red: 0.95, green: 0.36, blue: 0.28), // Red
        Color(red: 0.64, green: 0.38, blue: 0.96), // Purple
        Color(red: 0.26, green: 0.52, blue: 0.96)  // Loop back to Blue
    ]

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 44, style: .continuous)
                .strokeBorder(
                    AngularGradient(
                        gradient: Gradient(colors: gradientColors),
                        center: .center,
                        angle: .degrees(rotationAngle)
                    ),
                    lineWidth: 10
                )
                .blur(radius: 10)

            RoundedRectangle(cornerRadius: 44, style: .continuous)
                .strokeBorder(
                    AngularGradient(
                        gradient: Gradient(colors: gradientColors),
                        center: .center,
                        angle: .degrees(rotationAngle)
                    ),
                    lineWidth: 3.5
                )
                .blur(radius: 2)
        }
        .onAppear {
            withAnimation(.linear(duration: 2.6).repeatForever(autoreverses: false)) {
                rotationAngle = 360
            }
        }
    }
}
