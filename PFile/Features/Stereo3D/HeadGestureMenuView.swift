import SwiftUI

struct HeadGestureMenuView: View {
    let menu: HeadGestureMenu
    let eyeShift: Double
    let playback: () -> (isPlaying: Bool, position: String, duration: String)

    var body: some View {
        Group {
            if let presentation = menu.presentation {
                GeometryReader { geometry in
                    let halfWidth = geometry.size.width / 2
                    let width = min(halfWidth * (1 - 2 * eyeShift) * 0.9, 320)
                    let playback = playback()

                    HStack(spacing: 0) {
                        ForEach(0..<2, id: \.self) { eye in
                            controls(
                                presentation: presentation, width: width, isPlaying: playback.isPlaying,
                                time: "\(playback.position) / \(playback.duration)"
                            )
                            .position(
                                x: halfWidth * (0.5 + (eye == 0 ? eyeShift : -eyeShift)),
                                y: geometry.size.height / 2
                            )
                            .frame(width: halfWidth, height: geometry.size.height)
                            .clipped()
                        }
                    }
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func controls(
        presentation: HeadGestureMenu.Presentation, width: CGFloat, isPlaying: Bool, time: String
    ) -> some View {
        let scale = width / 2
        return ZStack(alignment: .topLeading) {
            ForEach(HeadGestureMenu.items) { item in
                let highlighted = presentation.highlightedAction == item.action
                let label = label(for: item.action, isPlaying: isPlaying)
                let buttonWidth = item.bounds.width * scale

                VStack(spacing: 2) {
                    Image(systemName: label.icon)
                        .font(.system(size: min(16, width * 0.065), weight: .semibold))
                    Text(label.title)
                        .font(.system(size: min(12, width * 0.05), weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                }
                .padding(.horizontal, 2)
                .frame(width: buttonWidth, height: item.bounds.height * scale)
                .background {
                    if highlighted {
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.white.opacity(0.2))
                            Rectangle()
                                .fill(.white.opacity(0.35))
                                .frame(width: buttonWidth * presentation.dwellProgress)
                        }
                    }
                }
                .background(.black.opacity(0.75))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .position(x: (1 + item.bounds.midX) * scale, y: (1 - item.bounds.midY) * scale)
            }

            Text(time)
                .font(.system(size: min(12, width * 0.05)))
                .monospacedDigit()
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.black.opacity(0.75), in: Capsule())
                .position(x: scale, y: 1.84 * scale)

            Circle()
                .fill(.white)
                .frame(width: 8, height: 8)
                .shadow(color: .black, radius: 2)
                .position(x: (1 + presentation.cursor.x) * scale, y: (1 - presentation.cursor.y) * scale)
        }
        .frame(width: width, height: width)
        .foregroundStyle(.white)
    }

    private func label(for action: HeadGestureMenu.Action, isPlaying: Bool) -> (icon: String, title: String) {
        switch action {
        case .back: ("gobackward.10", "10秒戻る")
        case .togglePlayback: isPlaying ? ("pause.fill", "一時停止") : ("play.fill", "再生")
        case .forward: ("goforward.10", "10秒進む")
        case .closeVideo: ("xmark", "動画を閉じる")
        }
    }
}
