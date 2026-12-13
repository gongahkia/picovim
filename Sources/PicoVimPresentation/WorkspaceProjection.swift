import PicoVimCore

/// Immutable labels and indexes for one editor snapshot. Every file strip
/// reads the same array and selects its own window's buffer by handle.
package struct WorkspaceProjection: Sendable {
    package let state: EditorState
    package let tabs: [Tab]
    package let files: [EditorState.Buffer]
    package let fileIndex: [BufferID: Int]
    package let active: EditorState.Tabpage
    private let titles: [BufferID: String]
    private let displays: [BufferID: [WindowID]]

    package struct Tab: Sendable, Equatable {
        package let id: TabpageID
        package let title: String
        package let modified: Bool
    }

    package init?(_ state: EditorState) {
        guard let active = state.tabpages.first(where: { $0.id == state.currentTabpage }) else { return nil }
        self.active = active
        self.state = state
        files = state.listedBuffers
        fileIndex = Dictionary(
            files.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let titles = Self.labels(state.buffers)
        self.titles = titles
        let modified = Set(state.buffers.lazy.filter(\.modified).map(\.id))
        var visible: [BufferID: [WindowID]] = [:]
        tabs = state.tabpages.enumerated().map { offset, tab in
            for window in tab.windows { visible[window.buffer, default: []].append(window.id) }
            let buffer = tab.windows.first { $0.id == tab.currentWindow }?.buffer
            return Tab(
                id: tab.id, title: buffer.flatMap { titles[$0] } ?? "Workspace \(offset + 1)",
                modified: tab.windows.contains { modified.contains($0.buffer) })
        }
        displays = visible
    }

    package func title(for buffer: BufferID) -> String { titles[buffer] ?? "Buffer \(buffer.rawValue)" }

    package func closeRestriction(_ buffer: EditorState.Buffer, in window: WindowID) -> String? {
        guard buffer.listed, buffer.kind.isEmpty else { return "Use Neovim to close this special buffer." }
        if buffer.modified { return "Save the file before closing it." }
        if displays[buffer.id]?.contains(where: { $0 != window }) == true {
            return "File is displayed in another split or workspace."
        }
        return nil
    }

    private static func labels(_ buffers: [EditorState.Buffer]) -> [BufferID: String] {
        var result: [BufferID: String] = [:]
        var names: [String: [EditorState.Buffer]] = [:]
        for buffer in buffers {
            if buffer.kind == "terminal" {
                result[buffer.id] = "Terminal \(buffer.id.rawValue)"
            } else if let name = buffer.name.split(separator: "/").last {
                names[String(name), default: []].append(buffer)
            } else {
                result[buffer.id] = "[No Name] \(buffer.id.rawValue)"
            }
        }
        for (name, group) in names {
            if group.count == 1 {
                result[group[0].id] = name
                continue
            }
            // Include the parent for collisions. Handles disambiguate equal
            // parent names, different roots and canonically equivalent paths.
            let parents = group.map { $0.name.split(separator: "/").dropLast().last ?? "/" }
            let counts = Dictionary(grouping: parents, by: { $0 }).mapValues(\.count)
            for (buffer, parent) in zip(group, parents) {
                let suffix = counts[parent] == 1 ? "" : " #\(buffer.id.rawValue)"
                result[buffer.id] = "\(name) · \(parent)\(suffix)"
            }
        }
        return result
    }
}
