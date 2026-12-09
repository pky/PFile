import SwiftUI

struct DeletionCandidatesView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: DeletionCandidatesViewModel

    init(
        connectionId: UUID,
        locationKey: String?,
        candidateRepository: any DeletionCandidateRepository,
        fileRepository: any FileRepository
    ) {
        _viewModel = State(initialValue: DeletionCandidatesViewModel(
            connectionId: connectionId,
            locationKey: locationKey,
            candidateRepository: candidateRepository,
            fileRepository: fileRepository
        ))
    }

    var body: some View {
        NavigationStack {
            List(viewModel.candidates) { candidate in
                VStack(alignment: .leading, spacing: 4) {
                    Text(candidate.name)
                    Text(candidate.path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let size = candidate.fileSize {
                        Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if viewModel.failedPaths.contains(candidate.path) {
                        Label("処理に失敗しました", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                .swipeActions(allowsFullSwipe: false) {
                    Button {
                        Task { await viewModel.unmark(candidate) }
                    } label: {
                        Label("候補から外す", systemImage: "minus.circle")
                    }
                    .disabled(viewModel.isDeleting)
                }
            }
            .overlay {
                if viewModel.candidates.isEmpty {
                    ContentUnavailableView("削除候補はありません", systemImage: "trash")
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 12) {
                    if let resultMessage = viewModel.resultMessage {
                        Label(resultMessage, systemImage: "checkmark.circle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if let errorMessage = viewModel.errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    if viewModel.isDeleting {
                        ProgressView("削除中")
                    }
                    Button("NASから削除（\(viewModel.candidates.count)件）", role: .destructive) {
                        viewModel.requestDeletion()
                    }
                    .disabled(viewModel.candidates.isEmpty || viewModel.isDeleting)
                }
                .padding()
                .frame(maxWidth: .infinity)
                .background(.bar)
            }
            .navigationTitle("削除候補")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") { dismiss() }
                        .disabled(viewModel.isDeleting)
                }
            }
            .alert("NASから削除", isPresented: confirmationPresentation) {
                Button("削除", role: .destructive) {
                    Task { await viewModel.confirmDeletion() }
                }
                Button("キャンセル", role: .cancel) {
                    viewModel.cancelDeletion()
                }
            } message: {
                Text("\(viewModel.candidates.count)件のファイルをNASから完全に削除します。この操作は取り消せません。")
            }
        }
        .interactiveDismissDisabled(viewModel.isDeleting)
        .task { await viewModel.load() }
    }

    private var confirmationPresentation: Binding<Bool> {
        // アラートの自動終了で承認前にフラグが消えないよう、各ボタンが確認状態を更新する。
        Binding(get: { viewModel.isConfirmingDeletion }, set: { _ in })
    }
}
