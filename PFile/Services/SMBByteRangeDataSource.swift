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

    private let client: SMB2Manager
    private let path: String
    private let ownerID: String
    private let lock = NSLock()
    private let readGate = SMBByteRangeReadGate()
    private var cachedLength: UInt64?

    /// 直近に読んだデータ。readGate を取得している間だけ触る。
    private var recentReads: [(offset: UInt64, data: Data)] = []
    private let recentReadLimit: Int

    /// - Parameter recentReadLimit: 読み直しに備えて残す直近のデータの上限（バイト）。0 なら残さない。
    init(client: SMB2Manager, path: String, fileSize: UInt64, ownerID: String, recentReadLimit: Int = 0) {
        self.recentReadLimit = recentReadLimit
        self.client = client
        self.path = path
        self.ownerID = ownerID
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
        do {
            try Task.checkCancellation()
            if let data = recentData(in: range) {
                await readGate.release()
                return data
            }
            let data = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
                client.contents(atPath: path, range: range, progress: nil) { cont.resume(with: $0) }
            }
            // AVPlayer は要求を取り消した直後に同じ位置を要求し直すため、取り消された分も残す。
            remember(data, at: range.lowerBound)
            // AMSMB2 のread自体は中断できないため、完了後にキャンセルを再確認して古い応答を捨てる。
            try Task.checkCancellation()
            await readGate.release()
            return data
        } catch {
            await readGate.release()
            throw error
        }
    }

    /// 範囲の先頭を含むデータがあれば返す。範囲の途中までしかないときは短く返し、続きは呼び出し側が読む。
    private func recentData(in range: ClosedRange<UInt64>) -> Data? {
        for read in recentReads.reversed() where read.offset <= range.lowerBound {
            let start = range.lowerBound - read.offset
            guard start < UInt64(read.data.count) else { continue }
            let count = min(UInt64(read.data.count) - start, range.upperBound - range.lowerBound + 1)
            return Data(read.data.dropFirst(Int(start)).prefix(Int(count)))
        }
        return nil
    }

    private func remember(_ data: Data, at offset: UInt64) {
        guard recentReadLimit > 0, !data.isEmpty else { return }
        recentReads.append((offset, data))
        var total = recentReads.reduce(0) { $0 + $1.data.count }
        while total > recentReadLimit {
            total -= recentReads.removeFirst().data.count
        }
    }

    /// 新しい読み取りを止めたあとに呼び、実行中の読み取りが終わるまで待つ。
    func waitForActiveRead() async {
        await readGate.acquire()
        await readGate.release()
    }
}

#endif
