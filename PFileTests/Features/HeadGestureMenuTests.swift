@testable import PFile
import Foundation
import simd
import Testing

@MainActor
struct HeadGestureMenuTests {
    enum Posture: CaseIterable {
        case upright, lyingOnRight, lyingOnLeft, lyingOnBack
    }

    @Test("浅い戻しでも最初に下げ始めた向きが中央になり、上段を決定しない", arguments: [false, true])
    func shallowFirstReturnKeepsOpeningCenter(inList: Bool) {
        let input = MenuInput()
        if inList { input.menu.showList(inheritingCenter: false) }
        input.hold(x: 0, y: 0, ticks: 30)
        input.move(y: -10, ticks: 18)
        input.move(y: -4, ticks: 18)
        input.move(y: -10, ticks: 18)
        input.move(y: 0, ticks: 18)
        #expect(input.menu.mode == (inList ? .listMenu : .playback))
        #expect(input.menu.presentation?.highlightedAction == .closeMenu)
        #expect(abs(input.menu.presentation?.cursor.y ?? 1) < 0.05)
        input.hold(x: 0, y: 0, ticks: 125)
        #expect(input.actions.isEmpty)
    }

    @Test("左右に9度ぶれる深いうなずきでも、着地した項目から離れずに決定できる", arguments: [false, true])
    func sidewaysLandingStartsDwell(inList: Bool) {
        let input = MenuInput()
        if inList { input.menu.showList(inheritingCenter: false) }
        input.hold(x: 0, y: 0, ticks: 30)
        input.move(x: -9, y: -20, ticks: 18)
        input.move(y: 0, ticks: 18)
        input.move(y: -20, ticks: 18)
        input.move(x: 5, y: -8, ticks: 12)
        input.hold(x: 5, y: -8.1, ticks: 1)
        input.move(x: 9, y: 0, ticks: 18)
        #expect(input.menu.mode == (inList ? .listMenu : .playback))
        let action: HeadGestureMenu.Action = inList ? .exitStereo : .forward
        #expect(input.menu.presentation?.highlightedAction == action)
        input.expectSettledSelection(x: 9, y: 0, action: action, dwellTicks: inList ? 120 : 90)
    }

    @Test("3回目のうなずきが始まる前に3.2度上がっても、着地後に上段の決定時間を数える", arguments: [false, true])
    func thirdNodAfterTouchingUpperItem(inList: Bool) {
        let input = MenuInput()
        if inList { input.menu.showList(inheritingCenter: false) }
        input.hold(x: 0, y: 0, ticks: 30)
        input.move(y: -10, ticks: 18)
        input.move(y: 0, ticks: 18)
        input.move(y: -10, ticks: 18)
        input.move(y: 3.2, ticks: 18)
        input.move(y: -10, ticks: 18)
        input.move(y: 5.76, ticks: 18)
        let action: HeadGestureMenu.Action = inList ? .parentFolder : .togglePlayback
        #expect(input.menu.presentation?.highlightedAction == action)
        input.expectSettledSelection(x: 0, y: 5.76, action: action, dwellTicks: 90)
    }

    @Test("毎秒1.5度で合計6度沈んでも一覧を開かず、取り直しで5秒を延ばさない")
    func followsSlowDriftUntilCentralTimeout() throws {
        let input = MenuInput()
        input.openMenu()
        let initialProgress = try #require(input.menu.presentation?.dwellProgress)
        for sample in 1...240 {
            input.hold(x: 0, y: -1.5 * Double(sample) / 60, ticks: 1)
        }
        #expect(input.actions.isEmpty)
        #expect(input.menu.presentation?.highlightedAction == .closeMenu)
        let elapsedTicks = Int((initialProgress * 300).rounded()) + 240
        input.hold(x: 0, y: -6, ticks: 300 - elapsedTicks - 1)
        #expect(input.actions.isEmpty)
        #expect(abs(try #require(input.menu.presentation).cursor.y) < 0.05)
        input.hold(x: 0, y: -6, ticks: 1)
        input.hold(x: 0, y: -6, ticks: 125)
        #expect(input.actions == [.closeMenu])
    }

    @Test("照準後に正面から追加でうなずき、最高点より上に着地した項目も決定できる")
    func landingPastTheNodPeakAfterAiming() {
        let input = MenuInput()
        input.openMenu()
        input.hold(x: 7.8, y: 0, ticks: 1)
        input.hold(x: 0, y: 0, ticks: 37)
        input.move(y: -20, ticks: 18)
        input.move(y: -8, ticks: 12)
        input.hold(x: 0, y: -8.1, ticks: 1)
        input.move(y: 5.76, ticks: 18)
        #expect(input.menu.presentation?.highlightedAction == .togglePlayback)
        input.expectSettledSelection(x: 0, y: 5.76, action: .togglePlayback, dwellTicks: 90)
    }

