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

    /// A tab being dragged to a new place among the visible tabs.
    private struct Drag {
        let key: AnyHashable
        let item: TabButton
        let start: Int
        var slot: Int
        /// The pointer's distance from the tab's left edge when it was picked up.
        let grab: CGFloat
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
        // The dragged tab and its neighbours are placed by the drag itself.
        if drag != nil { return }
        guard let projection else {
            for item in buttons.values { item.removeFromSuperview() }
            buttons.removeAll()
            order.removeAll()
            indicator.isHidden = true
            return
        }
        let animated = animates
        defer { laidOutWidth = bounds.width }
        let active: Int?
        let count: Int
        if let split {
            active = projection.fileIndex[split.buffer]
            count = projection.files.count
        } else {
            active = projection.tabs.firstIndex { $0.id == projection.active.id }
            count = projection.tabs.count
        }
        let trailing = trailWidth
        trail?.isHidden = trailing == 0
        trail?.frame = CGRect(x: bounds.width - trailing, y: 0, width: trailing, height: bounds.height - 1)
        let available = max(0, bounds.width - (split == nil ? 30 : trailing))
        viewport.update(count: count, selected: active, available: available)
        create.isHidden = split != nil
        create.frame = CGRect(x: available, y: 0, width: 30, height: bounds.height)
        previous.frame = CGRect(x: available - 44, y: 0, width: 22, height: bounds.height)
        next.frame = CGRect(x: available - 22, y: 0, width: 22, height: bounds.height)
        previous.isHidden = !viewport.overflow
        next.isHidden = !viewport.overflow
        previous.isEnabled = viewport.canScrollLeft
        next.isEnabled = viewport.canScrollRight

        func key(_ index: Int) -> AnyHashable {
            split == nil ? AnyHashable(projection.tabs[index].id) : AnyHashable(projection.files[index].id)
        }
        var indices = Array(viewport.visible)
        var visible = indices.map(key)
        if let held {
            if held.order != visible, Set(held.order) == Set(visible), Date() < held.until {
                let byKey = Dictionary(uniqueKeysWithValues: zip(visible, indices))
                indices = held.order.compactMap { byKey[$0] }
                visible = held.order
            } else {
                self.held = nil
            }
        }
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
                    (animated ? item.animator() : item).frame = frame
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
                if active == index { activeFrame = frame }
                if let split {
                    let buffer = projection.files[index]
                    let title = projection.title(for: buffer.id)
                    item.configure(
                        title: buffer.readOnly ? "[RO] " + title : title,
                        detail: buffer.name.isEmpty ? title : buffer.name,
                        active: active == index, modified: buffer.modified,
                        select: .show(buffer.id, in: split.id), close: .closeFile(buffer.id, in: split.id),
                        restriction: projection.closeRestriction(buffer, in: split.id),
                        left: index > 0 ? .reorderFile(buffer.id, to: index - 1) : nil,
                        right: index + 1 < count ? .reorderFile(buffer.id, to: index + 1) : nil)
                    continue
                }
                let tab = projection.tabs[index]
                item.configure(
                    title: tab.title, detail: "Workspace \(index+1) · \(tab.title)",
                    active: active == index, modified: tab.modified,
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

    /// Picks up a tab; false when there is nothing to reorder.
    func beginDrag(_ item: TabButton, at x: CGFloat) -> Bool {
        guard drag == nil, order.count > 1, let key = buttons.first(where: { $0.value === item })?.key,
            let start = order.firstIndex(of: key)
        else { return false }
        held = nil
        drag = Drag(key: key, item: item, start: start, slot: start, grab: x - item.frame.minX)
        // Above its neighbours, below the selection bar, and lifted a little.
        addSubview(item, positioned: .below, relativeTo: indicator)
        item.lifted = true
        return true
    }

    func drag(_ item: TabButton, to x: CGFloat) {
        guard var drag, drag.item === item else { return }
        let last = order.count - 1
        let left = min(max(0, x - drag.grab), slot(last).minX)
        item.frame.origin.x = left
        let target = min(last, max(0, Int((left + viewport.width / 2) / viewport.width)))
        if target != drag.slot {
            drag.slot = target
            self.drag = drag
            NSAnimationContext.runAnimationGroup { context in
                context.duration = animates ? Self.duration : 0
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                context.allowsImplicitAnimation = animates
                for (position, key) in arranged(drag).enumerated() where key != drag.key {
                    guard let other = buttons[key] else { continue }
                    (animates ? other.animator() : other).frame = slot(position)
                }
            }
        }
        placeIndicator(for: drag)
    }

    func endDrag(_ item: TabButton) {
        guard let drag, drag.item === item else { return }
        self.drag = nil
        item.lifted = false
        let arrangement = arranged(drag)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animates ? Self.duration : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            context.allowsImplicitAnimation = animates
            (animates ? item.animator() : item).frame = slot(drag.slot)
            placeIndicator(for: nil)
        }
        guard drag.slot != drag.start else { return }
        held = (arrangement, Date().addingTimeInterval(1.5))
        order = arrangement
        let target = viewport.visible.lowerBound + drag.slot
        if let tab = drag.key.base as? TabpageID {
            submit(.reorder(tab, to: target))
        } else if let buffer = drag.key.base as? BufferID {
            submit(.reorderFile(buffer, to: target))
        }
    }

    private func arranged(_ drag: Drag) -> [AnyHashable] {
        var keys = order.filter { $0 != drag.key }
        keys.insert(drag.key, at: min(drag.slot, keys.count))
        return keys
    }

    /// The selection bar stays under the selected tab, following it when it
    /// is the one being dragged.
    private func placeIndicator(for drag: Drag?) {
        guard !indicator.isHidden,
            let selected = buttons.first(where: { $0.value.isActive })
        else { return }
        let frame: CGRect
        if let drag, selected.value === drag.item {
            frame = drag.item.frame
            indicator.frame = CGRect(x: frame.minX, y: bounds.height - 2, width: frame.width, height: 2)
            return
        }
        let arrangement = drag.map(arranged) ?? order
        guard let position = arrangement.firstIndex(of: selected.key) else { return }
        frame = slot(position)
        let bar = CGRect(x: frame.minX, y: bounds.height - 2, width: frame.width, height: 2)
        (animates ? indicator.animator() : indicator).frame = bar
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
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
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
            if !dragging, abs(next.locationInWindow.x - start.x) > 4 {
                dragging = strip.beginDrag(self, at: strip.convert(start, from: nil).x)
                if dragging { isHighlighted = false }
            }
            if dragging {
                strip.drag(self, to: strip.convert(next.locationInWindow, from: nil).x)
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
        if case .show = selection, let selection {
            item("Show in This Split", selection)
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
