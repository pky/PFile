import CoreGraphics
import Foundation
import Observation
import simd

@MainActor
@Observable
final class HeadGestureMenu {
    enum Action {
        case previousVideo, togglePlayback, nextVideo
        case back, closeMenu, forward
        case backMinute, closeVideo, forwardMinute
    }

    struct Item: Identifiable {
        let action: Action
        let bounds: CGRect

        var id: Action { action }

        init(_ action: Action, x: CGFloat, y: CGFloat) {
            self.action = action
            bounds = CGRect(x: x - 0.29, y: y - 0.22, width: 0.58, height: 0.44)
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
    }

    private struct Nod {
        let peak: Sample
        var lowest: Double
        var leftmost: Double
        var rightmost: Double
    }

    // 座標は中央が原点で、右と上が正。表示と項目の判定で共通に使う。
    static let items: [Item] = [
        Item(.previousVideo, x: -0.65, y: 0.48),
        Item(.togglePlayback, x: 0, y: 0.48),
        Item(.nextVideo, x: 0.65, y: 0.48),
        Item(.back, x: -0.65, y: 0),
        Item(.closeMenu, x: 0, y: 0),
        Item(.forward, x: 0.65, y: 0),
        Item(.backMinute, x: -0.65, y: -0.48),
        Item(.closeVideo, x: 0, y: -0.48),
        Item(.forwardMinute, x: 0.65, y: -0.48)
    ]

    private static let degree = Double.pi / 180
    // 頭を向けすぎても端の項目から外れないように、カーソルを外縁の内側で止める。
    private static let cursorLimit = SIMD2(0.9, 0.68)

    private(set) var presentation: Presentation?
    var disabledActions: Set<Action> = [.previousVideo, .nextVideo]

    @ObservationIgnored private var screenAxes: (right: SIMD3<Double>, up: SIMD3<Double>)?
    @ObservationIgnored private var lastSampleTime: TimeInterval?
    @ObservationIgnored private var lastAttitude: simd_quatd?
    @ObservationIgnored private var waveform: [Sample] = []
    @ObservationIgnored private var nod: Nod?
    @ObservationIgnored private var restingPeak: Sample?
    @ObservationIgnored private var firstNodStart: TimeInterval?
    @ObservationIgnored private var openedAt: TimeInterval?
    @ObservationIgnored private var settling: (attitude: simd_quatd, time: TimeInterval)?
    @ObservationIgnored private var cursorOrigin: simd_quatd?
    @ObservationIgnored private var selectionDuration: TimeInterval = 0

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
            lastAttitude = nil
            settling = nil
            selectionDuration = 0
        }
        defer { lastAttitude = attitude }

        if let presentation, let openedAt {
            if cursorOrigin == nil || nod != nil {
                let sample = waveSample(attitude, right: screenRight, up: screenUp, time: time)
                if detectNod(sample) != nil {
                    // 中央を測っている間に始まったうなずきが戻ったら、その向きから測り直す。
                    cursorOrigin = nil
                    settling = nil
                    selectionDuration = 0
                    self.presentation = Presentation()
                }
            }
            if let cursorOrigin {
                let offset = Self.pointingAngles(cursorOrigin.inverse * attitude, right: screenRight, up: screenUp)
                return updateSelection(presentation, offset: offset, elapsed: elapsed <= 0.5 ? elapsed : 0)
            }
            if time - openedAt + 1e-9 >= 5 {
                close()
                return nil
            }

            if let settling,
               simd_length(Self.pointingAngles(settling.attitude.inverse * attitude, right: screenRight, up: screenUp))
                    <= 2 * Self.degree {
                if time - settling.time + 1e-9 >= 0.4 {
                    cursorOrigin = settling.attitude
                    self.settling = nil
                }
            } else {
                settling = (attitude, time)
            }
            return nil
        }

        if let firstNodStart, time - firstNodStart > 3 {
            self.firstNodStart = nil
        }
        let sample = waveSample(attitude, right: screenRight, up: screenUp, time: time)
        if let peakTime = detectNod(sample) {
            if firstNodStart != nil {
                firstNodStart = nil
                openedAt = time
                presentation = Presentation()
            } else {
                firstNodStart = peakTime
            }
        }
        return nil
    }

    private func waveSample(
        _ attitude: simd_quatd, right: SIMD3<Double>, up: SIMD3<Double>, time: TimeInterval
    ) -> Sample {
        // 重力に依存せず、直前の姿勢から見た画面の上下左右を積算する。
        guard let lastAttitude, let previous = waveform.last else {
            return Sample(time: time, angles: .zero)
        }
        let delta = Self.pointingAngles(lastAttitude.inverse * attitude, right: right, up: up)
        return Sample(time: time, angles: previous.angles + delta)
    }

    func close() {
        if presentation != nil { presentation = nil }
        screenAxes = nil
        lastSampleTime = nil
        lastAttitude = nil
        resetWaveform()
        openedAt = nil
        settling = nil
        cursorOrigin = nil
        selectionDuration = 0
    }

    private func resetWaveform() {
        waveform.removeAll(keepingCapacity: true)
        nod = nil
        restingPeak = nil
        firstNodStart = nil
    }

    private func detectNod(_ sample: Sample) -> TimeInterval? {
        waveform.removeAll { sample.time - $0.time > 0.6 }
        waveform.append(sample)
        let minimumDrop = 5 * Self.degree
        if let restingPeak, sample.time - restingPeak.time <= 0.6,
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
               simd_distance(recent.angles, sample.angles) <= Self.degree,
               restingPeak.map({ sample.time - $0.time > 0.6 || sample.angles.y > $0.angles.y }) ?? true {
                restingPeak = sample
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
        return nod.peak.time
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

    private func updateSelection(
        _ previous: Presentation, offset: SIMD2<Double>, elapsed: TimeInterval
    ) -> Action? {
        let rawCursor = offset / (12 * Self.degree)
        let cursor = SIMD2(
            min(max(rawCursor.x, -Self.cursorLimit.x), Self.cursorLimit.x),
            min(max(rawCursor.y, -Self.cursorLimit.y), Self.cursorLimit.y)
        )
        let action: Action?
        if abs(rawCursor.x) > 2 || abs(rawCursor.y) > 2 {
            action = nil
        } else {
            let point = CGPoint(x: cursor.x, y: cursor.y)
            action = Self.items.first { $0.bounds.contains(point) && !disabledActions.contains($0.action) }?.action
        }
        selectionDuration = action == previous.highlightedAction ? selectionDuration + elapsed : 0

        var progress = 0.0
        var selected: Action?
        if let action {
            let dwellTime = action == .closeVideo || action == .closeMenu ? 3.0 : 1.5
            if selectionDuration + 1e-9 >= dwellTime {
                switch action {
                case .back, .forward, .backMinute, .forwardMinute:
                    selectionDuration = 0
                    selected = action
                case .previousVideo, .togglePlayback, .nextVideo, .closeMenu, .closeVideo:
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
}
