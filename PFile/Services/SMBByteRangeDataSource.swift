import Foundation

#if !targetEnvironment(simulator)
import AMSMB2

private actor SMBByteRangeReadGate {
    private var isReading = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if !isReading {
            isReading = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        if waiters.isEmpty {
            isReading = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// AMSMB2 で SMB 上のファイルを byte range 読みする ByteRangeDataSource 実装。
/// AVPlayer の AVAssetResourceLoader 経由で MP4 / MOV を再生するときの読み出し元になる。
final class SMBByteRangeDataSource: ByteRangeDataSource, @unchecked Sendable {
    struct ReadStatus {
        var startedAt: TimeInterval?
        var lastReceivedAt: TimeInterval?
        var totalBytes: Int64 = 0
        fileprivate var currentBytes: Int64 = 0
    }

    private let client: SMB2Manager
    private let path: String
    private let ownerID: String
    private let lock = NSLock()
    private let readGate = SMBByteRangeReadGate()
    private var cachedLength: UInt64?
    private let tracksProgress: Bool
    private var status = ReadStatus()

    init(client: SMB2Manager, path: String, fileSize: UInt64, ownerID: String, tracksProgress: Bool = false) {
        self.client = client
        self.path = path
        self.ownerID = ownerID
        self.tracksProgress = tracksProgress
        self.cachedLength = fileSize > 0 ? fileSize : nil
    }

    func contentLength() async throws -> UInt64 {
        lock.lock()
        let cached = cachedLength
        lock.unlock()
        if let cached { return cached }

        let attrs = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[URLResourceKey: any Sendable], Error>) in
            client.attributesOfItem(atPath: path) { cont.resume(with: $0) }
        }
        let size = (attrs[.fileSizeKey] as? Int64).map { UInt64(max(0, $0)) } ?? 0
        lock.lock()
        cachedLength = size
        lock.unlock()
        return size
    }

    func readRange(_ range: ClosedRange<UInt64>) async throws -> Data {
        await readGate.acquire()
        if tracksProgress {
            lock.withLock {
                status.startedAt = ProcessInfo.processInfo.systemUptime
                status.currentBytes = 0
            }
        }
        do {
            try Task.checkCancellation()
            let data = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
                client.contents(atPath: path, range: range, progress: progressHandler) { cont.resume(with: $0) }
            }
            // AMSMB2 のread自体は中断できないため、完了後にキャンセルを再確認して古い応答を捨てる。
            try Task.checkCancellation()
            await finishRead()
            return data
        } catch {
            await finishRead()
            throw error
        }
    }

    var readStatus: ReadStatus { lock.withLock { status } }

    private var progressHandler: SMB2Manager.ReadProgressHandler {
        guard tracksProgress else { return nil }
        return { [self] bytes, _ in
            // AMSMB2 は要求ごとの累計を通知するため、増分だけを加算する。
            lock.withLock {
                if bytes > status.currentBytes {
                    status.totalBytes += bytes - status.currentBytes
                    status.currentBytes = bytes
                    status.lastReceivedAt = ProcessInfo.processInfo.systemUptime
                }
            }
            return true
        }
    }

    private func finishRead() async {
        if tracksProgress { lock.withLock { status.startedAt = nil } }
        await readGate.release()
    }

    /// 新しい読み取りを止めたあとに呼び、実行中の読み取りが終わるまで待つ。
    func waitForActiveRead() async {
        await readGate.acquire()
        await readGate.release()
    }
}

#endif
