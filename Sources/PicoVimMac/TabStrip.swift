import AppKit
import PicoVimCore
import PicoVimPresentation

@MainActor
final class TabStrip: NSView {
    var submit: (WorkspaceAction) -> Void = { _ in }
    private var projection: WorkspaceProjection?
    private var split: EditorState.Window?
    private var viewport = TabViewport()
    /// Buttons by workspace or buffer handle, so a tab keeps its view as
    /// neighbours open, close or move, and can animate in and out.
    private var buttons: [AnyHashable: TabButton] = [:]
    private var order: [AnyHashable] = []
    private let indicator = NSView()
    private var laidOutWidth: CGFloat?
    private var scroll: CGFloat = 0

    /// A tab being dragged to a new place. Places count across all tabs,
    /// so the strip can scroll under a drag resting at its edge.
    private struct Drag {
        let key: AnyHashable
        let item: TabButton
        /// Every tab in the order shown when the drag began.
        let keys: [AnyHashable]
        let start: Int
        var slot: Int
        /// The pointer's distance from the tab's left edge when it was picked up.
        let grab: CGFloat
        var pointer: CGPoint = .zero
        /// A file tab carried out of its strip, over the editor, and the
        /// picture of it that follows the pointer.
        var outside = false
        var ghost: NSView?
        var arranged: [AnyHashable] {
            var keys = keys.filter { $0 != key }
            keys.insert(key, at: min(slot, keys.count))
            return keys
        }
    }

    /// File strips only: a tab dragged out of the strip. Called with the
    /// pointer in window coordinates while it moves (`commit` false), at the
    /// drop (true), and with nil when it comes back. Returns whether a drop
    /// there does something.
    var dragOutside: ((_ buffer: BufferID, _ point: CGPoint?, _ commit: Bool) -> Bool)?

    /// Lights the strip as a drop target.
    var dropHighlighted = false {
        didSet {
            guard dropHighlighted != oldValue else { return }
            layer?.borderColor = NSColor.controlAccentColor.cgColor
            layer?.borderWidth = dropHighlighted ? 2 : 0
        }
    }
    private var drag: Drag?
    /// The order a drop asked for, shown until Neovim's order agrees (or a
    /// moment passes), so the tab does not jump back while the change travels.
    private var held: (order: [AnyHashable], until: Date)?

    /// Tab motion is short and skipped for Reduce Motion and live resizing.
    private var animates: Bool {
        window != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && window?.inLiveResize != true
            && laidOutWidth == bounds.width
    }
    private static let duration = 0.18

