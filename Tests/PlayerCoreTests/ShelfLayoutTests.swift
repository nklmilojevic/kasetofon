import Testing
@testable import PlayerCore

@Suite struct ShelfLayoutMapping {
    func grid(_ layout: ShelfLayout) -> [[Int?]] {
        let columns = layout.slotCount / layout.rows
        return (0..<layout.rows).map { row in (0..<columns).map { layout.itemIndex(forSlot: $0 * layout.rows + row) } }
    }

    @Test func oneRowIsUnchanged() {
        let layout = ShelfLayout(rows: 1, columns: 4, count: 6)
        #expect(layout.slotCount == 6)
        #expect((0..<6).map { layout.itemIndex(forSlot: $0) } == [0, 1, 2, 3, 4, 5])
    }

    @Test func shortShelvesDoNotReserveEmptyRows() {
        #expect(ShelfLayout(rows: 3, columns: 7, count: 5).rows == 1)
        #expect(ShelfLayout(rows: 3, columns: 7, count: 8).rows == 2)
        #expect(ShelfLayout(rows: 3, columns: 7, count: 0).rows == 1)
    }

    @Test func fillsRowsBeforeScrolling() {
        #expect(grid(ShelfLayout(rows: 2, columns: 4, count: 6)) == [[0, 1, 2, 3], [4, 5, nil, nil]])
    }

    @Test func laterScreenfulsContinueInReadingOrder() {
        #expect(grid(ShelfLayout(rows: 2, columns: 3, count: 14)) == [
            [0, 1, 2, 6, 7, 8, 12, 13],
            [3, 4, 5, 9, 10, 11, nil, nil],
        ])
    }

    @Test func everyItemAppearsExactlyOnce() {
        for rows in 1...3 {
            for columns in 1...7 {
                for count in 0...40 {
                    let layout = ShelfLayout(rows: rows, columns: columns, count: count)
                    let shown = (0..<layout.slotCount).compactMap { layout.itemIndex(forSlot: $0) }
                    #expect(shown.sorted() == Array(0..<count), "rows \(rows) columns \(columns) count \(count)")
                }
            }
        }
    }
}
