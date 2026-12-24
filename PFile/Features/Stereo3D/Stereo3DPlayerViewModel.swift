#if !targetEnvironment(simulator)
import AMSMB2
import AVFoundation
import CoreMotion
import Observation
import simd
import UIKit

@MainActor
@Observable
final class Stereo3DPlayerViewModel: Identifiable {
    private(set) var renderer: Stereo3DRealtimeRenderer?
    private(set) var errorMessage: String?
    private(set) var hasFrame = false
    private(set) var isBuffering = false
    private(set) var wantsToPlay = true
    private(set) var showsControls = false
    private(set) var closeRequested = false
    private(set) var duration = 0.0
    private(set) var position: Double
    private var scrubPosition: Double?
    /// 左右の映像を内側へ寄せる量（片目幅に対する割合）。ゴーグルごとに合う値が違うので保存する。
    private(set) var eyeShift = UserDefaults.standard.object(forKey: Stereo3DPlayerViewModel.eyeShiftKey) as? Double ?? 0.139

    var displayedPosition: Double { scrubPosition ?? position }

    static let eyeShiftRange = 0.0...0.25
    private static let eyeShiftKey = "stereo3D.eyeShift"

    private let item: DirectoryItem
    private let connection: RemoteConnection
    private let smbClientManager: SMBClientManager
    private let startPositionSeconds: Double
    private let playbackHistoryService: PlaybackHistoryService
    let headGestureMenu = HeadGestureMenu()
    @ObservationIgnored private let motionManager = CMMotionManager()
    @ObservationIgnored private var motionSession: UUID?
    @ObservationIgnored private let sessionID = UUID()
    @ObservationIgnored private var controller: AVPlayerVideoController?
    @ObservationIgnored private var historySaveTask: Task<Void, Never>?
    @ObservationIgnored private var client: SMB2Manager?
    @ObservationIgnored private var setupTask: Task<Void, Never>?
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var hasPlayed = false
    @ObservationIgnored private var backgroundPlaybackIntent: Bool?
    @ObservationIgnored private var hideControlsTask: Task<Void, Never>?
    @ObservationIgnored private var isAdjustingEyeShift = false

    init(
        item: DirectoryItem,
        connection: RemoteConnection,
        smbClientManager: SMBClientManager,
        startPositionSeconds: Double,
        playbackHistoryService: PlaybackHistoryService
    ) {
        self.item = item
        self.connection = connection
        self.smbClientManager = smbClientManager
        self.startPositionSeconds = startPositionSeconds
        self.playbackHistoryService = playbackHistoryService
        self.position = startPositionSeconds
    }

    static func supports(_ name: String) -> Bool {
        ["mp4", "m4v", "mov"].contains((name as NSString).pathExtension.lowercased())
    }

    func start() {
        guard !isActive else { return }
        isActive = true
        hasFrame = false
        closeRequested = false
        OrientationService.shared.activate(fixed: .landscape, contextID: sessionID)
        UIApplication.shared.isIdleTimerDisabled = true

        guard StereoDepthEstimator.modelURL != nil else {
            errorMessage = "奥行き推定のモデルが入っていません"
            return
        }
        setupTask = Task {
            defer { setupTask = nil }
            do {
                try await preparePlayback()
            } catch {
                guard !Task.isCancelled else { return }
                fail("3D 再生を開始できませんでした")
            }
        }
    }

    func stop() {
        stopPlayback()
        guard isActive else { return }
        isActive = false
        OrientationService.shared.deactivate(contextID: sessionID)
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func closePlayback() {
        guard !closeRequested else { return }
        stopPlayback()
        closeRequested = true
    }

    private func stopPlayback() {
        stopHeadMotion()
        savePlaybackProgress()
        hasPlayed = false
        setupTask?.cancel()
        hideControlsTask?.cancel()
        hideControlsTask = nil
        backgroundPlaybackIntent = nil
        renderer?.stop()
        renderer = nil
        controller?.tearDown()
        controller = nil
        if let client {
            self.client = nil
            Self.disconnect(client)
        }
    }

    func toggleControls() {
        showsControls.toggle()
        if showsControls { headGestureMenu.close() }
        scheduleControlsHide()
    }

    func togglePlayback() {
        guard backgroundPlaybackIntent == nil, let controller else { return }
        controller.togglePlayPause()
        if controller.isSeeking { renderer?.invalidateDepth() }
        updatePlaybackIntent()
        scheduleControlsHide()
    }

    /// 操作部は左右の目に同じ位置で重なり立体視を妨げるため、再生中は操作が止まって3秒で隠す。
    private func scheduleControlsHide() {
        hideControlsTask?.cancel()
        hideControlsTask = nil
        guard showsControls, wantsToPlay, scrubPosition == nil, !isAdjustingEyeShift else { return }
        hideControlsTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            self.hideControlsTask = nil
            self.showsControls = false
        }
    }

