import CoreGraphics
import Foundation
import Observation
import simd

@MainActor
@Observable
final class HeadGestureMenu {
    enum Action {
        case back, togglePlayback, forward, closeVideo
    }

    struct Item: Identifiable {
        let action: Action
        let bounds: CGRect

        var id: Action { action }

        init(_ action: Action, x: CGFloat, y: CGFloat) {
            self.action = action
            bounds = CGRect(x: x - 0.29, y: y - 0.24, width: 0.58, height: 0.48)
        }
    }

    struct Presentation: Equatable {
        var cursor = SIMD2<Double>.zero
        var highlightedAction: Action?
        var dwellProgress = 0.0
    }

    // 座標は中央が原点で、右と上が正。表示と項目の判定で共通に使う。
    static let items: [Item] = [
        Item(.back, x: -0.65, y: 0.48),
        Item(.togglePlayback, x: 0, y: 0.48),
        Item(.forward, x: 0.65, y: 0.48),
        Item(.closeVideo, x: 0, y: -0.48)
    ]

    /// 頭を向けすぎても端の項目から外れないように、カーソルを項目の外縁の内側で止める。
    private static let cursorLimit = SIMD2(0.9, 0.68)

    private(set) var presentation: Presentation?

    @ObservationIgnored private var neutral: simd_quatd?
    @ObservationIgnored private var screenAxes: (right: SIMD3<Double>, up: SIMD3<Double>)?
    @ObservationIgnored private var lastSampleTime: TimeInterval?
    @ObservationIgnored private var isHeadDown = false
    @ObservationIgnored private var completedNods = 0
    @ObservationIgnored private var nodPhaseDuration: TimeInterval = 0
    @ObservationIgnored private var settlingAngles: SIMD2<Double>?
    @ObservationIgnored private var cursorOrigin: SIMD2<Double>?
    @ObservationIgnored private var selectionDuration: TimeInterval = 0

    func update(
        attitude: simd_quatd, screenRight: SIMD3<Double>, screenUp: SIMD3<Double>, time: TimeInterval
    ) -> Action? {
        if let screenAxes, screenAxes.right != screenRight || screenAxes.up != screenUp {
            close()
        }
        screenAxes = (screenRight, screenUp)

        let elapsed = max(0, time - (lastSampleTime ?? time))
        let continuousTime = elapsed <= 0.5 ? elapsed : 0
        lastSampleTime = time

        guard let neutral else {
            self.neutral = attitude
            return nil
        }

        // 寝た姿勢でも同じ動きで使えるように、重力でなく画面の向きを基準に測る。
        let angles = Self.pointingAngles(neutral.inverse * attitude, right: screenRight, up: screenUp)
        if let presentation {
            guard let cursorOrigin else {
                // うなずき続けている間に項目を選ばないように、頭が止まってからその向きを中央にする。
                guard let settling = settlingAngles, simd_distance(settling, angles) <= 2 * .pi / 180 else {
                    settlingAngles = angles
                    selectionDuration = 0
                    return nil
                }
                selectionDuration += continuousTime
                if selectionDuration + 1e-9 >= 0.4 {
                    self.cursorOrigin = angles
                    selectionDuration = 0
                }
                return nil
            }
            return updateSelection(presentation, offset: angles - cursorOrigin, elapsed: continuousTime)
        }

        if detectDoubleNod(angles, neutral: neutral, attitude: attitude, elapsed: elapsed) {
            presentation = Presentation()
        }
        return nil
    }

    func close() {
        if presentation != nil { presentation = nil }
        neutral = nil
        screenAxes = nil
        lastSampleTime = nil
        isHeadDown = false
        completedNods = 0
        nodPhaseDuration = 0
        settlingAngles = nil
        cursorOrigin = nil
        selectionDuration = 0
    }

    /// 下を向いて戻す動きが、間を空けずに2回続いたら true を返す。
    private func detectDoubleNod(
        _ angles: SIMD2<Double>, neutral: simd_quatd, attitude: simd_quatd, elapsed: TimeInterval
    ) -> Bool {
        let degree = Double.pi / 180
        let facesSideways = abs(angles.x) > 10 * degree
        nodPhaseDuration += elapsed

        if isHeadDown || completedNods > 0, facesSideways || nodPhaseDuration > 1 {
            self.neutral = attitude
            isHeadDown = false
            completedNods = 0
            return false
        }
        if isHeadDown {
            guard angles.y > -4 * degree else { return false }
            isHeadDown = false
            completedNods += 1
            nodPhaseDuration = 0
            return completedNods == 2
        }
        if angles.y <= -8 * degree, !facesSideways {
            isHeadDown = true
            nodPhaseDuration = 0
        } else if completedNods == 0 {
            // うなずきの途中で基準が頭についていくと浅く測られるため、下を向き始めたら基準を止める。
            if angles.y > -2 * degree {
                self.neutral = simd_slerp(neutral, attitude, -expm1(-elapsed))
                nodPhaseDuration = 0
            } else if nodPhaseDuration > 1 {
                self.neutral = attitude
                nodPhaseDuration = 0
            }
        }
        return false
    }

    private func updateSelection(
        _ previous: Presentation, offset: SIMD2<Double>, elapsed: TimeInterval
    ) -> Action? {
        let range = 12 * Double.pi / 180
        let rawCursor = SIMD2(Self.normalizedAngle(offset.x) / range, Self.normalizedAngle(offset.y) / range)
        let cursor = SIMD2(
            min(max(rawCursor.x, -Self.cursorLimit.x), Self.cursorLimit.x),
            min(max(rawCursor.y, -Self.cursorLimit.y), Self.cursorLimit.y)
        )
        let action: Action?
        if abs(rawCursor.x) > 2 || abs(rawCursor.y) > 2 {
            action = nil
        } else {
            let point = CGPoint(x: cursor.x, y: cursor.y)
            action = Self.items.first { $0.bounds.contains(point) }?.action
        }
        selectionDuration = action == previous.highlightedAction ? selectionDuration + elapsed : 0

        var progress = 0.0
        var selected: Action?
        if let action {
            let dwellTime = action == .closeVideo ? 3.0 : 1.5
            if selectionDuration + 1e-9 >= dwellTime {
                switch action {
                case .back, .forward:
                    selectionDuration = 0
                    selected = action
                case .togglePlayback, .closeVideo:
                    close()
                    return action
                }
            }
            progress = selectionDuration / dwellTime
        } else if selectionDuration + 1e-9 >= 5 {
            close()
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

    private static func normalizedAngle(_ angle: Double) -> Double {
        atan2(sin(angle), cos(angle))
    }
}
