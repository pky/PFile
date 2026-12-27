#if !targetEnvironment(simulator)
import AMSMB2
import AVFoundation
import CoreMotion
import Observation
import OSLog
import Photos
import simd
import UIKit

@MainActor
@Observable
final class Stereo3DPlayerViewModel: Identifiable {
    typealias Playback = Stereo3DList.Playback

    private(set) var renderer: Stereo3DRealtimeRenderer?
    private(set) var errorMessage: String?
    private(set) var hasFrame = false
    private(set) var isBuffering = false
    private(set) var wantsToPlay = true
    private(set) var showsControls = false
    private(set) var isBrowsing = false
    private(set) var closeRequested = false
    private(set) var duration = 0.0
    private(set) var position = 0.0
    private var scrubPosition: Double?
    /// 左右の映像を内側へ寄せる量（片目幅に対する割合）。ゴーグルごとに合う値が違うので保存する。
    private(set) var eyeShift = UserDefaults.standard.object(forKey: Stereo3DPlayerViewModel.eyeShiftKey) as? Double ?? 0.139

    private(set) var zoom = Stereo3DPlayerViewModel.clampedZoom(
        UserDefaults.standard.object(forKey: Stereo3DPlayerViewModel.zoomKey) as? Double ?? 1
    )

    var displayedPosition: Double { scrubPosition ?? position }