    func suspendPlaybackForBackground() {
        guard backgroundPlaybackIntent == nil else { return }
        stopHeadMotion()
        savePlaybackProgress()
        backgroundPlaybackIntent = controller?.intendsToPlay ?? wantsToPlay
        renderer?.setSuspended(true)
        wantsToPlay = false
        controller?.pause()
    }

    private func savePlaybackProgress() {
        guard hasPlayed, let controller else { return }
        let position = controller.isSeeking ? controller.fallbackPositionSeconds : self.position
        let duration = self.duration
        let previousSave = historySaveTask
        historySaveTask = Task { [playbackHistoryService, connection, item] in
            // サムネイル取得を待つ間に次の保存が先に完了するのを防ぐ。
            await previousSave?.value
            await playbackHistoryService.saveProgress(
                source: .remote(connection.id),
                connection: connection,
                item: item,
                currentPositionSeconds: position,
                durationSeconds: duration,
                thumbnailData: nil
            )
        }
    }

    func resumePlaybackAfterBackgroundIfNeeded() {
        guard let shouldResume = backgroundPlaybackIntent else { return }
        backgroundPlaybackIntent = nil
        renderer?.setSuspended(false)
        startHeadMotionIfNeeded()
        guard let controller else {
            wantsToPlay = shouldResume
            return
        }
        if shouldResume {
            controller.play()
            if controller.isSeeking { renderer?.invalidateDepth() }
        }
        updatePlaybackIntent()
    }

    func setScrubbing(_ editing: Bool) {
        if editing {
            scrubPosition = displayedPosition
        } else if let target = scrubPosition {
            scrubPosition = nil
            seek(to: target)
        }
        scheduleControlsHide()
    }

    func setSeekPosition(_ seconds: Double) {
        if scrubPosition != nil {
            scrubPosition = seconds
        } else {
            seek(to: seconds)
            scheduleControlsHide()
        }
    }

    func setEyeShift(_ value: Double) {
        eyeShift = min(max(value, Self.eyeShiftRange.lowerBound), Self.eyeShiftRange.upperBound)
        UserDefaults.standard.set(eyeShift, forKey: Self.eyeShiftKey)
        renderer?.eyeShift = Float(eyeShift)
        scheduleControlsHide()
    }

    func setAdjustingEyeShift(_ editing: Bool) {
        isAdjustingEyeShift = editing
        scheduleControlsHide()
    }

    private func seek(to seconds: Double) {
        guard let controller, duration > 0 else { return }
        position = min(max(0, seconds), duration)
        renderer?.invalidateDepth()
        controller.seek(toSeconds: position)
    }

    private func preparePlayback() async throws {
        let videoOutput = AVPlayerItemVideoOutput(
            pixelBufferAttributes: StereoFrameRenderer.bufferAttributes()
        )
        videoOutput.suppressesPlayerRendering = true
        let renderer = try Stereo3DRealtimeRenderer(videoOutput: videoOutput)
        try await renderer.loadModel()
        try Task.checkCancellation()

        let credential = try smbClientManager.loadCredential(for: connection)
        let share = credential.shareName == "/" ? "" : credential.shareName
        let client = try smbClientManager.makeDedicatedClient(for: connection)
        // 接続・属性取得中に閉じた場合は、準備処理がクライアントを切断する。
        var attached = false
        defer { if !attached { Self.disconnect(client) } }
        try await SMB2OperationGate.runAsync {
            try await client.connectShare(name: share)
        }
        try Task.checkCancellation()
        let path = try await Self.resolvePath(client: client, path: item.path)
        let fileSize = try await resolveFileSize(client: client, path: path)
        try Task.checkCancellation()

        let id = sessionID.uuidString
        let dataSource = SMBByteRangeDataSource(client: client, path: path, fileSize: fileSize, ownerID: id)
        let controller = AVPlayerVideoController(
            dataSource: dataSource, contentType: contentType, fileName: item.name,
            startPositionSeconds: startPositionSeconds,
            ownerID: id, mediaID: id, videoOutput: videoOutput
        )
        self.client = client
        self.controller = controller
        attached = true
        connectCallbacks(controller: controller, renderer: renderer)
        if backgroundPlaybackIntent != nil { controller.pause() }
        controller.load()
        try Task.checkCancellation()

        guard let asset = controller.player.currentItem?.asset,
              let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw Stereo3DConversionError.unsupportedFormat
        }
        let (transform, formats) = try await track.load(.preferredTransform, .formatDescriptions)
        try Task.checkCancellation()

