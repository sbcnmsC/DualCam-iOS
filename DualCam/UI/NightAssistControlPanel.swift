import SwiftUI

/// Independent hardware/screen illumination controls; image enhancement remains a separate filter.
struct NightAssistControlPanel: View {
    @Binding var rearTorchEnabled: Bool
    @Binding var screenFillEnabled: Bool
    @Binding var screenFillIntensity: Double
    @Binding var screenFillRingBrightness: Double
    @Binding var screenFillRingWidth: Double
    @Binding var rearTorchLevel: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("辅助补光")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)

            Toggle(isOn: $rearTorchEnabled) {
                Label("后置 LED 持续补光", systemImage: "flashlight.on.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
            }
            .tint(.yellow)

            if rearTorchEnabled {
                HStack {
                    Text("LED 亮度")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                    Slider(value: $rearTorchLevel, in: 0.15...1.0)
                        .tint(.yellow)
                }
            }

            Divider().overlay(Color.white.opacity(0.12))

            Toggle(isOn: $screenFillEnabled) {
                Label("前置屏幕环形补光", systemImage: "sun.max.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
            }
            .tint(.yellow)

            if screenFillEnabled {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("静态光带亮度")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.6))
                        Spacer()
                        Text("\(Int(screenFillRingBrightness * 100))%")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                    }
                    Slider(value: $screenFillRingBrightness, in: 0.10...1.0)
                        .tint(.white)

                    HStack {
                        Text("补光范围")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.6))
                        Spacer()
                        Text("\(Int(screenFillRingWidth * 100))%")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                    }
                    Slider(value: $screenFillRingWidth, in: 0.04...0.20)
                        .tint(.white)

                    HStack {
                        Text("屏幕亮度")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.6))
                        Spacer()
                        Text("\(Int(screenFillIntensity * 100))%")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                    }
                    Slider(value: $screenFillIntensity, in: 0.55...1.0)
                        .tint(.white)
                }
            }

            Text("仅控制 LED 与屏幕补光，并非系统相机的夜间模式。")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 248)
        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}
