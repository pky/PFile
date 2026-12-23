#if !targetEnvironment(simulator)
import MetalKit
import SwiftUI

struct Stereo3DPlayerView: View {
    let viewModel: Stereo3DPlayerViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            ZStack {
                Color.black
                if let renderer = viewModel.renderer {
                    Stereo3DMetalView(renderer: renderer)
                        .allowsHitTesting(false)
                }
            }
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture { viewModel.toggleControls() }
            .accessibilityHidden(true)

            if let error = viewModel.errorMessage {
                VStack(spacing: 16) {
                    Text(error).multilineTextAlignment(.center)
                    Button("閉じる", action: viewModel.closePlayback)
                }
                .padding()
            } else {
                HeadGestureMenuView(menu: viewModel.headGestureMenu, eyeShift: viewModel.eyeShift) {
                    (
                        viewModel.wantsToPlay,
                        Self.timeLabel(viewModel.displayedPosition),
                        Self.timeLabel(viewModel.duration)
                    )
                }
                if !viewModel.hasFrame || viewModel.isBuffering {
                    ProgressView("読み込み中")
                        .allowsHitTesting(false)
                }
                if viewModel.showsControls || !viewModel.hasFrame {
                    controls
                }
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear { viewModel.start() }
        .onDisappear { viewModel.stop() }
        .onChange(of: viewModel.closeRequested) { _, requested in
            if requested { dismiss() }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .background:
                viewModel.suspendPlaybackForBackground()
            case .active:
                viewModel.resumePlaybackAfterBackgroundIfNeeded()
            case .inactive:
                break
            @unknown default:
                break
            }
        }
    }

    private var controls: some View {
        VStack {
            HStack {
                Button(action: viewModel.closePlayback) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title)
                }
                .accessibilityLabel("閉じる")
                Spacer()
            }
            Spacer()
            if viewModel.hasFrame {
                HStack(spacing: 12) {
                    Text("左右の寄せ")
                    Slider(
                        value: Binding(get: { viewModel.eyeShift }, set: viewModel.setEyeShift),
                        in: Stereo3DPlayerViewModel.eyeShiftRange,
                        onEditingChanged: viewModel.setAdjustingEyeShift
                    )
                    .accessibilityLabel("左右の映像を内側へ寄せる量")
                    Text("\(Int((viewModel.eyeShift * 100).rounded()))%")
                }
                .monospacedDigit()
                .padding(12)
                .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 12))
                let upperBound = viewModel.duration > 0 ? viewModel.duration : 1
                HStack(spacing: 12) {
                    Button {
                        viewModel.togglePlayback()
                    } label: {
                        Image(systemName: viewModel.wantsToPlay ? "pause.fill" : "play.fill")
                    }
                    .accessibilityLabel(viewModel.wantsToPlay ? "一時停止" : "再生")
                    Text(Self.timeLabel(viewModel.displayedPosition))
                    Slider(
                        value: Binding(get: { min(viewModel.displayedPosition, upperBound) },
                                       set: viewModel.setSeekPosition),
                        in: 0...upperBound,
                        onEditingChanged: viewModel.setScrubbing
                    )
                    .disabled(viewModel.duration <= 0)
                    .accessibilityLabel("再生位置")
                    Text(Self.timeLabel(viewModel.duration))
                }
                .monospacedDigit()
                .padding(12)
                .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding(20)
    }

    private static func timeLabel(_ seconds: Double) -> String {
        let total = Int(exactly: seconds.rounded(.down)) ?? 0
        let minutes = (total / 60) % 60
        let seconds = total % 60
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }
}

private struct Stereo3DMetalView: UIViewRepresentable {
    let renderer: Stereo3DRealtimeRenderer

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer.device)
        view.isOpaque = true
        view.backgroundColor = .black
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = false
        view.preferredFramesPerSecond = 60
        renderer.attach(to: view)
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {}
}
#endif