    @Test("追加うなずきの着地が終わってから中央補正の安定時間を測る")
    func settlingForTheCenterStartsAfterAnExtraNod() throws {
        let input = MenuInput()
        input.openMenu()
        input.hold(x: 0, y: 0, ticks: 30)
        input.move(y: -10, ticks: 18)
        input.move(y: -3.5, ticks: 18)
        input.hold(x: 0, y: -3.5, ticks: 30)
        #expect((try #require(input.menu.presentation).cursor.y) < -0.2)
        input.hold(x: 0, y: -3.5, ticks: 24)
        #expect(abs(try #require(input.menu.presentation).cursor.y) < 0.05)
        #expect(input.actions.isEmpty)
    }

    @Test("最後のうなずきから中央を通らず向けた項目は、静止するまで決定せず、そのまま決定できる", arguments: [6.0, 10.0, 15.0, 20.0])
    func selectingDirectlyFromNod(depth: Double) {
        typealias Action = HeadGestureMenu.Action
        let targets: [(Double, Double, Action, Int)] = [
            (-7.8, 5.76, .previousVideo, 90), (0, 5.76, .togglePlayback, 90), (7.8, 5.76, .nextVideo, 90),
            (-7.8, 0, .back, 90), (0, -3.2, .closeMenu, 300), (7.8, 0, .forward, 90),
            (-7.8, -5.76, .backMinute, 90), (0, -5.76, .showList, 120), (7.8, -5.76, .forwardMinute, 90),
            (0, 11.04, .exitStereo, 120)
        ]

        for (x, y, action, ticks) in targets {
            let input = MenuInput()
            input.menu.disabledActions = []
            input.hold(x: 0, y: 0, ticks: 30)
            input.move(y: -10, ticks: 18)
            input.move(y: 0, ticks: 18)
            input.move(y: -depth, ticks: 18)
            // 下段へ折り返す場合も、うなずきを検出できるところまで戻す。
            let returnY = min(-2.6, -depth + max(depth / 2, 3) + 0.2)
            input.move(y: returnY, ticks: 12)
            #expect(input.menu.presentation != nil)
            let bypassX = x == 0 && y > 0 ? 5.0 : x
            if bypassX != 0 { input.move(x: bypassX, y: returnY, ticks: 12) }
            input.move(x: bypassX, y: y, ticks: 18)
            if bypassX != x { input.move(x: x, y: y, ticks: 12) }
            #expect(input.actions.isEmpty)
            #expect(input.menu.presentation?.highlightedAction == action)
            if action == .closeMenu {
                input.hold(x: x, y: y, ticks: ticks)
                #expect(input.actions == [.closeMenu])
            } else {
                input.expectSettledSelection(x: x, y: y, action: action, dwellTicks: ticks)
            }
        }
    }

    @Test("開いた直後に4.5度を超えて向けた項目を決定時間の境界で選べる", arguments: [4.51, -4.51])
    func selectingBeyondSettlingRadius(pitch: Double) {
        let input = MenuInput()
        input.openMenu()
        let dwellTicks = pitch > 0 ? 90 : 120
        let action: HeadGestureMenu.Action = pitch > 0 ? .togglePlayback : .showList
        input.hold(x: 0, y: pitch, ticks: dwellTicks)
        #expect(input.menu.presentation?.highlightedAction == action)
        #expect(input.actions.isEmpty)
        input.hold(x: 0, y: pitch, ticks: 1)
        #expect(input.actions == [action])
    }

    @Test("4.5度以内で項目に触れても決定せず、止まるたびに中央を取り直す", arguments: [-1.0, 1.0])
    func recentersRepeatedlyInsideRadius(direction: Double) throws {
        let input = MenuInput()
        input.openMenu()
        for distance in [4.5, 9.0, 13.5] {
            input.hold(x: direction * distance, y: 0, ticks: 26)
            #expect(input.menu.presentation?.highlightedAction == .closeMenu)
            #expect(simd_length(try #require(input.menu.presentation).cursor) < 0.05)
        }
        input.hold(x: direction * 13.5, y: 0, ticks: 125)
        #expect(input.actions.isEmpty)
    }

