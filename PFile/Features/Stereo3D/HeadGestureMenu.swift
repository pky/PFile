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
    @ObservationIgnored private var armed = true
    @ObservationIgnored private var tiltDuration: TimeInterval?
    @ObservationIgnored private var cursorOrigin: SIMD2<Double>?
    @ObservationIgnored private var selectionDuration: TimeInterval = 0

    func update(
        attitude: simd_quatd, screenRight: SIMD3<Double>, screenUp: SIMD3<Double>, time: TimeInterval
    ) -> Action? {
        if let screenAxes, screenAxes.right != screenRight || screenAxes.up != screenUp {
            reset()
        }
        screenAxes = (screenRight, screenUp)

        let elapsed = max(0, time - (lastSampleTime ?? time))
        let continuousTime = elapsed <= 0.5 ? elapsed : 0
        lastSampleTime = time

        guard let neutral else {
            self.neutral = attitude
            return nil
        }

        let tilt = Self.tilt(from: neutral, to: attitude, right: screenRight, up: screenUp)
        if let presentation {
            var offset = SIMD2<Double>.zero
            if cursorOrigin != nil || tilt < 15 * .pi / 180 {
                let angles = Self.pointingAngles(neutral.inverse * attitude, right: screenRight, up: screenUp)
                guard let origin = cursorOrigin else {
                    cursorOrigin = angles
                    selectionDuration = 0
                    return nil
                }
                offset = angles - origin
            }
            return updateSelection(presentation, offset: offset, elapsed: continuousTime)
        }

        let isTilted = tilt >= 20 * .pi / 180 - 1e-9
        if !isTilted || !armed {
            self.neutral = simd_slerp(neutral, attitude, -expm1(-elapsed / 3))
        }
        if !armed, tilt < 10 * .pi / 180 { armed = true }
        guard armed, isTilted else {
            tiltDuration = nil
            return nil
        }

        let held = tiltDuration.map { $0 + continuousTime } ?? 0
        tiltDuration = held
        if held + 1e-9 >= 1 {
            presentation = Presentation()
        }
        return nil
    }

    func close() {
        if presentation != nil {
            presentation = nil
            armed = false
        }
        lastSampleTime = nil
        tiltDuration = nil
        cursorOrigin = nil
        selectionDuration = 0
    }

    func reset() {
        close()
        neutral = nil
        screenAxes = nil
        armed = true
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

    private static func tilt(
        from neutral: simd_quatd, to attitude: simd_quatd, right: SIMD3<Double>, up: SIMD3<Double>
    ) -> Double {
        let relative = neutral.inverse * attitude
        let twist = abs(normalizedAngle(2 * atan2(relative.imag.z, relative.real)))
        if let neutralRoll = screenRoll(neutral, right: right, up: up),
           let currentRoll = screenRoll(attitude, right: right, up: up) {
            // 首や体を横に向けて片方の角度だけが増えても、傾きと判定しない。
            return min(abs(normalizedAngle(currentRoll - neutralRoll)), twist)
        }
        return twist
    }

    private static func screenRoll(
        _ attitude: simd_quatd, right: SIMD3<Double>, up: SIMD3<Double>
    ) -> Double? {
        let rightZ = attitude.act(right).z
        let upZ = attitude.act(up).z
        guard hypot(rightZ, upZ) >= 0.5 else { return nil }
        return atan2(rightZ, upZ)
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
