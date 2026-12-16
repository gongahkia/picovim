import PicoVimCore

/// One step of the breadcrumb trail: a symbol and its siblings, which its
/// menu lists. Indices are into `SymbolOutline.symbols`.
package struct Crumb: Sendable, Equatable {
    package struct Entry: Sendable, Equatable {
        package let index: Int
        package let name: String
        package let kind: Int

        package init(index: Int, name: String, kind: Int) {
            self.index = index
            self.name = name
            self.kind = kind
        }
    }

    package let current: Entry
    package let siblings: [Entry]

    package init(current: Entry, siblings: [Entry]) {
        self.current = current
        self.siblings = siblings
    }
}

/// The Outline sidebar's tree: document symbols, which arrive flattened in
/// walk order with their depth, turned back into parents and children.
package struct SymbolOutline: Sendable, Equatable {
    package let symbols: [Symbol]
    /// Top-level symbols, then each symbol's children, by index.
    package let roots: [Int]
    private let childIndices: [[Int]]
    private let parents: [Int?]

    package init(_ symbols: [Symbol]) {
        self.symbols = symbols
        var roots: [Int] = []
        var children = Array(repeating: [Int](), count: symbols.count)
        var parents = [Int?](repeating: nil, count: symbols.count)
        // The open chain of ancestors; a symbol hangs under the deepest one
        // that is shallower than itself.
        var chain: [Int] = []
        for (index, symbol) in symbols.enumerated() {
            while let last = chain.last, symbols[last].depth >= symbol.depth { chain.removeLast() }
            if let parent = chain.last {
                children[parent].append(index)
                parents[index] = parent
            } else {
                roots.append(index)
            }
            chain.append(index)
        }
        self.roots = roots
        childIndices = children
        self.parents = parents
    }

    package func children(of index: Int) -> [Int] { childIndices[index] }

    package func parent(of index: Int) -> Int? { parents[index] }

    /// The innermost symbol whose lines contain `line` (0-based), or nil.
    package func innermost(containing line: Int) -> Int? {
        var best: Int?
        for (index, symbol) in symbols.enumerated() where symbol.firstLine <= line && line <= symbol.lastLine {
            if let current = best {
                let a = symbols[current]
                let narrower = symbol.lastLine - symbol.firstLine < a.lastLine - a.firstLine
                if symbol.depth > a.depth || (symbol.depth == a.depth && narrower) { best = index }
            } else {
                best = index
            }
        }
        return best
    }

    /// The symbols beside `index`: its parent's children, or the top level.
    package func siblings(of index: Int) -> [Int] {
        parents[index].map { childIndices[$0] } ?? roots
    }

    /// The breadcrumb trail at `line`: each symbol from the top level down
    /// to the innermost one around the line, with the symbols beside it.
    package func breadcrumbs(at line: Int) -> [Crumb] {
        guard let innermost = innermost(containing: line) else { return [] }
        return (ancestors(of: innermost) + [innermost]).map { index in
            Crumb(current: entry(index), siblings: siblings(of: index).map(entry))
        }
    }

    private func entry(_ index: Int) -> Crumb.Entry {
        Crumb.Entry(index: index, name: symbols[index].name, kind: symbols[index].kind)
    }

    /// From the top-level symbol down to the parent of `index`.
    package func ancestors(of index: Int) -> [Int] {
        var result: [Int] = []
        var next = parents[index]
        while let current = next {
            result.insert(current, at: 0)
            next = parents[current]
        }
        return result
    }
}
