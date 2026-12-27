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
        #expect(input.menu.presentation?.highlightedAction == (inList ? .closeMenu : nil))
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
        let action: HeadGestureMenu.Action = inList ? .exitStereo : .brightnessDown
        #expect(input.menu.presentation?.highlightedAction == action)
        input.expectSettledSelection(x: 9, y: 0, action: action, dwellTicks: inList ? 120 : 60)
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
        #expect(input.menu.presentation?.highlightedAction == nil)
        let elapsedTicks = Int((initialProgress * 300).rounded()) + 240
        input.hold(x: 0, y: -6, ticks: 300 - elapsedTicks - 1)
        #expect(input.actions.isEmpty)
        #expect(abs(try #require(input.menu.presentation).cursor.y) < 0.05)
        input.hold(x: 0, y: -6, ticks: 1)
        input.hold(x: 0, y: -6, ticks: 125)
        #expect(input.actions.isEmpty && input.menu.presentation == nil)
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
            (-8.52, 0, .volumeDown, 60), (8.52, 0, .brightnessDown, 60),
            (-8.52, -3.36, .closeMenu, 120), (8.52, -3.36, .showList, 120),
            (-8.52, -6.72, .seek, 120), (0, -6.72, .seek, 120), (8.52, -6.72, .seek, 120),
            (0, 10.2, .exitStereo, 120)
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
            if action == .seek && x == 0 {
                input.hold(x: x, y: y, ticks: 320)
                #expect(input.actions.isEmpty && input.menu.presentation == nil)
            } else {
                input.expectSettledSelection(x: x, y: y, action: action, dwellTicks: ticks)
            }
        }
    }

    @Test("開いた直後に4.5度を超えて向けた項目を決定時間の境界で選べる", arguments: [5.2, -5.2])
    func selectingBeyondSettlingRadius(pitch: Double) {
        let input = MenuInput()
        input.openMenu()
        if pitch < 0 { input.hold(x: 0, y: 0, ticks: 24) }
        let dwellTicks = pitch > 0 ? 90 : 120
        let action: HeadGestureMenu.Action = pitch > 0 ? .togglePlayback : .seek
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
            #expect(input.menu.presentation?.highlightedAction == nil)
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
        input.hold(x: 7.8, y: 3.5, ticks: 65)
        #expect(input.actions == [.brightnessDown])
        input.move(y: 0, ticks: 12)
        input.hold(x: 0, y: 0, ticks: 300)
        #expect(input.menu.presentation == nil)
        #expect(input.actions == [.brightnessDown])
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
        #expect(presentation.highlightedAction == nil)
        #expect(abs(presentation.cursor.y) < 0.05)
        input.hold(x: 0, y: -drop, ticks: 140)
        #expect(input.actions.isEmpty)
        input.hold(x: 0, y: -drop, ticks: 180)
        #expect(input.actions.isEmpty && input.menu.presentation == nil)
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
        #expect(presentation.highlightedAction == nil)
        #expect(abs(presentation.cursor.y) < 0.05)
        input.hold(x: 0, y: 0, ticks: 140)
        #expect(input.actions.isEmpty)
    }

    @Test("開いた直後に上段を見直しても中央を取り直さず、そのまま決定できる", arguments: [5.6, 5.76], [-2.0, -5.76])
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

    @Test("安定判定の直前に上段へ入り、中央へ戻ると決定時間の境界で閉じる", arguments: [false, true])
    func enteringTheTopTakesPriorityOverRecentering(inList: Bool) {
        let input = MenuInput()
        if inList {
            input.menu.showList(inheritingCenter: false)
            input.hold(x: 0, y: 0, ticks: 30)
        }
        input.openMenu()
        input.hold(x: 0, y: 2.1, ticks: 24)
        input.hold(x: 0, y: 5.76, ticks: 1)
        #expect(input.menu.presentation?.highlightedAction == (inList ? .parentFolder : .togglePlayback))
        input.hold(x: 0, y: 0, ticks: inList ? 120 : 300)
        #expect(input.actions.isEmpty && input.menu.presentation != nil)
        #expect(input.menu.presentation?.highlightedAction == (inList ? .closeMenu : nil))
        input.hold(x: 0, y: 0, ticks: 1)
        if inList {
            #expect(input.actions == [.closeMenu] && input.menu.mode == .list)
        } else {
            #expect(input.actions.isEmpty && input.menu.presentation == nil)
        }
    }

    @Test("一覧メニューの無効な項目と空白を通算5秒見続けると一覧に戻る")
    func disabledItemAndEmptySpaceShareTimeout() {
        let input = MenuInput()
        input.menu.showList(inheritingCenter: false)
        input.menu.setListActions(disabled: [], menuDisabled: [.resumeVideo], showsTabs: false)
        input.hold(x: 0, y: 0, ticks: 30)
        input.openMenu()
        input.hold(x: -7.8, y: 0, ticks: 181)
        #expect(input.menu.mode == .listMenu && input.menu.presentation?.highlightedAction == nil)
        input.hold(x: -7.8, y: -5.76, ticks: 119)
        #expect(input.menu.mode == .listMenu && input.actions.isEmpty)
        input.hold(x: -7.8, y: -5.76, ticks: 1)
        #expect(input.menu.mode == .list && input.actions.isEmpty)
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
            #expect(input.menu.presentation?.highlightedAction == nil)
        }
        #expect(input.actions.isEmpty)
        sample(remainingTicks)
        #expect(input.actions.isEmpty && input.menu.presentation == nil)
    }

    @Test(
        "座位・横向き・仰向けで、2回のうなずきから頭の動きだけで17項目を操作できる",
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
                        #expect(actions.isEmpty, "\(scenario)でも動画の操作は実行しない")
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
        let items: [(Action, Double, Double, Double, Int, Bool)] = [
            (.previousVideo, -0.71, 0.56, 0.42, 90, false),
            (.togglePlayback, 0, 0.56, 0.42, 90, false),
            (.nextVideo, 0.71, 0.56, 0.42, 90, false),
            (.volumeUp, -0.71, 0.28, 0.42, 60, true),
            (.volumeDown, -0.71, 0, 0.42, 60, true),
            (.brightnessUp, 0.71, 0.28, 0.42, 60, true),
            (.brightnessDown, 0.71, 0, 0.42, 60, true),
            (.closeMenu, -0.71, -0.28, 0.42, 120, false),
            (.showList, 0.71, -0.28, 0.42, 120, false),
            (.seek, 0, -0.56, 1.84, 120, false),
            (.exitStereo, 0, 0.85, 0.42, 120, false),
            (.zoomOut, -0.71, 0.9, 0.42, 60, true),
            (.zoomIn, 0.71, 0.9, 0.42, 60, true),
            (.backward60, -0.76, -0.84, 0.32, 60, true),
            (.backward10, -0.42, -0.84, 0.32, 60, true),
            (.forward10, 0.42, -0.84, 0.32, 60, true),
            (.forward60, 0.76, -0.84, 0.32, 60, true)
        ]
        #expect(HeadGestureMenu.items.count == items.count)
        for (action, x, y, width, dwellTicks, repeats) in items {
            let bounds = try #require(HeadGestureMenu.items.first { $0.action == action }?.bounds)
            #expect(abs(bounds.midX - x) < 1e-9)
            #expect(abs(bounds.midY - y) < 1e-9)
            #expect(abs(bounds.width - width) < 1e-9)
            #expect(abs(bounds.height - (action == .seek ? 0.28 : 0.26)) < 1e-9)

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
            } else if action == .seek {
                #expect(menu.presentation?.highlightedAction == .seek)
            } else {
                #expect(menu.presentation == nil)
            }
        }

        menu.disabledActions = [.previousVideo, .nextVideo]
        for x in [-7.8, 7.8] {
            try openAndCenter()
            let elapsed = Int((try #require(menu.presentation?.dwellProgress) * 300).rounded())
            hold([x, 5.76, 0], ticks: 299 - elapsed)
            #expect(menu.presentation != nil)
            #expect(menu.presentation?.highlightedAction == nil)
            hold(pointing)
            #expect(menu.presentation == nil)
            #expect(actions.isEmpty)
        }

        try openAndCenter()
        let elapsed = Int((try #require(menu.presentation?.dwellProgress) * 300).rounded())
        hold([60, 0, 0], ticks: 299 - elapsed)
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
                hold([8.52, 8.1 + wobble, 0])
                #expect(menu.presentation?.highlightedAction == .nextVideo)
            }
            #expect(actions.isEmpty, "揺れがあっても1.5秒より前には決定しない")
            hold([8.52, 8.1 + amplitude, 0])
            #expect(actions == [.nextVideo], "開いてすぐ向けた項目を1.5秒で決定する")
        }

        for drop in [1.0, 2.0] {
            reset()
            nod()
            nod(returnFraction: (10 - drop) / 10)
            #expect(menu.presentation?.highlightedAction == nil)
            let elapsedTicks = Int(((try #require(menu.presentation?.dwellProgress)) * 300).rounded())
            hold([0, -drop, 0], ticks: 294 - elapsedTicks)
            #expect(menu.presentation?.highlightedAction == nil)
            #expect(actions.isEmpty, "開いて一度も中央から外れなければ4.9秒では閉じない")
            hold([0, -drop, 0], ticks: 6)
            #expect(actions.isEmpty && menu.presentation == nil, "中央で5秒経過して閉じる")
        }

        reset()
        nod()
        nod(returnFraction: 0.6)
        #expect(menu.presentation != nil)
        hold(.zero)
        hold([7.8, 0, 0])
        hold(.zero, ticks: 300)
        #expect(actions.isEmpty && menu.presentation != nil, "開いた直後に横へ向いても中央では5秒必要")
        hold(.zero)
        #expect(actions.isEmpty && menu.presentation == nil)

        for count in [2, 3, 5] {
            reset()
            for _ in 0..<(count - 1) { nod(halfTicks: 24) }
            nod(depth: 15, halfTicks: 24, returnFraction: 0.6)
            #expect(menu.presentation?.highlightedAction == .seek)
            #expect(menu.presentation?.dwellProgress == 0)
            hold(pointing, ticks: 10)
            #expect(menu.presentation?.dwellProgress == 0, "\(count)回目のうなずきから戻る間は数えない")
            hold(pointing, ticks: 150)
            #expect(actions.isEmpty && menu.presentation?.highlightedAction == .seek)
            hold(pointing, ticks: 180)
            #expect(actions.isEmpty && menu.presentation == nil)
        }
    }

    @Test("シークバーは横の動きが止まってから2秒で決定し、同じ位置では繰り返さない")
    func seekAfterHoldingStill() throws {
        let input = MenuInput()
        input.openMenu()
        input.move(y: -6.72, ticks: 18)
        for x in [-8.0, 8.0, -6.0, 0.0] {
            input.move(x: x, y: -6.72, ticks: 80)
            #expect(input.actions.isEmpty)
        }
        input.hold(x: 2, y: -6.72, ticks: 1)
        input.hold(x: 3, y: -5.5, ticks: 119)
        #expect(input.actions.isEmpty)
        input.hold(x: 3, y: -8, ticks: 1)
        #expect(input.actions == [.seek])
        #expect(abs(try #require(input.menu.presentation?.seekFraction) - 0.65625) < 1e-9)
        input.hold(x: 3, y: -6.72, ticks: 150)
        #expect(input.actions == [.seek])
        for (x, fraction) in [(-10.0, 0.0), (10.0, 1.0)] {
            let count = input.actions.count
            input.hold(x: x, y: -6.72, ticks: 1)
            input.hold(x: x * 1.5, y: -6.72, ticks: 119)
            #expect(input.actions.count == count)
            input.hold(x: x, y: -6.72, ticks: 1)
            #expect(input.actions.count == count + 1)
            #expect(input.menu.presentation?.seekFraction == fraction)
        }
        input.hold(x: 10, y: -6.72, ticks: 299)
        #expect(input.menu.presentation != nil)
        input.hold(x: 10, y: -6.72, ticks: 1)
        #expect(input.menu.presentation == nil)
        #expect(input.actions == [.seek, .seek, .seek])

        let reentry = MenuInput()
        reentry.openMenu()
        reentry.hold(x: 0, y: 0, ticks: 24)
        reentry.hold(x: 0, y: -6.72, ticks: 121)
        reentry.move(y: 0, ticks: 18)
        reentry.move(y: -6.72, ticks: 18)
        reentry.hold(x: 0, y: -6.72, ticks: 120)
        #expect(reentry.actions == [.seek, .seek])

        for x in [0.0, 4.5, 4.51] {
            let landing = MenuInput()
            landing.hold(x: 0, y: 0, ticks: 30)
            landing.move(y: -10, ticks: 18)
            landing.move(y: 0, ticks: 18)
            landing.move(y: -15, ticks: 18)
            landing.hold(x: x, y: -5.5, ticks: 1)
            #expect(landing.menu.presentation?.dwellProgress == 0)
            if x > 4.5 {
                landing.expectSettledSelection(x: x, y: -5.5, action: .seek, dwellTicks: 120)
                continue
            }
            landing.hold(x: x, y: -5.5, ticks: 24)
            landing.hold(x: x, y: -5.5, ticks: 299)
            #expect(landing.menu.presentation != nil && landing.actions.isEmpty)
            landing.hold(x: x, y: -5.5, ticks: 1)
            #expect(landing.menu.presentation == nil && landing.actions.isEmpty)
        }

        let moving = MenuInput()
        moving.hold(x: 0, y: 0, ticks: 30)
        moving.move(y: -10, ticks: 18)
        moving.move(y: 0, ticks: 18)
        moving.move(y: -15, ticks: 18)
        moving.move(y: -5.5, ticks: 18)
        moving.hold(x: 0, y: -5.5, ticks: 60)
        moving.hold(x: 1.5, y: -5.5, ticks: 130)
        #expect(moving.actions.isEmpty)
        moving.hold(x: 1.51, y: -5.5, ticks: 120)
        #expect(moving.actions.isEmpty)
        moving.hold(x: 1.51, y: -5.5, ticks: 1)
        #expect(moving.actions == [.seek])
    }

    @Test("読み込みや着地のずれをまたいでも、バーを意図して向けたときだけシークする")
    func seekRequiresIntentAfterOpening() {
        func landing(_ y: Double, x: Double = 0, disabled: Bool = false, interrupted: Bool = false) -> MenuInput {
            let input = MenuInput()
            if disabled { input.menu.disabledActions = [.seek] }
            input.hold(x: 0, y: 0, ticks: 30)
            input.move(y: -10, ticks: 18)
            input.move(y: 0, ticks: 18)
            input.move(y: -15, ticks: 18)
            input.move(y: -7, ticks: 18)
            #expect(input.menu.presentation != nil)
            if interrupted { input.skipSamples(36) }
            input.hold(x: x, y: y, ticks: 1)
            return input
        }

        let crossing = landing(-6, x: 4)
        crossing.hold(x: 4, y: -6, ticks: 180)
        #expect(crossing.menu.presentation?.isSeekLocked == true && crossing.actions.isEmpty)
        crossing.hold(x: 4.55, y: -6, ticks: 143)
        #expect(crossing.menu.presentation?.isSeekLocked == true && crossing.actions.isEmpty)
        crossing.hold(x: 4.55, y: -6, ticks: 7)
        #expect(crossing.menu.presentation == nil && crossing.actions.isEmpty)

        let wobble = landing(-6, x: 4.3)
        wobble.hold(x: 4.3, y: -6, ticks: 150)
        #expect(wobble.menu.presentation?.isSeekLocked == true && wobble.actions.isEmpty)
        for _ in 0..<14 {
            wobble.move(x: 4.6, y: -6, ticks: 6)
            wobble.move(x: 4, y: -6, ticks: 6)
            #expect(wobble.menu.presentation?.isSeekLocked == true && wobble.actions.isEmpty)
        }
        wobble.move(x: 4.6, y: -6, ticks: 6)
        wobble.move(x: 4, y: -6, ticks: 6)
        #expect(wobble.menu.presentation == nil && wobble.actions.isEmpty)

        let unlocking = landing(-6, x: 4)
        unlocking.hold(x: 4, y: -6, ticks: 180)
        #expect(unlocking.menu.presentation?.isSeekLocked == true && unlocking.actions.isEmpty)
        unlocking.hold(x: 5.6, y: -6, ticks: 1)
        #expect(unlocking.menu.presentation?.isSeekLocked == false && unlocking.actions.isEmpty)
        unlocking.hold(x: 5.6, y: -6, ticks: 119)
        #expect(unlocking.menu.presentation?.isSeekLocked == false && unlocking.actions.isEmpty)
        unlocking.hold(x: 5.6, y: -6, ticks: 1)
        #expect(unlocking.actions == [.seek])

        for movesSideways in [false, true] {
            let input = landing(-5.5, disabled: true)
            input.hold(x: 0, y: -5.5, ticks: 96)
            #expect(input.menu.presentation != nil && input.menu.presentation?.highlightedAction == nil)
            input.menu.disabledActions = []
            input.hold(x: 0, y: -5.5, ticks: 150)
            #expect(input.menu.presentation?.highlightedAction == .seek && input.actions.isEmpty)
            if movesSideways {
                input.hold(x: 1.51, y: -5.5, ticks: 120)
                #expect(input.actions.isEmpty)
                input.hold(x: 1.51, y: -5.5, ticks: 1)
                #expect(input.actions == [.seek])
            } else {
                input.hold(x: 0, y: -5.5, ticks: 150)
                #expect(input.menu.presentation != nil && input.actions.isEmpty)
                input.hold(x: 0, y: -5.5, ticks: 1)
                #expect(input.menu.presentation == nil && input.actions.isEmpty)
            }
        }

        let gap = landing(-4.8)
        gap.hold(x: 0, y: -4.8, ticks: 42)
        #expect(gap.menu.presentation != nil && gap.menu.presentation?.highlightedAction == nil)
        gap.hold(x: 0, y: -5.4, ticks: 150)
        #expect(gap.menu.presentation?.highlightedAction == .seek && gap.actions.isEmpty)
        gap.hold(x: 0, y: -5.4, ticks: 151)
        #expect(gap.menu.presentation == nil && gap.actions.isEmpty)

        let interrupted = landing(-5.5, interrupted: true)
        interrupted.hold(x: 0, y: -5.5, ticks: 299)
        #expect(interrupted.menu.presentation?.highlightedAction == .seek && interrupted.actions.isEmpty)
        interrupted.hold(x: 0, y: -5.5, ticks: 1)
        #expect(interrupted.menu.presentation == nil && interrupted.actions.isEmpty)

        let deliberate = MenuInput()
        deliberate.openMenu()
        deliberate.hold(x: 0, y: 0, ticks: 30)
        deliberate.move(y: -14, ticks: 18)
        deliberate.move(y: -6.7, ticks: 18)
        deliberate.expectSettledSelection(x: 0, y: -6.7, action: .seek, dwellTicks: 120)

        for count in [3, 5] {
            let input = MenuInput()
            input.hold(x: 0, y: 0, ticks: 30)
            for _ in 0..<(count - 1) {
                input.move(y: -10, ticks: 18)
                input.move(y: 0, ticks: 18)
            }
            input.move(y: -15, ticks: 18)
            input.move(y: -6, ticks: 18)
            input.hold(x: 0, y: -6, ticks: 150)
            #expect(input.menu.presentation?.highlightedAction == .seek && input.actions.isEmpty)
            input.hold(x: 0, y: -6, ticks: 180)
            #expect(input.menu.presentation == nil && input.actions.isEmpty)
        }
    }

    @MainActor
    private final class MenuInput {
        let menu = HeadGestureMenu()
        private(set) var actions: [HeadGestureMenu.Action] = []
        private var pointing = SIMD2<Double>.zero
        private var tick = 0

        func skipSamples(_ ticks: Int) {
            tick += ticks
        }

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

    @Test
    func seekPreviewUntilConfirmation() {
        let input = MenuInput()
        input.hold(x: 0, y: 0, ticks: 30)
        input.move(y: -10, ticks: 18)
        input.move(y: 0, ticks: 18)
        input.move(y: -15, ticks: 18)
        input.move(y: -7, ticks: 18)
        input.hold(x: 4, y: -6, ticks: 1)
        #expect(input.menu.presentation?.seekFraction != nil)
        #expect(input.menu.presentation?.pendingSeekFraction == nil)
        input.hold(x: 4, y: -6, ticks: 180)
        #expect(input.menu.presentation?.isSeekLocked == true)
        #expect(input.menu.presentation?.pendingSeekFraction == nil)

        input.hold(x: 5.6, y: -6, ticks: 120)
        #expect(input.actions.isEmpty)
        #expect(input.menu.presentation?.pendingSeekFraction != nil)
        #expect(input.menu.presentation?.pendingSeekFraction == input.menu.presentation?.seekFraction)

        input.hold(x: 5.6, y: -6, ticks: 1)
        #expect(input.actions == [.seek])
        #expect(input.menu.presentation?.seekFraction != nil)
        #expect(input.menu.presentation?.pendingSeekFraction == nil)
        input.hold(x: 5.6, y: -6, ticks: 30)
        #expect(input.menu.presentation?.seekFraction != nil)
        #expect(input.menu.presentation?.pendingSeekFraction == nil)

        input.hold(x: 2, y: -6, ticks: 1)
        #expect(input.menu.presentation?.pendingSeekFraction != nil)
        #expect(input.menu.presentation?.pendingSeekFraction == input.menu.presentation?.seekFraction)
    }
}
