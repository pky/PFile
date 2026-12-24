import SwiftUI

struct MediaListDetailView: View {

    @Environment(\.appEnvironment) private var appEnvironment
    @Environment(\.editMode) private var systemEditMode
    let list: MediaList
    let stereoLists: [MediaList]
    let stereoBrowsePath: String?
    var isActive: Bool = true
    var onReturnHome: (() async -> Void)? = nil

    @State private var viewModel: MediaListDetailViewModel?
    @State private var selectedRoute: MediaViewerRoute?
#if !targetEnvironment(simulator)
    @State private var stereo3DPlayer: Stereo3DPlayerViewModel?
#endif
    @State private var showRenameAlert = false
    @State private var renameText = ""
    @State private var editMode: EditMode = .inactive
    @State private var selectedFileIDs: Set<UUID> = []
    @State private var thumbnailChoiceFile: MediaFile?
    @State private var orientationContextID = UUID()

    var body: some View {
        Group {
            if let viewModel {
                content(viewModel: viewModel)
            } else {
                ProgressView()
            }
        }
        .navigationTitle(list.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isActive {
                if let viewModel {
                    toolbarItems(viewModel: viewModel)
                }
                if isEditing {
                    ToolbarItem(placement: .bottomBar) {
                        Button(role: .destructive) {
                            Task { await removeSelectedFiles() }
                        } label: {
                            Text(selectedFileIDs.isEmpty
                                ? "リストから削除"
                                : "リストから削除(\(selectedFileIDs.count))")
                        }
                        .disabled(selectedFileIDs.isEmpty)
                    }
                }
            }
        }
        .task(id: isActive) {
            guard isActive else { return }
            await loadWhenActivated()
            updateOrientationScope()
        }
        .alert("名前を変更", isPresented: $showRenameAlert) {
            TextField("リスト名", text: $renameText)
            Button("変更") {
                guard !renameText.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                let name = renameText
                Task {
                    try? await appEnvironment.mediaListRepository.renameList(list, to: name)
                    NotificationCenter.default.post(name: .mediaListsDidChange, object: nil)
                }
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("リスト名を変更します。")
        }
        .fullScreenCover(item: $selectedRoute, onDismiss: {
            viewModel?.refreshFiles(reason: "viewer_dismissed")
        }) { route in
            MediaViewerContainerView(route: route, onReturnHome: onReturnHome)
                .environment(\.appEnvironment, appEnvironment)
        }
#if !targetEnvironment(simulator)
        .fullScreenCover(item: $stereo3DPlayer, onDismiss: {
            viewModel?.refreshFiles(reason: "viewer_dismissed")
        }) { player in
            Stereo3DPlayerView(viewModel: player)
        }
#endif
        .sheet(item: $thumbnailChoiceFile) { file in
            if let viewModel {
                ThumbnailChoiceView(
                    item: file.toDirectoryItem(),
                    loadCandidates: { progress in
                        await viewModel.generateThumbnailChoices(for: file, progress: progress)
                    },
                    loadPreview: { position in
                        await viewModel.generateThumbnailPreview(for: file, position: position)
                    },
                    selectCandidate: { image in
                        viewModel.selectThumbnail(image, for: file)
                    }
                )
            }
        }
        .environment(\.editMode, $editMode)
        .onChange(of: editMode) { _, newValue in
            if newValue != .active {
                selectedFileIDs.removeAll()
            }
        }
        .onChange(of: viewModel?.files.map(\.id) ?? []) { _, newIDs in
            selectedFileIDs = selectedFileIDs.intersection(Set(newIDs))
            updateOrientationScope()
        }
        .onChange(of: viewModel?.sortKey) { _, _ in
            viewModel?.applySortChange()
        }
        .onChange(of: viewModel?.sortOrder) { _, _ in
            viewModel?.applySortChange()
        }
        .onChange(of: viewModel?.dateDisplayMode) { _, _ in
            viewModel?.applySortChange()
        }
        .onAppear {
            updateOrientationScope()
        }
        .onDisappear {
            OrientationService.shared.deactivate(contextID: orientationContextID)
        }
        .onChange(of: isActive) { _, _ in
            updateOrientationScope()
        }
    }

    private func updateOrientationScope() {
        guard isActive,
              let files = viewModel?.files,
              !files.isEmpty else {
            OrientationService.shared.deactivate(contextID: orientationContextID)
            return
        }

        let scopes = Set(files.map { file in
            OrientationScope(
                source: ContentSource.from(id: file.sourceID) ?? .remote(file.connectionId)
            )
        })
        guard scopes.count == 1, let scope = scopes.first else {
            OrientationService.shared.deactivate(contextID: orientationContextID)
            return
        }
        OrientationService.shared.activate(scope, contextID: orientationContextID)
    }

    // MARK: - Toolbar

    @MainActor
    private func makeViewModel() -> MediaListDetailViewModel {
        MediaListDetailViewModel(
            list: list,
            repository: appEnvironment.mediaListRepository,
            remoteConnectionRepository: appEnvironment.remoteConnectionRepository,
            mediaThumbnailProvider: appEnvironment.mediaThumbnailProvider,
            thumbnailService: appEnvironment.thumbnailService,
            smbClientManager: appEnvironment.smbClientManager
        )
    }

    @MainActor
    private func loadWhenActivated() async {
        let vm: MediaListDetailViewModel
        if let existingViewModel = viewModel {
            vm = existingViewModel
        } else {
            let newViewModel = makeViewModel()
            viewModel = newViewModel
            vm = newViewModel
        }
        await vm.load()
    }

    @ToolbarContentBuilder
    private func toolbarItems(viewModel: MediaListDetailViewModel) -> some ToolbarContent {
        @Bindable var prefs = appEnvironment.viewPreferences
        @Bindable var detailViewModel = viewModel
        ToolbarItem(placement: .navigationBarTrailing) {
            if !isEditing {
                Button {
                    renameText = list.name
                    showRenameAlert = true
                } label: {
                    Image(systemName: "pencil")
                }
            }
        }
        ToolbarItem(placement: .navigationBarTrailing) {
            Menu {
                Picker("表示形式", selection: $prefs.viewMode) {
                    ForEach(ViewMode.allCases, id: \.self) { mode in
                        Label(mode.displayName, systemImage: mode.systemImage).tag(mode)
                    }
                }
                Divider()
                Picker("並び順", selection: $detailViewModel.sortKey) {
                    ForEach(MediaListSortKey.allCases, id: \.self) { key in
                        Text(key.displayName).tag(key)
                    }
                }
                Picker("順序", selection: $detailViewModel.sortOrder) {
                    ForEach(SortOrder.allCases, id: \.self) { order in
                        Text(order.displayName).tag(order)
                    }
                }
                Picker("表示する日付", selection: $detailViewModel.dateDisplayMode) {
                    ForEach(MediaListDateDisplayMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                if !prefs.viewMode.isListMode {
                    Divider()
                    Section("グリッドサイズ") {
                        Button("極小") { prefs.gridCellWidth = 80 }
                        Button("小") { prefs.gridCellWidth = 110 }
                        Button("中") { prefs.gridCellWidth = 150 }
                        Button("大") { prefs.gridCellWidth = 200 }
                        Button("極大") { prefs.gridCellWidth = 260 }
                    }
                }
            } label: {
                Image(systemName: prefs.viewMode.systemImage)
            }
        }
        ToolbarItem(placement: .navigationBarTrailing) {
            if !viewModel.files.isEmpty {
                EditButton()
            }
        }
    }

    // MARK: - Content

    @ViewBuilder
    private func content(viewModel: MediaListDetailViewModel) -> some View {
        switch appEnvironment.viewPreferences.viewMode {
        case .list, .listDetail:
            listContent(viewModel: viewModel)
        case .gridTitled, .gridNoTitle, .gridDetail:
            gridContent(viewModel: viewModel)
        }
    }

    // MARK: - リスト表示

    @ViewBuilder
    private func listContent(viewModel: MediaListDetailViewModel) -> some View {
        let showDetail = appEnvironment.viewPreferences.viewMode == .listDetail
        List(selection: $selectedFileIDs) {
            ForEach(viewModel.files) { file in
                Group {
                    if isEditing {
                        MediaFileRowView(
                            file: file,
                            thumbnail: viewModel.thumbnail(for: file),
                            showDetail: showDetail,
                            dateDisplayMode: viewModel.dateDisplayMode
                        )
                    } else {
                        Button {
                            openFile(file)
                        } label: {
                            MediaFileRowView(
                                file: file,
                                thumbnail: viewModel.thumbnail(for: file),
                                showDetail: showDetail,
                                dateDisplayMode: viewModel.dateDisplayMode
                            )
                        }
                        .foregroundStyle(.primary)
                    }
                }
                .task(id: file.id) {
                    await viewModel.loadThumbnail(for: file)
                }
                .tag(file.id)
                .contextMenu {
                    if !isEditing {
#if !targetEnvironment(simulator)
                        stereoPlaybackButton(file: file, viewModel: viewModel)
#endif
                        if viewModel.canChooseThumbnail(for: file) {
                            Button {
                                thumbnailChoiceFile = file
                            } label: {
                                Label("サムネイルを選び直す", systemImage: "photo.on.rectangle.angled")
                            }
                        }
                        Button(role: .destructive) {
                            Task { await viewModel.removeFile(file) }
                        } label: {
                            Label("削除", systemImage: "trash")
                        }
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    if !isEditing {
                        Button(role: .destructive) {
                            Task { await viewModel.removeFile(file) }
                        } label: {
                            Label("削除", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .overlay { emptyOrLoadingOverlay(viewModel: viewModel) }
        .refreshable { await viewModel.load() }
    }

    // MARK: - グリッド表示

    @ViewBuilder
    private func gridContent(viewModel: MediaListDetailViewModel) -> some View {
        let gridItems = [GridItem(.adaptive(minimum: appEnvironment.viewPreferences.gridCellWidth), spacing: 8)]
        ScrollView {
            LazyVGrid(columns: gridItems, spacing: 8) {
                ForEach(viewModel.files) { file in
                    Button {
                        if isEditing {
                            toggleSelection(for: file)
                        } else {
                            openFile(file)
                        }
                    } label: {
                        gridCell(
                            file: file,
                            viewModel: viewModel,
                            isSelected: selectedFileIDs.contains(file.id)
                        )
                    }
                    .foregroundStyle(.primary)
                    .task(id: file.id) {
                        await viewModel.loadThumbnail(for: file)
                    }
                    .contextMenu {
                        if !isEditing {
#if !targetEnvironment(simulator)
                            stereoPlaybackButton(file: file, viewModel: viewModel)
#endif
                            if viewModel.canChooseThumbnail(for: file) {
                                Button {
                                    thumbnailChoiceFile = file
                                } label: {
                                    Label("サムネイルを選び直す", systemImage: "photo.on.rectangle.angled")
                                }
                            }
                            Button(role: .destructive) {
                                Task { await viewModel.removeFile(file) }
                            } label: {
                                Label("削除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .padding(8)
        }
        .overlay { emptyOrLoadingOverlay(viewModel: viewModel) }
        .refreshable { await viewModel.load() }
    }

#if !targetEnvironment(simulator)
    @ViewBuilder
    private func stereoPlaybackButton(file: MediaFile, viewModel: MediaListDetailViewModel) -> some View {
        if Stereo3DTabs.mediaConnection(for: file, viewModel: viewModel) != nil {
            Button {
                guard let (list, selection) = Stereo3DTabs(environment: appEnvironment).fromMediaList(
                    selected: file, viewModel: viewModel, lists: stereoLists, browsePath: stereoBrowsePath
                ) else { return }
                stereo3DPlayer = Stereo3DPlayerViewModel(
                    list: list, selection: selection,
                    smbClientManager: appEnvironment.smbClientManager,
                    playbackHistoryService: appEnvironment.playbackHistoryService
                )
            } label: {
                Label("3D で再生", systemImage: "eyeglasses")
            }
        }
    }
#endif

    // MARK: - グリッドセル

    @ViewBuilder
    private func gridCell(file: MediaFile, viewModel: MediaListDetailViewModel, isSelected: Bool) -> some View {
        let thumbnail = viewModel.thumbnail(for: file)
        let placeholder = file.itemTypeRaw == "video" ? "play.rectangle.fill" : "photo.fill"
        switch appEnvironment.viewPreferences.viewMode {
        case .list, .listDetail:
            EmptyView()
        case .gridTitled:
            gridCellBody(isSelected: isSelected) {
                VStack(spacing: 4) {
                    MediaThumbnailView(thumbnail: thumbnail, placeholderSystemImage: placeholder)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .cornerRadius(6)
                    Text(file.name)
                        .font(.caption)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: Constants.Grid.cellTitleHeight, maxHeight: Constants.Grid.cellTitleHeight, alignment: .top)
                }
            }
        case .gridNoTitle:
            gridCellBody(isSelected: isSelected) {
                MediaThumbnailView(thumbnail: thumbnail, placeholderSystemImage: placeholder)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .cornerRadius(6)
            }
        case .gridDetail:
            gridCellBody(isSelected: isSelected) {
                VStack(spacing: 4) {
                    MediaThumbnailView(thumbnail: thumbnail, placeholderSystemImage: placeholder)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .cornerRadius(6)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(file.name)
                            .font(.caption)
                            .lineLimit(2)
                            .foregroundStyle(.primary)
                        HStack(spacing: 4) {
                            if let date = viewModel.dateDisplayMode.date(for: file) {
                                Text(date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: .autoupdatingCurrent)))
                            } else {
                                Text("日時なし")
                            }
                            if let size = file.fileSize {
                                Text("·")
                                Text(size, format: .byteCount(style: .file))
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: Constants.Grid.cellDetailInfoHeight, maxHeight: Constants.Grid.cellDetailInfoHeight, alignment: .topLeading)
                }
            }
        }
    }

    @ViewBuilder
    private func gridCellBody<Content: View>(isSelected: Bool, @ViewBuilder content: () -> Content) -> some View {
        ZStack(alignment: .topTrailing) {
            content()
            if isEditing {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .padding(6)
            }
        }
        .padding(4)
        .background(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Overlay

    @ViewBuilder
    private func emptyOrLoadingOverlay(viewModel: MediaListDetailViewModel) -> some View {
        if viewModel.isLoading {
            ProgressView()
        } else if viewModel.files.isEmpty {
            ContentUnavailableView(
                "ファイルがありません",
                systemImage: "photo.on.rectangle",
                description: Text("ファイルブラウザからリストに追加してください")
            )
        }
    }

    // MARK: - Helpers

    private func openFile(_ file: MediaFile) {
        guard let viewModel else { return }
        Task {
            let resolvedFile = await viewModel.resolvePlayableFile(
                file,
                smbClientManager: appEnvironment.smbClientManager
            )
            var startPosition: Double = 0
            let resumePlayback = UserDefaults.standard.object(forKey: "Settings.resumePlayback") as? Bool ?? true
            if resumePlayback, resolvedFile.itemTypeRaw == "video" {
                startPosition = (try? await appEnvironment.watchHistoryRepository.fetchLastPosition(
                    sourceID: resolvedFile.sourceID,
                    filePath: resolvedFile.path,
                    fileId: resolvedFile.fileId
                )) ?? 0
            }
            selectedRoute = MediaViewerPageSource
                .files(
                    sourceID: resolvedFile.sourceID,
                    allFiles: viewModel.files,
                    connectionResolver: { viewModel.sourceConnection(for: $0) },
                    startPositionSeconds: startPosition
                )?
                .route(for: resolvedFile)
        }
    }

    private var isEditing: Bool {
        editMode == .active || systemEditMode?.wrappedValue == .active
    }

    private func toggleSelection(for file: MediaFile) {
        if selectedFileIDs.contains(file.id) {
            selectedFileIDs.remove(file.id)
        } else {
            selectedFileIDs.insert(file.id)
        }
    }

    private func removeSelectedFiles() async {
        guard let viewModel else { return }
        let filesToRemove = viewModel.files.filter { selectedFileIDs.contains($0.id) }
        guard !filesToRemove.isEmpty else { return }
        await viewModel.removeFiles(filesToRemove)
        selectedFileIDs.removeAll()
        editMode = .inactive
    }
}

// MARK: - MediaFileRowView

private struct MediaFileRowView: View {
    let file: MediaFile
    let thumbnail: UIImage?
    var showDetail: Bool = false
    var dateDisplayMode: MediaListDateDisplayMode = .listAddedAt

    var body: some View {
        HStack(spacing: 12) {
            MediaThumbnailView(
                thumbnail: thumbnail,
                placeholderSystemImage: file.itemTypeRaw == "video" ? "play.rectangle.fill" : "photo.fill",
                width: 80,
                height: 45
            )
            .cornerRadius(6)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if showDetail {
                    Text(file.displaySubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let date = dateDisplayMode.date(for: file) {
                        Text(date.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }
}
