@testable import PFile
import Foundation
import simd
import Testing

@MainActor
struct HeadGestureMenuTests {
    @Test("左右どちらの横向きでも、頭の傾きで開き、視線を留めた項目を操作できる")
    func tiltToOpenAndDwellToSelectInEitherLandscapeOrientation() {
        let orientations: [(right: SIMD3<Double>, up: SIMD3<Double>)] = [
            ([0, -1, 0], [1, 0, 0]),
            ([0, 1, 0], [-1, 0, 0])
        ]
        for (index, axes) in orientations.enumerated() {
            let menu = HeadGestureMenu()
            var actions: [HeadGestureMenu.Action] = []
            var tick = 0

            func send(_ attitude: simd_quatd, ticks: Int = 1) {
                for _ in 0..<ticks {
                    if let action = menu.update(
                        attitude: attitude, screenRight: axes.right, screenUp: axes.up,
                        time: Double(tick) / 100
                    ) {
                        actions.append(action)
                    }
                    tick += 1
                }
            }

            let neutral = simd_quatd(angle: .pi / 2, axis: axes.right)
            let roll = simd_quatd(angle: (index == 0 ? 24 : -24) * .pi / 180, axis: [0, 0, 1])
            let lookDown = simd_quatd(angle: -6 * .pi / 180, axis: axes.right)
            send(neutral)
            send(neutral * roll, ticks: 91)
            #expect(menu.presentation == nil)
            send(neutral * roll, ticks: 11)
            #expect(menu.presentation != nil)
            #expect(menu.presentation?.highlightedAction == nil)

            send(neutral * lookDown * roll, ticks: 400)
            #expect(menu.presentation?.cursor == .zero)
            #expect(menu.presentation?.highlightedAction == nil)
            #expect(actions.isEmpty)

            send(neutral * lookDown)
            #expect(simd_length(menu.presentation?.cursor ?? [1, 1]) < 1e-9)
            let lookRight = simd_quatd(angle: -7.5 * .pi / 180, axis: axes.up)
            let upperRight = neutral * lookRight
            send(upperRight, ticks: 150)
            #expect(menu.presentation?.highlightedAction == .forward)
            #expect(actions.isEmpty)
            send(upperRight)
            #expect(actions == [.forward])
            send(upperRight, ticks: 150)
            #expect(actions == [.forward, .forward])

            let lookFarRight = simd_quatd(angle: -.pi / 3, axis: axes.up)
            send(neutral * lookFarRight, ticks: 500)
            #expect(menu.presentation != nil)
            #expect(menu.presentation?.highlightedAction == nil)
            #expect(actions == [.forward, .forward])
            send(neutral * lookFarRight)
            #expect(menu.presentation == nil)

            send(neutral)
            send(neutral * roll, ticks: 102)
            #expect(menu.presentation != nil)
            send(neutral * lookDown)
            send(neutral, ticks: 150)
            #expect(menu.presentation?.highlightedAction == .togglePlayback)
            #expect(actions == [.forward, .forward])
            send(neutral, ticks: 151)
            #expect(actions == [.forward, .forward, .togglePlayback])
            #expect(menu.presentation == nil)

            menu.reset()
            let lookingUp = simd_quatd(angle: 2 * .pi / 3, axis: axes.right)
            send(lookingUp)
            for step in 1...100 {
                let turn = simd_quatd(angle: Double(step) / 100 * .pi / 3, axis: [0, 0, 1])
                send(turn * lookingUp)
                #expect(menu.presentation == nil)
            }
            let turned = simd_quatd(angle: .pi / 3, axis: [0, 0, 1]) * lookingUp
            send(turned, ticks: 200)
            #expect(menu.presentation == nil)
            #expect(actions == [.forward, .forward, .togglePlayback])

            menu.reset()
            let reclined = simd_quatd(angle: 3 * .pi / 4, axis: axes.right)
            send(reclined)
            for step in 1...50 {
                let turn = simd_quatd(angle: Double(step) / 50 * .pi / 6, axis: axes.up)
                send(reclined * turn)
            }
            let lookedAside = reclined * simd_quatd(angle: .pi / 6, axis: axes.up)
            send(lookedAside, ticks: 200)
            #expect(menu.presentation == nil)
            #expect(actions == [.forward, .forward, .togglePlayback])

            menu.reset()
            send(neutral)
            send(neutral * roll, ticks: 102)
            send(neutral)
            send(neutral * lookDown, ticks: 291)
            #expect(menu.presentation?.highlightedAction == .closeVideo)
            #expect(abs((menu.presentation?.dwellProgress ?? 0) - 2.9 / 3) < 1e-9)
            #expect(actions == [.forward, .forward, .togglePlayback])
            send(neutral * lookDown, ticks: 10)
            #expect(actions == [.forward, .forward, .togglePlayback, .closeVideo])
            #expect(menu.presentation == nil)
            send(neutral * lookDown, ticks: 150)
            #expect(actions == [.forward, .forward, .togglePlayback, .closeVideo])

            menu.reset()
            send(neutral)
            send(neutral * roll, ticks: 101)
            #expect(menu.presentation != nil)
            send(neutral * roll, ticks: 400)
            #expect(menu.presentation != nil)
            send(neutral)
            send(neutral, ticks: 490)
            #expect(menu.presentation != nil)
            #expect(menu.presentation?.highlightedAction == nil)
            send(neutral, ticks: 9)
            #expect(menu.presentation != nil)
            send(neutral, ticks: 2)
            #expect(menu.presentation == nil)
            #expect(actions == [.forward, .forward, .togglePlayback, .closeVideo])
        }
    }
}