    @Test("上段と下段を見比べてメニューが出ても3Dを終了しない", arguments: [-5.76, 5.76])
    func lookingBetweenRowsDoesNotExit(endingAt pitch: Double) throws {
        let input = MenuInput()
        input.menu.showList(inheritingCenter: false)
        input.menu.setListActions(disabled: [], menuDisabled: [.parentFolder, .resumeVideo], showsTabs: false)
        input.hold(x: 0, y: 5.76, ticks: 30)
        for _ in 0..<2 {
            input.move(y: -5.76, ticks: 36)
            input.move(y: 5.76, ticks: 36)
        }
        #expect(input.menu.mode == .listMenu)
        input.move(y: pitch, ticks: 36)
        input.hold(x: 0, y: pitch, ticks: 125)
        #expect(!input.actions.contains(.exitStereo))
        let layout = try #require(input.menu.mode == .listMenu ? input.menu.visibleItems : nil)
        #expect(layout.allSatisfy { $0.bounds.midY >= 0 })
        let exit = try #require(layout.first { $0.action == .exitStereo })
        #expect(abs(exit.bounds.midX - 0.65) < 1e-9)
        #expect(abs(exit.bounds.midY) < 1e-9)
        input.hold(x: 7.8, y: 5.76, ticks: 125)
        #expect(input.actions == [.exitStereo])
    }

    @Test("うなずく前に頭が3.5度上がり、止まらず項目へ向けたあとも、正面を見て一覧に切り替わらない")
    func restingInFrontAfterSelectingDoesNotOpenTheList() {
        let input = MenuInput()
        input.hold(x: 0, y: 0, ticks: 20)
        input.move(y: 3.5, ticks: 12)
        for _ in 0..<2 {
            input.move(y: -8, ticks: 18)
            input.move(y: 0, ticks: 18)
        }
        input.move(x: 7.8, y: 3.5, ticks: 12)
        input.hold(x: 7.8, y: 3.5, ticks: 95)
        #expect(input.actions == [.forward])
        input.move(y: 0, ticks: 12)
        input.hold(x: 0, y: 0, ticks: 200)
        #expect(input.actions == [.forward, .closeMenu])
    }

    @Test("うなずきの戻りが正面を正確に通らなくても、止まらず向けた項目を決定できる", arguments: [-1.5, 1.5])
    func aimingWithoutPassingTheExactCenter(miss: Double) {
        let input = MenuInput()
        input.menu.disabledActions = []
        input.hold(x: 0, y: 0, ticks: 20)
        input.move(y: -10, ticks: 18)
        input.move(y: 0, ticks: 18)
        input.move(y: -10, ticks: 18)
        input.move(x: miss, y: -0.5, ticks: 18)
        input.move(x: 7.8, y: 5.76, ticks: 12)
        input.hold(x: 7.8, y: 5.76, ticks: 95)
        #expect(input.actions == [.nextVideo])
    }

    @Test("一覧のメニューで下の空いた場所を見てから正面に戻しても、上のフォルダへ移らない")
    func lookingBelowTheListMenuKeepsTheCenter() {
        let input = MenuInput()
        input.menu.showList(inheritingCenter: false)
        input.hold(x: 0, y: 0, ticks: 30)
        input.openMenu()
        input.move(y: -5.76, ticks: 12)
        input.hold(x: 0, y: -5.76, ticks: 40)
        input.move(y: 0, ticks: 12)
        input.hold(x: 0, y: 0, ticks: 200)
        #expect(!input.actions.contains(.parentFolder))
    }

    @Test("うなずきの後に少し下がって止まると中央を取り直す", arguments: [2.5, 3.5, 4.4], [0, 36])
    func recentersAfterSettlingBelowCenter(drop: Double, pauseBeforeDrop: Int) throws {
        let input = MenuInput()
        input.openMenu()
        input.hold(x: 0, y: 0, ticks: pauseBeforeDrop)
        input.hold(x: 0, y: -drop, ticks: 1)
        #expect(abs(try #require(input.menu.presentation).cursor.y) > 0.1)
        input.hold(x: 0, y: -drop, ticks: 40)
        let presentation = try #require(input.menu.presentation)
        #expect(presentation.highlightedAction == .closeMenu)
        #expect(abs(presentation.cursor.y) < 0.05)
        input.hold(x: 0, y: -drop, ticks: 140)
        #expect(input.actions.isEmpty)
        input.hold(x: 0, y: -drop, ticks: 180)
        #expect(input.actions == [.closeMenu])
    }

