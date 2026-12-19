import Foundation
import PicoVimPresentation
import Testing

@testable import PicoVimCore

struct WindowMotionTests {
    private func split(_ grid: Int, _ row: Int, _ column: Int, _ width: Int, _ height: Int) -> Frame.GridPlacement {
        Frame.GridPlacement(
            grid: grid, row: row, column: column, width: width, height: height, mouse: true, floating: false)
    }

    @Test func aWindowThatShrinksForANewSplitEasesIntoPlace() throws {
        let old = [split(2, 0, 0, 80, 22)]
        let new = [split(3, 0, 0, 40, 22), split(2, 0, 41, 39, 22)]
        let motion = try #require(WindowMotion.between(old, new, current: nil, at: 10))
        #expect(motion.moves.map(\.grid) == [2])
        #expect(motion.box(of: 2, at: 10) == WindowMotion.Box(row: 0, column: 0, width: 80, height: 22))
        let middle = try #require(motion.box(of: 2, at: 10 + WindowMotion.duration / 2))
        #expect(middle.column > 20 && middle.column < 41 && middle.width < 80 && middle.width > 39)
        #expect(motion.box(of: 2, at: 11) == WindowMotion.Box(row: 0, column: 41, width: 39, height: 22))
        #expect(motion.box(of: 3, at: 10) == nil)
        #expect(!motion.finished(at: 10.1) && motion.finished(at: 10.2))
    }

    @Test func floatsMessagesAndUnchangedLayoutsDoNotAnimate() {
        let window = split(2, 0, 0, 80, 22)
        var float = Frame.GridPlacement(grid: 4, row: 3, column: 3, width: 10, height: 4, mouse: true, floating: true)
        var message = Frame.GridPlacement(
            grid: 5, row: 20, column: 0, width: 80, height: 24, mouse: true, floating: false)
        message.message = true
        let moved = [window, float, message]
        float = Frame.GridPlacement(grid: 4, row: 9, column: 9, width: 10, height: 4, mouse: true, floating: true)
        message = Frame.GridPlacement(grid: 5, row: 15, column: 0, width: 80, height: 24, mouse: true, floating: false)
        message.message = true
        #expect(WindowMotion.between(moved, [window, float, message], current: nil, at: 0) == nil)
        // A tab switch shows other windows: nothing in both moved.
        #expect(WindowMotion.between([window], [split(7, 0, 0, 40, 22)], current: nil, at: 0) == nil)
    }

    @Test func aChangeMidAnimationStartsFromWhereTheWindowIs() throws {
        let first = try #require(
            WindowMotion.between([split(2, 0, 0, 80, 22)], [split(2, 0, 41, 39, 22)], current: nil, at: 0))
        let halfway = try #require(first.box(of: 2, at: WindowMotion.duration / 2))
        let second = try #require(
            WindowMotion.between(
                [split(2, 0, 41, 39, 22)], [split(2, 0, 0, 80, 22)], current: first, at: WindowMotion.duration / 2))
        #expect(second.box(of: 2, at: WindowMotion.duration / 2) == halfway)
    }
}
