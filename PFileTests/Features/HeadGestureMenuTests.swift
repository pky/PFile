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
        "座位・横向き・仰向けで、2回のうなずきから頭の動きだけで9項目を操作できる",
        arguments: Posture.allCases, [false, true]
    )
    func doubleNodOpensMenu(posture: Posture, landscapeRight: Bool) throws {
        typealias Action = HeadGestureMenu.Action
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
        var actions: [Action] = []
        var pointing = SIMD3<Double>.zero
        var tick = 0
        var seed: UInt64 = 23
        var openedAt: Int?

        func jitter() -> Double {
            seed = 6_364_136_223_846_793_005 &* seed &+ 1
            return Double(seed >> 32) / Double(UInt32.max) * 0.6 - 0.3
        }

        func hold(_ target: SIMD3<Double>, ticks: Int = 1) {
            pointing = target
            for _ in 0..<ticks {
                tick += 1
                let attitude = neutral
                    * simd_quatd(angle: -(target.x + jitter()) * radiansPerDegree, axis: up)
                    * simd_quatd(angle: (target.y + jitter()) * radiansPerDegree, axis: right)
                    * simd_quatd(angle: (target.z + jitter()) * radiansPerDegree, axis: screenNormal)
                if let action = menu.update(
                    attitude: attitude, screenRight: right, screenUp: up, time: Double(tick) / 60
                ) {
                    actions.append(action)
                }
                if openedAt == nil, menu.presentation != nil {
                    openedAt = tick
                }
            }
        }

        func move(to target: SIMD3<Double>, ticks: Int = 12) {
            let start = pointing
            for step in 1...ticks {
                let fraction = (1 - cos(.pi * Double(step) / Double(ticks))) / 2
                hold(start + (target - start) * fraction)
            }
        }

        func nod(depth: Double = 10, halfTicks: Int = 18, returnFraction: Double = 1, yaw: Double = 0) {
            let start = pointing
            move(to: start + [yaw, -depth, 0], ticks: halfTicks)
            move(to: start + [0, -depth * (1 - returnFraction), 0], ticks: halfTicks)
        }

        func reset() {
            menu.close()
            seed = 23
            actions.removeAll()
            openedAt = nil
            hold(.zero, ticks: 12)
        }

        for depth in [6.0, 10.0, 20.0] {
            for halfTicks in [9, 18, 30] {
                for returnFraction in [0.6, 1.0] {
                    reset()
                    nod(depth: depth, halfTicks: halfTicks, returnFraction: returnFraction)
                    #expect(openedAt == nil)
                    nod(depth: depth, halfTicks: halfTicks, returnFraction: returnFraction)
                    #expect(openedAt != nil, "深さ\(depth)度、往復\(2 * halfTicks)サンプル、戻り\(returnFraction)")
                }
            }
        }

        for depth in [6.0, 10.0, 20.0] {
            reset()
            move(to: [0, -20, 0], ticks: 30)
            nod(depth: depth)
            #expect(openedAt == nil)
            nod(depth: depth)
            #expect(openedAt != nil, "視線を20度下げた直後でも深さ\(depth)度のうなずきで開く")
        }

        reset()
        for _ in 0..<2 {
            move(to: pointing + [0, -6, 0], ticks: 30)
            move(to: pointing + [0, 4, 0], ticks: 18)
        }
        #expect(openedAt != nil, "頭の向きが少しずつ下がっても開く")

        reset()
        nod()
        hold(.zero, ticks: 200)
        #expect(openedAt == nil, "1回では開かない")
        nod()
        #expect(openedAt == nil, "2回の間隔が長いと開かない")

        for waitTicks in [45, 60, 75, 90] {
            reset()
            nod(halfTicks: 45)
            hold(.zero, ticks: waitTicks)
            nod(halfTicks: 45)
            #expect(openedAt == nil, "期限切れの1回目と組み合わせて開かない")
            nod()
            #expect(openedAt != nil, "\(Double(waitTicks) / 60)秒待った後の2回で開く")
        }

        reset()
        nod(depth: 4)
        nod(depth: 4)
        #expect(openedAt == nil, "深さ4度のうなずきは数えない")

        reset()
        nod()
        move(to: [0, -20, 0])
        hold(pointing, ticks: 100)
        #expect(openedAt == nil, "下向きに保持しても開かない")
        move(to: .zero)
        #expect(openedAt == nil, "最高点から1.5秒を過ぎた戻しは数えない")

        reset()
        nod()
        tick += 31
        nod()
        #expect(openedAt == nil, "サンプルが0.5秒を超えて途切れたら数え直す")

        for sign in [-1.0, 1.0] {
            reset()
            nod()
            nod(yaw: sign * 16)
            nod()
            #expect(openedAt == nil, "左右の振れが深さ以上なら1回目から数え直す")

            for target in [SIMD3(sign * 40, 0, 0), SIMD3(0, 0, sign * 35)] {
                reset()
                for _ in 0..<2 {
                    move(to: target)
                    move(to: .zero)
                }
                #expect(openedAt == nil, "左右だけを向いたり傾けたりしても開かない")
            }
        }

        reset()
        for _ in 0..<2 {
            move(to: [0, -15, 0], ticks: 300)
            move(to: .zero, ticks: 300)
        }
        #expect(openedAt == nil, "毎秒5度以下の動きでは開かない")

        for count in [3, 5] {
            for depth in [6.0, 10.0, 20.0] {
                for halfTicks in [9, 18, 30] {
                    for gapTicks in [0, 12] {
                        reset()
                        for _ in 0..<count {
                            nod(depth: depth, halfTicks: halfTicks)
                            hold(.zero, ticks: gapTicks)
                        }
                        let scenario = "\(count)回、深さ\(depth)度、往復\(2 * halfTicks)サンプル、間隔\(gapTicks)サンプル"
                        #expect(openedAt != nil, "\(scenario)で開く")
                        hold(.zero, ticks: 250)
                        #expect(menu.presentation == nil, "\(scenario)の後に閉じる")
                        #expect(actions.filter { $0 != .closeMenu }.isEmpty, "\(scenario)でも動画の操作は実行しない")
                    }
                }
            }
        }

        func openAndCenter() throws {
            reset()
            nod()
            nod()
            _ = try #require(menu.presentation)
            hold(.zero, ticks: 32)
        }

        menu.disabledActions = []
        let items: [(Action, Double, Double, Int, Bool)] = [
            (.previousVideo, -0.65, 0.48, 90, false),
            (.togglePlayback, 0, 0.48, 90, false),
            (.nextVideo, 0.65, 0.48, 90, false),
            (.back, -0.65, 0, 90, true),
            (.closeMenu, 0, 0, 180, false),
            (.forward, 0.65, 0, 90, true),
            (.backMinute, -0.65, -0.48, 90, true),
            (.closeVideo, 0, -0.48, 180, false),
            (.forwardMinute, 0.65, -0.48, 90, true)
        ]
        #expect(HeadGestureMenu.items.count == items.count)
        for (action, x, y, dwellTicks, repeats) in items {
            let bounds = try #require(HeadGestureMenu.items.first { $0.action == action }?.bounds)
            #expect(abs(bounds.midX - x) < 1e-9)
            #expect(abs(bounds.midY - y) < 1e-9)
            #expect(abs(bounds.height - 0.44) < 1e-9)

            try openAndCenter()
            hold([12 * x, 12 * y, 0])
            #expect(menu.presentation?.highlightedAction == action)
            let elapsedTicks = try #require(menu.presentation?.dwellProgress) * Double(dwellTicks)
            hold(pointing, ticks: dwellTicks - Int(elapsedTicks.rounded()) - 1)
            #expect(actions.isEmpty, "決定時間の1サンプル前は実行しない")
            hold(pointing)
            #expect(actions == [action])
            if repeats {
                #expect(menu.presentation?.highlightedAction == action)
                hold(pointing, ticks: dwellTicks - 1)
                #expect(actions == [action])
                hold(pointing)
                #expect(actions == [action, action])
            } else {
                #expect(menu.presentation == nil)
            }
        }

        menu.disabledActions = [.previousVideo, .nextVideo]
        for x in [-7.8, 7.8] {
            try openAndCenter()
            hold([x, 5.76, 0], ticks: 300)
            #expect(menu.presentation != nil)
            #expect(menu.presentation?.highlightedAction == nil)
            hold(pointing)
            #expect(menu.presentation == nil)
            #expect(actions.isEmpty)
        }

        try openAndCenter()
        hold([60, 0, 0], ticks: 300)
        #expect(menu.presentation != nil)
        #expect(menu.presentation?.highlightedAction == nil, "右へ60度向くと選択が外れる")
        hold(pointing)
        #expect(menu.presentation == nil, "項目から外れて5秒で閉じる")
        #expect(actions.isEmpty)
        nod()
        #expect(menu.presentation == nil, "閉じた直後の1回のうなずきでは開かない")

        reset()
        nod()
        nod()
        _ = try #require(menu.presentation)
        hold([0, 8, 0])
        hold([0, 8, 0], ticks: 12)
        hold([0, 9.3, 0], ticks: 13)
        #expect(abs((menu.presentation?.cursor.y ?? 1) - 1.3 / 12) < 0.06,
                "安定の計測を始めた向きが中央になる")

        reset()
        nod()
        nod()
        let opened = try #require(openedAt)
        for offset in tick..<(opened + 299) {
            hold([0, offset.isMultiple(of: 2) ? 4 : -4, 0])
        }
        #expect(menu.presentation != nil)
        hold([0, 4, 0])
        #expect(menu.presentation == nil, "中央が決まらなければ開いてから5秒で閉じる")
        #expect(actions.isEmpty)
    }
}
