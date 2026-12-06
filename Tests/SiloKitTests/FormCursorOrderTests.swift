import Testing
@testable import SiloKit

@Suite("FormCursorOrder")
struct FormCursorOrderTests {

    @Test("Moving starts at the first option, then steps and stops at the ends")
    func next() {
        let ids = ["graphics", "sync", "avx"]
        #expect(FormCursorOrder.next(current: nil, in: ids, step: 1) == "graphics")
        #expect(FormCursorOrder.next(current: "graphics", in: ids, step: 1) == "sync")
        #expect(FormCursorOrder.next(current: "avx", in: ids, step: 1) == "avx")
        #expect(FormCursorOrder.next(current: "graphics", in: ids, step: -1) == "graphics")
        #expect(FormCursorOrder.next(current: "gone", in: ids, step: 1) == "graphics")
        #expect(FormCursorOrder.next(current: "sync", in: [], step: 1) == nil)
    }

    @Test("A picker's choices wrap round both ways")
    func cycle() {
        let choices = ["auto", "gptk", "dxmt"]
        #expect(FormCursorOrder.cycle(choices, from: "auto", step: 1) == "gptk")
        #expect(FormCursorOrder.cycle(choices, from: "dxmt", step: 1) == "auto")
        #expect(FormCursorOrder.cycle(choices, from: "auto", step: -1) == "dxmt")
        #expect(FormCursorOrder.cycle(choices, from: "unknown", step: 1) == "gptk")   // treated as the first
        #expect(FormCursorOrder.cycle([String](), from: "x", step: 1) == "x")
    }

    @MainActor
    @Test("The cursor walks registered options in on-screen order and changes the highlighted one")
    func cursor() {
        let cursor = GamepadFormCursor()
        var flipped = 0, stepped: [Int] = []
        cursor.register("b", .init { _ in flipped += 1 })
        cursor.register("a", .init { stepped.append($0) })
        cursor.setPosition("b", 200)
        cursor.setPosition("a", 100)
        cursor.activate()                       // nothing highlighted yet: highlights the first
        #expect(cursor.current == "a")
        cursor.adjust(-1)
        cursor.activate()
        #expect(stepped == [-1, 1])
        cursor.move(1)
        #expect(cursor.current == "b")
        cursor.activate()
        #expect(flipped == 1)
        cursor.unregister("b")
        #expect(cursor.current == nil)
    }

    @MainActor
    @Test("Closing a sheet clears the highlight but keeps the save action the next sheet just set")
    func resetKeepsSave() {
        let cursor = GamepadFormCursor()
        var saved = false
        cursor.register("detail.play", .init { _ in })
        cursor.setPosition("detail.play", 1)
        cursor.move(1)
        cursor.saveAction = { saved = true }     // the settings sheet opening as the details one closes
        cursor.reset()                           // the details sheet's onDismiss, a moment later
        #expect(cursor.current == nil)
        cursor.save()
        #expect(saved)
    }
}
