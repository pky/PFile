import SwiftUI

struct HeadGestureMenuView: View {
    let menu: HeadGestureMenu
    let eyeShift: Double
    let playback: () -> (isPlaying: Bool, position: Double?, duration: Double, status: String?)?

    var body: some View {
        Group {
            if let presentation = menu.presentation {
                StereoEyeOverlay(eyeShift: eyeShift) { width in
                    let playback = playback()
                    controls(
                        presentation: presentation, width: width, isPlaying: playback?.isPlaying == true,
                        position: playback?.position, duration: playback?.duration ?? 0,
                        status: playback?.status
                    )
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func controls(
        presentation: HeadGestureMenu.Presentation, width: CGFloat, isPlaying: Bool,
        position: Double?, duration: Double, status: String?
    ) -> some View {
        let scale = width / 2
        let gridBottom = menu.visibleItems.map { (1 - $0.bounds.minY) * scale }.max() ?? 0
        let time = position.map { position in
            let seconds = presentation.seekFraction.map { $0 * duration } ?? position
            return "\(Self.timeLabel(seconds)) / \(Self.timeLabel(duration))"
        }
        return VStack(spacing: 6) {
            ZStack(alignment: .topLeading) {
                ForEach(menu.visibleItems) { item in
                    Group {
                        if item.action == .seek {
                            seekBar(presentation, scale: scale, position: position ?? 0, duration: duration)
                        } else {
                            button(item, presentation: presentation, scale: scale, isPlaying: isPlaying)
                        }
                    }
                    .opacity(menu.disabledActions.contains(item.action) ? 0.35 : 1)
                    .position(x: (1 + item.bounds.midX) * scale, y: (1 - item.bounds.midY) * scale)
                }

                if presentation.seekFraction == nil {
                    Circle()
                        .fill(.white)
                        .frame(width: 8, height: 8)
                        .shadow(color: .black, radius: 2)
                        .position(x: (1 + presentation.cursor.x) * scale, y: (1 - presentation.cursor.y) * scale)
                }
            }
            .frame(width: width, height: gridBottom)

            if let text = presentation.isSeekLocked ? "左右に動かすと選べます" : status ?? time {
                Text(text)
                    .font(.system(size: min(12, width * 0.05)))
                    .monospacedDigit()
                    .padding(.horizontal, 6)
                    .frame(height: 20)
                    .background(.black.opacity(0.75), in: Capsule())
            }
        }
        .frame(width: width, height: width, alignment: .top)
        .foregroundStyle(.white)
    }

    private func button(
        _ item: HeadGestureMenu.Item, presentation: HeadGestureMenu.Presentation, scale: CGFloat, isPlaying: Bool
    ) -> some View {
        let label = label(for: item.action, isPlaying: isPlaying)
        let buttonWidth = item.bounds.width * scale
        let compact = menu.mode == .playback
        return VStack(spacing: 2) {
            Image(systemName: label.icon)
                .font(.system(size: compact ? min(13, scale * 0.09) : min(16, scale * 0.13), weight: .semibold))
            Text(label.title)
                .font(.system(size: compact ? min(10, scale * 0.075) : min(12, scale * 0.1), weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(compact ? 0.5 : 0.65)
        }
        .padding(.horizontal, 2)
        .frame(width: buttonWidth, height: item.bounds.height * scale)
        .background {
            if presentation.highlightedAction == item.action {
                ZStack(alignment: .leading) {
                    Rectangle().fill(.white.opacity(0.2))
                    Rectangle()
                        .fill(.white.opacity(0.35))
                        .frame(width: buttonWidth * presentation.dwellProgress)
                }
            }
        }
        .background(.black.opacity(0.75))
        .clipShape(RoundedRectangle(cornerRadius: compact ? 8 : 12))
    }

    private func seekBar(
        _ presentation: HeadGestureMenu.Presentation, scale: CGFloat, position: Double, duration: Double
    ) -> some View {
        let played = duration > 0 ? min(1, max(0, position / duration)) : 0
        let fraction = presentation.seekFraction ?? played
        let width = 1.6 * scale
        return ZStack {
            Capsule()
                .fill(.white.opacity(0.35))
                .frame(width: width, height: 4)
                .overlay(alignment: .leading) {
                    Capsule().fill(.white).frame(width: width * played)
                }
            ZStack {
                Circle().fill(.white).frame(width: 10, height: 10)
                if presentation.seekFraction != nil {
                    Circle().stroke(.white.opacity(0.35), lineWidth: 2)
                    Circle()
                        .trim(from: 0, to: presentation.dwellProgress)
                        .stroke(.white, lineWidth: 2)
                        .rotationEffect(.degrees(-90))
                }
            }
            .frame(width: 24, height: 24)
            .offset(x: width * (fraction - 0.5))
        }
        .frame(width: 1.84 * scale, height: 0.28 * scale)
        .background(.black.opacity(0.75), in: Capsule())
    }

    static func timeLabel(_ seconds: Double) -> String {
        let total = Int(exactly: seconds.rounded(.down)) ?? 0
        let minutes = (total / 60) % 60
        let seconds = total % 60
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }

    private func label(for action: HeadGestureMenu.Action, isPlaying: Bool) -> (icon: String, title: String) {
        switch action {
        case .previousVideo: ("backward.end.fill", "前の動画")
        case .togglePlayback: isPlaying ? ("pause.fill", "一時停止") : ("play.fill", "再生")
        case .nextVideo: ("forward.end.fill", "次の動画")
        case .volumeUp: ("speaker.wave.3.fill", "音量を上げる")
        case .volumeDown: ("speaker.wave.1.fill", "音量を下げる")
        case .brightnessUp: ("sun.max.fill", "明るくする")
        case .brightnessDown: ("sun.min.fill", "暗くする")
        case .closeMenu: ("xmark.circle", "メニューを閉じる")
        case .showList: ("rectangle.grid.2x2", "一覧に戻る")
        case .zoomOut: ("minus.magnifyingglass", "縮小")
        case .zoomIn: ("plus.magnifyingglass", "拡大")
        case .backward60: ("gobackward.60", "60秒戻る")
        case .backward10: ("gobackward.10", "10秒戻る")
        case .forward10: ("goforward.10", "10秒進む")
        case .forward60: ("goforward.60", "60秒進む")
        case .seek: ("", "")
        case .parentFolder: ("folder", "上のフォルダへ")
        case .resumeVideo: ("play.fill", "動画に戻る")
        case .exitStereo: ("xmark", menu.mode == .playback ? "動画を閉じる" : "一覧を閉じる")
        case .item, .previousPage, .nextPage, .previousTab, .nextTab: ("", "")
        }
    }
}

struct StereoEyeOverlay<Content: View>: View {
    let eyeShift: Double
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View {
        GeometryReader { geometry in
            let halfWidth = geometry.size.width / 2
            let width = min(halfWidth * (1 - 2 * eyeShift) * 0.9, 320)

            HStack(spacing: 0) {
                ForEach(0..<2, id: \.self) { eye in
                    content(width)
                        .position(
                            x: halfWidth * (0.5 + (eye == 0 ? eyeShift : -eyeShift)),
                            y: geometry.size.height / 2
                        )
                        .frame(width: halfWidth, height: geometry.size.height)
                        .clipped()
                }
            }
        }
        .ignoresSafeArea()
    }
}
