@testable import PFile
import Foundation
import Testing

@MainActor
struct DeletionCandidatesViewModelTests {

    private static let locationKey = "nas.example.local|445|share"
    private let parentPath = "/Movies"
    private let firstPath = "/Movies/first.mp4"
    private let secondPath = "/Movies/second.mp4"
    private let thirdPath = "/Movies/third.mp4"
    private let composedName = "\u{304C}.mp4"
    private let decomposedName = "\u{304B}\u{3099}.mp4"
    private let fileSize: Int64 = 1024

    @Test("削除を承認すると候補の全パスを1回ずつ削除して一覧から外す")
    func confirmDeletion_afterRequest_deletesEachCandidateOnce() async throws {
        let fixture = await makeFixture()

        fixture.viewModel.requestDeletion()
        #expect(fixture.viewModel.isConfirmingDeletion)
        #expect(fixture.fileRepository.deletedPaths.isEmpty)
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.deletedPaths == [firstPath, secondPath, thirdPath])
        #expect(fixture.viewModel.candidates.isEmpty)
        let remaining = try await fixture.candidateRepository.fetch(connectionId: fixture.connectionId)
        #expect(remaining.isEmpty)
    }

    @Test("削除をキャンセルするとファイルも候補も残る")
    func cancelDeletion_keepsCandidatesWithoutDeletingFiles() async {
        let fixture = await makeFixture()
        fixture.viewModel.requestDeletion()

        fixture.viewModel.cancelDeletion()
        #expect(!fixture.viewModel.isConfirmingDeletion)
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.deletedPaths.isEmpty)
        #expect(fixture.viewModel.candidates.map(\.path) == [firstPath, secondPath, thirdPath])
    }

    @Test("削除の確認を要求せずに承認を呼んでもファイルは削除されない")
    func confirmDeletion_withoutRequest_doesNotDeleteFiles() async {
        let fixture = await makeFixture()

        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.deletedPaths.isEmpty)
        #expect(fixture.viewModel.candidates.map(\.path) == [firstPath, secondPath, thirdPath])
    }

    @Test("3件のうち削除に失敗した1件だけ候補に残してエラーを出す")
    func confirmDeletion_oneFailure_keepsOnlyFailedCandidate() async throws {
        let fixture = await makeFixture()
        fixture.fileRepository.failingDeletePaths = [secondPath]

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.deletedPaths == [firstPath, thirdPath])
        #expect(fixture.viewModel.candidates.map(\.path) == [secondPath])
        #expect(fixture.viewModel.failedPaths == [secondPath])
        #expect(fixture.viewModel.errorMessage != nil)
        let remaining = try await fixture.candidateRepository.fetch(connectionId: fixture.connectionId)
        #expect(remaining.map(\.path) == [secondPath])
    }

    enum VerificationFailure: CaseIterable, Sendable {
        case stillPresent
        case listFailure
    }

    @Test("削除後に消えたことを確認できなくても候補から外し、確認できなかった旨を表示する", arguments: VerificationFailure.allCases)
    func unconfirmedDeletion_removesCandidate(failure: VerificationFailure) async throws {
        let fixture = await makeFixture(paths: [firstPath])
        let repository = fixture.fileRepository
        let remainingItem = makeItem(at: firstPath, size: fileSize + 1)
        repository.afterDelete = { [weak repository] _ in
            switch failure {
            case .stillPresent:
                repository?.directoryItemsByPath[parentPath] = [remainingItem]
            case .listFailure:
                repository?.failingListPaths.insert(parentPath)
            }
        }

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        #expect(repository.deletedPaths == [firstPath])
        #expect(repository.listedPaths == [parentPath, parentPath])
        #expect(fixture.viewModel.candidates.isEmpty)
        #expect(fixture.viewModel.failedPaths.isEmpty)
        #expect(fixture.viewModel.errorMessage?.contains("1件は削除を実行しましたが") == true)
        #expect(fixture.viewModel.resultMessage == nil)
        let remaining = try await fixture.candidateRepository.fetch(connectionId: fixture.connectionId)
        #expect(remaining.isEmpty)
    }

    @Test("消えた候補の件数と削除前の一覧から得た合計サイズを表示する")
    func verifiedDeletion_reportsCountAndSize() async throws {
        let fixture = await makeFixture(paths: [firstPath, secondPath])
        let unknownSizeItem = DirectoryItem(
            name: "third.mp4",
            path: thirdPath,
            itemType: .video,
            size: nil,
            modifiedAt: nil,
            createdAt: nil
        )
        try await fixture.candidateRepository.add(
            connectionId: fixture.connectionId,
            locationKey: Self.locationKey,
            item: unknownSizeItem
        )
        fixture.fileRepository.directoryItemsByPath[parentPath]?.append(makeItem(at: thirdPath))
        await fixture.viewModel.load()

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        let size = ByteCountFormatter.string(fromByteCount: 3 * fileSize, countStyle: .file)
        #expect(fixture.viewModel.resultMessage?.contains("3件をNASから削除しました") == true)
        #expect(fixture.viewModel.resultMessage?.contains(size) == true)
        #expect(fixture.viewModel.candidates.isEmpty)
        #expect(fixture.viewModel.errorMessage == nil)
    }

    @Test("NAS から消えた候補は候補一覧から外せなくても削除結果に含める")
    func verifiedDeletion_countsCandidateRemovalFailure() async {
        let fixture = await makeFixture(paths: [firstPath])
        fixture.fileRepository.afterDelete = { [candidateRepository = fixture.candidateRepository] _ in
            candidateRepository.shouldThrow = true
        }

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        let size = ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
        #expect(fixture.viewModel.resultMessage?.contains("1件をNASから削除しました") == true)
        #expect(fixture.viewModel.resultMessage?.contains(size) == true)
        #expect(fixture.viewModel.errorMessage?.contains("候補から外せませんでした") == true)
    }

    @Test("一部の候補が削除後も残っているときは、消えた候補だけを削除結果に含める")
    func partialDeletion_reportsVerifiedCountAndSize() async {
        let fixture = await makeFixture(paths: [firstPath, secondPath])
        let repository = fixture.fileRepository
        let remainingItem = makeItem(at: secondPath)
        repository.afterDelete = { [weak repository] path in
            guard path == secondPath else { return }
            repository?.directoryItemsByPath[parentPath] = [remainingItem]
        }

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        let size = ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
        #expect(repository.deletedPaths == [firstPath, secondPath])
        #expect(fixture.viewModel.resultMessage?.contains("1件をNASから削除しました") == true)
        #expect(fixture.viewModel.resultMessage?.contains(size) == true)
        #expect(fixture.viewModel.errorMessage?.contains("1件は削除を実行しましたが") == true)
        #expect(fixture.viewModel.candidates.isEmpty)
    }

    @Test("削除後に同名同サイズのファイルが現れても、次の確認で削除しない")
    func unconfirmedDeletion_doesNotDeleteReplacementOnRetry() async {
        let fixture = await makeFixture(paths: [firstPath])
        let repository = fixture.fileRepository
        let replacement = makeItem(at: firstPath, size: fileSize, fileId: nil)
        repository.afterDelete = { [weak repository] _ in
            repository?.directoryItemsByPath[parentPath] = [replacement]
            repository?.afterDelete = nil
        }

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.viewModel.candidates.isEmpty)
        fixture.viewModel.requestDeletion()
        #expect(!fixture.viewModel.isConfirmingDeletion)
        await fixture.viewModel.confirmDeletion()

        #expect(repository.deletedRawNames == [replacement.name])
    }

    @Test("次の削除がすべてサイズの照合で止まったら前回の削除結果を消す")
    func sizeMismatch_clearsPreviousDeletionResult() async throws {
        let fixture = await makeFixture(paths: [firstPath, secondPath])
        let repository = fixture.fileRepository
        repository.directoryItemsByPath[parentPath] = [
            makeItem(at: firstPath),
            makeItem(at: secondPath, size: fileSize + 1),
        ]

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()
        try #require(fixture.viewModel.resultMessage != nil)

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        #expect(repository.deletedPaths == [firstPath])
        #expect(fixture.viewModel.resultMessage == nil)
    }

    @Test("削除を承認しても別の接続の候補とファイルは残る")
    func confirmDeletion_doesNotDeleteOtherConnectionsCandidates() async throws {
        let otherConnectionId = UUID()
        let otherPath = "/Movies/other.mp4"
        let fixture = await makeFixture(additionalCandidates: [
            DeletionCandidate(connectionId: otherConnectionId, locationKey: Self.locationKey, path: otherPath, name: "other.mp4"),
            DeletionCandidate(connectionId: otherConnectionId, locationKey: Self.locationKey, path: firstPath, name: "first.mp4"),
        ])

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.deletedPaths == [firstPath, secondPath, thirdPath])
        let remaining = try await fixture.candidateRepository.fetch(connectionId: otherConnectionId)
        #expect(remaining.map(\.path).sorted() == [firstPath, otherPath])
    }

    @Test("2つのタスクで承認しても各パスの削除は1回だけ")
    func confirmDeletion_overlappingTasks_deleteEachCandidateOnce() async {
        let fixture = await makeFixture()
        let deletionStarted = AsyncStream<Void>.makeStream()
        let resumeDeletion = AsyncStream<Void>.makeStream()
        var isFirstDelete = true
        fixture.fileRepository.beforeDelete = {
            guard isFirstDelete else { return }
            isFirstDelete = false
            deletionStarted.continuation.finish()
            for await _ in resumeDeletion.stream {}
        }

        fixture.viewModel.requestDeletion()
        let firstTask = Task { @MainActor in
            await fixture.viewModel.confirmDeletion()
            deletionStarted.continuation.finish()
        }
        for await _ in deletionStarted.stream {}
        #expect(fixture.viewModel.isDeleting)

        fixture.viewModel.requestDeletion()
        #expect(!fixture.viewModel.isConfirmingDeletion)
        let secondTask = Task { @MainActor in
            await fixture.viewModel.confirmDeletion()
        }
        await secondTask.value
        resumeDeletion.continuation.finish()
        await firstTask.value

        #expect(fixture.fileRepository.deletedPaths == [firstPath, secondPath, thirdPath])
        #expect(!fixture.viewModel.isDeleting)
    }

    @Test("印を外すと候補から消え、ファイルは削除されない")
    func unmark_removesOnlyCandidate() async throws {
        let fixture = await makeFixture()
        let candidate = try #require(fixture.viewModel.candidates.first)

        await fixture.viewModel.unmark(candidate)

        #expect(fixture.fileRepository.deletedPaths.isEmpty)
        #expect(fixture.viewModel.candidates.map(\.path) == [secondPath, thirdPath])
        let remaining = try await fixture.candidateRepository.fetch(connectionId: fixture.connectionId)
        #expect(remaining.map(\.path) == [secondPath, thirdPath])
    }

    @Test("候補が空なら削除の確認を表示しない")
    func requestDeletion_withoutCandidates_doesNotShowConfirmation() async {
        let fixture = await makeFixture(paths: [])

        fixture.viewModel.requestDeletion()

        #expect(!fixture.viewModel.isConfirmingDeletion)
    }

    @Test("ディレクトリに置き換わった候補は削除せず、失敗として残す")
    func confirmDeletion_replacedByDirectory_keepsCandidate() async {
        let fixture = await makeFixture()
        fixture.fileRepository.directoryItemsByPath[parentPath] = [
            makeItem(at: firstPath),
            makeItem(at: secondPath, type: .directory),
            makeItem(at: thirdPath),
        ]

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.deletedPaths == [firstPath, thirdPath])
        #expect(fixture.viewModel.candidates.map(\.path) == [secondPath])
        #expect(fixture.viewModel.failedPaths == [secondPath])
        #expect(fixture.viewModel.errorMessage?.contains("1件") == true)
    }

    @Test("先の候補を削除した直後にディレクトリへ置き換わった候補は削除せずに残す")
    func confirmDeletion_replacedByDirectoryAfterFirstDelete_keepsCandidate() async {
        let fixture = await makeFixture(paths: [firstPath, secondPath])
        let replacement = makeItem(at: secondPath, type: .directory)
        fixture.fileRepository.afterDelete = { [weak fileRepository = fixture.fileRepository] path in
            guard path == firstPath else { return }
            fileRepository?.directoryItemsByPath[parentPath] = [replacement]
        }

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.deletedPaths == [firstPath])
        #expect(fixture.viewModel.failedPaths == [secondPath])
        #expect(fixture.viewModel.candidates.map(\.path) == [secondPath])
    }

    @Test("親ディレクトリの一覧にない候補は削除せず、失敗として残す")
    func confirmDeletion_missingItem_keepsCandidate() async {
        let fixture = await makeFixture()
        fixture.fileRepository.directoryItemsByPath[parentPath] = [
            makeItem(at: firstPath),
            makeItem(at: thirdPath),
        ]

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.deletedPaths == [firstPath, thirdPath])
        #expect(fixture.viewModel.candidates.map(\.path) == [secondPath])
        #expect(fixture.viewModel.failedPaths == [secondPath])
        #expect(fixture.viewModel.errorMessage?.contains("1件") == true)
    }

    @Test("正規化後の名前が一致する項目が複数あれば、候補の表記にかかわらず削除を拒否する", arguments: [true, false])
    func confirmDeletion_ambiguousCanonicalName_keepsCandidate(usesDecomposedName: Bool) async throws {
        let composedItem = makeItem(at: "\(parentPath)/\(composedName)")
        let decomposedItem = makeItem(at: "\(parentPath)/\(decomposedName)")
        try #require(!composedItem.name.utf8.elementsEqual(decomposedItem.name.utf8))
        let candidatePath = usesDecomposedName ? decomposedItem.path : composedItem.path
        let fixture = await makeFixture(paths: [candidatePath])
        fixture.fileRepository.directoryItemsByPath[parentPath] = [composedItem, decomposedItem]

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.deletedPaths.isEmpty)
        #expect(fixture.viewModel.candidates.count == 1)
        #expect(fixture.viewModel.candidates.first?.path.utf8.elementsEqual(candidatePath.utf8) == true)
        #expect(fixture.viewModel.failedPaths == [candidatePath])
        #expect(fixture.viewModel.errorMessage != nil)
    }

    @Test("正規化後の名前が一致してもパスのバイト列が異なる1件は削除せずに候補を残す", arguments: [true, false])
    func confirmDeletion_singleCanonicalEquivalentPath_keepsCandidate(candidateUsesDecomposedName: Bool) async throws {
        let candidateName = candidateUsesDecomposedName ? decomposedName : composedName
        let listedName = candidateUsesDecomposedName ? composedName : decomposedName
        let candidatePath = "\(parentPath)/\(candidateName)"
        let listedItem = makeItem(at: "\(parentPath)/\(listedName)", size: fileSize)
        let candidatePathBytes = Array(candidatePath.utf8)
        try #require(!listedItem.path.utf8.elementsEqual(candidatePathBytes))
        let fixture = await makeFixture(paths: [candidatePath])
        fixture.fileRepository.directoryItemsByPath[parentPath] = [listedItem]

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.listedPaths == [parentPath])
        #expect(fixture.fileRepository.deletedPaths.isEmpty)
        #expect(fixture.viewModel.candidates.map { Array($0.path.utf8) } == [candidatePathBytes])
        #expect(fixture.viewModel.failedPaths.map { Array($0.utf8) } == [candidatePathBytes])
        #expect(fixture.viewModel.errorMessage != nil)
    }

    @Test("NFD の名前で印を付けた候補は、同じパスに NFC の名前の項目しかなければ削除しない")
    func confirmDeletion_sameNormalizedPathWithDifferentRawName_keepsCandidate() async throws {
        let fixture = await makeFixture(paths: [])
        let path = "\(parentPath)/\(composedName)"
        let markedItem = makeItem(at: path, name: decomposedName)
        let listedItem = makeItem(at: path, name: composedName)
        fixture.fileRepository.items = [listedItem]
        let markViewModel = DeletionMarkViewModel(
            connectionId: fixture.connectionId,
            locationKey: Self.locationKey,
            repository: fixture.candidateRepository
        )
        await markViewModel.toggle(markedItem)
        try #require(markViewModel.isMarked)
        await fixture.viewModel.load()

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.listedPaths == [parentPath])
        #expect(fixture.fileRepository.deletedRawNames.isEmpty)
        #expect(fixture.fileRepository.deletedAtPathCalls.isEmpty)
        #expect(fixture.fileRepository.items.map(\.id) == [listedItem.id])
        #expect(fixture.viewModel.candidates.map(\.path) == [path])
        #expect(fixture.viewModel.failedPaths == [path])
    }

    @Test("名前が NFD でパスが NFC の項目は、親ディレクトリと NFD の名前を渡して1回だけ削除する")
    func confirmDeletion_matchingDecomposedName_deletesUsingRawName() async throws {
        let fixture = await makeFixture(paths: [])
        let item = makeItem(at: "\(parentPath)/\(composedName)", name: decomposedName)
        fixture.fileRepository.items = [item]
        try await fixture.candidateRepository.add(connectionId: fixture.connectionId, locationKey: Self.locationKey, item: item)
        await fixture.viewModel.load()

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.deletedDirectories == [parentPath])
        #expect(fixture.fileRepository.deletedRawNames.map { Array($0.utf8) } == [Array(decomposedName.utf8)])
        #expect(fixture.fileRepository.deletedAtPathCalls.isEmpty)
        #expect(fixture.viewModel.candidates.isEmpty)
        #expect(fixture.viewModel.failedPaths.isEmpty)
    }

    @Test("名前とサイズが同じでも、保存したファイル ID と一覧のファイル ID が違えば削除しない")
    func confirmDeletion_fileIdMismatch_keepsCandidate() async throws {
        let fixture = await makeFixture(paths: [])
        let markedItem = makeItem(at: firstPath, fileId: 42)
        fixture.fileRepository.items = [makeItem(at: firstPath, fileId: 43)]
        try await fixture.candidateRepository.add(connectionId: fixture.connectionId, locationKey: Self.locationKey, item: markedItem)
        await fixture.viewModel.load()

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.deletedRawNames.isEmpty)
        #expect(fixture.fileRepository.deletedAtPathCalls.isEmpty)
        #expect(fixture.viewModel.candidates.map(\.path) == [firstPath])
        #expect(fixture.viewModel.failedPaths == [firstPath])
    }

    @Test("一覧の項目にだけファイル ID があるときは削除できる")
    func confirmDeletion_onlyListedItemHasFileId_deletesCandidate() async {
        let fixture = await makeFixture(paths: [firstPath])
        fixture.fileRepository.directoryItemsByPath[parentPath] = [makeItem(at: firstPath, fileId: 42)]

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.deletedPaths == [firstPath])
        #expect(fixture.fileRepository.deletedAtPathCalls.isEmpty)
        #expect(fixture.viewModel.candidates.isEmpty)
        #expect(fixture.viewModel.failedPaths.isEmpty)
    }

    @Test("保存した名前が空の候補は、一覧に同じパスの項目があっても削除しない")
    func confirmDeletion_emptyCandidateName_keepsCandidate() async {
        let connectionId = UUID()
        let candidate = DeletionCandidate(
            connectionId: connectionId,
            locationKey: Self.locationKey,
            path: firstPath,
            name: "",
            fileSize: fileSize
        )
        let fixture = await makeFixture(paths: [], additionalCandidates: [candidate], connectionId: connectionId)
        fixture.fileRepository.items = [makeItem(at: firstPath)]

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.deletedRawNames.isEmpty)
        #expect(fixture.fileRepository.deletedAtPathCalls.isEmpty)
        #expect(fixture.viewModel.candidates.map(\.path) == [firstPath])
        #expect(fixture.viewModel.failedPaths == [firstPath])
    }

    @Test("保存時とサイズが違うファイルは削除せず、失敗として候補に残す")
    func confirmDeletion_sizeMismatch_keepsCandidate() async {
        let fixture = await makeFixture()
        fixture.fileRepository.directoryItemsByPath[parentPath] = [
            makeItem(at: firstPath),
            makeItem(at: secondPath, size: fileSize + 1),
            makeItem(at: thirdPath),
        ]

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.deletedPaths == [firstPath, thirdPath])
        #expect(fixture.viewModel.candidates.map(\.path) == [secondPath])
        #expect(fixture.viewModel.failedPaths == [secondPath])
        #expect(fixture.viewModel.errorMessage?.contains("1件") == true)
    }

    @Test("親ディレクトリの一覧を取得できなければ、その親の候補はすべて失敗として残す")
    func confirmDeletion_listFailure_keepsAllCandidatesInParent() async {
        let fixture = await makeFixture()
        fixture.fileRepository.failingListPaths = [parentPath]

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.listedPaths == [parentPath, parentPath, parentPath])
        #expect(fixture.fileRepository.deletedPaths.isEmpty)
        #expect(fixture.viewModel.candidates.map(\.path) == [firstPath, secondPath, thirdPath])
        #expect(fixture.viewModel.failedPaths == [firstPath, secondPath, thirdPath])
        #expect(fixture.viewModel.errorMessage?.contains("3件") == true)
    }

    @Test("ルート直下の候補はルートの一覧を取得してから削除する")
    func confirmDeletion_rootCandidate_listsRootDirectory() async {
        let rootPath = "/a.mp4"
        let fixture = await makeFixture(paths: [rootPath])
        fixture.fileRepository.beforeDelete = { [weak fileRepository = fixture.fileRepository] in
            #expect(fileRepository?.listedPaths == ["/"])
        }

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.deletedPaths == [rootPath])
    }

    @Test("ルート直下の候補を削除するときは親ディレクトリとして / を渡す")
    func confirmDeletion_rootCandidate_passesSlashToDeleteFile() async {
        let fixture = await makeFixture(paths: ["/a.mp4"])

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.deletedDirectories == ["/"])
        #expect(fixture.fileRepository.deletedRawNames == ["a.mp4"])
        #expect(fixture.fileRepository.deletedAtPathCalls.isEmpty)
        #expect(fixture.viewModel.candidates.isEmpty)
    }

    @Test("同じ接続IDでも接続先が違う候補は一覧を取得せずに残し、一致する候補は削除する")
    func confirmDeletion_mismatchedLocation_skipsCandidateAndDeletesMatchingCandidate() async throws {
        let connectionId = UUID()
        let mismatchedParentPath = "/Archive"
        let mismatchedItem = makeItem(at: "\(mismatchedParentPath)/sample.mp4")
        let mismatchedCandidate = DeletionCandidate(
            connectionId: connectionId,
            locationKey: "other.example.local|445|share",
            path: mismatchedItem.path,
            name: mismatchedItem.name,
            addedAt: Date(timeIntervalSinceReferenceDate: -1)
        )
        let fixture = await makeFixture(
            paths: [firstPath],
            additionalCandidates: [mismatchedCandidate],
            connectionId: connectionId
        )
        fixture.fileRepository.directoryItemsByPath[mismatchedParentPath] = [mismatchedItem]

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        #expect(!fixture.fileRepository.listedPaths.contains(mismatchedParentPath))
        #expect(fixture.fileRepository.deletedPaths == [firstPath])
        #expect(fixture.viewModel.candidates.map(\.path) == [mismatchedItem.path])
        #expect(fixture.viewModel.failedPaths == [mismatchedItem.path])
        #expect(fixture.viewModel.errorMessage?.contains("1件") == true)
        #expect(fixture.viewModel.errorMessage?.contains("印を付けたときと接続先が変わっています。") == true)
        let remaining = try await fixture.candidateRepository.fetch(connectionId: connectionId)
        #expect(remaining.map(\.path) == [mismatchedItem.path])
    }

    @Test("接続先が不明なら親の一覧も取得せず、すべての削除候補を失敗として残す")
    func confirmDeletion_missingLocationKey_keepsAllCandidatesWithoutAccessingFiles() async throws {
        let fixture = await makeFixture(currentLocationKey: nil)

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.listedPaths.isEmpty)
        #expect(fixture.fileRepository.deletedPaths.isEmpty)
        #expect(fixture.viewModel.candidates.map(\.path) == [firstPath, secondPath, thirdPath])
        #expect(fixture.viewModel.failedPaths == [firstPath, secondPath, thirdPath])
        #expect(fixture.viewModel.errorMessage?.contains("3件") == true)
        #expect(fixture.viewModel.errorMessage?.contains("印を付けたときと接続先が変わっています。") == true)
        let remaining = try await fixture.candidateRepository.fetch(connectionId: fixture.connectionId)
        #expect(remaining.map(\.path) == [firstPath, secondPath, thirdPath])
    }

    private func makeFixture(
        paths: [String]? = nil,
        additionalCandidates: [DeletionCandidate] = [],
        connectionId: UUID = UUID(),
        currentLocationKey: String? = DeletionCandidatesViewModelTests.locationKey
    ) async -> Fixture {
        let items = (paths ?? [firstPath, secondPath, thirdPath]).map { makeItem(at: $0) }
        let candidates = items.enumerated().map { index, item in
            DeletionCandidate(
                connectionId: connectionId,
                locationKey: Self.locationKey,
                path: item.path,
                name: item.name,
                fileSize: item.size,
                addedAt: Date(timeIntervalSinceReferenceDate: TimeInterval(index))
            )
        }
        let candidateRepository = MockDeletionCandidateRepository(candidates: candidates + additionalCandidates)
        let fileRepository = MockFileRepository()
        fileRepository.directoryItemsByPath = Dictionary(grouping: items) { item in
            (item.path as NSString).deletingLastPathComponent
        }
        let viewModel = DeletionCandidatesViewModel(
            connectionId: connectionId,
            locationKey: currentLocationKey,
            candidateRepository: candidateRepository,
            fileRepository: fileRepository
        )
        await viewModel.load()
        return Fixture(
            connectionId: connectionId,
            candidateRepository: candidateRepository,
            fileRepository: fileRepository,
            viewModel: viewModel
        )
    }

    private func makeItem(
        at path: String,
        name: String? = nil,
        type: DirectoryItem.ItemType = .video,
        size: Int64? = nil,
        fileId: UInt64? = nil
    ) -> DirectoryItem {
        DirectoryItem(
            name: name ?? (path as NSString).lastPathComponent,
            path: path,
            itemType: type,
            size: type == .directory ? nil : (size ?? fileSize),
            modifiedAt: nil,
            createdAt: nil,
            fileId: fileId
        )
    }

    private struct Fixture {
        let connectionId: UUID
        let candidateRepository: MockDeletionCandidateRepository
        let fileRepository: MockFileRepository
        let viewModel: DeletionCandidatesViewModel
    }
}