    /// The editor's background, opacity included. A translucent window has a
    /// clear background, which would leave the strip see-through.
    var canvas: NSColor? {
        didSet {
            guard canvas != oldValue else { return }
            needsDisplay = true
            for item in buttons.values { item.needsDisplay = true }
        }
    }
    private lazy var previous = tool("chevron.left", "Previous tabs", #selector(back))
    private lazy var next = tool("chevron.right", "Next tabs", #selector(forward))
    private lazy var create = tool("plus", "New Workspace", #selector(newWorkspace))

    override var isFlipped: Bool { true }

    private func tool(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
        let button = NSButton(
            image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(),
            target: self, action: action)
        button.isBordered = false
        button.controlSize = .small
        button.toolTip = label
        button.contentTintColor = .secondaryLabelColor
        addSubview(button)
        return button
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        indicator.wantsLayer = true
        indicator.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        indicator.isHidden = true
        addSubview(indicator)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        indicator.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
    }

    /// A view kept at the right end of a window's strip, such as the
    /// breadcrumbs; the tabs share out what is left.
    var trail: BreadcrumbBar? {
        didSet {
            guard trail !== oldValue else { return }
            if oldValue?.superview === self { oldValue?.removeFromSuperview() }
            if let trail { addSubview(trail) }
            needsLayout = true
        }
    }

    /// The split's file status at the far right, while the surface is on.
    var statusChange: ((FileStatusChange) -> Void)? {
        didSet {
            if statusChange == nil {
                fileStatus?.removeFromSuperview()
                fileStatus = nil
            } else if fileStatus == nil {
                let bar = FileStatusBar()
                bar.changed = { [weak self] in self?.statusChange?($0) }
                addSubview(bar)
                fileStatus = bar
            }
            needsLayout = true
        }
    }
    private var fileStatus: FileStatusBar?

    /// The split's buffer's status, when it is a loaded file.
    private var splitBuffer: EditorState.Buffer? {
        guard let split, let projection else { return nil }
        return projection.state.buffers.first { $0.id == split.buffer }
    }

    /// Up to a third of a strip at least 360 points wide.
    private var statusWidth: CGFloat {
        guard let fileStatus, bounds.width >= 360, let buffer = splitBuffer, buffer.status != nil else { return 0 }
        fileStatus.show(buffer.status, modified: buffer.modified)
        return fileStatus.idealWidth(room: (bounds.width / 3).rounded())
    }

    /// At most this share of the strip goes to the trail, and none when the
    /// strip is too narrow for tabs and a trail both.
    private var trailWidth: CGFloat {
        guard let trail, split != nil, !trail.isEmpty, bounds.width >= 320 else { return 0 }
        return min(trail.idealWidth, (bounds.width * 0.45).rounded())
    }

    func update(_ projection: WorkspaceProjection?, split: EditorState.Window? = nil) {
        self.projection = projection
        self.split = split
        needsLayout = true
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        (canvas ?? window?.backgroundColor ?? .windowBackgroundColor).setFill()
        bounds.fill()
        NSColor.labelColor.withAlphaComponent(0.045).setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }

    override func layout() {
        super.layout()
        guard let projection else {
            for item in buttons.values { item.removeFromSuperview() }
            buttons.removeAll()
            order.removeAll()
            indicator.isHidden = true
            return
        }
        let animated = animates
        defer { laidOutWidth = bounds.width }
        // The order shown: Neovim's, or one a drag asked for that Neovim has
        // not reported yet. Indices stay Neovim's, for the tab's data.
        let natural = allKeys
        var keys = natural
        if let drag {
            keys = drag.arranged
        } else if let held {
            if held.order != natural, Set(held.order) == Set(natural), Date() < held.until {
                keys = held.order
            } else {
                self.held = nil
            }
        }
        let indexOf = Dictionary(natural.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let count = keys.count
        let activeKey: AnyHashable? =
            split.map { AnyHashable($0.buffer) } ?? AnyHashable(projection.active.id)
        let active = activeKey.flatMap { keys.firstIndex(of: $0) }
        let status = split == nil ? 0 : statusWidth
        fileStatus?.isHidden = status == 0
        fileStatus?.frame = CGRect(x: bounds.width - status, y: 0, width: status, height: bounds.height - 1)
        let trailing = min(trailWidth, max(0, bounds.width - status - 120))
        trail?.isHidden = trailing == 0
        trail?.frame = CGRect(x: bounds.width - status - trailing, y: 0, width: trailing, height: bounds.height - 1)
        let available = max(0, bounds.width - (split == nil ? 30 : trailing + status))
        // A drag keeps the strip where it is, unless it scrolls it on purpose.
        viewport.update(count: count, selected: drag == nil ? active : nil, available: available)
        create.isHidden = split != nil
        create.frame = CGRect(x: available, y: 0, width: 30, height: bounds.height)
        previous.frame = CGRect(x: available - 44, y: 0, width: 22, height: bounds.height)
        next.frame = CGRect(x: available - 22, y: 0, width: 22, height: bounds.height)
        previous.isHidden = !viewport.overflow
        next.isHidden = !viewport.overflow
        previous.isEnabled = viewport.canScrollLeft
        next.isEnabled = viewport.canScrollRight

        let visible = viewport.visible.map { keys[$0] }
        let indices = visible.compactMap { indexOf[$0] }
        guard indices.count == visible.count else { return }
        let wanted = Set(visible)
        var activeFrame: CGRect?

        NSAnimationContext.runAnimationGroup { context in
            context.duration = animated ? Self.duration : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            context.allowsImplicitAnimation = animated

            // Closing tabs collapse towards their left edge and fade.
            for (id, item) in buttons where !wanted.contains(id) {
                buttons[id] = nil
                guard animated else {
                    item.removeFromSuperview()
                    continue
                }
                item.isEnabled = false
                var collapsed = item.frame
                collapsed.size.width = 0
                item.animator().frame = collapsed
                item.animator().alphaValue = 0
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.duration) { [weak item] in
                    item?.removeFromSuperview()
                }
            }

            for (position, index) in indices.enumerated() {
                let id = visible[position]
                let frame = slot(position)
                let left = frame.minX
                let item: TabButton
                if let existing = buttons[id] {
                    item = existing
                    // The dragged tab follows the pointer instead.
                    if drag?.item !== item { (animated ? item.animator() : item).frame = frame }
                } else {
                    item = TabButton(frame: frame)
                    item.submit = { [weak self] action in self?.submit(action) }
                    addSubview(item, positioned: .below, relativeTo: indicator)
                    buttons[id] = item
                    if animated && !order.isEmpty {
                        // New tabs grow from nothing at their slot.
                        item.frame = CGRect(x: left, y: 0, width: 0, height: bounds.height)
                        item.alphaValue = 0
                        item.animator().frame = frame
                        item.animator().alphaValue = 1
                    }
                }
                if active == viewport.visible.lowerBound + position { activeFrame = frame }
                if let split {
                    let buffer = projection.files[index]
                    let title = projection.title(for: buffer.id)
                    item.configure(
                        title: buffer.readOnly ? "[RO] " + title : title,
                        detail: buffer.name.isEmpty ? title : buffer.name,
                        active: id == activeKey, modified: buffer.modified,
                        select: .show(buffer.id, in: split.id), close: .closeFile(buffer.id, in: split.id),
                        restriction: projection.closeRestriction(buffer, in: split.id),
                        left: index > 0 ? .reorderFile(buffer.id, to: index - 1) : nil,
                        right: index + 1 < count ? .reorderFile(buffer.id, to: index + 1) : nil)
                    continue
                }
                let tab = projection.tabs[index]
                item.configure(
                    title: tab.title, detail: "Workspace \(index+1) · \(tab.title)",
                    active: id == activeKey, modified: tab.modified,
                    select: .select(tab.id), close: .close(tab.id),
                    restriction: projection.tabs.count > 1 ? nil : "Use Close Window for the last workspace.",
                    left: index > 0 ? .reorder(tab.id, to: index - 1) : nil,
                    right: index + 1 < count ? .reorder(tab.id, to: index + 1) : nil)
            }

            // One accent bar glides to the selected tab.
            if let activeFrame {
                let bar = CGRect(x: activeFrame.minX, y: bounds.height - 2, width: activeFrame.width, height: 2)
                if indicator.isHidden {
                    indicator.frame = bar
                    indicator.isHidden = false
                } else {
                    (animated ? indicator.animator() : indicator).frame = bar
                }
            } else {
                indicator.isHidden = true
            }
        }
        order = visible
    }

    private func slot(_ position: Int) -> CGRect {
        let left = (CGFloat(position) * viewport.width).rounded()
        let right = (CGFloat(position + 1) * viewport.width).rounded()
        return CGRect(x: left, y: 0, width: right - left, height: bounds.height)
    }

    // MARK: Dragging to reorder

    private var allKeys: [AnyHashable] {
        guard let projection else { return [] }
        return split == nil ? projection.tabs.map { AnyHashable($0.id) } : projection.files.map { AnyHashable($0.id) }
    }

    /// The order shown, all tabs included.
    private var shownKeys: [AnyHashable] {
        let natural = allKeys
        if let held, Set(held.order) == Set(natural), Date() < held.until { return held.order }
        return natural
    }

    /// Picks up a tab; false when there is nothing to reorder or carry.
    func beginDrag(_ item: TabButton, at x: CGFloat) -> Bool {
        let keys = shownKeys
        guard drag == nil, let key = buttons.first(where: { $0.value === item })?.key,
            let start = keys.firstIndex(of: key), keys.count > 1 || dragOutside != nil
        else { return false }
        held = nil
        drag = Drag(key: key, item: item, keys: keys, start: start, slot: start, grab: x - item.frame.minX)
        // Above its neighbours, below the selection bar, and lifted a little.
        addSubview(item, positioned: .below, relativeTo: indicator)
        item.lifted = true
        return true
    }

    func drag(_ item: TabButton, to x: CGFloat) { drag(item, to: CGPoint(x: x, y: bounds.midY)) }

    func drag(_ item: TabButton, to point: CGPoint) {
        guard var drag, drag.item === item else { return }
        drag.pointer = point
        // A file tab pulled well above or below its strip leaves it.
        let away = point.y < -18 || point.y > bounds.height + 18
        if away, split != nil, let dragOutside, let buffer = drag.key.base as? BufferID {
            if !drag.outside {
                drag.outside = true
                drag.ghost = ghost(of: item)
                drag.slot = drag.start
                item.alphaValue = 0.35
            }
            self.drag = drag
            let windowPoint = convert(point, to: nil)
            if let ghost = drag.ghost, let host = ghost.superview {
                let center = host.convert(windowPoint, from: nil)
                ghost.frame.origin = CGPoint(x: center.x - drag.grab, y: center.y - ghost.frame.height / 2)
            }
            let useful = dragOutside(buffer, windowPoint, false)
            drag.ghost?.alphaValue = useful ? 0.95 : 0.55
            relayout()
            return
        }
        if drag.outside {
            // Back in the strip: carry on reordering.
            drag.ghost?.removeFromSuperview()
            drag.ghost = nil
            drag.outside = false
            item.alphaValue = 1
            if let buffer = drag.key.base as? BufferID { _ = dragOutside?(buffer, nil, false) }
        }
        let shown = viewport.visible
        let left = min(max(0, point.x - drag.grab), slot(max(0, shown.count - 1)).minX)
        item.frame.origin.x = left
        let local = min(shown.count - 1, max(0, Int((left + viewport.width / 2) / viewport.width)))
        let target = min(drag.keys.count - 1, shown.lowerBound + local)
        let changed = target != drag.slot
        drag.slot = target
        self.drag = drag
        if changed { relayout() }
        placeIndicator(for: drag)
    }

    /// Called while a drag rests: scrolls the strip when the tab is held at
    /// either end of an overflowing strip.
    func dragRested(_ item: TabButton) {
        guard let drag, drag.item === item, !drag.outside, viewport.overflow else { return }
        let edge: CGFloat = 24
        let right = slot(max(0, viewport.visible.count - 1)).maxX
        if drag.pointer.x < edge, viewport.canScrollLeft {
            viewport.scroll(-1)
        } else if drag.pointer.x > right - edge, viewport.canScrollRight {
            viewport.scroll(1)
        } else {
            return
        }
        self.drag(item, to: drag.pointer)
        relayout()
    }

    func endDrag(_ item: TabButton) {
        guard let drag, drag.item === item else { return }
        self.drag = nil
        item.lifted = false
        item.alphaValue = 1
        if drag.outside {
            drag.ghost?.removeFromSuperview()
            // Over another split or the workspace bar: the file goes there,
            // and its tab stays where it was.
            if let buffer = drag.key.base as? BufferID {
                _ = dragOutside?(buffer, convert(drag.pointer, to: nil), true)
            }
            relayout()
            return
        }
        let arrangement = drag.arranged
        if drag.slot != drag.start { held = (arrangement, Date().addingTimeInterval(1.5)) }
        relayout()
        guard drag.slot != drag.start else { return }
        if let tab = drag.key.base as? TabpageID {
            submit(.reorder(tab, to: drag.slot))
        } else if let buffer = drag.key.base as? BufferID {
            submit(.reorderFile(buffer, to: drag.slot))
        }
    }

    private func relayout() {
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    /// A picture of the tab that floats over the window while carried out.
    private func ghost(of item: TabButton) -> NSView? {
        guard let host = window?.contentView, let picture = item.bitmapImageRepForCachingDisplay(in: item.bounds)
        else { return nil }
        item.cacheDisplay(in: item.bounds, to: picture)
        let image = NSImage(size: item.bounds.size)
        image.addRepresentation(picture)
        let view = NSImageView(image: image)
        view.frame = host.convert(item.bounds, from: item)
        view.wantsLayer = true
        view.layer?.shadowOpacity = 0.3
        view.layer?.shadowRadius = 6
        view.layer?.shadowOffset = CGSize(width: 0, height: -2)
        host.addSubview(view)
        return view
    }

    /// The selection bar stays under the selected tab, following it when it
    /// is the one being dragged.
    private func placeIndicator(for drag: Drag?) {
        guard !indicator.isHidden, let drag,
            let selected = buttons.first(where: { $0.value.isActive }), selected.value === drag.item
        else { return }
        let frame = drag.item.frame
        indicator.frame = CGRect(x: frame.minX, y: bounds.height - 2, width: frame.width, height: 2)
    }

    override func scrollWheel(with event: NSEvent) {
        guard viewport.overflow else { return }
        if event.phase.contains(.began) { scroll = 0 }
        let delta =
            abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        scroll -= event.hasPreciseScrollingDeltas ? delta / 48 : delta
        guard abs(scroll) >= 1 else { return }
        viewport.scroll(Int(min(16, max(-16, scroll))))
        scroll.formTruncatingRemainder(dividingBy: 1)
        needsLayout = true
    }

    @objc private func back() {
        viewport.scroll(-1)
        needsLayout = true
    }
    @objc private func forward() {
        viewport.scroll(1)
        needsLayout = true
    }
    @objc private func newWorkspace() { submit(.create) }
}

/// NSButton supplies tracking and pressed state. Close stays a separate
/// accessible control. A context menu keeps the handles captured when opened.
@MainActor
final class TabButton: NSButton {
    var submit: (WorkspaceAction) -> Void = { _ in }
    private var selection: WorkspaceAction?
    private var deletion: WorkspaceAction?
    private var restriction: String?
    private var moveLeft: WorkspaceAction?
    private var moveRight: WorkspaceAction?
    private var active = false
    var isActive: Bool { active }
    /// Raised with a shadow while dragged.
    var lifted = false {
        didSet {
            guard lifted != oldValue else { return }
            wantsLayer = true
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOffset = CGSize(width: 0, height: -1)
            layer?.shadowRadius = 4
            layer?.shadowOpacity = lifted ? 0.25 : 0
            needsDisplay = true
        }
    }
    private var hovered = false
    private let closeButton = NSButton()
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        target = self
        action = #selector(choose)
        isBordered = false
        setButtonType(.momentaryChange)
        closeButton.isBordered = false
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")
        closeButton.controlSize = .small
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(closeTab)
        addSubview(closeButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    func configure(
        title: String, detail: String, active: Bool, modified: Bool,
        select: WorkspaceAction, close: WorkspaceAction, restriction: String?,
        left: WorkspaceAction? = nil, right: WorkspaceAction? = nil
    ) {
        moveLeft = left
        moveRight = right
        self.title = (modified ? "• " : "") + title
        setAccessibilityLabel(detail + (modified ? " · Modified" : ""))
        toolTip = detail
        self.active = active
        self.selection = select
        deletion = close
        self.restriction = restriction
        closeButton.isEnabled = restriction == nil
        closeButton.toolTip = restriction ?? "Close"
        placeClose()
        updateHover()
    }

    // Follows the frame while it animates.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeClose()
    }

    private func placeClose() {
        closeButton.frame = CGRect(x: bounds.width - 23, y: (bounds.height - 18) / 2, width: 18, height: 18)
        closeButton.isHidden = !(active || hovered) || bounds.width < 64
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
    }

    private func updateHover() {
        closeButton.isHidden = !(active || hovered) || bounds.width < 64
        needsDisplay = true
    }
    override func mouseEntered(with event: NSEvent) {
        hovered = true
        updateHover()
    }
    override func mouseExited(with event: NSEvent) {
        hovered = false
        updateHover()
    }
    override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { closeTab() } }

    /// A click selects; moving more than a few points first drags the tab
    /// to a new place in its strip.
    override func mouseDown(with event: NSEvent) {
        guard let strip = superview as? TabStrip, let window else { return super.mouseDown(with: event) }
        let start = event.locationInWindow
        var dragging = false
        isHighlighted = true
        while true {
            // Wake now and then while the pointer rests, so a drag held at
            // the strip's edge keeps it scrolling.
            guard
                let next = window.nextEvent(
                    matching: [.leftMouseDragged, .leftMouseUp], until: Date(timeIntervalSinceNow: 0.2),
                    inMode: .eventTracking, dequeue: true)
            else {
                if dragging { strip.dragRested(self) }
                continue
            }
            let inside = bounds.contains(convert(next.locationInWindow, from: nil))
            if next.type == .leftMouseUp {
                isHighlighted = false
                if dragging {
                    strip.endDrag(self)
                } else if inside {
                    choose()
                }
                return
            }
            if !dragging, max(abs(next.locationInWindow.x - start.x), abs(next.locationInWindow.y - start.y)) > 4 {
                dragging = strip.beginDrag(self, at: strip.convert(start, from: nil).x)
                if dragging { isHighlighted = false }
            }
            if dragging {
                strip.drag(self, to: strip.convert(next.locationInWindow, from: nil))
            } else {
                isHighlighted = inside
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if active || lifted {
            ((superview as? TabStrip)?.canvas ?? window?.backgroundColor ?? .windowBackgroundColor).setFill()
            bounds.fill()
        }
        if isHighlighted || hovered {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.13 : 0.055).setFill()
            bounds.fill()
        }
        NSColor.separatorColor.setFill()
        CGRect(x: bounds.maxX - 1, y: 5, width: 1, height: max(0, bounds.height - 10)).fill()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        let label = NSAttributedString(
            string: title,
            attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: active ? .medium : .regular),
                .foregroundColor: active ? NSColor.labelColor : NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph,
            ])
        let height = ceil(label.size().height)
        label.draw(
            in: CGRect(x: 10, y: floor((bounds.height - height) / 2), width: max(0, bounds.width - 35), height: height))
    }

    @objc private func choose() { if let selection { submit(selection) } }
    @objc private func closeTab() {
        guard restriction == nil, let deletion else {
            NSSound.beep()
            return
        }
        submit(deletion)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func item(_ title: String, _ action: WorkspaceAction, enabled: Bool = true) {
            let entry = menu.addItem(withTitle: title, action: #selector(invoke(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = action
            entry.isEnabled = enabled
        }
        if case .select = selection {
            item("New Workspace", .create)
        }
        if moveLeft != nil || moveRight != nil {
            item("Move Left", moveLeft ?? .create, enabled: moveLeft != nil)
            item("Move Right", moveRight ?? .create, enabled: moveRight != nil)
            menu.addItem(.separator())
        }
        if case .show(let buffer, _) = selection, let selection {
            item("Show in This Split", selection)
            // The workspace bar to drop it on is hidden with one workspace.
            item("Open in New Workspace", .newWorkspace(buffer))
            menu.addItem(.separator())
        }
        if let deletion {
            let title: String
            if case .closeFile = deletion { title = "Close File" } else { title = "Close Workspace" }
            item(restriction ?? title, deletion, enabled: restriction == nil)
        }
        return menu
    }

    @objc private func invoke(_ item: NSMenuItem) {
        if let action = item.representedObject as? WorkspaceAction { submit(action) }
    }
}
