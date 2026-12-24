@testable import PFile
import Foundation
import simd
import Testing

@MainActor
struct HeadGestureMenuTests {
    enum Posture: CaseIterable {
        case upright, lyingOnRight, lyingOnLeft, lyingOnBack
    }

    @Test(
        "座位・横向き・仰向けで、2回のうなずきから頭の動きだけでメニューを操作できる",
        arguments: Posture.allCases, [false, true]
    )
    func doubleNodOpensMenu(posture: Posture, landscapeRight: Bool) throws {
        let right: SIMD3<Double> = landscapeRight ? [0, -1, 0] : [0, 1, 0]
        let up: SIMD3<Double> = landscapeRight ? [1, 0, 0] : [-1, 0, 0]
        let screenNormal: SIMD3<Double> = [0, 0, 1]
        let radiansPerDegree = Double.pi / 180
        let neutral: simd_quatd
        switch posture {
        case .upright:
            neutral = simd_quatd(angle: .pi / 2, axis: right)
        case .lyingOnRight:
            neutral = simd_quatd(angle: .pi / 2, axis: right)
                * simd_quatd(angle: -.pi / 2, axis: screenNormal)
        case .lyingOnLeft:
            neutral = simd_quatd(angle: .pi / 2, axis: right)
                * simd_quatd(angle: .pi / 2, axis: screenNormal)
        case .lyingOnBack:
            neutral = simd_quatd(angle: 0, axis: screenNormal)
        }

        let menu = HeadGestureMenu()
        var actions: [HeadGestureMenu.Action] = []
        var attitude = neutral
        var tick = 0
        var openedAt: Int? = nil

        func pose(pitch: Double = 0, yaw: Double = 0, roll: Double = 0) -> simd_quatd {
            neutral
                * simd_quatd(angle: -yaw * radiansPerDegree, axis: up)
                * simd_quatd(angle: pitch * radiansPerDegree, axis: right)
                * simd_quatd(angle: roll * radiansPerDegree, axis: screenNormal)
        }

        func hold(_ target: simd_quatd, ticks: Int = 1) {
            attitude = target
            for _ in 0..<ticks {
                tick += 1
                if let action = menu.update(
                    attitude: target, screenRight: right, screenUp: up, time: Double(tick) / 100
                ) {
                    actions.append(action)
                }
                if openedAt == nil, menu.presentation != nil {
                    openedAt = tick
                }
            }
        }

        func move(to target: simd_quatd, ticks: Int = 25) {
            let start = attitude
            for step in 1...ticks {
                let fraction = (1 - cos(.pi * Double(step) / Double(ticks))) / 2
                hold(simd_slerp(start, target, fraction))
            }
        }

        func nod(depth: Double = 12, yaw: Double = 0, halfDurationTicks: Int = 25) {
            move(to: pose(pitch: -depth, yaw: yaw), ticks: halfDurationTicks)
            move(to: neutral, ticks: halfDurationTicks)
        }

        func startAtNeutral() {
            menu.close()
            openedAt = nil
            hold(neutral)
        }

        startAtNeutral()
        nod()
        hold(neutral, ticks: 101)
        #expect(openedAt == nil, "1回のうなずきでは開かない")

        startAtNeutral()
        nod(depth: 7.9)
        nod(depth: 7.9)
        #expect(openedAt == nil, "8度未満ではうなずきに数えない")

        startAtNeutral()
        nod(depth: 8.1)
        nod(depth: 8.1)
        #expect(openedAt != nil, "8度を超えて戻す動きが2回続くと開く")

        startAtNeutral()
        move(to: pose(pitch: -12))
        hold(pose(pitch: -12), ticks: 101)
        move(to: neutral)
        nod()
        #expect(openedAt == nil, "下を向いたまま1秒を超えたうなずきは数えない")

        startAtNeutral()
        nod()
        hold(neutral, ticks: 101)
        nod()
        #expect(openedAt == nil, "うなずきの間が1秒を超えると開かない")

        for sign in [-1.0, 1.0] {
            startAtNeutral()
            nod()
            nod(yaw: sign * 14)
            #expect(openedAt == nil, "2回目に左右へ10度を超えて向くと開かない")

            startAtNeutral()
            for _ in 0..<2 {
                move(to: pose(roll: sign * 24))
                hold(pose(roll: sign * 24), ticks: 110)
                move(to: neutral)
            }
            #expect(openedAt == nil, "左右に頭を傾けても開かない")

            for yaw in [30.0, 60.0] {
                startAtNeutral()
                for _ in 0..<2 {
                    move(to: pose(yaw: sign * yaw))
                    move(to: neutral)
                }
                #expect(openedAt == nil, "左右へ\(yaw)度向いて戻る動きを2回続けても開かない")
            }
        }

        for slowPosition in [pose(pitch: -12), pose(pitch: -25, yaw: 25, roll: 70)] {
            startAtNeutral()
            for _ in 0..<2 {
                move(to: slowPosition, ticks: 300)
                move(to: neutral, ticks: 300)
            }
            #expect(openedAt == nil, "寝返りのようにゆっくり姿勢を変えても開かない")
        }
        #expect(actions.isEmpty)

        for nodCount in [3, 5] {
            for gapTicks in [5, 20] {
                startAtNeutral()
                nod(depth: 15, halfDurationTicks: 20)
                for _ in 1..<nodCount {
                    hold(neutral, ticks: gapTicks)
                    nod(depth: 15, halfDurationTicks: 20)
                }
                hold(neutral, ticks: 300)
                let scenario = "\(nodCount)回、間隔\(gapTicks * 10)ミリ秒のうなずきの後に3秒静止"
                #expect(menu.presentation?.cursor == .zero, "\(scenario)するとカーソルは中央にある")
                #expect(menu.presentation?.highlightedAction == nil)
                #expect(actions.isEmpty, "\(scenario)しても操作は実行されない")
            }
        }

        startAtNeutral()
        nod()
        #expect(openedAt == nil)
        move(to: pose(pitch: -12))
        #expect(openedAt == nil)
        move(to: pose(pitch: -4.1), ticks: 15)
        #expect(openedAt == nil, "2回目に下向きの角度が4度以上残っている間は開かない")
        move(to: pose(pitch: -3.9), ticks: 5)
        #expect(menu.presentation?.highlightedAction == nil)
        try #require(openedAt != nil, "2回目に4度未満まで戻すと開く")

        hold(pose(pitch: 3), ticks: 30)
        #expect(menu.presentation?.highlightedAction == nil)
        hold(pose(pitch: 4.5))
        // 直前の向きとの差は1度でも、計測開始時の向きとの差が2.5度なので計測し直す。
        hold(pose(pitch: 5.5), ticks: 20)
        hold(pose(pitch: 7), ticks: 20)
        #expect(menu.presentation?.cursor == .zero, "計測し直してから0.39秒では中央が決まらない")
        #expect(menu.presentation?.highlightedAction == nil)
        #expect(actions.isEmpty)
        let center = pose(pitch: 6)
        hold(center)
        #expect(menu.presentation?.cursor == .zero)
        hold(pose(pitch: 6.5))
        #expect(abs((menu.presentation?.cursor.y ?? 1) - 0.5 / 12) < 1e-6,
                "2度以内に0.4秒留まった時点の向きが中央になる")
        #expect(menu.presentation?.highlightedAction == nil)