    static let eyeShiftRange = 0.0...0.25
    private static let eyeShiftKey = "stereo3D.eyeShift"
    static let zoomRange = 0.3...1.0
    private static let zoomKey = "stereo3D.zoom"
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "jp.pky.pfile", category: "stereo3d.playback"
    )
    private enum PlaybackStage: String {
        case resolve, model, connect, stat, load, playing
    }

    let list: Stereo3DList
    private let smbClientManager: SMBClientManager
    private let playbackHistoryService: PlaybackHistoryService
    var headGestureMenu: HeadGestureMenu { list.gesture }
    @ObservationIgnored weak var volumeView: UIView?
    private(set) var adjustmentLabel: String?
    @ObservationIgnored private let motionManager = CMMotionManager()
    @ObservationIgnored private var motionSession: UUID?
    @ObservationIgnored private let sessionID = UUID()
    @ObservationIgnored private var selection: Stereo3DList.Selection
    @ObservationIgnored private var resumePositions: [Stereo3DList.VideoLocation: Double] = [:]
    @ObservationIgnored private var lastPlayed: (selection: Stereo3DList.Selection, position: Double)?
    @ObservationIgnored private var overridePositionForSetup: Double?
    @ObservationIgnored private var playback: Playback?
    @ObservationIgnored private var playbackID: UUID?
    @ObservationIgnored private var controller: AVPlayerVideoController?
    @ObservationIgnored private var historySaveTask: Task<Void, Never>?
    @ObservationIgnored private var client: SMB2Manager?
    @ObservationIgnored private var dataSource: SMBByteRangeDataSource?
    @ObservationIgnored private var setupTask: Task<Void, Never>?
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var stage: PlaybackStage = .resolve {
        didSet { stageStartedAt = ProcessInfo.processInfo.systemUptime }
    }
    @ObservationIgnored private var stageStartedAt: TimeInterval = 0
    @ObservationIgnored private var lastProgressAt: TimeInterval?
    @ObservationIgnored private var waitingSince: TimeInterval?
    @ObservationIgnored private var reportedStage: PlaybackStage?
    @ObservationIgnored private var resumeTrigger: String?
    @ObservationIgnored private var restartCount = 0
    @ObservationIgnored private var lastPlaybackPosition = 0.0
    @ObservationIgnored private var continuousPlaybackSeconds = 0.0
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var isInBackground = false
    @ObservationIgnored private var hasPlayed = false
    @ObservationIgnored private var pausesOnFirstFrame = false
    @ObservationIgnored private var hideControlsTask: Task<Void, Never>?
    @ObservationIgnored private var isAdjustingDisplay = false

    init(
        list: Stereo3DList,
        selection: Stereo3DList.Selection,
        smbClientManager: SMBClientManager,
        playbackHistoryService: PlaybackHistoryService
    ) {
        self.list = list
        self.selection = selection
        self.smbClientManager = smbClientManager
        self.playbackHistoryService = playbackHistoryService
    }

    func start() {
        guard !isActive else { return }
        isActive = true
        resetRestartCount()
        closeRequested = false
        OrientationService.shared.activate(fixed: .landscape, contextID: sessionID)
        UIApplication.shared.isIdleTimerDisabled = true
        guard !isInBackground else { return }
        if isBrowsing {
            list.show()
            startHeadMotionIfNeeded()
        } else {
            startPlayback()
        }
    }

    private func startPlayback(at overridePosition: Double? = nil, paused: Bool = false) {
        overridePositionForSetup = overridePosition
        pausesOnFirstFrame = paused
        position = overridePosition ?? 0
        duration = 0
        scrubPosition = nil
        hasPlayed = false
        wantsToPlay = true
        isBuffering = false
        hasFrame = false
        showsControls = false
        isAdjustingDisplay = false
        errorMessage = nil

        guard StereoDepthEstimator.modelURL != nil else {
            fail("3D 再生に必要なデータがありません", allowsVideoSwitching: false)
            return
        }
        updateMenuActions()
        let resolve = selection.video.resolve
        let id = UUID()
        playbackID = id
        startHeadMotionIfNeeded()
        stage = .resolve
        waitingSince = ProcessInfo.processInfo.systemUptime
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.playbackID == id else { return }
                self.checkPlayback()
            }
        }
        setupTask = Task {
            defer { if playbackID == id { setupTask = nil } }
            do {
                try Task.checkCancellation()
                let playback = await resolve()
                try Task.checkCancellation()
                guard playbackID == id else { return }
                let startPosition = overridePosition
                    ?? (playback.resumesPlayback ? resumePositions[playback.location] ?? playback.startPosition : 0)
                self.playback = playback
                position = startPosition
                try await preparePlayback(playback, startPosition: startPosition, id: id)
            } catch {
                guard !Task.isCancelled, playbackID == id else { return }
                if stage == .connect, restartCount > 0 {
                    // 応答がなく長く待った接続を繰り返すと、ほかの SMB 接続も待たせ続ける。
                    guard ProcessInfo.processInfo.systemUptime - stageStartedAt < 20 else {
                        fail("NAS から読み込めません")
                        return
                    }
                    // 回線が一瞬切れただけで回数を使い切らないよう、間を空ける。
                    try? await Task.sleep(for: .seconds(3))
                    guard !Task.isCancelled, playbackID == id else { return }
                    restartPlayback(trigger: "connect_failed")
                    return
                }
                fail("3D 再生を開始できませんでした")
            }
        }
    }

    func stop() {
        list.suspend()
        stopPlayback()
        isInBackground = false
        overridePositionForSetup = nil
        guard isActive else { return }
        isActive = false
        OrientationService.shared.deactivate(contextID: sessionID)
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func closePlayback() {
        guard !closeRequested else { return }
        closeRequested = true
        stop()
    }

    private func stopPlayback(keepingHeadMotion: Bool = false) {
        if !keepingHeadMotion { stopHeadMotion() }
        savePlaybackProgress()
        hasPlayed = false
        playbackID = nil
        monitorTask?.cancel()
        monitorTask = nil
        clearPlaybackWait()
        lastProgressAt = nil
        let pendingStat = stage == .stat ? setupTask : nil
        setupTask?.cancel()
        setupTask = nil
        hideControlsTask?.cancel()
        hideControlsTask = nil
        renderer?.stop()
        renderer = nil
        controller?.tearDown()
        controller = nil
        playback = nil
        duration = 0
        if let client {
            Self.disconnect(client, after: dataSource, pendingStat: pendingStat)
            self.client = nil
            dataSource = nil
        }
    }

    private func checkPlayback() {
        guard isActive, !closeRequested, !isInBackground, !isBrowsing else { return }
        controller?.recheckBuffer()
        updatePlaybackWait()
        guard let waitingSince else { return }

        let read = dataSource?.readStatus ?? .init()
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - waitingSince
        if elapsed >= 3, reportedStage != stage {
            reportedStage = stage
            logPlayback(event: "waiting", trigger: waitReason, elapsed: elapsed, read: read)
        }
        guard let lastProgressAt else {
            // 接続の順番待ちには終わりがないことがあるため、接続のタイムアウトより長く待ったらエラーにする。
            if stage == .connect, now - stageStartedAt >= 90 {
                logPlayback(event: "failed", trigger: "connect_wait", elapsed: elapsed, read: read)
                fail("NAS から読み込めません")
            }
            return
        }
        let progress = max(lastProgressAt, read.lastReceivedAt ?? lastProgressAt)
        if now - progress >= 15 {
            restartPlayback(trigger: "no_progress")
        }
    }

    private var waitReason: String {
        if controller?.isSeeking == true { return "seek" }
        return hasFrame ? "buffer" : "first_frame"
    }

    private func updatePlaybackWait() {
        // 最初の映像が出るまでは、着信などで止まっても読み込みの監視を続ける。
        if hasFrame, controller?.intendsToPlay == false || controller?.hasReachedEnd == true {
            clearPlaybackWait()
            return
        }
        guard waitingSince == nil, !hasFrame || controller?.isSeeking == true
            || controller?.isWaitingForData == true else { return }
        let now = ProcessInfo.processInfo.systemUptime
        waitingSince = now
        if lastProgressAt != nil { lastProgressAt = now }
        continuousPlaybackSeconds = 0
    }

    private func clearPlaybackWait() {
        waitingSince = nil
        reportedStage = nil
        resumeTrigger = nil
        if isBuffering { isBuffering = false }
    }

    private func playbackAdvanced(to seconds: Double) {
        let delta = seconds - lastPlaybackPosition
        lastPlaybackPosition = seconds
        position = seconds
        guard delta > 0 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if lastProgressAt != nil { lastProgressAt = now }
        if let start = waitingSince {
            if reportedStage != nil || resumeTrigger != nil {
                logPlayback(event: "resumed", trigger: resumeTrigger ?? "playing", elapsed: now - start,
                            read: dataSource?.readStatus ?? .init())
            }
            clearPlaybackWait()
        }
        if restartCount > 0 {
            continuousPlaybackSeconds += delta
            if continuousPlaybackSeconds >= 2 { resetRestartCount() }
        }
    }

    private func restartPlayback(trigger: String) {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - (waitingSince ?? now)
        let read = dataSource?.readStatus ?? .init()
        guard restartCount < 3 else {
            logPlayback(event: "failed", trigger: trigger, elapsed: elapsed, read: read)
            fail("NAS から読み込めません")
            return
        }
        let current = currentPosition()
        let target = duration > 0 ? min(current, max(0, duration - 1)) : current
        let paused = pausesOnFirstFrame || controller?.intendsToPlay == false
        restartCount += 1
        continuousPlaybackSeconds = 0
        logPlayback(event: "restart", trigger: trigger, elapsed: elapsed, read: read)
        stopPlayback(keepingHeadMotion: true)
        startPlayback(at: target, paused: paused)
    }

    private func resetRestartCount() {
        restartCount = 0
        continuousPlaybackSeconds = 0
    }

    private func logPlayback(event: String, trigger: String, elapsed: TimeInterval,
                             read: SMBByteRangeDataSource.ReadStatus) {
        let player = controller?.player
        let item = player?.currentItem
        let sinceReceived = read.lastReceivedAt.map { ProcessInfo.processInfo.systemUptime - $0 } ?? -1
        let line = "event=\(event) stage=\(stage.rawValue) trigger=\(trigger) waitSeconds=\(elapsed) bufferedSeconds=\(controller?.bufferedSeconds ?? 0)"
            + " isPlaybackBufferEmpty=\(item?.isPlaybackBufferEmpty ?? false) isPlaybackBufferFull=\(item?.isPlaybackBufferFull ?? false)"
            + " rate=\(player?.rate ?? 0) seeking=\(controller?.isSeeking ?? false) reading=\(read.startedAt != nil)"
            + " sinceReceivedSeconds=\(sinceReceived) receivedBytes=\(read.totalBytes) restarts=\(restartCount)"
        print(line)
        Self.logger.notice("\(line, privacy: .public)")
    }

    func toggleControls() {
        guard hasFrame, !isBrowsing, errorMessage == nil else { return }
        showsControls.toggle()
        if showsControls { headGestureMenu.close() }
        scheduleControlsHide()
    }

    func togglePlayback() {
        guard let controller else { return }
        controller.togglePlayPause()
        if controller.isSeeking { renderer?.invalidateDepth() }
        updatePlaybackIntent()
        scheduleControlsHide()
    }

    /// 操作部は左右の目に同じ位置で重なり立体視を妨げるため、再生中は操作が止まって3秒で隠す。
    private func scheduleControlsHide() {
        hideControlsTask?.cancel()
        hideControlsTask = nil
        guard showsControls, wantsToPlay, scrubPosition == nil, !isAdjustingDisplay else { return }
        hideControlsTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            self.hideControlsTask = nil
            self.showsControls = false
        }
    }

    func suspendPlaybackForBackground() {
        guard !closeRequested, !isInBackground else { return }
        isInBackground = true
        if isBrowsing {
            list.suspend()
            stopHeadMotion()
            return
        }
        if errorMessage != nil {
            stopHeadMotion()
            return
        }
        // 停止中に SMB 接続が切れるため、接続ごと破棄し、復帰時に同じ位置から作り直す。
        if hasFrame, let controller {
            let position = currentPosition()
            overridePositionForSetup = duration > 0 && duration - position < 1 ? 0 : position
            pausesOnFirstFrame = !controller.intendsToPlay
        }
        stopPlayback()
    }

    private func currentPosition() -> Double {
        guard let controller, controller.isSeeking else { return position }
        return controller.fallbackPositionSeconds
    }

    private func savePlaybackProgress() {
        guard hasFrame, hasPlayed, let playback else { return }
        let position = currentPosition()
        let duration = self.duration
        let safePosition = max(0, position)
        let resumePosition = duration > 0 && duration - safePosition <= 10 ? 0 : safePosition
        lastPlayed = (selection, resumePosition)
        resumePositions[playback.location] = resumePosition
        list.markPlayed(selection, location: playback.location)
        let previousSave = historySaveTask
        historySaveTask = Task { [playbackHistoryService, playback] in
            // サムネイル取得を待つ間に次の保存が先に完了するのを防ぐ。
            await previousSave?.value
            await playbackHistoryService.saveProgress(
                source: playback.source,
                connection: playback.connection,
                item: playback.item,
                currentPositionSeconds: position,
                durationSeconds: duration,
                thumbnailData: nil
            )
        }
    }

    func resumePlaybackAfterBackgroundIfNeeded() {
        guard isInBackground else { return }
        isInBackground = false
        guard isActive, !closeRequested else { return }
        if isBrowsing {
            list.resumeAfterBackground()
            startHeadMotionIfNeeded()
            return
        }
        if errorMessage != nil {
            startHeadMotionIfNeeded()
            return
        }
        startPlayback(at: overridePositionForSetup, paused: pausesOnFirstFrame)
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

    func setAdjustingDisplay(_ editing: Bool) {
        isAdjustingDisplay = editing
        scheduleControlsHide()
    }

    private static func clampedZoom(_ value: Double) -> Double {
        min(max(value, zoomRange.lowerBound), zoomRange.upperBound)
    }

    func setZoom(_ value: Double) {
        zoom = Self.clampedZoom(value)
        UserDefaults.standard.set(zoom, forKey: Self.zoomKey)
        renderer?.zoom = Float(zoom)
        scheduleControlsHide()
    }

    func skip(seconds: Double) {
        guard let controller else { return }
        seek(to: controller.fallbackPositionSeconds + seconds)
        scheduleControlsHide()
    }

    private func seek(to seconds: Double) {
        guard let controller, duration > 0 else { return }
        position = min(max(0, seconds), duration)
        renderer?.invalidateDepth()
        controller.seek(toSeconds: position)
        continuousPlaybackSeconds = 0
        updatePlaybackWait()
    }

    private func preparePlayback(_ playback: Playback, startPosition: Double, id: UUID) async throws {
        stage = .model
        var videoOutput = AVPlayerItemVideoOutput(
            pixelBufferAttributes: StereoFrameRenderer.bufferAttributes()
        )
        videoOutput.suppressesPlayerRendering = true
        let renderer = try Stereo3DRealtimeRenderer(videoOutput: videoOutput)
        defer { if self.renderer !== renderer { renderer.stop() } }
        try await renderer.loadModel()
        try Task.checkCancellation()

        let ownerID = id.uuidString
        let controller: AVPlayerVideoController
        if let connection = playback.connection {
            controller = try await makeSMBController(
                item: playback.item, connection: connection, startPosition: startPosition,
                ownerID: ownerID, videoOutput: videoOutput
            )
        } else {
            let asset = try await PhotoVideoRequest().load(path: playback.item.path)
            try Task.checkCancellation()
            controller = AVPlayerVideoController(
                asset: asset, startPositionSeconds: startPosition, ownerID: ownerID, videoOutput: videoOutput
            )
        }
        guard playbackID == id, !Task.isCancelled else { return }
        stage = .load
        self.controller = controller
        connectCallbacks(controller: controller, renderer: renderer, id: id)
        controller.load()
        try Task.checkCancellation()

        guard let asset = controller.player.currentItem?.asset,
              let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw Stereo3DConversionError.unsupportedFormat
        }
        try Task.checkCancellation()
        let (transform, formats, naturalSize) = try await track.load(.preferredTransform, .formatDescriptions, .naturalSize)
        try Task.checkCancellation()
        guard playbackID == id, self.controller === controller else { return }

        let size = Stereo3DRealtimeRenderer.sourceSize(format: formats.first, fallback: naturalSize)
        if max(size.width, size.height) > 1920 {
            let outputSize = Stereo3DRealtimeRenderer.outputSize(for: size)
            videoOutput = AVPlayerItemVideoOutput(
                pixelBufferAttributes: StereoFrameRenderer.bufferAttributes(
                    width: outputSize.width, height: outputSize.height
                )
            )
            guard controller.replaceVideoOutput(with: videoOutput) else {
                throw Stereo3DConversionError.unsupportedFormat
            }
        }
        renderer.configure(videoOutput: videoOutput, transform: transform, format: formats.first)
        renderer.eyeShift = Float(eyeShift)
        renderer.zoom = Float(zoom)
        self.renderer = renderer
    }

    private func makeSMBController(
        item: DirectoryItem, connection: RemoteConnection, startPosition: Double,
        ownerID: String, videoOutput: AVPlayerItemVideoOutput
    ) async throws -> AVPlayerVideoController {
        stage = .connect
        let credential = try smbClientManager.loadCredential(for: connection)
        let share = credential.shareName == "/" ? "" : credential.shareName
        let client = try smbClientManager.makeDedicatedClient(for: connection)
        let setup = setupTask
        do {
            try await SMB2OperationGate.runAsync {
                // ゲート待ちの間に閉じた再生や切り替え前の再生は接続しない。
                guard setup?.isCancelled == false else { throw CancellationError() }
                try await client.connectShare(name: share)
            }
        } catch {
            // 接続のタイムアウト後に切断や解放をすると、遅れて届いた応答が解放済みの待機データに書き込まれる。
            // 解放時にも切断が走るため、失敗した接続は解放せずに残す。
            if !(error is CancellationError) { _ = Unmanaged.passRetained(client) }
            throw error
        }
        // AMSMB2 はタイムアウト後も libsmb2 のコールバックが解放済みの待機データを参照するため、接続後はタイムアウトさせない。
        client.timeout = 0
        guard !Task.isCancelled else {
            Self.disconnect(client)
            throw CancellationError()
        }
        self.client = client
        stage = .stat
        lastProgressAt = ProcessInfo.processInfo.systemUptime
        let path = try await resolvePath(client: client, path: item.path)
        try Task.checkCancellation()
        let fileSize = try await resolveFileSize(item: item, client: client, path: path)
        try Task.checkCancellation()

        let dataSource = SMBByteRangeDataSource(
            client: client, path: path, fileSize: fileSize, ownerID: ownerID, tracksProgress: true
        )
        let controller = AVPlayerVideoController(
            dataSource: dataSource, contentType: Self.contentType(for: item), fileName: item.name,
            startPositionSeconds: startPosition,
            ownerID: ownerID, mediaID: ownerID, videoOutput: videoOutput,
            maxChunkSize: 2 * 1024 * 1024, resumeBufferSeconds: 2
        )
        self.dataSource = dataSource
        return controller
    }

    private func startHeadMotionIfNeeded() {
        guard isActive, !closeRequested, !isInBackground,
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
        guard isBrowsing || errorMessage != nil || !showsControls else { return }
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
            if !isBrowsing { headGestureMenu.close() }
            return
        }

        let q = motion.attitude.quaternion
        let attitude = simd_quatd(ix: q.x, iy: q.y, iz: q.z, r: q.w)
        if isBrowsing {
            switch list.update(attitude: attitude, screenRight: right, screenUp: up, time: motion.timestamp) {
            case .play(let selection): playFromList(selection)
            case .resumeVideo:
                if let lastPlayed { playFromList(lastPlayed.selection, at: lastPlayed.position) }
            case .exit: closePlayback()
            case nil: break
            }
            return
        }

        let slider = volumeView?.subviews.compactMap { $0 as? UISlider }.first
        if headGestureMenu.disabledActions.contains(.volumeUp) != (slider == nil) {
            if slider == nil {
                headGestureMenu.disabledActions.formUnion([.volumeUp, .volumeDown])
            } else {
                headGestureMenu.disabledActions.subtract([.volumeUp, .volumeDown])
            }
        }
        let previous = headGestureMenu.presentation?.highlightedAction
        let action = headGestureMenu.update(attitude: attitude, screenRight: right, screenUp: up, time: motion.timestamp)
        let highlighted = headGestureMenu.presentation?.highlightedAction
        if (highlighted == .volumeUp || highlighted == .volumeDown),
           previous != .volumeUp, previous != .volumeDown {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback)
            try? session.setActive(true)
        }
        switch action {
        case .previousVideo: switchVideo(by: -1)
        case .nextVideo: switchVideo(by: 1)
        case .togglePlayback: togglePlayback()
        case .seek:
            if let fraction = headGestureMenu.presentation?.seekFraction {
                seek(to: duration * fraction)
            }
        case .backward60: skip(seconds: -60)
        case .backward10: skip(seconds: -10)
        case .forward10: skip(seconds: 10)
        case .forward60: skip(seconds: 60)
        case .zoomOut: setZoom(((zoom * 10).rounded() - 1) / 10)
        case .zoomIn: setZoom(((zoom * 10).rounded() + 1) / 10)
        case .volumeUp: changeVolume(by: 0.1, slider: slider)
        case .volumeDown: changeVolume(by: -0.1, slider: slider)
        case .brightnessUp: changeBrightness(by: 0.1)
        case .brightnessDown: changeBrightness(by: -0.1)
        case .showList: showList()
        case .exitStereo: closePlayback()
        default: break
        }
        updateAdjustmentLabel()
    }

    private func changeVolume(by amount: Float, slider: UISlider?) {
        guard let slider else { return }
        let current = AVAudioSession.sharedInstance().outputVolume
        slider.setValue(min(1, max(0, current + amount)), animated: false)
        slider.sendActions(for: .valueChanged)
    }

    private func changeBrightness(by amount: CGFloat) {
        let screen = UIScreen.main
        screen.brightness = min(1, max(0, screen.brightness + amount))
    }

    private func updateAdjustmentLabel() {
        let label: String?
        switch headGestureMenu.presentation?.highlightedAction {
        case .zoomOut, .zoomIn:
            label = "表示サイズ \(Int((zoom * 100).rounded()))%"
        case .volumeUp, .volumeDown:
            let volume = AVAudioSession.sharedInstance().outputVolume
            label = "音量 \(Int((volume * 100).rounded()))%"
        case .brightnessUp, .brightnessDown:
            label = "明るさ \(Int((UIScreen.main.brightness * 100).rounded()))%"
        default:
            label = nil
        }
        if adjustmentLabel != label { adjustmentLabel = label }
    }

    private func showList() {
        stopPlayback(keepingHeadMotion: true)
        isBrowsing = true
        list.show(returningTo: selection, inheritingCenter: true)
        startHeadMotionIfNeeded()
    }

    private func playFromList(_ selection: Stereo3DList.Selection, at position: Double? = nil) {
        resetRestartCount()
        self.selection = selection
        isBrowsing = false
        headGestureMenu.showPlayback()
        startPlayback(at: position)
    }

    private func switchVideo(by offset: Int) {
        guard isActive, !closeRequested, !isInBackground,
              selection.video.source == .photoLibrary || restartCount > 0
                || ((hasFrame || errorMessage != nil) && setupTask == nil),
              let next = selection.offset(by: offset) else { return }
        stopPlayback()
        resetRestartCount()
        selection = next
        startPlayback()
    }

    private func connectCallbacks(controller: AVPlayerVideoController, renderer: Stereo3DRealtimeRenderer, id: UUID) {
        controller.onTimeChanged = { [weak self, weak controller] seconds in
            guard let self, self.playbackID == id, self.hasFrame, let controller, !controller.isSeeking else { return }
            self.playbackAdvanced(to: seconds)
        }
        controller.onSeekCompleted = { [weak self, weak controller] finished in
            guard let self, self.playbackID == id, let controller else { return }
            // 連続シークの途中でも完了を記録し、シーク先への移動は再生時間から除く。
            if finished, self.lastProgressAt != nil { self.lastProgressAt = ProcessInfo.processInfo.systemUptime }
            self.lastPlaybackPosition = controller.currentPositionSeconds
            self.continuousPlaybackSeconds = 0
        }
        controller.onDurationChanged = { [weak self] duration in
            guard let self, self.playbackID == id else { return }
            self.duration = duration
            self.updateMenuActions()
        }
        controller.onBufferingChanged = { [weak self] buffering in
            guard let self, self.playbackID == id else { return }
            self.updatePlaybackWait()
            if self.isBuffering != buffering, buffering || self.waitingSince == nil {
                self.isBuffering = buffering
            }
        }
        controller.onBufferResumed = { [weak self] elapsed in
            guard let self, self.playbackID == id else { return }
            // play() の要求だけで待機時間をリセットすると、再開に失敗した場合に再接続できない。
            self.resumeTrigger = elapsed >= 5 ? "short_buffer" : "buffer"
        }
        controller.onPlayingChanged = { [weak self] playing in
            guard let self, self.playbackID == id else { return }
            if playing { self.hasPlayed = true }
            if !playing { self.continuousPlaybackSeconds = 0 }
            self.updatePlaybackIntent()
            self.updatePlaybackWait()
        }
        controller.onFailed = { [weak self] _ in
            guard let self, self.playbackID == id else { return }
            self.fail("動画を読み込めませんでした")
        }
        renderer.canReadFrames = { [weak controller] in controller?.isSeeking == false }
        renderer.isPlaybackPaused = { [weak controller] in controller?.isPaused == true }
        renderer.onDrawableAttached = { [weak self, weak controller] in
            guard self?.playbackID == id else { return }
            controller?.markDrawableReady()
        }
        renderer.onFirstFrame = { [weak self] in
            guard let self, self.playbackID == id else { return }
            self.hasFrame = true
            self.stage = .playing
            self.lastPlaybackPosition = self.controller?.currentPositionSeconds ?? self.position
            self.updatePlaybackWait()
            self.updateMenuActions()
            if self.pausesOnFirstFrame {
                self.pausesOnFirstFrame = false
                self.controller?.pause()
                self.updatePlaybackIntent()
            }
        }
        renderer.onFailure = { [weak self] message in
            guard let self, self.playbackID == id else { return }
            self.fail(message)
        }
    }

    private func updatePlaybackIntent() {
        wantsToPlay = controller?.intendsToPlay == true
        renderer?.setMeasuring(hasPlayed && wantsToPlay)
    }

    private func updateMenuActions(allowsVideoSwitching: Bool = true) {
        var disabled: Set<HeadGestureMenu.Action> = []
        if !hasFrame || errorMessage != nil {
            disabled.formUnion([.togglePlayback, .zoomOut, .zoomIn])
        }
        if !hasFrame || errorMessage != nil || duration <= 0 {
            disabled.formUnion([.seek, .backward60, .backward10, .forward10, .forward60])
        }
        if !hasFrame, errorMessage == nil, selection.video.source != .photoLibrary, restartCount == 0 {
            disabled.formUnion([.previousVideo, .nextVideo])
        }
        if headGestureMenu.disabledActions.contains(.volumeUp) {
            disabled.formUnion([.volumeUp, .volumeDown])
        }
        if !allowsVideoSwitching || selection.offset(by: -1) == nil {
            disabled.insert(.previousVideo)
        }
        if !allowsVideoSwitching || selection.offset(by: 1) == nil {
            disabled.insert(.nextVideo)
        }
        headGestureMenu.disabledActions = disabled
    }

    private func fail(_ message: String, allowsVideoSwitching: Bool = true) {
        stopPlayback()
        errorMessage = message
        updateMenuActions(allowsVideoSwitching: allowsVideoSwitching)
        startHeadMotionIfNeeded()
    }

    private static func contentType(for item: DirectoryItem) -> String {
        switch (item.name as NSString).pathExtension.lowercased() {
        case "mov": AVFileType.mov.rawValue
        case "m4v": "com.apple.m4v-video"
        default: AVFileType.mp4.rawValue
        }
    }

    private func resolvePath(client: SMB2Manager, path: String) async throws -> String {
        let original = path.hasPrefix("/") ? String(path.dropFirst()) : path
        let normalized = original.precomposedStringWithCanonicalMapping
        guard !normalized.utf8.elementsEqual(original.utf8) else { return normalized }
        if (try? await attributes(client: client, path: normalized)) != nil { return normalized }
        try Task.checkCancellation()
        if (try? await attributes(client: client, path: original)) != nil { return original }
        return normalized
    }

    private func resolveFileSize(item: DirectoryItem, client: SMB2Manager, path: String) async throws -> UInt64 {
        if let size = item.size, size > 0 { return UInt64(size) }
        let attributes = try await attributes(client: client, path: path)
        return UInt64(max(0, attributes[.fileSizeKey] as? Int64 ?? 0))
    }

    private func attributes(client: SMB2Manager, path: String) async throws -> [URLResourceKey: any Sendable] {
        let result: [URLResourceKey: any Sendable] = try await withCheckedThrowingContinuation { continuation in
            client.attributesOfItem(atPath: path) { continuation.resume(with: $0) }
        }
        try Task.checkCancellation()
        lastProgressAt = ProcessInfo.processInfo.systemUptime
        return result
    }

    private static func disconnect(
        _ client: SMB2Manager, after dataSource: SMBByteRangeDataSource? = nil,
        pendingStat: Task<Void, Never>? = nil
    ) {
        Task {
            // 無応答の NAS をゲートの中で待つと、ほかの SMB の接続と切断まで止まるため、応答を確かめてから切断する。
            await pendingStat?.value
            await dataSource?.waitForActiveRead()
            try? await client.echo()
            try? await SMB2OperationGate.runAsync {
                try await client.disconnectShare(gracefully: true)
            }
        }
    }
}

@MainActor
private final class PhotoVideoRequest {
    private let manager = PHImageManager.default()
    private var requestID: PHImageRequestID?
    private var continuation: CheckedContinuation<AVAsset, Error>?

    func load(path: String) async throws -> AVAsset {
        try Task.checkCancellation()
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited,
              let id = PhotoAssetItem.assetID(from: path),
              let video = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject,
              video.mediaType == .video else { throw CocoaError(.fileReadNoSuchFile) }

        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                requestID = manager.requestAVAsset(forVideo: video, options: options) { asset, _, info in
                    let failed = info?[PHImageErrorKey] != nil || info?[PHImageCancelledKey] as? Bool == true
                    Task { @MainActor in
                        if let asset, !failed {
                            self.finish(.success(asset))
                        } else {
                            self.finish(.failure(CocoaError(.fileReadUnknown)))
                        }
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in
                if let requestID = self.requestID {
                    self.manager.cancelImageRequest(requestID)
                }
                self.finish(.failure(CancellationError()))
            }
        }
    }

    // キャンセルと取得完了が競合しても、先に処理した結果だけを返す。
    private func finish(_ result: Result<AVAsset, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        requestID = nil
        continuation.resume(with: result)
    }
}
#endif
