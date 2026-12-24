import CoreGraphics
import Foundation
import Observation
import simd

@MainActor
@Observable
final class HeadGestureMenu {
    enum Action: Hashable {
        case previousVideo, togglePlayback, nextVideo
        case back, closeMenu, forward
        case backMinute, showList, forwardMinute
        case item(Int), previousPage, nextPage
        case previousTab, currentTab, nextTab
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
            dwellTime: TimeInterval = 1.5, completion: Completion = .close, height: CGFloat = 0.44
        ) {
            self.action = action
            bounds = CGRect(x: x - 0.29, y: y - height / 2, width: 0.58, height: height)
            self.dwellTime = dwellTime
            self.completion = completion
        }
    }

    struct Presentation: Equatable {
        var cursor = SIMD2<Double>.zero
        var highlightedAction: Action?
        var dwellProgress = 0.0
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

    private enum NodReturn {
        case opening(peak: simd_quatd)
        case extra
    }

    private static let closeMenuItem = Item(.closeMenu, x: 0, y: 0, dwellTime: 2)

    // 座標は中央が原点で、右と上が正。表示と項目の判定で共通に使う。
    static let items: [Item] = [
        Item(.previousVideo, x: -0.65, y: 0.48),
        Item(.togglePlayback, x: 0, y: 0.48),
        Item(.nextVideo, x: 0.65, y: 0.48),
        Item(.back, x: -0.65, y: 0, completion: .repeatAction),
        closeMenuItem,
        Item(.forward, x: 0.65, y: 0, completion: .repeatAction),
        Item(.backMinute, x: -0.65, y: -0.48, completion: .repeatAction),
        Item(.showList, x: 0, y: -0.48, dwellTime: 2),
        Item(.forwardMinute, x: 0.65, y: -0.48, completion: .repeatAction),
        topItem(.exitStereo, x: 0)
    ]

    static let listItems: [Item] = [
        Item(.item(0), x: -0.65, y: 0.48, dwellTime: 2, completion: .waitForExit),
        Item(.item(1), x: 0, y: 0.48, dwellTime: 2, completion: .waitForExit),
        Item(.item(2), x: 0.65, y: 0.48, dwellTime: 2, completion: .waitForExit),
        Item(.previousPage, x: -0.65, y: 0, completion: .repeatAction),
        Item(.nextPage, x: 0.65, y: 0, completion: .repeatAction),
        Item(.item(3), x: -0.65, y: -0.48, dwellTime: 2, completion: .waitForExit),
        Item(.item(4), x: 0, y: -0.48, dwellTime: 2, completion: .waitForExit),
        Item(.item(5), x: 0.65, y: -0.48, dwellTime: 2, completion: .waitForExit)
    ]

    private static func topItem(_ action: Action, x: CGFloat, completion: Item.Completion = .close) -> Item {
        Item(action, x: x, y: 0.92, dwellTime: 2, completion: completion, height: 0.38)
    }

    private static let tabItems: [Item] = [
        topItem(.previousTab, x: -0.65, completion: .repeatAction),
        topItem(.currentTab, x: 0),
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
            if let item = item(at: offset), item.action != .closeMenu {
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
        previousListSlot = nil
    }

    private func finishMenu() {
        if mode == .listMenu {
            mode = .list
            waitsForItemExit = true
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
            $0.bounds.minY > Self.cursorLimit.y && $0.action != .currentTab
                && x >= $0.bounds.minX && x < $0.bounds.maxX
        }
        let upperLimit = topItem.map { $0.bounds.maxY - 0.02 } ?? Self.cursorLimit.y
        let y = min(max(rawCursor.y, -Self.cursorLimit.y), upperLimit)
        let outside = abs(rawCursor.x) > 2 || abs(rawCursor.y) > 2
        return (SIMD2(x, y), outside)
    }

    private func item(at offset: SIMD2<Double>) -> Item? {
        // 正面が中央から少しずれていても隣の項目に重ならないように、近くはすべて中央として扱う。
        if simd_length(offset) <= Self.centerRadius + 1e-9 {
            return visibleItems.first { $0.action == .closeMenu }
        }
        let (cursor, outside) = cursorPosition(for: offset)
        guard !outside else { return nil }
        let rawY = offset.y / (12 * Self.degree)
        if mode == .list, showsTabs,
           let label = visibleItems.first(where: { $0.action == .currentTab }),
           rawY >= label.bounds.minY, cursor.x >= label.bounds.minX, cursor.x < label.bounds.maxX {
            return label
        }
        let point = CGPoint(x: cursor.x, y: cursor.y)
        return visibleItems.first { $0.bounds.contains(point) }
    }

    private func updateSelection(
        _ previous: Presentation, offset: SIMD2<Double>, attitude: simd_quatd,
        right: SIMD3<Double>, up: SIMD3<Double>, time: TimeInterval, elapsed: TimeInterval, returningFromNod: Bool
    ) -> Action? {
        var (cursor, outside) = cursorPosition(for: offset)
        let hovered = item(at: offset)
        let nodInProgress = nod != nil || nodReturn != nil
        if mode != .list {
            let isNearCenter = hovered?.action == .closeMenu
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
        let itemLocked = mode == .list && waitsForItemExit && item?.completion == .waitForExit
        let isInitialMenuCenter = action == .closeMenu && aimedAtItemAt == nil
        let canAccumulateDwell = !itemLocked && (!returningFromNod || isInitialMenuCenter)
        if action == previous.highlightedAction, canAccumulateDwell {
            selectionDuration += elapsed
        } else {
            selectionDuration = 0
        }

        var progress = 0.0
        var selected: Action?
        if let item {
            let dwellTime = isInitialMenuCenter ? 5 : item.dwellTime
            if selectionDuration + 1e-9 >= dwellTime, !nodInProgress || isInitialMenuCenter {
                switch item.completion {
                case .repeatAction:
                    selectionDuration = 0
                    selected = action
                case .waitForExit:
                    waitsForItemExit = true
                    selectionDuration = 0
                    selected = action
                case .close:
                    finishMenu()
                    return action
                }
            }
            progress = min(1, selectionDuration / dwellTime)
        } else if mode != .list && selectionDuration + 1e-9 >= 5 {
            finishMenu()
            return nil
        }

        let current = Presentation(cursor: cursor, highlightedAction: action, dwellProgress: progress)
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