        for (action, yaw) in [(HeadGestureMenu.Action.forward, 7.8), (.back, -7.8)] {
            let before = actions
            let target = pose(pitch: 12, yaw: yaw)
            hold(target, ticks: 150)
            #expect(menu.presentation?.highlightedAction == action)
            #expect(actions == before)
            hold(target)
            #expect(actions == before + [action])
            hold(target, ticks: 149)
            #expect(actions == before + [action])
            hold(target)
            #expect(actions == before + [action, action])
        }

        hold(center, ticks: 500)
        #expect(menu.presentation != nil)
        #expect(menu.presentation?.highlightedAction == nil)
        hold(center)
        #expect(menu.presentation == nil)
        #expect(actions == [.forward, .forward, .back, .back])

        startAtNeutral()
        nod()
        nod()
        hold(neutral, ticks: 41)
        #expect(menu.presentation?.cursor == .zero)
        hold(pose(pitch: 6, yaw: 7.8))
        #expect(menu.presentation?.highlightedAction == .forward)
        let beforeTurningRight = actions
        let farRight = pose(pitch: 6, yaw: 60)
        hold(farRight)
        #expect(menu.presentation?.highlightedAction == nil)
        hold(farRight, ticks: 499)
        #expect(menu.presentation != nil, "右へ60度向いてから4.99秒では閉じない")
        #expect(menu.presentation?.highlightedAction == nil)
        #expect(actions == beforeTurningRight)
        hold(farRight)
        #expect(menu.presentation == nil, "右へ60度向いてから5秒で閉じる")
        #expect(actions == beforeTurningRight)

        for (action, pitch, dwellTicks) in [
            (HeadGestureMenu.Action.togglePlayback, 6.0, 150),
            (.closeVideo, -6.0, 300)
        ] {
            openedAt = nil
            let before = actions
            hold(neutral, ticks: 550)
            #expect(openedAt == nil)
            nod()
            #expect(openedAt == nil, "閉じた後も1回のうなずきでは開き直さない")
            nod()
            #expect(menu.presentation != nil)
            hold(neutral, ticks: 41)
            #expect(menu.presentation?.cursor == .zero)
            let target = pose(pitch: pitch)
            hold(target, ticks: dwellTicks)
            #expect(menu.presentation?.highlightedAction == action)
            let expectedProgress = Double(dwellTicks - 1) / Double(dwellTicks)
            #expect(abs((menu.presentation?.dwellProgress ?? 0) - expectedProgress) < 1e-9)
            #expect(actions == before)
            hold(target)
            #expect(menu.presentation == nil)
            #expect(actions == before + [action])
            openedAt = nil
            hold(target, ticks: 550)
            #expect(openedAt == nil)
            #expect(actions == before + [action])
        }
    }
}
