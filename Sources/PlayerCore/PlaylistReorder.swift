import Foundation

public struct ReorderMove: Sendable, Equatable {
    public var rangeStart: Int
    public var rangeLength: Int
    public var insertBefore: Int

    public init(rangeStart: Int, rangeLength: Int, insertBefore: Int) {
        self.rangeStart = rangeStart
        self.rangeLength = rangeLength
        self.insertBefore = insertBefore
    }
}

public enum PlaylistReorder {
    public static func apply<T>(_ items: [T], move: ReorderMove) -> [T]? {
        let start = move.rangeStart
        let length = move.rangeLength
        let destination = move.insertBefore
        guard length > 0,
              start >= 0,
              start + length <= items.count,
              destination >= 0,
              destination <= items.count,
              !(start...(start + length)).contains(destination)
        else { return nil }
        var result = items
        let slice = Array(result[start..<(start + length)])
        result.removeSubrange(start..<(start + length))
        let target = destination > start ? destination - length : destination
        result.insert(contentsOf: slice, at: target)
        return result
    }

    public static func plan<T>(_ items: [T], moving indices: IndexSet, insertBefore destination: Int) -> (moves: [ReorderMove], result: [T])? {
        guard !indices.isEmpty,
              destination >= 0,
              destination <= items.count,
              let last = indices.max(),
              last < items.count
        else { return nil }

        let runs = Array(indices.rangeView)
        var leftRuns: [Range<Int>] = []
        var rightRuns: [Range<Int>] = []
        var blockStart = destination
        var blockEnd = destination

        for run in runs {
            if run.upperBound < destination {
                leftRuns.append(run)
            } else if run.lowerBound > destination {
                rightRuns.append(run)
            } else {
                blockStart = run.lowerBound
                blockEnd = run.upperBound
            }
        }

        var moves: [ReorderMove] = []
        for run in leftRuns.reversed() {
            moves.append(ReorderMove(rangeStart: run.lowerBound, rangeLength: run.count, insertBefore: blockStart))
            blockStart -= run.count
        }
        for run in rightRuns {
            moves.append(ReorderMove(rangeStart: run.lowerBound, rangeLength: run.count, insertBefore: blockEnd))
            blockEnd += run.count
        }
        guard !moves.isEmpty else { return nil }

        var result = items
        for move in moves {
            guard let next = apply(result, move: move) else { return nil }
            result = next
        }
        return (moves, result)
    }
}