    @Test("1回目の戻しが3.5度上がりすぎても一覧を開かない")
    func recentersAfterOvershootingTheFirstNod() throws {
        let input = MenuInput()
        input.hold(x: 0, y: 0, ticks: 20)
        input.move(y: -10, ticks: 18)
        input.move(y: 3.5, ticks: 18)
        input.move(y: -10, ticks: 18)
        input.move(y: 0, ticks: 18)
        input.hold(x: 0, y: 0, ticks: 40)
        let presentation = try #require(input.menu.presentation)
        #expect(presentation.highlightedAction == .closeMenu)
        #expect(abs(presentation.cursor.y) < 0.05)
        input.hold(x: 0, y: 0, ticks: 140)
        #expect(input.actions.isEmpty)
    }

    @Test("開いた直後に上段を見直しても中央を取り直さず、そのまま決定できる", arguments: [4.6, 5.76], [-2.0, -5.76])
    func returningToTheTopSelectsIt(pitch: Double, lookedAt: Double) {
        let input = MenuInput()
        input.openMenu()
        input.move(y: pitch, ticks: 12)
        input.move(y: lookedAt, ticks: 12)
        input.move(y: pitch, ticks: 12)
        #expect(input.menu.presentation?.highlightedAction == .togglePlayback)
        input.hold(x: 0, y: pitch, ticks: 75)
        #expect(input.actions.isEmpty)
        input.hold(x: 0, y: pitch, ticks: 15)
        #expect(input.actions == [.togglePlayback])
    }

    @Test("安定判定の直前に4.5度を超えて上段へ入り、中央へ戻ると2秒で閉じる")
    func enteringTheTopTakesPriorityOverRecentering() {
        let input = MenuInput()
        input.openMenu()
        input.hold(x: 0, y: 2.1, ticks: 24)
        input.hold(x: 0, y: 4.6, ticks: 1)
        #expect(input.menu.presentation?.highlightedAction == .togglePlayback)
        input.hold(x: 0, y: 0, ticks: 120)
        #expect(input.actions.isEmpty)
        input.hold(x: 0, y: 0, ticks: 1)
        #expect(input.actions == [.closeMenu])
    }

    @Test("中央枠内のうなずきが続いても中央から離れなければ5秒で閉じる")
    func lateNodsInsideTheCenterDoNotDelayClosing() throws {
        let input = MenuInput()
        input.openMenu()
        input.hold(x: 0, y: 0, ticks: 96)
        let progress = try #require(input.menu.presentation?.dwellProgress)
        let remainingTicks = 300 - Int((progress * 300).rounded())
        let phase = 12 - remainingTicks % 24
        func sample(_ step: Int) {
            input.hold(x: 0, y: 2.62 * cos(2 * .pi * Double(step + phase) / 24), ticks: 1)
        }
        for step in 1..<remainingTicks {
            sample(step)
            #expect(input.menu.presentation?.highlightedAction == .closeMenu)
        }
        #expect(input.actions.isEmpty)
        sample(remainingTicks)
        #expect(input.actions == [.closeMenu])
    }