        renderer.configure(transform: transform, format: formats.first)
        renderer.eyeShift = Float(eyeShift)
        renderer.setSuspended(backgroundPlaybackIntent != nil)
        self.renderer = renderer
        startHeadMotionIfNeeded()
    }

    private func startHeadMotionIfNeeded() {
        guard isActive, renderer != nil, backgroundPlaybackIntent == nil,
              motionSession == nil, motionManager.isDeviceMotionAvailable else { return }

        let session = UUID()
        motionSession = session
        motionManager.deviceMotionUpdateInterval = 1.0 / 60
        motionManager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: .main) { [weak self] motion, _ in
            guard let motion else { return }
            MainActor.assumeIsolated {
                // 停止後にキューに残っていたサンプルを、新しい受け取りに混ぜない。
                guard let self, self.motionSession == session else { return }
                self.updateHeadGesture(motion)
            }
        }
    }

    private func stopHeadMotion() {
        motionSession = nil
        motionManager.stopDeviceMotionUpdates()
        headGestureMenu.close()
    }

    private func updateHeadGesture(_ motion: CMDeviceMotion) {
        guard hasFrame, !showsControls else { return }
        let scene = UIApplication.shared.connectedScenes
            .first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene
        let right: SIMD3<Double>
        let up: SIMD3<Double>
        switch scene?.interfaceOrientation {
        case .landscapeRight:
            right = [0, -1, 0]
            up = [1, 0, 0]
        case .landscapeLeft:
            right = [0, 1, 0]
            up = [-1, 0, 0]
        default:
            headGestureMenu.close()
            return
        }

        let q = motion.attitude.quaternion
        let attitude = simd_quatd(ix: q.x, iy: q.y, iz: q.z, r: q.w)
        switch headGestureMenu.update(attitude: attitude, screenRight: right, screenUp: up, time: motion.timestamp) {
        case .back: seekByHeadGesture(-10)
        case .togglePlayback: togglePlayback()
        case .forward: seekByHeadGesture(10)
        case .closeVideo: closePlayback()
        case nil: break
        }
    }

    private func seekByHeadGesture(_ offset: Double) {
        guard let controller else { return }
        let base = controller.isSeeking ? controller.fallbackPositionSeconds : displayedPosition
        seek(to: base + offset)
    }

    private func connectCallbacks(controller: AVPlayerVideoController, renderer: Stereo3DRealtimeRenderer) {
        controller.onTimeChanged = { [weak self] seconds in self?.position = seconds }
        controller.onDurationChanged = { [weak self] duration in self?.duration = duration }
        controller.onBufferingChanged = { [weak self] buffering in self?.isBuffering = buffering }
        controller.onPlayingChanged = { [weak self] playing in
            guard let self else { return }
            if playing { self.hasPlayed = true }
            self.updatePlaybackIntent()
        }
        controller.onFailed = { [weak self] _ in self?.fail("動画を読み込めませんでした") }
        renderer.canReadFrames = { [weak controller] in controller?.isSeeking == false }
        renderer.isPlaybackPaused = { [weak controller] in controller?.isPaused == true }
        renderer.onDrawableAttached = { [weak controller] in controller?.markDrawableReady() }
        renderer.onFirstFrame = { [weak self] in self?.hasFrame = true }
        renderer.onFailure = { [weak self] message in self?.fail(message) }
    }

    private func updatePlaybackIntent() {
        wantsToPlay = controller?.intendsToPlay == true
        renderer?.setMeasuring(hasPlayed && wantsToPlay)
    }

    private func fail(_ message: String) {
        errorMessage = message
        stopPlayback()
    }

    private var contentType: String {
        switch (item.name as NSString).pathExtension.lowercased() {
        case "mov": AVFileType.mov.rawValue
        case "m4v": "com.apple.m4v-video"
        default: AVFileType.mp4.rawValue
        }
    }

    private static func resolvePath(client: SMB2Manager, path: String) async throws -> String {
        let original = path.hasPrefix("/") ? String(path.dropFirst()) : path
        let normalized = original.precomposedStringWithCanonicalMapping
        guard !normalized.utf8.elementsEqual(original.utf8) else { return normalized }
        if (try? await attributes(client: client, path: normalized)) != nil { return normalized }
        try Task.checkCancellation()
        if (try? await attributes(client: client, path: original)) != nil { return original }
        return normalized
    }

    private func resolveFileSize(client: SMB2Manager, path: String) async throws -> UInt64 {
        if let size = item.size, size > 0 { return UInt64(size) }
        let attributes = try await Self.attributes(client: client, path: path)
        return UInt64(max(0, attributes[.fileSizeKey] as? Int64 ?? 0))
    }

    private static func attributes(client: SMB2Manager, path: String) async throws -> [URLResourceKey: any Sendable] {
        try await withCheckedThrowingContinuation { continuation in
            client.attributesOfItem(atPath: path) { continuation.resume(with: $0) }
        }
    }

    private static func disconnect(_ client: SMB2Manager) {
        Task {
            try? await SMB2OperationGate.runAsync {
                try await client.disconnectShare(gracefully: true)
            }
        }
    }
}
#endif
