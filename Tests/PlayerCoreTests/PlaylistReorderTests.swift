import Foundation
import Testing
@testable import PlayerCore

@Suite struct PlaylistReorderTests {
    @Test func applyMovesSingleAndContiguousRanges() {
        let items = ["A", "B", "C", "D", "E"]
        #expect(PlaylistReorder.apply(items, move: ReorderMove(rangeStart: 1, rangeLength: 1, insertBefore: 4)) == ["A", "C", "D", "B", "E"])
        #expect(PlaylistReorder.apply(items, move: ReorderMove(rangeStart: 3, rangeLength: 1, insertBefore: 1)) == ["A", "D", "B", "C", "E"])
        #expect(PlaylistReorder.apply(items, move: ReorderMove(rangeStart: 4, rangeLength: 1, insertBefore: 0)) == ["E", "A", "B", "C", "D"])
        #expect(PlaylistReorder.apply(items, move: ReorderMove(rangeStart: 0, rangeLength: 2, insertBefore: 5)) == ["C", "D", "E", "A", "B"])
    }

    @Test func applyRejectsNoOpsAndOutOfBounds() {
        let items = ["A", "B", "C", "D"]
        #expect(PlaylistReorder.apply(items, move: ReorderMove(rangeStart: 1, rangeLength: 2, insertBefore: 1)) == nil)
        #expect(PlaylistReorder.apply(items, move: ReorderMove(rangeStart: 1, rangeLength: 2, insertBefore: 2)) == nil)
        #expect(PlaylistReorder.apply(items, move: ReorderMove(rangeStart: 1, rangeLength: 2, insertBefore: 3)) == nil)
        #expect(PlaylistReorder.apply(items, move: ReorderMove(rangeStart: 0, rangeLength: 0, insertBefore: 2)) == nil)
        #expect(PlaylistReorder.apply(items, move: ReorderMove(rangeStart: -1, rangeLength: 1, insertBefore: 2)) == nil)
        #expect(PlaylistReorder.apply(items, move: ReorderMove(rangeStart: 3, rangeLength: 2, insertBefore: 0)) == nil)
        #expect(PlaylistReorder.apply(items, move: ReorderMove(rangeStart: 0, rangeLength: 1, insertBefore: -1)) == nil)
        #expect(PlaylistReorder.apply(items, move: ReorderMove(rangeStart: 0, rangeLength: 1, insertBefore: 5)) == nil)
        #expect(PlaylistReorder.apply([String](), move: ReorderMove(rangeStart: 0, rangeLength: 1, insertBefore: 0)) == nil)
    }

    @Test func planProducesOneMoveForContiguousSelections() throws {
        let items = ["A", "B", "C", "D", "E"]
        let down = try #require(PlaylistReorder.plan(items, moving: IndexSet(1...2), insertBefore: 5))
        #expect(down.moves == [ReorderMove(rangeStart: 1, rangeLength: 2, insertBefore: 5)])
        #expect(down.result == ["A", "D", "E", "B", "C"])

        let up = try #require(PlaylistReorder.plan(items, moving: IndexSet(3...4), insertBefore: 0))
        #expect(up.moves == [ReorderMove(rangeStart: 3, rangeLength: 2, insertBefore: 0)])
        #expect(up.result == ["D", "E", "A", "B", "C"])

        #expect(PlaylistReorder.plan(items, moving: IndexSet(1...2), insertBefore: 1) == nil)
        #expect(PlaylistReorder.plan(items, moving: IndexSet(1...2), insertBefore: 2) == nil)
        #expect(PlaylistReorder.plan(items, moving: IndexSet(1...2), insertBefore: 3) == nil)
    }

    @Test func planHandlesNonContiguousSelections() throws {
        let items = ["A", "B", "C", "D"]
        let plan = try #require(PlaylistReorder.plan(items, moving: IndexSet([0, 3]), insertBefore: 2))
        #expect(plan.result == ["B", "A", "D", "C"])
        var replayed = items
        for move in plan.moves {
            replayed = try #require(PlaylistReorder.apply(replayed, move: move))
        }
        #expect(replayed == plan.result)

        let anchored = try #require(PlaylistReorder.plan(["A", "B", "C", "D", "E"], moving: IndexSet([0, 1, 4]), insertBefore: 1))
        #expect(anchored.moves == [ReorderMove(rangeStart: 4, rangeLength: 1, insertBefore: 2)])
        #expect(anchored.result == ["A", "B", "E", "C", "D"])
    }

    @Test func planRejectsInvalidInputs() {
        let items = ["A", "B", "C"]
        #expect(PlaylistReorder.plan(items, moving: IndexSet(), insertBefore: 0) == nil)
        #expect(PlaylistReorder.plan(items, moving: IndexSet(integer: 0), insertBefore: -1) == nil)
        #expect(PlaylistReorder.plan(items, moving: IndexSet(integer: 0), insertBefore: 4) == nil)
        #expect(PlaylistReorder.plan(items, moving: IndexSet(integer: 3), insertBefore: 0) == nil)
    }

    @Test func planMatchesReferenceReorderAcrossAllSubsetsAndDestinations() throws {
        let items = Array(0..<6)
        for mask in 1..<(1 << items.count) {
            var indices = IndexSet()
            for bit in 0..<items.count where (mask & (1 << bit)) != 0 {
                indices.insert(bit)
            }
            for destination in 0...items.count {
                let beforeCount = destination - indices.count(in: 0..<destination)
                let unselected = items.filter { !indices.contains($0) }
                let selected = items.filter { indices.contains($0) }
                let expected = Array(unselected[..<beforeCount]) + selected + Array(unselected[beforeCount...])

                let planned = PlaylistReorder.plan(items, moving: indices, insertBefore: destination)
                if expected == items {
                    #expect(planned == nil, "mask=\(mask) dest=\(destination)")
                } else {
                    let plan = try #require(planned, "mask=\(mask) dest=\(destination)")
                    #expect(plan.result == expected, "mask=\(mask) dest=\(destination)")
                    var replayed = items
                    for move in plan.moves {
                        replayed = try #require(PlaylistReorder.apply(replayed, move: move), "mask=\(mask) dest=\(destination)")
                    }
                    #expect(replayed == expected, "mask=\(mask) dest=\(destination)")
                }
            }
        }
    }
}
