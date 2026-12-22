@testable import PFile
import Foundation
import Testing

@MainActor
struct Stereo3DConversionJobTests {
    @Test("拡張子を置き換え、名前に含まれるドットを保持する")
    func outputName_replacesOnlyFinalExtension() {
        #expect(Stereo3DFileNaming.outputName(for: "a.mkv") == "a_3D.mp4")
        #expect(Stereo3DFileNaming.outputName(for: "a.b.mp4") == "a.b_3D.mp4")
        #expect(Stereo3DFileNaming.outputName(for: "a") == "a_3D.mp4")
    }

    @Test("仮アップロード名はドットで始まり、出力名と異なる")
    func temporaryUploadName_isHiddenAndDistinct() {
        let outputName = "a_3D.mp4"
        let temporaryName = Stereo3DFileNaming.temporaryUploadName(for: outputName, token: "sample")

        #expect(temporaryName.hasPrefix("."))
        #expect(temporaryName != outputName)
    }

    @Test("出力が既にあれば、ファイルを転送せず出力名の重複を返す")
    func run_outputExistsBeforeDownload() async throws {
        try await withFixture { fixture in
            fixture.repository.outputAppearsOnCheck = 1

            await #expect(throws: fixture.outputAlreadyExists) {
                try await fixture.run()
            }

            #expect(fixture.repository.calls == [.exists(fixture.outputPath)])
        }
    }

    @Test("アップロード直前に出力が現れたら、アップロードせず出力名の重複を返す")
    func run_outputExistsBeforeUpload() async throws {
        try await withFixture { fixture in
            fixture.repository.outputAppearsOnCheck = 2

            await #expect(throws: fixture.outputAlreadyExists) {
                try await fixture.run()
            }

            #expect(fixture.repository.calls == fixture.callsBeforeUpload)
        }
    }

    @Test("リネーム直前に出力が現れたら、仮ファイルを削除して出力名の重複を返す")
    func run_outputExistsBeforeRename() async throws {
        try await withFixture { fixture in
            fixture.repository.outputAppearsOnCheck = 3

            await #expect(throws: fixture.outputAlreadyExists) {
                try await fixture.run()
            }

            let temporaryPath = try fixture.requireTemporaryUploadPath()
            #expect(fixture.repository.calls == fixture.callsBeforeUpload + [
                .upload(temporaryPath), .exists(fixture.outputPath), .delete(temporaryPath)
            ])
        }
    }

    @Test("アップロードに失敗したら仮ファイルを削除し、削除結果にかかわらず元のエラーを返す",
          arguments: [false, true])
    func run_uploadFailurePreservesOriginalError(deleteFails: Bool) async throws {
        try await withFixture { fixture in
            fixture.repository.uploadError = .upload
            fixture.repository.deleteError = deleteFails ? .delete : nil

            await #expect(throws: RepositoryError.upload) {
                try await fixture.run()
            }

            let temporaryPath = try fixture.requireTemporaryUploadPath()
            #expect(fixture.repository.calls == fixture.callsBeforeUpload + [
                .upload(temporaryPath), .delete(temporaryPath)
            ])
        }
    }

    @Test("リネームに失敗したら仮ファイルを削除し、元のエラーを返す")
    func run_renameFailureDeletesTemporaryUpload() async throws {
        try await withFixture { fixture in
            fixture.repository.renameError = .rename

            await #expect(throws: RepositoryError.rename) {
                try await fixture.run()
            }

            let temporaryPath = try fixture.requireTemporaryUploadPath()
            #expect(fixture.repository.calls == fixture.callsBeforeUpload + [
                .upload(temporaryPath), .exists(fixture.outputPath),
                .rename(temporaryPath, fixture.outputName), .delete(temporaryPath)
            ])
        }
    }

    @Test("変換中のキャンセルではアップロードもリネームも行わず、キャンセルエラーを返す")
    func run_cancellationDuringConversion() async throws {
        try await withFixture { fixture in
            await #expect(throws: CancellationError.self) {
                try await Task { try await fixture.run(conversion: .cancel) }.value
            }

            #expect(fixture.repository.calls == fixture.callsThroughConversion)
        }
    }

    @Test("アップロード後のキャンセルでは仮ファイルを削除し、キャンセルエラーを返す")
    func run_cancellationAfterUpload() async throws {
        try await withFixture { fixture in
            fixture.repository.cancelAfterUpload = true

            await #expect(throws: CancellationError.self) {
                try await Task { try await fixture.run() }.value
            }

            let temporaryPath = try fixture.requireTemporaryUploadPath()
            #expect(fixture.repository.calls == fixture.callsBeforeUpload + [
                .upload(temporaryPath), .delete(temporaryPath)
            ])
        }
    }

    @Test("成功時は仮ファイルをリネームし、最後に完了を通知して出力パスを返す")
    func run_successRenamesAndFinishes() async throws {
        try await withFixture { fixture in
            let outputPath = try await fixture.run()

            let temporaryPath = try fixture.requireTemporaryUploadPath()
            #expect(fixture.repository.calls == fixture.callsBeforeUpload + [
                .upload(temporaryPath), .exists(fixture.outputPath),
                .rename(temporaryPath, fixture.outputName)
            ])
            #expect(outputPath == fixture.outputPath)
            let finished = Stereo3DConversionPhase.finished(outputPath: fixture.outputPath)
            #expect(fixture.lastPhase?.phase == finished)
            #expect(fixture.lastPhase?.precedingCall == .rename(temporaryPath, fixture.outputName))
        }
    }

    @Test("親フォルダがルートなら、先頭にスラッシュが一つだけある出力パスを返す")
    func run_rootParentUsesSingleSlash() async throws {
        try await withFixture(parent: "/") { fixture in
            let outputPath = try await fixture.run()

            let temporaryPath = try fixture.requireTemporaryUploadPath()
            #expect(fixture.repository.calls == fixture.callsBeforeUpload + [
                .upload(temporaryPath), .exists("/a_3D.mp4"), .rename(temporaryPath, fixture.outputName)
            ])
            #expect(outputPath == "/a_3D.mp4")
        }
    }

    @Test("モデル未準備と未対応形式の変換エラーをそのまま返す")
    func run_propagatesConverterErrors() async throws {
        let errors: [Stereo3DConversionError] = [.modelUnavailable, .unsupportedFormat]
        for error in errors {
            try await withFixture { fixture in
                await #expect(throws: error) {
                    try await fixture.run(conversion: .fail(error))
                }

                #expect(fixture.repository.calls == fixture.callsThroughConversion)
            }
        }
    }

    private func withFixture(
        parent: String = "/Movies",
        _ test: (Fixture) async throws -> Void
    ) async throws {
        let fixture = try Fixture(parent: parent)
        defer {
            #expect(!fixture.repository.calls.contains(.upload(fixture.outputPath)))
            #expect(!fixture.repository.calls.contains(.delete(fixture.outputPath)))
            let contents = try? FileManager.default.contentsOfDirectory(atPath: fixture.workDirectory.path)
            #expect(contents?.isEmpty == true)
            try? FileManager.default.removeItem(at: fixture.workDirectory)
        }
        try await test(fixture)
    }
}

