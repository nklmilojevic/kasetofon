public struct ShelfLayout: Equatable, Sendable {
    public var rows: Int
    public var columns: Int
    public var count: Int

    public init(rows: Int, columns: Int, count: Int) {
        self.columns = max(1, columns)
        self.count = max(0, count)
        let needed = (self.count + self.columns - 1) / self.columns
        self.rows = max(1, min(rows, needed))
    }

    private var pageSize: Int { rows * columns }

    public var slotCount: Int {
        guard rows > 1 else { return count }
        let fullPages = count / pageSize
        let remainder = count % pageSize
        return (fullPages * columns + min(columns, remainder)) * rows
    }

    public func itemIndex(forSlot slot: Int) -> Int? {
        guard rows > 1 else { return slot < count ? slot : nil }
        let column = slot / rows
        let row = slot % rows
        let index = (column / columns) * pageSize + row * columns + column % columns
        return index < count ? index : nil
    }
}
