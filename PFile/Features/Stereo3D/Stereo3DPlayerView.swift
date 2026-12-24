#if !targetEnvironment(simulator)
import MediaPlayer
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
                        .id(ObjectIdentifier(renderer))
                        .allowsHitTesting(false)
                }
            }
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture { viewModel.toggleControls() }
            .accessibilityHidden(true)

            if viewModel.isBrowsing {
                Stereo3DListView(list: viewModel.list, eyeShift: viewModel.eyeShift)
                closeButton
            } else if let error = viewModel.errorMessage {
                if viewModel.headGestureMenu.presentation == nil {
                    StereoEyeOverlay(eyeShift: viewModel.eyeShift) { width in
                        Text(error)
                            .multilineTextAlignment(.center)
                            .frame(width: width)
                    }
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(error)
                }
                closeButton
            } else {
                if (!viewModel.hasFrame || viewModel.isBuffering), viewModel.headGestureMenu.presentation == nil {
                    ProgressView("読み込み中")
                        .allowsHitTesting(false)
                }
                if viewModel.showsControls || !viewModel.hasFrame {
                    controls
                }
            }
            if !viewModel.isBrowsing {
                HeadGestureMenuView(menu: viewModel.headGestureMenu, eyeShift: viewModel.eyeShift) {
                    (
                        viewModel.wantsToPlay,
                        viewModel.errorMessage == nil ? viewModel.displayedPosition : nil,
                        viewModel.duration,
                        viewModel.adjustmentLabel
                    )
                }
            }
        }
        .background {
            StereoVolumeView(viewModel: viewModel)
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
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

    private var closeButton: some View {
        Button("閉じる", action: viewModel.closePlayback)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(20)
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
                    Text(HeadGestureMenuView.timeLabel(viewModel.displayedPosition))
                    Slider(
                        value: Binding(get: { min(viewModel.displayedPosition, upperBound) },
                                       set: viewModel.setSeekPosition),
                        in: 0...upperBound,
                        onEditingChanged: viewModel.setScrubbing
                    )
                    .disabled(viewModel.duration <= 0)
                    .accessibilityLabel("再生位置")
                    Text(HeadGestureMenuView.timeLabel(viewModel.duration))
                }
                .monospacedDigit()
                .padding(12)
                .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding(20)
    }
}

private struct StereoVolumeView: UIViewRepresentable {
    let viewModel: Stereo3DPlayerViewModel

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView()
        view.showsRouteButton = false
        return view
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {
        viewModel.volumeView = view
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