    @Test(
        "座位・横向き・仰向けで、2回のうなずきから頭の動きだけで10項目を操作できる",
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
                for halfTicks in [9, 12, 18, 24, 30] {
                    for gapTicks in [0, 12] {
                        reset()
                        for _ in 0..<count {
                            nod(depth: depth, halfTicks: halfTicks)
                            hold(.zero, ticks: gapTicks)
                        }
                        let scenario = "\(count)回、深さ\(depth)度、往復\(2 * halfTicks)サンプル、間隔\(gapTicks)サンプル"
                        #expect(openedAt != nil, "\(scenario)で開く")
                        hold(.zero, ticks: 310)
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
            (.closeMenu, 0, 0, 120, false),
            (.forward, 0.65, 0, 90, true),
            (.backMinute, -0.65, -0.48, 90, true),
            (.showList, 0, -0.48, 120, false),
            (.forwardMinute, 0.65, -0.48, 90, true),
            (.exitStereo, 0, 0.92, 120, false)
        ]
        #expect(HeadGestureMenu.items.count == items.count)
        for (action, x, y, dwellTicks, repeats) in items {
            let bounds = try #require(HeadGestureMenu.items.first { $0.action == action }?.bounds)
            #expect(abs(bounds.midX - x) < 1e-9)
            #expect(abs(bounds.midY - y) < 1e-9)
            #expect(abs(bounds.height - (action == .exitStereo ? 0.38 : 0.44)) < 1e-9)

            try openAndCenter()
            if action == .closeMenu { hold([7.8, 0, 0]) }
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

        menu.disabledActions = []
        for amplitude in [1.0, 2.0] {
            reset()
            nod()
            nod()
            _ = try #require(openedAt)
            for frame in 0..<90 {
                let wobble = frame.isMultiple(of: 2) ? amplitude : -amplitude
                hold([7.8, 5.76 + wobble, 0])
                #expect(menu.presentation?.highlightedAction == .nextVideo)
            }
            #expect(actions.isEmpty, "揺れがあっても1.5秒より前には決定しない")
            hold([7.8, 5.76 + amplitude, 0])
            #expect(actions == [.nextVideo], "開いてすぐ向けた項目を1.5秒で決定する")
        }

        for drop in [1.0, 2.0] {
            reset()
            nod()
            nod(returnFraction: (10 - drop) / 10)
            #expect(menu.presentation?.highlightedAction == .closeMenu)
            let elapsedTicks = Int(((try #require(menu.presentation?.dwellProgress)) * 300).rounded())
            hold([0, -drop, 0], ticks: 294 - elapsedTicks)
            #expect(menu.presentation?.highlightedAction == .closeMenu)
            #expect(actions.isEmpty, "開いて一度も中央から外れなければ4.9秒では閉じない")
            hold([0, -drop, 0], ticks: 6)
            #expect(actions == [.closeMenu], "中央で5秒経過して閉じる")
        }

        reset()
        nod()
        nod(returnFraction: 0.6)
        #expect(menu.presentation != nil)
        hold(.zero)
        hold([7.8, 0, 0])
        hold(.zero, ticks: 120)
        #expect(actions.isEmpty, "開いた直後に横へ向いても中央では2秒必要")
        hold(.zero)
        #expect(actions == [.closeMenu])

        for count in [2, 3, 5] {
            reset()
            for _ in 0..<(count - 1) { nod(halfTicks: 24) }
            nod(depth: 15, halfTicks: 24, returnFraction: 0.6)
            #expect(menu.presentation?.highlightedAction == .showList)
            #expect(menu.presentation?.dwellProgress == 0)
            hold(pointing, ticks: 10)
            #expect(menu.presentation?.dwellProgress == 0, "\(count)回目のうなずきから戻る間は数えない")
            for _ in 0..<24 where menu.presentation?.dwellProgress == 0 { hold(pointing) }
            let progress = try #require(menu.presentation?.dwellProgress)
            #expect(progress > 0)
            let remaining = 120 - Int((progress * 120).rounded())
            hold(pointing, ticks: remaining - 1)
            #expect(actions.isEmpty)
            hold(pointing)
            #expect(actions == [.showList], "下段中央に向けたまま一覧を選べる")
        }
    }

    @MainActor
    private final class MenuInput {
        let menu = HeadGestureMenu()
        private(set) var actions: [HeadGestureMenu.Action] = []
        private var pointing = SIMD2<Double>.zero
        private var tick = 0

        func openMenu() {
            hold(x: 0, y: 0, ticks: 20)
            for _ in 0..<2 {
                move(y: -10, ticks: 18)
                move(y: 0, ticks: 18)
            }
            #expect(menu.presentation != nil)
        }

        func move(x: Double = 0, y: Double, ticks: Int) {
            let start = pointing
            for step in 1...ticks {
                let fraction = (1 - cos(.pi * Double(step) / Double(ticks))) / 2
                let position = start + (SIMD2(x, y) - start) * fraction
                hold(x: position.x, y: position.y, ticks: 1)
            }
        }

        func expectSettledSelection(x: Double, y: Double, action: HeadGestureMenu.Action, dwellTicks: Int) {
            for _ in 0..<25 where menu.presentation?.dwellProgress == 0 {
                hold(x: x, y: y, ticks: 1)
                #expect(actions.isEmpty)
            }
            let progress = menu.presentation?.dwellProgress ?? 0
            #expect(progress > 0, "着地した項目から外さずに決定時間を数え始める")
            let remaining = dwellTicks - Int((progress * Double(dwellTicks)).rounded())
            hold(x: x, y: y, ticks: remaining - 1)
            #expect(actions.isEmpty)
            hold(x: x, y: y, ticks: 1)
            #expect(actions == [action])
        }

        func hold(x: Double, y: Double, ticks: Int) {
            pointing = SIMD2(x, y)
            let right: SIMD3<Double> = [1, 0, 0]
            let up: SIMD3<Double> = [0, 1, 0]
            let attitude = simd_quatd(angle: -x * .pi / 180, axis: up)
                * simd_quatd(angle: y * .pi / 180, axis: right)
            for _ in 0..<ticks {
                tick += 1
                if let action = menu.update(attitude: attitude, screenRight: right, screenUp: up, time: Double(tick) / 60) {
                    actions.append(action)
                }
            }
        }
    }
}
