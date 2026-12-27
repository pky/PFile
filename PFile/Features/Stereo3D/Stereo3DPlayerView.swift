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
                StereoSeekPreviewView(viewModel: viewModel)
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
                HStack(spacing: 16) {
                    displaySlider(
                        "左右の寄せ", value: Binding(get: { viewModel.eyeShift }, set: viewModel.setEyeShift),
                        range: Stereo3DPlayerViewModel.eyeShiftRange
                    )
                    .accessibilityLabel("左右の映像を内側へ寄せる量")
                    displaySlider(
                        "表示サイズ", value: Binding(get: { viewModel.zoom }, set: viewModel.setZoom),
                        range: Stereo3DPlayerViewModel.zoomRange
                    )
                    .accessibilityLabel("表示サイズ")
                }
                .monospacedDigit()
                .padding(12)
                .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 12))
                let upperBound = viewModel.duration > 0 ? viewModel.duration : 1
                HStack(spacing: 12) {
                    skipButton(seconds: -60)
                    skipButton(seconds: -10)
                    Button(action: viewModel.togglePlayback) {
                        Image(systemName: viewModel.wantsToPlay ? "pause.fill" : "play.fill")
                            .frame(width: 48, height: 48)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(viewModel.wantsToPlay ? "一時停止" : "再生")
                    skipButton(seconds: 10)
                    skipButton(seconds: 60)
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

    private func displaySlider(
        _ title: String, value: Binding<Double>, range: ClosedRange<Double>
    ) -> some View {
        HStack(spacing: 12) {
            Text(title)
            Slider(
                value: value,
                in: range,
                onEditingChanged: viewModel.setAdjustingDisplay
            )
            Text("\(Int((value.wrappedValue * 100).rounded()))%")
        }
    }

    private func skipButton(seconds: Int) -> some View {
        let direction = seconds < 0 ? "gobackward" : "goforward"
        let title = seconds < 0 ? "戻る" : "進む"
        return Button {
            viewModel.skip(seconds: Double(seconds))
        } label: {
            Image(systemName: "\(direction).\(abs(seconds))")
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .disabled(viewModel.duration <= 0)
        .accessibilityLabel("\(abs(seconds))秒\(title)")
    }
}

private struct StereoSeekPreviewView: View {
    let viewModel: Stereo3DPlayerViewModel

    var body: some View {
        if let preview = viewModel.seekPreview {
            let seconds = viewModel.previewPosition
            let isDragging = viewModel.showsControls
            GeometryReader { geometry in
                if seconds != nil, !preview.failed {
                    StereoEyeOverlay(eyeShift: viewModel.eyeShift) { width in
                        let height = isDragging ? min(144, geometry.size.height * 0.36) : width * 0.38
                        ZStack {
                            if let image = preview.image {
                                Image(decorative: image, scale: 1)
                                    .resizable()
                                    .scaledToFit()
                            } else {
                                ProgressView().controlSize(.small)
                            }
                        }
                        .frame(width: width * (isDragging ? 0.8 : 0.46), height: height)
                        .background(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        // ドラッグ中は、画面の下にある操作部と重ならないように上端へ寄せる。
                        .offset(y: isDragging ? (height - geometry.size.height) / 2 + 24 : 0)
                    }
                }
            }
            .ignoresSafeArea()
            .id(ObjectIdentifier(preview))
            .onChange(of: seconds, initial: true) { _, target in
                preview.request(seconds: target)
            }
            .onDisappear { preview.request(seconds: nil) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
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
