import CoreFoundation
import MobileVLCKit

@MainActor
final class VLCResourceRetirement {
    static let shared = VLCResourceRetirement()
    static let minimumHoldSeconds: CFAbsoluteTime = 2.0
    static let maximumHoldSeconds: CFAbsoluteTime = 10.0
    private static let pollInterval: Duration = .milliseconds(250)

    private struct Entry {
        let objects: [AnyObject]
        let isQuiescent: () -> Bool
        let retiredAt: CFAbsoluteTime
        let reason: String
    }

    private let now: () -> CFAbsoluteTime
    private let schedulesPolling: Bool
    private var entries: [Entry] = []
    private var pollingTask: Task<Void, Never>?

    init(now: @escaping () -> CFAbsoluteTime = CFAbsoluteTimeGetCurrent, schedulesPolling: Bool = true) {
        self.now = now
        self.schedulesPolling = schedulesPolling
    }

    var retainedEntryCount: Int { entries.count }

    func isRetaining(_ object: AnyObject) -> Bool {
        entries.contains { entry in entry.objects.contains { $0 === object } }
    }

    func retire(objects: [AnyObject], isQuiescent: @escaping () -> Bool, reason: String) {
        guard !objects.isEmpty else { return }
        entries.append(Entry(objects: objects, isQuiescent: isQuiescent, retiredAt: now(), reason: reason))
        MediaDiagnostics.playback("event=vlc_retire reason=\(reason) entryCount=\(entries.count) heldMs=0 forced=false")
        startPollingIfNeeded()
    }

    func retire(player: VLCMediaPlayer?, media: [VLCMedia], thumbnailer: VLCMediaThumbnailer? = nil, reason: String) {
        media.forEach { $0.parseStop() }
        var objects: [AnyObject] = media
        if let player { objects.append(player) }
        if let thumbnailer { objects.append(thumbnailer) }

        retire(objects: objects, isQuiescent: {
            guard let player else { return true }
            switch player.state {
            case .stopped, .ended, .error: return true
            default: return false
            }
        }, reason: reason)
    }

    func releaseEligibleEntries() {
        let currentTime = now()
        var entryCount = entries.count
        entries.removeAll { entry in
            let elapsed = currentTime - entry.retiredAt
            guard elapsed >= Self.minimumHoldSeconds else { return false }
            let forced = elapsed >= Self.maximumHoldSeconds
            guard forced || entry.isQuiescent() else { return false }

            entryCount -= 1
            MediaDiagnostics.playback(
                "event=vlc_release reason=\(entry.reason) entryCount=\(entryCount) heldMs=\(Int(elapsed * 1000)) forced=\(forced)"
            )
            return true
        }
    }

    private func startPollingIfNeeded() {
        guard schedulesPolling, pollingTask == nil else { return }
        pollingTask = Task {
            while !entries.isEmpty {
                try? await Task.sleep(for: Self.pollInterval)
                releaseEligibleEntries()
            }
            pollingTask = nil
        }
    }
}