@MainActor
private final class Fixture {
    let sourcePath: String
    let outputPath: String
    let outputName = "a_3D.mp4"
    let workDirectory: URL
    let repository: RecordingRepository
    private let parentPrefix: String
    private(set) var lastPhase: (phase: Stereo3DConversionPhase, precedingCall: RecordingRepository.Call?)?

    init(parent: String) throws {
        parentPrefix = parent == "/" ? "/" : parent + "/"
        sourcePath = parentPrefix + "a.mkv"
        outputPath = parentPrefix + outputName
        workDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        repository = RecordingRepository(workDirectory: workDirectory)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: false)
    }

    var outputAlreadyExists: Stereo3DConversionError {
        .outputAlreadyExists(path: outputPath)
    }

    var callsThroughConversion: [RecordingRepository.Call] {
        [.exists(outputPath), .download(sourcePath), .convert]
    }

    var callsBeforeUpload: [RecordingRepository.Call] {
        callsThroughConversion + [.exists(outputPath)]
    }

    func run(conversion: FakeConverter.Behavior = .succeed) async throws -> String {
        let converter = FakeConverter(workDirectory: workDirectory, behavior: conversion) {
            self.repository.recordConversion()
        }
        let job = Stereo3DConversionJob(
            fileRepository: repository,
            converter: converter,
            workDirectory: workDirectory,
            makeToken: { "sample" }
        )
        return try await job.run(sourcePath: sourcePath) {
            self.lastPhase = ($0, self.repository.calls.last)
        }
    }

    func requireTemporaryUploadPath() throws -> String {
        let path = try #require(repository.uploadedPath)
        #expect(path.hasPrefix(parentPrefix + "."))
        #expect(!path.dropFirst(parentPrefix.count).contains("/"))
        #expect(path != outputPath)
        return path
    }
}

