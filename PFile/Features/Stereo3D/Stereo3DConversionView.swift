import SwiftUI

struct Stereo3DConversionView: View {
    @Environment(\.dismiss) private var dismiss
    let viewModel: Stereo3DConversionViewModel
    let onSuccessfulDismiss: () -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                switch viewModel.state {
                case .running(let phase):
                    switch phase {
                    case .checking:
                        ProgressView("確認中")
                    case .downloading(let fraction):
                        progress("ダウンロード中", fraction: fraction)
                    case .converting(let fraction):
                        progress("変換中", fraction: fraction)
                    case .uploading:
                        ProgressView("NAS に保存中")
                    case .finished:
                        EmptyView()
                    }
                case .finished(let path, let elapsed):
                    Text("完了").font(.headline)
                    Text((path as NSString).lastPathComponent)
                    let seconds = max(0, elapsed.components.seconds)
                    Text("所要時間 \(seconds / 60):\(String(format: "%02d", Int(seconds % 60)))")
                        .foregroundStyle(.secondary)
                case .failed(let message):
                    Text("失敗").font(.headline)
                    Text(message)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .navigationTitle("3D に変換")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if viewModel.isRunning {
                        Button("キャンセル", role: .cancel) { viewModel.cancel() }
                    } else {
                        Button("閉じる") { dismiss() }
                    }
                }
            }
        }
        .interactiveDismissDisabled(viewModel.isRunning)
        .onAppear { viewModel.start() }
        .onDisappear {
            viewModel.cancel()
            if case .finished = viewModel.state {
                onSuccessfulDismiss()
            }
        }
    }

    private func progress(_ title: String, fraction: Double) -> some View {
        ProgressView(value: fraction) {
            Text(title)
        } currentValueLabel: {
            Text(fraction, format: .percent.precision(.fractionLength(0)))
                .monospacedDigit()
        }
    }
}
