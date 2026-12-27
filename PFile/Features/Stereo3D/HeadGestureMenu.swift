import CoreGraphics
import Foundation
import Observation
import simd

@MainActor
@Observable
final class HeadGestureMenu {
    enum Action: Hashable {
        case previousVideo, togglePlayback, nextVideo
        case volumeUp, volumeDown, brightnessUp, brightnessDown
        case closeMenu, showList, seek
        case backward60, backward10, forward10, forward60
        case zoomOut, zoomIn
        case item(Int), previousPage, nextPage
        case previousTab, nextTab
        case parentFolder, resumeVideo, exitStereo
    }

    enum Mode { case playback, list, listMenu }

    struct Item: Identifiable {
        enum Completion { case close, repeatAction, waitForExit }

        let action: Action
        let bounds: CGRect
        let dwellTime: TimeInterval
        let completion: Completion

        var id: Action { action }

        init(
            _ action: Action, x: CGFloat, y: CGFloat,
            dwellTime: TimeInterval = 1.5, completion: Completion = .close,
            width: CGFloat = 0.58, height: CGFloat = 0.44
        ) {
            self.action = action
            bounds = CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height)
            self.dwellTime = dwellTime
            self.completion = completion
        }
    }

    struct Presentation: Equatable {
        var cursor = SIMD2<Double>.zero
        var highlightedAction: Action?
        var dwellProgress = 0.0
        var isSeekLocked = false
        /// シークバーを意図して選んでいて、まだ確定していないか。
        var isSeekPending = false

        var pendingSeekFraction: Double? { isSeekPending ? seekFraction : nil }

        var seekFraction: Double? {
            guard highlightedAction == .seek else { return nil }
            return min(1, max(0, (cursor.x + 0.8) / 1.6))
        }
    }

    private struct Sample {
        let time: TimeInterval
        let angles: SIMD2<Double>
        let attitude: simd_quatd
        let canStartNod: Bool
    }

    private struct Nod {
        let peak: Sample
        var lowest: Double
        var leftmost: Double
        var rightmost: Double
    }

    private enum SeekIntent: Equatable {
        case waiting
        case center(since: TimeInterval)
        case bar(x: Double)
        case confirmed
    }

    private enum NodReturn {
        case opening(peak: simd_quatd)
        case extra
    }

    private static let closeMenuItem = Item(.closeMenu, x: 0, y: 0, dwellTime: 2)

    // 座標は中央が原点で、右と上が正。表示と項目の判定で共通に使う。
    static let items: [Item] = [
        Item(.exitStereo, x: 0, y: 0.85, dwellTime: 2, width: 0.42, height: 0.26),
        Item(.previousVideo, x: -0.71, y: 0.56, width: 0.42, height: 0.26),
        Item(.togglePlayback, x: 0, y: 0.56, width: 0.42, height: 0.26),
        Item(.nextVideo, x: 0.71, y: 0.56, width: 0.42, height: 0.26),
        Item(.volumeUp, x: -0.71, y: 0.28, dwellTime: 1, completion: .repeatAction, width: 0.42, height: 0.26),
        Item(.volumeDown, x: -0.71, y: 0, dwellTime: 1, completion: .repeatAction, width: 0.42, height: 0.26),
        Item(.brightnessUp, x: 0.71, y: 0.28, dwellTime: 1, completion: .repeatAction, width: 0.42, height: 0.26),
        Item(.brightnessDown, x: 0.71, y: 0, dwellTime: 1, completion: .repeatAction, width: 0.42, height: 0.26),
        Item(.closeMenu, x: -0.71, y: -0.28, dwellTime: 2, width: 0.42, height: 0.26),
        Item(.showList, x: 0.71, y: -0.28, dwellTime: 2, width: 0.42, height: 0.26),
        Item(.seek, x: 0, y: -0.56, dwellTime: 2, completion: .waitForExit, width: 1.84, height: 0.28),
        Item(.zoomOut, x: -0.71, y: 0.9, dwellTime: 1, completion: .repeatAction, width: 0.42, height: 0.26),
        Item(.zoomIn, x: 0.71, y: 0.9, dwellTime: 1, completion: .repeatAction, width: 0.42, height: 0.26),
        Item(.backward60, x: -0.76, y: -0.84, dwellTime: 1, completion: .repeatAction, width: 0.32, height: 0.26),
        Item(.backward10, x: -0.42, y: -0.84, dwellTime: 1, completion: .repeatAction, width: 0.32, height: 0.26),
        Item(.forward10, x: 0.42, y: -0.84, dwellTime: 1, completion: .repeatAction, width: 0.32, height: 0.26),
        Item(.forward60, x: 0.76, y: -0.84, dwellTime: 1, completion: .repeatAction, width: 0.32, height: 0.26)
    ]

    private static let listItems: [Item] = [
        Item(.item(0), x: -0.65, y: 0.48, dwellTime: 2, completion: .waitForExit),
        Item(.item(1), x: 0, y: 0.48, dwellTime: 2, completion: .waitForExit),
        Item(.item(2), x: 0.65, y: 0.48, dwellTime: 2, completion: .waitForExit),
        Item(.previousPage, x: -0.65, y: 0, completion: .repeatAction),
        Item(.nextPage, x: 0.65, y: 0, completion: .repeatAction),
        Item(.item(3), x: -0.65, y: -0.48, dwellTime: 2, completion: .waitForExit),
        Item(.item(4), x: 0, y: -0.48, dwellTime: 2, completion: .waitForExit),
        Item(.item(5), x: 0.65, y: -0.48, dwellTime: 2, completion: .waitForExit),
        topItem(.exitStereo, x: 0)
    ]

    private static func topItem(_ action: Action, x: CGFloat, completion: Item.Completion = .close) -> Item {
        Item(action, x: x, y: 0.92, dwellTime: 2, completion: completion, height: 0.38)
    }

    private static let tabItems: [Item] = [
        topItem(.previousTab, x: -0.65, completion: .repeatAction),
        topItem(.nextTab, x: 0.65, completion: .repeatAction)
    ]
    private static let listItemsWithTabs = listItems + tabItems

    private static let listMenuItems: [Item] = [
        Item(.parentFolder, x: 0, y: 0.48),
        Item(.resumeVideo, x: -0.65, y: 0),
        closeMenuItem,
        Item(.exitStereo, x: 0.65, y: 0, dwellTime: 2)
    ]

    private static let degree = Double.pi / 180
    private static let settlingTolerance = 2 * degree
    private static let centerRadius = 4.5 * degree
    private static let waveformWindow = 0.6
    // 頭を向けすぎても端の項目から外れないように、カーソルを外縁の内側で止める。
    private static let cursorLimit = SIMD2(0.9, 0.68)
    private static let zoomRowEntry = 0.845
    private static let skipRowEntry = -0.8
    private static let outerRowActions: Set<Action> = [
        .zoomOut, .zoomIn, .backward60, .backward10, .forward10, .forward60
    ]

    private(set) var presentation: Presentation?
    private(set) var mode: Mode = .playback
    private var playbackDisabledActions: Set<Action> = [.previousVideo, .nextVideo]
    private var showsTabs = false
    private var listDisabledActions: Set<Action> = []
    private var listMenuDisabledActions: Set<Action> = []

    var visibleItems: [Item] {
        switch mode {
        case .playback: Self.items
        case .list: showsTabs ? Self.listItemsWithTabs : Self.listItems
        case .listMenu: Self.listMenuItems
        }
    }

    var disabledActions: Set<Action> {
        get {
            switch mode {
            case .playback: playbackDisabledActions
            case .list: listDisabledActions
            case .listMenu: listMenuDisabledActions
            }
        }
        set { playbackDisabledActions = newValue }
    }

    @ObservationIgnored private var screenAxes: (right: SIMD3<Double>, up: SIMD3<Double>)?
    @ObservationIgnored private var lastSampleTime: TimeInterval?
    @ObservationIgnored private var waveform: [Sample] = []
    @ObservationIgnored private var nod: Nod?
    @ObservationIgnored private var restingPeak: Sample?
    @ObservationIgnored private var firstNod: Sample?
    @ObservationIgnored private var aimedAtItemAt: TimeInterval?
    @ObservationIgnored private var nodReturn: NodReturn?
    @ObservationIgnored private var recenterStartedAt: TimeInterval?
    @ObservationIgnored private var settling: (attitude: simd_quatd, time: TimeInterval)?
    @ObservationIgnored private var cursorOrigin: simd_quatd?
    @ObservationIgnored private var seekIntent = SeekIntent.confirmed
    @ObservationIgnored private var seekAnchor: Double?
    @ObservationIgnored private var selectionDuration: TimeInterval = 0
    @ObservationIgnored private var outsideDuration: TimeInterval = 0
    @ObservationIgnored private var waitsForItemExit = false
    @ObservationIgnored private var previousListSlot: Action?

    func showList(inheritingCenter: Bool) {
        mode = .list
        waitsForItemExit = inheritingCenter
        if inheritingCenter {
            resetSelection(keepingCenter: true)
        } else {
            close()
        }
    }

    func showPlayback() {
        mode = .playback
        waitsForItemExit = false
        close()
    }

    func setListActions(disabled: Set<Action>, menuDisabled: Set<Action>, showsTabs: Bool) {
        self.showsTabs = showsTabs
        listDisabledActions = disabled
        listMenuDisabledActions = menuDisabled
    }

    func didChangeTab() {
        resetWaveform()
        previousListSlot = nil
    }

    func update(
        attitude: simd_quatd, screenRight: SIMD3<Double>, screenUp: SIMD3<Double>, time: TimeInterval
    ) -> Action? {
        if let screenAxes, screenAxes.right != screenRight || screenAxes.up != screenUp {
            close()
        }
        screenAxes = (screenRight, screenUp)

        let elapsed = max(0, time - (lastSampleTime ?? time))
        lastSampleTime = time
        if elapsed > 0.5 {
            resetWaveform()
            if case .center = seekIntent { seekIntent = .waiting }
            nodReturn = nil
            settling = nil
            selectionDuration = 0
            outsideDuration = 0
        }
        if let firstNod, time - firstNod.time > 3 {
            self.firstNod = nil
        }

        let menuIsOpen = mode != .list && presentation != nil
        let sample = waveSample(attitude, right: screenRight, up: screenUp, time: time)
        var returnedNod = detectNod(sample)
        if menuIsOpen, let aimedAtItemAt, let returnedNod, aimedAtItemAt >= returnedNod.time {
            // 項目に入った後で、同じ動きがうなずきだったと判明した場合は照準を取り消す。
            self.aimedAtItemAt = nil
        }
        if menuIsOpen, aimedAtItemAt != nil, returnedNod?.canStartNod == false {
            // 項目の上から始まった上下は、項目を見比べる動きなのでうなずきとして扱わない。
            returnedNod = nil
        }
        if let returnedNod {
            if menuIsOpen {
                // 開いたあとのうなずきは、最高点を越えて戻したときも着地まで追う。
                nodReturn = .extra
                settling = nil
            } else if let firstNod, mode != .list || returnedNod.canStartNod
                        || isShallowReturn(from: firstNod, to: returnedNod, right: screenRight, up: screenUp) {
                self.firstNod = nil
                if mode == .list { mode = .listMenu }
                cursorOrigin = firstNod.attitude
                settling = nil
                nodReturn = .opening(peak: returnedNod.attitude)
                selectionDuration = 0
                outsideDuration = 0
                seekIntent = mode == .playback ? .waiting : .confirmed
                presentation = Presentation()
            } else if returnedNod.canStartNod {
                firstNod = returnedNod
                selectionDuration = 0
                return nil
            }
        }

        let returningFromNod = nodReturn != nil || returnedNod != nil
        if let nodReturn {
            if case .opening(let peak) = nodReturn, let cursorOrigin,
               simd_length(Self.pointingAngles(peak.inverse * attitude, right: screenRight, up: screenUp))
                <= Self.settlingTolerance,
               simd_length(Self.pointingAngles(cursorOrigin.inverse * attitude, right: screenRight, up: screenUp))
                <= Self.centerRadius {
                // 最初に定めた中央まで戻れば、停止を待たずに項目へ向けられる。
                self.nodReturn = nil
                settling = nil
            } else if settledAttitude(attitude, right: screenRight, up: screenUp, time: time) != nil {
                self.nodReturn = nil
                // 追加のうなずきが着地するまでの時間を、中央の補正には使わない。
                if case .extra = nodReturn { settling = nil }
            }
        }
        guard let presentation else { return nil }
        if let cursorOrigin {
            let offset = Self.pointingAngles(cursorOrigin.inverse * attitude, right: screenRight, up: screenUp)
            return updateSelection(
                presentation, offset: offset, attitude: attitude, right: screenRight, up: screenUp,
                time: time, elapsed: elapsed <= 0.5 ? elapsed : 0, returningFromNod: returningFromNod
            )
        }

        // バックグラウンドからの復帰など、一覧に引き継げる中央がないときだけ姿勢を測る。
        let startedAt = recenterStartedAt ?? time
        recenterStartedAt = startedAt
        if time - startedAt + 1e-9 >= 1 {
            cursorOrigin = attitude
        } else if let stable = settledAttitude(attitude, right: screenRight, up: screenUp, time: time) {
            cursorOrigin = stable
        }
        return nil
    }

    /// 1回目の戻しが浅く、2回目が真下の項目の上から始まったか。項目を見比べる動きと区別する。
    private func isShallowReturn(
        from first: Sample, to second: Sample, right: SIMD3<Double>, up: SIMD3<Double>
    ) -> Bool {
        let shift = Self.pointingAngles(first.attitude.inverse * second.attitude, right: right, up: up)
        return shift.y < 0 && abs(shift.x) <= Self.centerRadius
    }

    private func settledAttitude(
        _ attitude: simd_quatd, right: SIMD3<Double>, up: SIMD3<Double>, time: TimeInterval
    ) -> simd_quatd? {
        guard let settling,
              simd_length(Self.pointingAngles(settling.attitude.inverse * attitude, right: right, up: up))
                <= Self.settlingTolerance else {
            settling = (attitude, time)
            return nil
        }
        return time - settling.time + 1e-9 >= 0.4 ? settling.attitude : nil
    }

    private func waveSample(
        _ attitude: simd_quatd, right: SIMD3<Double>, up: SIMD3<Double>, time: TimeInterval
    ) -> Sample {
        var canStartNod = true
        if presentation != nil, let cursorOrigin {
            let offset = Self.pointingAngles(cursorOrigin.inverse * attitude, right: right, up: up)
            if let item = item(at: offset), !item.bounds.contains(CGPoint.zero) {
                canStartNod = disabledActions.contains(item.action)
            }
        }
        // 重力に依存せず、直前の姿勢から見た画面の上下左右を積算する。
        guard let previous = waveform.last else {
            return Sample(time: time, angles: .zero, attitude: attitude, canStartNod: canStartNod)
        }
        let delta = Self.pointingAngles(previous.attitude.inverse * attitude, right: right, up: up)
        return Sample(time: time, angles: previous.angles + delta, attitude: attitude, canStartNod: canStartNod)
    }

    func close() {
        if mode == .listMenu { mode = .list }
        screenAxes = nil
        lastSampleTime = nil
        resetSelection(keepingCenter: false)
    }

    private func resetSelection(keepingCenter: Bool) {
        presentation = mode == .list ? Presentation() : nil
        resetWaveform()
        aimedAtItemAt = nil
        nodReturn = nil
        recenterStartedAt = nil
        settling = nil
        if !keepingCenter { cursorOrigin = nil }
        selectionDuration = 0
        outsideDuration = 0
        seekIntent = .confirmed
        seekAnchor = nil
        previousListSlot = nil
    }

    private func finishMenu() {
        waitsForItemExit = mode == .listMenu
        if mode == .listMenu {
            mode = .list
        }
        resetSelection(keepingCenter: true)
    }

    private func resetWaveform() {
        waveform.removeAll(keepingCapacity: true)
        nod = nil
        restingPeak = nil
        firstNod = nil
    }

    private func detectNod(_ sample: Sample) -> Sample? {
        waveform.removeAll { sample.time - $0.time > Self.waveformWindow }
        waveform.append(sample)
        let minimumDrop = 5 * Self.degree
        if let restingPeak, sample.time - restingPeak.time <= Self.waveformWindow,
           restingPeak.angles.y - sample.angles.y >= minimumDrop {
            // 視線を下げていったん止まった場合は、続く下げ始めをうなずきの最高点にする。
            beginNod(from: restingPeak, to: sample)
        } else if nod == nil,
                  let peak = waveform.reversed().max(by: { $0.angles.y < $1.angles.y }),
                  peak.angles.y - sample.angles.y >= minimumDrop {
            beginNod(from: peak, to: sample)
        }

        guard var nod else { return nil }
        guard sample.time - nod.peak.time <= 1.5 else {
            resetWaveform()
            return nil
        }
        nod.lowest = min(nod.lowest, sample.angles.y)
        nod.leftmost = min(nod.leftmost, sample.angles.x)
        nod.rightmost = max(nod.rightmost, sample.angles.x)
        self.nod = nod

        let depth = nod.peak.angles.y - nod.lowest
        guard sample.angles.y - nod.lowest >= max(depth / 2, 3 * Self.degree) else {
            if let recent = waveform.last(where: { $0.time <= sample.time - 0.05 + 1e-9 }),
               simd_distance(recent.angles, sample.angles) <= Self.degree {
                let stationary = waveform.last(where: { $0.time <= sample.time - 0.2 + 1e-9 }).map {
                    simd_distance($0.angles, sample.angles) <= 0.5 * Self.degree
                } ?? false
                let isNewPeak = restingPeak.map {
                    sample.time - $0.time > Self.waveformWindow || sample.angles.y >= $0.angles.y
                } ?? true
                if stationary || isNewPeak { restingPeak = sample }
            }
            return nil
        }
        guard nod.rightmost - nod.leftmost < depth else {
            resetWaveform()
            return nil
        }

        self.nod = nil
        restingPeak = nil
        waveform = [sample]
        return nod.peak
    }

    private func beginNod(from peak: Sample, to sample: Sample) {
        let horizontal = waveform.lazy.filter { $0.time >= peak.time }.map { $0.angles.x }
        nod = Nod(
            peak: peak, lowest: sample.angles.y,
            leftmost: horizontal.min() ?? sample.angles.x,
            rightmost: horizontal.max() ?? sample.angles.x
        )
        restingPeak = nil
    }

    private func cursorPosition(for offset: SIMD2<Double>) -> (cursor: SIMD2<Double>, outside: Bool) {
        let rawCursor = offset / (12 * Self.degree)
        let x = min(max(rawCursor.x, -Self.cursorLimit.x), Self.cursorLimit.x)
        let topItem = visibleItems.first {
            $0.bounds.minY > Self.cursorLimit.y
                && x >= $0.bounds.minX && x < $0.bounds.maxX
        }
        let upperLimit = topItem.map { $0.bounds.maxY - 0.02 } ?? Self.cursorLimit.y
        let bottomItem = visibleItems.first {
            $0.bounds.maxY < -Self.cursorLimit.y
                && x >= $0.bounds.minX && x < $0.bounds.maxX
        }
        let lowerLimit = bottomItem.map { $0.bounds.minY + 0.02 } ?? -Self.cursorLimit.y
        let y = min(max(rawCursor.y, lowerLimit), upperLimit)
        let outside = abs(rawCursor.x) > 2 || abs(rawCursor.y) > 2
        return (SIMD2(x, y), outside)
    }

    private func item(at offset: SIMD2<Double>) -> Item? {
        // 正面が中央から少しずれていても隣の項目に重ならないように、近くはすべて中央として扱う。
        if simd_length(offset) <= Self.centerRadius + 1e-9 {
            return visibleItems.first { $0.bounds.contains(CGPoint.zero) }
        }
        let (cursor, outside) = cursorPosition(for: offset)
        guard !outside else { return nil }
        let point = CGPoint(x: cursor.x, y: cursor.y)
        return visibleItems.first { $0.bounds.contains(point) }
    }

    private func updateSeekIntent(
        hovered: Item?, offset: SIMD2<Double>, isNearCenter: Bool, nodInProgress: Bool, time: TimeInterval
    ) {
        if nodInProgress {
            seekIntent = .waiting
        } else if case .bar(let x) = seekIntent, hovered?.action == .seek {
            if abs(offset.x - x) > 1.5 * Self.degree + 1e-9 { seekIntent = .confirmed }
        } else if abs(offset.x) > Self.centerRadius + 1e-9 {
            seekIntent = .confirmed
        } else if let hovered {
            if hovered.action != .seek {
                seekIntent = .confirmed
            } else {
                seekIntent = .bar(x: offset.x)
            }
        } else if isNearCenter {
            if case .center(let start) = seekIntent {
                if time - start + 1e-9 >= 0.4 { seekIntent = .confirmed }
            } else {
                seekIntent = .center(since: time)
            }
        } else {
            seekIntent = .waiting
        }
    }

    private func updateSelection(
        _ previous: Presentation, offset: SIMD2<Double>, attitude: simd_quatd,
        right: SIMD3<Double>, up: SIMD3<Double>, time: TimeInterval, elapsed: TimeInterval, returningFromNod: Bool
    ) -> Action? {
        var (cursor, outside) = cursorPosition(for: offset)
        var hovered = item(at: offset)
        // 上下に頭が揺れても隣の段へ移らないように、倍率とスキップの段は深く向けたときだけ選ぶ。
        // 一度入った後は、項目の範囲から出るまで選択を保つ。
        if mode == .playback, !outside, abs(cursor.y) > Self.cursorLimit.y,
           cursor.y < Self.zoomRowEntry, cursor.y > Self.skipRowEntry,
           !Self.outerRowActions.contains(previous.highlightedAction ?? .closeMenu) {
            let limit = cursor.y > 0 ? Self.cursorLimit.y : -Self.cursorLimit.y
            if let inner = visibleItems.first(where: {
                $0.action != .togglePlayback && $0.bounds.contains(CGPoint(x: cursor.x, y: limit))
            }) {
                cursor.y = limit
                hovered = inner
            }
        }
        // 中央から斜め下のスキップへ向けた動きは、うなずきの戻りを待たずに決定できる。
        if let nod, let hovered, hovered.bounds.maxY < -Self.cursorLimit.y,
           nod.rightmost - nod.leftmost > Self.centerRadius {
            self.nod = nil
        }
        let nodInProgress = nod != nil || nodReturn != nil
        let isNearCenter = simd_length(offset) <= Self.centerRadius + 1e-9 || hovered?.bounds.contains(CGPoint.zero) == true
        if mode == .playback, seekIntent != .confirmed {
            updateSeekIntent(
                hovered: hovered, offset: offset, isNearCenter: isNearCenter, nodInProgress: nodInProgress, time: time
            )
            // ロック中にたまった時間を、シークの決定に使わない。
            if seekIntent == .confirmed { seekAnchor = nil }
        }
        if mode != .list {
            if !returningFromNod, hovered != nil, !isNearCenter, aimedAtItemAt == nil {
                aimedAtItemAt = time
            }
            if aimedAtItemAt == nil, isNearCenter, !nodInProgress {
                if settledAttitude(attitude, right: right, up: up, time: time) != nil {
                    cursorOrigin = attitude
                    settling = (attitude, time)
                    cursor = .zero
                }
            } else if nodReturn == nil {
                settling = nil
            }
        }
        let item = hovered.flatMap { disabledActions.contains($0.action) ? nil : $0 }
        let action = item?.action
        if mode == .list {
            let movedToAnotherItem = previousListSlot != nil && hovered?.action != previousListSlot
            if hovered?.completion != .waitForExit || movedToAnotherItem { waitsForItemExit = false }
            previousListSlot = hovered?.action
            outsideDuration = outside ? outsideDuration + elapsed : 0
            if outsideDuration + 1e-9 >= 5 {
                close()
                return nil
            }
        }
        var current = Presentation(cursor: cursor, highlightedAction: action)
        if action == .seek, case .bar = seekIntent { current.isSeekLocked = true }
        let isInitialMenuCenter = mode != .list && isNearCenter && aimedAtItemAt == nil
        let itemLocked = mode == .list && waitsForItemExit && item?.completion == .waitForExit
        let canAccumulateDwell = !itemLocked && (!returningFromNod || isInitialMenuCenter)
        var movedAlongBar = false
        if let fraction = current.seekFraction {
            // 両端の外側では、表示位置が変わらない間は同じ位置として扱う。
            let stationary = seekAnchor.map { abs(fraction - $0) * 19.2 <= 1.5 + 1e-9 } ?? false
            if !canAccumulateDwell || !stationary {
                seekAnchor = fraction
                waitsForItemExit = false
                movedAlongBar = true
            }
        } else if mode == .playback {
            seekAnchor = nil
            waitsForItemExit = false
        }
        if action == previous.highlightedAction, canAccumulateDwell, !movedAlongBar {
            selectionDuration += elapsed
        } else {
            selectionDuration = 0
        }

        var progress = 0.0
        var selected: Action?
        if let item {
            if action == .seek && (waitsForItemExit || seekIntent != .confirmed) {
                if selectionDuration + 1e-9 >= 5 {
                    finishMenu()
                    return nil
                }
                if current != previous { presentation = current }
                return nil
            }
            current.isSeekPending = action == .seek
            let dwellTime = isInitialMenuCenter ? 5 : item.dwellTime
            if selectionDuration + 1e-9 >= dwellTime, !nodInProgress || isInitialMenuCenter {
                switch item.completion {
                case .repeatAction:
                    selectionDuration = 0
                    selected = action
                case .waitForExit:
                    seekAnchor = current.seekFraction
                    waitsForItemExit = true
                    current.isSeekPending = false
                    selectionDuration = 0
                    selected = action
                case .close:
                    finishMenu()
                    return action
                }
            }
            progress = min(1, selectionDuration / dwellTime)
        } else if mode != .list {
            if selectionDuration + 1e-9 >= 5 {
                finishMenu()
                return nil
            }
            progress = selectionDuration / 5
        }

        current.dwellProgress = progress
        if current != previous { presentation = current }
        return selected
    }

    private static func pointingAngles(
        _ attitude: simd_quatd, right: SIMD3<Double>, up: SIMD3<Double>
    ) -> SIMD2<Double> {
        let direction = attitude.act([0, 0, -1])
        let horizontal = simd_dot(direction, right)
        let vertical = simd_dot(direction, up)
        let forward = -direction.z
        return SIMD2(atan2(horizontal, forward), atan2(vertical, hypot(horizontal, forward)))
    }
}