private enum RepositoryError: Error {
    case upload, rename, delete, unexpectedCall
}

private final class RecordingRepository: FileRepository {
    enum Call: Equatable {
        case exists(String)
        case download(String)
        case convert
        case upload(String)
        case rename(String, String)
        case delete(String)
    }

    static let downloadedData = Data([1])
    static let convertedData = Data([2])

    let workDirectory: URL
    var outputAppearsOnCheck: Int?
    var uploadError: RepositoryError?
    var renameError: RepositoryError?
    var deleteError: RepositoryError?
    var cancelAfterUpload = false
    private var existenceChecks = 0
    private(set) var calls: [Call] = []
    private(set) var uploadedPath: String?

    init(workDirectory: URL) {
        self.workDirectory = workDirectory
    }

    func recordConversion() {
        calls.append(.convert)
    }

    func fileExists(at path: String) async throws -> Bool {
        calls.append(.exists(path))
        existenceChecks += 1
        return outputAppearsOnCheck.map { existenceChecks >= $0 } ?? false
    }

    func download(from remotePath: String, to localURL: URL, progress: ((Double) -> Void)?) async throws {
        calls.append(.download(remotePath))
        try requireFileURL(localURL, inside: workDirectory)
        try Self.downloadedData.write(to: localURL)
        progress?(1)
    }

    func upload(from localURL: URL, to remotePath: String, progress: ((Double) -> Void)?) async throws {
        calls.append(.upload(remotePath))
        uploadedPath = remotePath
        try requireFileURL(localURL, inside: workDirectory)
        let data = try Data(contentsOf: localURL)
        #expect(data == Self.convertedData)
        if let uploadError { throw uploadError }
        progress?(1)
        if cancelAfterUpload {
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }

    func rename(at path: String, to newName: String) async throws {
        calls.append(.rename(path, newName))
        if let renameError { throw renameError }
    }

    func delete(at path: String) async throws {
        calls.append(.delete(path))
        if let deleteError { throw deleteError }
    }

    func listDirectory(at path: String) async throws -> [DirectoryItem] {
        throw unexpectedCall("listDirectory")
    }

    func createDirectory(at path: String) async throws {
        throw unexpectedCall("createDirectory")
    }

    func deleteFile(inDirectory directoryPath: String, rawName: String) async throws {
        throw unexpectedCall("deleteFile")
    }

    func move(from sourcePath: String, to destinationPath: String) async throws {
        throw unexpectedCall("move")
    }

    func copy(from sourcePath: String, to destinationPath: String) async throws {
        throw unexpectedCall("copy")
    }

    private func unexpectedCall(_ method: String) -> RepositoryError {
        Issue.record("想定外のリポジトリ呼び出し \(method)")
        return .unexpectedCall
    }
}

private struct FakeConverter: StereoVideoConverting {
    enum Behavior: Sendable {
        case succeed
        case cancel
        case fail(Stereo3DConversionError)
    }

    let workDirectory: URL
    let behavior: Behavior
    let didConvert: @MainActor @Sendable () -> Void

    func convert(input: URL, output: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try requireFileURL(input, inside: workDirectory)
        try requireFileURL(output, inside: workDirectory)
        let data = try Data(contentsOf: input)
        #expect(data == RecordingRepository.downloadedData)
        try RecordingRepository.convertedData.write(to: output)
        await didConvert()
        progress(1)
        switch behavior {
        case .succeed:
            break
        case .cancel:
            withUnsafeCurrentTask { $0?.cancel() }
        case .fail(let error):
            throw error
        }
    }
}

private func requireFileURL(_ url: URL, inside directory: URL) throws {
    try #require(url.isFileURL)
    try #require(url.standardizedFileURL.path.hasPrefix(directory.standardizedFileURL.path + "/"))
}
