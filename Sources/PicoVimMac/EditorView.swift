import AppKit
import CoreImage
import CoreText
import PicoVimCore
import PicoVimPresentation

@MainActor
package final class EditorView: NSView {
    let renderer: GridRenderer
    private let demo: Bool
    /// The screen as drawn, with the fallback background in its palette.
    package private(set) var screen: Screen?
    private var background: Int?
    private var dragging: MouseInput.Button?
    private var scroll = ScrollAccumulator()
    private var composition = Composition() { didSet { placeComposition() } }
    private var compositionView: CompositionView?
    private var workspace: WorkspaceProjection?
    private var strips: [WindowID: TabStrip] = [:]
    private var fileLayout = FileStripLayout()
    package var viewportChanged: (GridSize) -> Void = { _ in }
    package var sendInput: (String) -> Bool = { _ in false }
    package var sendAction: (EditorAction) -> Bool = { _ in false }
    package var didDraw: ((Screen) -> Void)?
    package var nativeShortcuts = true
    /// ⌘ keys the user mapped in Neovim. They go to Neovim even when a
    /// PicoVim menu item has the same shortcut.
    package var mappedCommandKeys: Set<String> = []
    package var optionKey = Preferences.OptionKey.off

    // MARK: Cursor animation and blink

    /// The animated cursor. macOS Reduce Motion turns movement off.
    package var cursorMotion = CursorMotion() {
        didSet { if cursorMotion != oldValue { jumpCursor() } }
    }
    private var animator = CursorAnimator()

    /// Settings ▸ Cursor ▸ Particles. macOS Reduce Motion turns them off.
    package var particleMode = ParticleMode.off
    private var particles = CursorParticles()
    private var effectiveParticles: ParticleMode {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .off : particleMode
    }

    /// Where particles were drawn since they were last all gone. Each tick
    /// redraws it, so none stays behind once the cursor has landed.
    private var drawnParticles = CGRect.null

    private func drawParticles(_ screen: Screen, context: CGContext) {
        let now = ProcessInfo.processInfo.systemUptime
        guard particles.alive(at: now), let color = renderer.cursorColor(screen) else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setFillColor(color)
        context.setStrokeColor(color)
        let stroke = max(1, renderer.geometry.cell.width / 6)
        context.setLineWidth(stroke)
        if let bounds = particles.bounds(at: now) {
            drawnParticles = drawnParticles.union(bounds.insetBy(dx: -stroke, dy: -stroke))
        }
        for particle in particles.particles(at: now) {
            context.setAlpha(particle.alpha)
            let box = CGRect(
                x: particle.center.x - particle.radius, y: particle.center.y - particle.radius,
                width: particle.radius * 2, height: particle.radius * 2)
            if particle.ring { context.strokeEllipse(in: box) } else { context.fillEllipse(in: box) }
        }
    }

    /// Settings ▸ Cursor ▸ Copying. macOS Reduce Motion turns it off.
    package var copyShine = false {
        didSet { if !copyShine { endShine() } }
    }
    private var shine: CopyShine?
    /// The frame the shine's cells belong to; a later scroll moves the text.
    private var shineSequence = 0

    /// Sweeps a band of light across text that was just yanked.
    package func showYank(_ spans: [YankSnapshot.Span]) {
        endShine()
        guard copyShine, let screen, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let frame = screen.frame
        let rects = spans.filter {
            frame.rows.indices.contains($0.row) && $0.column >= 0 && $0.width > 0
                && $0.column + $0.width <= frame.width
        }.map { cellsRect(row: $0.row, column: $0.column, width: $0.width) }
        shine = CopyShine(rects, at: ProcessInfo.processInfo.systemUptime)
        shineSequence = frame.sequence
        scheduleCursor()
        invalidateCursor()
    }

    private func endShine() {
        guard let shine else { return }
        self.shine = nil
        setNeedsDisplay(shine.bounds.insetBy(dx: -2, dy: -2))
    }

    private func drawShine(_ screen: Screen, context: CGContext) {
        let now = ProcessInfo.processInfo.systemUptime
        guard let shine, shine.alive(at: now) else { return }
        // Light on a dark background; on a light one, a shade of the text.
        let normal = screen.palette.normal
        let luminance =
            0.299 * Double((normal.background >> 16) & 255) + 0.587 * Double((normal.background >> 8) & 255)
            + 0.114 * Double(normal.background & 255)
        let rgb = luminance < 128 ? 0xff_ffff : normal.foreground
        func color(_ alpha: Double) -> CGColor {
            CGColor(
                srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: alpha)
        }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: shine.rects)
        context.setFillColor(color(shine.glow(at: now)))
        context.fill(shine.bounds)
        let band = shine.band(at: now)
        guard
            let gradient = CGGradient(
                colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                colors: [color(0), color(0.45), color(0)] as CFArray, locations: [0, 0.5, 1])
        else { return }
        context.drawLinearGradient(gradient, start: band.start, end: band.end, options: [])
    }

    /// Settings ▸ Smooth scrolling. macOS Reduce Motion turns it off.
    package var smoothScroll = false {
        didSet {
            guard !smoothScroll, scrollAnimation != nil else { return }
            endScrollAnimation()
            needsDisplay = true
        }
    }
    /// Settings ▸ Animate windows: under multigrid, split windows slide and
    /// stretch to their new places when the layout changes.
    package var windowAnimations = false {
        didSet { if !windowAnimations { endWindowMotion() } }
    }
    private var windowMotion: WindowMotion?
    private var windowMotionTimer: Timer?

    /// Each split's box on screen in points, after file strips push it down,
    /// as last drawn; and the grid size it was for.
    private var windowBoxes: [Int: WindowMotion.Box] = [:]
    private var windowBoxesGrid = (columns: 0, rows: 0)
    /// The same in cells: only a change here (a split opened, closed or
    /// resized) starts a slide. File strips folding away for a pop-up move
    /// windows on screen without one, and only steer a slide under way.
    private var windowCells: [Int: WindowMotion.Box] = [:]

    private func displayBox(_ layer: Frame.GridPlacement) -> WindowMotion.Box {
        var rect = pointRect(WindowMotion.Box(layer))
        let probe = CGPoint(x: rect.minX + 1, y: rect.minY + 1)
        rect.origin.y += fileLayout.displayPoint(probe).y - probe.y
        return WindowMotion.Box(
            row: Double(rect.minY), column: Double(rect.minX), width: Double(rect.width),
            height: Double(rect.height))
    }

    /// Called whenever the frame or the file strips change: windows whose
    /// place on screen changed start moving, or turn toward their new place.
    private func updateWindowMotion() {
        guard let frame = screen?.frame else { return }
        let splits = frame.layers.filter(\.split)
        let boxes = Dictionary(splits.map { ($0.grid, displayBox($0)) }) { first, _ in first }
        let cells = Dictionary(splits.map { ($0.grid, WindowMotion.Box($0)) }) { first, _ in first }
        let size = (frame.width, frame.height)
        let relaid = cells != windowCells
        defer {
            windowBoxes = boxes
            windowCells = cells
            windowBoxesGrid = size
        }
        guard windowAnimations, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            windowBoxesGrid == size
        else { return endWindowMotion() }
        guard relaid || windowMotion != nil else { return }
        let now = motionTime
        if let motion = WindowMotion.between(windowBoxes, boxes, current: windowMotion, at: now) {
            windowMotion = motion
        }
        placeMovingStrips()
        placeScrollbars()
        placeFolds()
        placeScopes()
        placeStatusBars()
        placeFolders()
        placeCallouts()
        placeMinimaps()
        placeTerminalBar()
        guard windowMotion != nil, windowMotionTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let motion = self.windowMotion else { return }
                if motion.finished(at: self.motionTime) { self.endWindowMotion() }
                self.placeMovingStrips()
                self.placeScrollbars()
                self.placeFolds()
                self.placeScopes()
                self.placeStatusBars()
                self.placeFolders()
                self.placeCallouts()
                self.placeMinimaps()
                self.placeTerminalBar()
                self.needsDisplay = true
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        windowMotionTimer = timer
    }

    private func endWindowMotion() {
        windowMotionTimer?.invalidate()
        windowMotionTimer = nil
        if windowMotion != nil { needsDisplay = true }
        windowMotion = nil
        placeMovingStrips()
        placeScrollbars()
        placeFolds()
        placeStatusBars()
        placeFolders()
        placeCallouts()
        placeMinimaps()
        placeTerminalBar()
    }

    /// Each moving window's file strip rides above it.
    private func placeMovingStrips() {
        let layers = screen?.frame.layers.filter(\.split) ?? []
        let now = motionTime
        for header in fileLayout.headers {
            guard let strip = strips[header.window.id] else { continue }
            var rect = header.rect
            if let motion = windowMotion,
                let layer = layers.first(where: { $0.row == header.window.row && $0.column == header.window.column }),
                let box = motion.box(of: layer.grid, at: now)
            {
                rect = CGRect(
                    x: CGFloat(box.column), y: CGFloat(box.row) - header.rect.height, width: CGFloat(box.width),
                    height: header.rect.height)
            }
            if strip.frame != rect { strip.frame = rect }
        }
    }

    /// For a window riding an animation: where it ends and where it is now,
    /// in points. A view over it keeps its place within the window.
    private func riding(grid: Int?) -> (final: CGRect, now: CGRect)? {
        guard let grid, let motion = windowMotion,
            let box = motion.box(of: grid, at: motionTime),
            let target = motion.moves.first(where: { $0.grid == grid })?.to
        else { return nil }
        func rect(_ box: WindowMotion.Box) -> CGRect {
            CGRect(x: box.column, y: box.row, width: box.width, height: box.height)
        }
        return (rect(target), rect(box))
    }

    /// The grid showing Neovim window `handle`, under multigrid.
    private func grid(showing handle: Int) -> Int? {
        screen?.frame.layers.first { $0.split && $0.window == handle }?.grid
    }

    /// The clock window animations run on. Tests hold it still with
    /// `holdWindowMotion`, so a slide can be read at one instant however
    /// slowly the test runs.
    private var heldMotionTime: TimeInterval?
    private var motionTime: TimeInterval { heldMotionTime ?? ProcessInfo.processInfo.systemUptime }

    /// Holds the animation clock at `seconds` after now, or lets it run
    /// again with nil; everything that rides a window is placed again.
    package func holdWindowMotion(_ seconds: TimeInterval?) {
        heldMotionTime = seconds.map { ProcessInfo.processInfo.systemUptime + $0 }
        placeMovingStrips()
        placeScrollbars()
        placeFolds()
        placeScopes()
        needsDisplay = true
    }

    /// Whether no window is still moving, for tests.
    package var windowMotionSettled: Bool {
        windowMotion?.finished(at: motionTime) ?? true
    }

    /// Where each moving window is drawn now, in points, for tests.
    package var windowMotionBoxes: [Int: WindowMotion.Box] {
        guard let motion = windowMotion else { return [:] }
        let now = motionTime
        return Dictionary(
            uniqueKeysWithValues: motion.moves.compactMap { move in
                motion.box(of: move.grid, at: now).map { (move.grid, $0) }
            })
    }

    private func pointRect(_ box: WindowMotion.Box) -> CGRect {
        let geometry = renderer.geometry
        let origin = geometry.rect(row: 0, column: 0).origin
        func snap(_ value: CGFloat) -> CGFloat { (value * geometry.scale).rounded() / geometry.scale }
        let minX = snap(origin.x + CGFloat(box.column) * geometry.cell.width)
        let minY = snap(origin.y + CGFloat(box.row) * geometry.cell.height)
        let maxX = snap(origin.x + CGFloat(box.column + box.width) * geometry.cell.width)
        let maxY = snap(origin.y + CGFloat(box.row + box.height) * geometry.cell.height)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func rect(_ box: WindowMotion.Box) -> CGRect {
        let scale = renderer.geometry.scale
        func snap(_ value: Double) -> CGFloat { (CGFloat(value) * scale).rounded() / scale }
        let minX = snap(box.column)
        let minY = snap(box.row)
        return CGRect(
            x: minX, y: minY, width: snap(box.column + box.width) - minX, height: snap(box.row + box.height) - minY)
    }

    /// Draws moving windows where they are now over the final layout: their
    /// final places are cleared, each window's final content is drawn at its
    /// current place (anything it has not grown into yet stays blank), and
    /// floats go back on top.
    private func drawWindowMotion(_ screen: Screen, context: CGContext, focused: Bool) {
        guard let motion = windowMotion else { return }
        let now = motionTime
        let layers = Dictionary(screen.frame.layers.map { ($0.grid, $0) }) { first, _ in first }
        let canvas = canvasColor ?? NSColor.textBackgroundColor.cgColor
        var moving: [(source: CGRect, final: CGRect, now: CGRect)] = []
        for move in motion.moves {
            guard let layer = layers[move.grid], let box = motion.box(of: move.grid, at: now) else { continue }
            moving.append((pointRect(WindowMotion.Box(layer)), rect(move.to), rect(box)))
        }
        guard !moving.isEmpty else { return }
        context.saveGState()
        context.setFillColor(canvas)
        for window in moving { context.fill(window.final) }
        for window in moving {
            let shift = CGPoint(x: window.now.minX - window.source.minX, y: window.now.minY - window.source.minY)
            context.saveGState()
            context.fill(window.now)
            context.clip(to: window.now.intersection(window.source.offsetBy(dx: shift.x, dy: shift.y)))
            context.translateBy(x: shift.x, y: shift.y)
            renderer.draw(screen, in: context, bounds: window.source, focused: focused, cursor: false)
            context.restoreGState()
        }
        let touched = moving.reduce(CGRect.null) { $0.union($1.final).union($1.now) }
        for layer in screen.frame.layers.reversed() where layer.floating {
            let rect = rect(displayBox(layer)).intersection(bounds)
            guard rect.intersects(touched) else { continue }
            context.saveGState()
            context.clip(to: rect)
            renderer.draw(screen, in: context, bounds: rect, focused: focused, layout: fileLayout, cursor: false)
            context.restoreGState()
        }
        context.restoreGState()
    }

    /// Settings ▸ Float shadows: a soft shadow under floating windows, where
    /// multigrid says they are.
    package var floatShadows = false {
        didSet { if floatShadows != oldValue { needsDisplay = true } }
    }

    private let terminalBar = TerminalBar()
    private var terminalDrawer = TerminalDrawer()
    /// A click on the terminal drawer's bar.
    package var terminalChosen: (TerminalAction) -> Void = { _ in }

    /// Shows the terminal drawer's bar over its status line; an empty drawer hides it.
    package func showTerminals(_ drawer: TerminalDrawer) {
        guard drawer != terminalDrawer else { return }
        terminalDrawer = drawer
        placeStatusBars()
        placeTerminalBar()
    }

    /// The terminal bar, while shown; for tests.
    package var terminalBarFrame: NSRect? {
        terminalBar.superview == nil || terminalBar.isHidden ? nil : terminalBar.frame
    }

    /// What a click at `point`, in this view, would choose on the terminal bar.
    package func terminalTarget(at point: CGPoint) -> TerminalAction? {
        guard let frame = terminalBarFrame else { return nil }
        terminalBar.layoutSubtreeIfNeeded()
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        return terminalBar.target(at: local).flatMap(action)
    }

    private func action(_ target: TerminalBar.Target) -> TerminalAction? {
        switch target {
        case .terminal(let buffer): .select(buffer)
        case .new: .new
        case .close: terminalDrawer.current.map { .close($0) }
        case .hide: .toggle
        }
    }

    private func placeTerminalBar() {
        guard let row = terminalDrawer.row, let screen, terminalDrawer.width > 0 else {
            terminalBar.removeFromSuperview()
            return
        }
        if terminalBar.superview == nil {
            addSubview(terminalBar)
            terminalBar.chosen = { [weak self] target in
                guard let self, let action = self.action(target) else { return }
                self.terminalChosen(action)
            }
        }
        func color(_ rgb: Int) -> NSColor {
            NSColor(
                srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        terminalBar.show(
            terminalDrawer, foreground: color(screen.palette.normal.foreground),
            background: color(screen.palette.normal.background))
        let rect = cellsRect(row: row, column: terminalDrawer.column, width: terminalDrawer.width)
        terminalBar.isHidden = windowMotion != nil || row >= screen.frame.height
        if terminalBar.frame != rect { terminalBar.frame = rect }
        terminalBar.needsLayout = true
    }

    private var minimapViews: [Int: MinimapView] = [:]
    private var minimapState = MinimapSnapshot()
    private var minimapShapes: [Int: MinimapShape] = [:]

    /// Shows a minimap beside each listed window, keeping the buffer shapes
    /// received before; an empty snapshot clears them.
    /// Zen mode: no scrollbars or minimap.
    package var quiet = false {
        didSet {
            guard quiet != oldValue else { return }
            placeScrollbars()
            placeMinimaps()
        }
    }

    package func showMinimap(_ snapshot: MinimapSnapshot) {
        for (buffer, shape) in snapshot.shapes { minimapShapes[buffer] = shape }
        if snapshot.windows.isEmpty, snapshot.shapes.isEmpty { minimapShapes = [:] }
        minimapState = snapshot
        placeMinimaps()
    }

    /// The minimaps shown, by window, for tests.
    package var minimapViewsShown: [Int: NSView] { minimapViews.filter { !$0.value.isHidden } }

    private func placeMinimaps() {
        let wanted = Set(quiet ? [] : minimapState.windows.map(\.window))
        for (id, view) in minimapViews where !wanted.contains(id) {
            view.removeFromSuperview()
            minimapViews[id] = nil
        }
        guard let screen else { return }
        let rgb = screen.palette.normal.foreground
        let color = NSColor(
            srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
        let floats = screen.frame.layers.filter(\.floating)
        for state in quiet ? [] : minimapState.windows {
            let view = minimapViews[state.window] ?? MinimapView()
            if view.superview == nil {
                addSubview(view)
                minimapViews[state.window] = view
            }
            let window = state.window
            view.scrollTo = { [weak self] top in self?.scrollRequested(window, top) }
            var rect = cellsRect(row: state.row, column: state.column, width: state.width)
            rect.size.height = cellSize.height * CGFloat(state.height)
            func overlaps(row: Int, column: Int, width: Int, height: Int) -> Bool {
                row < state.row + state.height && state.row < row + height && column < state.column + state.width
                    && state.column < column + width
            }
            let covered =
                minimapState.covers.contains {
                    overlaps(row: $0.row, column: $0.column, width: $0.width, height: $0.height)
                }
                || floats.contains { overlaps(row: $0.row, column: $0.column, width: $0.width, height: $0.height) }
            view.isHidden = covered || windowMotion != nil || state.row + state.height > screen.frame.height
            if view.frame != rect { view.frame = rect }
            view.show(state, shape: minimapShapes[state.buffer], color: color)
        }
    }

    private var calloutViews: [DiagnosticCalloutView] = []
    private var callouts = CalloutSnapshot()
    private var calloutPopover: NSPopover?

    /// Shows a note after each line with diagnostics; an empty snapshot clears them.
    package func showCallouts(_ snapshot: CalloutSnapshot) {
        guard snapshot != callouts else { return }
        callouts = snapshot
        placeCallouts()
    }

    /// The callout notes shown, for tests.
    package var calloutFrames: [(line: Int, frame: NSRect)] {
        calloutViews.filter { !$0.isHidden }.compactMap { view in view.callout.map { ($0.line, view.frame) } }
    }

    private func placeCallouts() {
        let wanted = callouts.callouts
        while calloutViews.count > wanted.count { calloutViews.removeLast().removeFromSuperview() }
        while calloutViews.count < wanted.count {
            let view = DiagnosticCalloutView()
            view.clicked = { [weak self, weak view] callout in
                guard let self, let view else { return }
                self.calloutPopover?.close()
                let popover = NSPopover()
                popover.behavior = .transient
                popover.contentViewController = DiagnosticListController(callout)
                popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
                self.calloutPopover = popover
            }
            addSubview(view)
            calloutViews.append(view)
        }
        let frame = screen?.frame
        let floats = frame?.layers.filter(\.floating) ?? []
        for (view, callout) in zip(calloutViews, wanted) {
            view.show(callout)
            let room = cellsRect(row: callout.row, column: callout.column, width: callout.width)
            let width = view.idealWidth(limit: room.width)
            let rect = CGRect(x: room.minX, y: room.minY, width: width, height: room.height)
            let lastColumn = callout.column + Int((width / max(cellSize.width, 1)).rounded(.up))
            let covered =
                callouts.covers.contains { cover in
                    (cover.row..<(cover.row + cover.height)).contains(callout.row)
                        && cover.column < lastColumn && callout.column < cover.column + cover.width
                }
                || floats.contains { layer in
                    (layer.row..<(layer.row + layer.height)).contains(callout.row)
                        && layer.column < lastColumn && callout.column < layer.column + layer.width
                }
            view.isHidden = covered || windowMotion != nil || frame.map { callout.row >= $0.height } ?? true
            if view.frame != rect { view.frame = rect }
        }
    }

    private var statusBars: [Int: NativeStatusBar] = [:]
    private var statusStates: [StatusBar] = []
    private let statusMenus = FileStatusMenus()

    /// Shows a native bar over each listed status line; an empty list
    /// leaves Neovim's own status lines showing.
    package func showStatusBars(_ bars: [StatusBar]) {
        statusStates = bars
        placeStatusBars()
        placeCallouts()
        placeMinimaps()
        placeTerminalBar()
    }

    /// Whether the current window has a native status bar, which then shows
    /// the mode and pending keys.
    package var statusBarShowsMode: Bool {
        guard let frame = screen?.frame else { return false }
        return statusStates.contains {
            $0.current && $0.row < frame.height
                && !(terminalDrawer.row == $0.row && terminalDrawer.column == $0.column)
        }
    }

    /// The native status bars, by window, for tests.
    package var statusBarViews: [Int: NSView] { statusBars }

    private func placeStatusBars() {
        let wanted = Set(statusStates.map(\.window))
        for (id, view) in statusBars where !wanted.contains(id) {
            view.removeFromSuperview()
            statusBars[id] = nil
        }
        guard let frame = screen?.frame else { return }
        var covers: [GridRenderer.Cover] = []
        defer {
            statusCovers = covers
            coverCells()
        }
        for state in statusStates {
            let view = statusBars[state.window] ?? NativeStatusBar()
            if view.superview == nil {
                addSubview(view)
                statusBars[state.window] = view
            }
            let split = workspace?.active.windows.first { $0.id.rawValue == state.window }
            let window = split?.id
            let buffer = split.flatMap { split in workspace?.state.buffers.first { $0.id == split.buffer } }
            view.opened = { [weak self, weak view] control, rect in
                guard let self, let view, let status = buffer?.status else { return }
                guard let window else { return }
                self.statusMenus.changed = { [weak self] change in self?.fileStatusChanged?(window, change) }
                let part: FileStatusMenus.Part =
                    switch control {
                    case .encoding: .encoding
                    case .lineEndings: .lineEndings
                    case .language: .language
                    }
                let menu = self.statusMenus.menu(part, status: status, modified: buffer?.modified ?? false)
                menu.popUp(positioning: nil, at: CGPoint(x: rect.minX, y: rect.maxY + 2), in: view)
            }
            // Clicks open menus only where file status changes can be sent.
            view.show(
                state, status: fileStatusChanged == nil ? nil : buffer?.status,
                mode: state.current ? ModeStatus(frame) : nil)
            // Hidden while windows slide, and where the line is off screen.
            let underDrawer = terminalDrawer.row == state.row && terminalDrawer.column == state.column
            view.isHidden = windowMotion != nil || state.row >= frame.height || underDrawer
            let rect = cellsRect(row: state.row, column: state.column, width: state.width)
            if view.frame != rect { view.frame = rect }
            if !view.isHidden {
                covers.append(
                    .init(
                        row: state.row, columns: state.column..<state.column + state.width,
                        background: state.background))
            }
        }
    }

    private var colors = ColorSnapshot()

    /// A ⌘-click landed on a colour: the colour and where it is, in this view.
    package var colorClicked: (ColorSwatch, NSRect) -> Void = { _, _ in }

    /// Shows a bar in each colour under its text; an empty snapshot clears them.
    package func showColors(_ snapshot: ColorSnapshot) {
        guard snapshot != colors else { return }
        colors = snapshot
        needsDisplay = true
    }

    /// The colour shown at a screen cell, if any.
    package func colorSwatch(row: Int, column: Int) -> ColorSwatch? {
        colors.swatches.first { $0.row == row && ($0.column..<($0.column + $0.width)).contains(column) }
    }

    /// Draws a rounded bar in each colour along the bottom of its text, with
    /// a faint outline so it shows on a background of the same colour. None
    /// under floats, or while windows slide.
    private func drawColors(_ screen: Screen, context: CGContext, only row: Int? = nil) {
        guard !colors.swatches.isEmpty, windowMotion == nil else { return }
        let frame = screen.frame
        let floats = frame.layers.filter(\.floating)
        let rgb = screen.palette.normal.foreground
        let outline = CGColor(
            srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 0.35)
        let scale = renderer.geometry.scale
        context.saveGState()
        for swatch in colors.swatches where row == nil || swatch.row == row {
            guard let color = swatch.rgb, swatch.row < frame.height,
                !colors.covers.contains(where: { $0.contains(row: swatch.row, column: swatch.column) }),
                !floats.contains(where: {
                    ($0.row..<($0.row + $0.height)).contains(swatch.row)
                        && ($0.column..<($0.column + $0.width)).contains(swatch.column)
                })
            else { continue }
            let cells = cellsRect(row: swatch.row, column: swatch.column, width: swatch.width)
            let height = max(2, (cellSize.height * 0.16 * scale).rounded() / scale)
            let bar = CGRect(x: cells.minX + 1, y: cells.maxY - height - 1, width: cells.width - 2, height: height)
            let path = CGPath(roundedRect: bar, cornerWidth: height / 2, cornerHeight: height / 2, transform: nil)
            context.addPath(path)
            context.setFillColor(
                CGColor(
                    srgbRed: CGFloat((color >> 16) & 255) / 255, green: CGFloat((color >> 8) & 255) / 255,
                    blue: CGFloat(color & 255) / 255, alpha: CGFloat(max(swatch.alpha, 0.15))))
            context.fillPath()
            context.addPath(path)
            context.setStrokeColor(outline)
            context.setLineWidth(1 / scale)
            context.strokePath()
        }
        context.restoreGState()
    }

    private var indentGuides = IndentGuides()

    /// Shows thin native indent guides; an empty value clears them.
    package func showIndentGuides(_ guides: IndentGuides) {
        guard guides != indentGuides else { return }
        indentGuides = guides
        needsDisplay = true
    }

    /// Draws each guide as a hairline at the left of its cell, only where
    /// the cell is blank and no float covers it, so a guide never crosses
    /// text or a pop-up. None while windows slide.
    private func drawIndentGuides(_ screen: Screen, context: CGContext, only: Int? = nil) {
        guard !indentGuides.rows.isEmpty, windowMotion == nil else { return }
        let frame = screen.frame
        let floats = frame.layers.filter(\.floating)
        let scale = renderer.geometry.scale
        let rgb = screen.palette.normal.foreground
        context.saveGState()
        context.setFillColor(
            CGColor(
                srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 0.18))
        let shown = only.map { row in indentGuides.rows[row].map { [row: $0] } ?? [:] } ?? indentGuides.rows
        for (row, columns) in shown where frame.rows.indices.contains(row) {
            let cells = frame.rows[row]
            for column in columns where cells.indices.contains(column) {
                guard cells[column].text == " ",
                    !indentGuides.covers.contains(where: { $0.contains(row: row, column: column) }),
                    !floats.contains(where: {
                        ($0.row..<($0.row + $0.height)).contains(row)
                            && ($0.column..<($0.column + $0.width)).contains(column)
                    })
                else { continue }
                let rect = cellsRect(row: row, column: column, width: 1)
                let x = (rect.minX * scale).rounded() / scale
                context.fill(CGRect(x: x, y: rect.minY, width: max(1 / scale, 1), height: rect.height))
            }
        }
        context.restoreGState()
    }

    /// Settings ▸ Blur behind see-through floats: under multigrid, a float
    /// with 'winblend' or 'pumblend' shows what is beneath it blurred, under
    /// its tinted background and crisp text, as Neovide's floating blur.
    package var floatBlur = false {
        didSet { if floatBlur != oldValue { needsDisplay = true } }
    }
    private lazy var blurContext = CIContext(options: [.cacheIntermediates: false])

    private func drawFloatBlur(_ screen: Screen, context: CGContext, focused: Bool) {
        guard floatBlur, !screen.frame.underlays.isEmpty else { return }
        let geometry = renderer.geometry
        let frame = screen.frame
        let radius = geometry.cell.height * 0.22
        let floats = frame.layers.reversed().filter(\.floating)
        for underlay in frame.underlays {
            let rect = cellsRect(row: underlay.row, column: underlay.column, width: underlay.width)
                .union(
                    cellsRect(row: underlay.row + underlay.height - 1, column: underlay.column, width: underlay.width)
                ).intersection(bounds)
            guard !rect.isEmpty, rect.intersects(context.boundingBoxOfClipPath) else { continue }
            let under = Screen(
                frame.replacing(underlay.beneath, row: underlay.row, column: underlay.column), palette: screen.palette)
            guard let image = blurredImage(under, rect: rect.insetBy(dx: -radius * 2, dy: -radius * 2), radius: radius)
            else { continue }
            context.saveGState()
            context.clip(to: rect)
            // The view is flipped; images draw bottom-up.
            let padded = rect.insetBy(dx: -radius * 2, dy: -radius * 2)
            context.translateBy(x: 0, y: padded.minY + padded.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: padded)
            context.restoreGState()
            let own = Screen(
                frame.replacing(underlay.own, row: underlay.row, column: underlay.column), palette: screen.palette)
            renderer.draw(
                own, in: context, bounds: rect, focused: focused, layout: fileLayout, cursor: false,
                tint: CGFloat(100 - underlay.blend) / 100)
            // Floats stacked above this one go back on top.
            guard let index = floats.firstIndex(where: { $0.grid == underlay.grid }) else { continue }
            for above in floats[(index + 1)...] {
                let top = cellsRect(row: above.row, column: above.column, width: above.width)
                    .union(cellsRect(row: above.row + above.height - 1, column: above.column, width: above.width))
                    .intersection(rect)
                guard !top.isEmpty else { continue }
                renderer.draw(screen, in: context, bounds: top, focused: focused, layout: fileLayout, cursor: false)
            }
        }
    }

    /// `screen` drawn over `rect` offscreen and blurred, for drawing at `rect`.
    private func blurredImage(_ screen: Screen, rect: CGRect, radius: CGFloat) -> CGImage? {
        let scale = renderer.geometry.scale
        let width = Int((rect.width * scale).rounded(.up))
        let height = Int((rect.height * scale).rounded(.up))
        guard width > 0, height > 0,
            let offscreen = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        offscreen.translateBy(x: 0, y: CGFloat(height))
        offscreen.scaleBy(x: scale, y: -scale)
        offscreen.translateBy(x: -rect.minX, y: -rect.minY)
        renderer.draw(screen, in: offscreen, bounds: rect, focused: false, layout: fileLayout, cursor: false)
        guard let sharp = offscreen.makeImage() else { return nil }
        let input = CIImage(cgImage: sharp)
        let blurred = input.clampedToExtent().applyingGaussianBlur(sigma: Double(radius * scale)).cropped(
            to: input.extent)
        return blurContext.createCGImage(blurred, from: input.extent)
    }

    private func drawFloatShadows(_ screen: Screen, context: CGContext) {
        guard floatShadows else { return }
        let floats = screen.frame.layers.filter(\.floating).reversed()
        guard !floats.isEmpty else { return }
        let geometry = renderer.geometry
        let dark =
            background.map { rgb in
                0.2126 * Double((rgb >> 16) & 255) + 0.7152 * Double((rgb >> 8) & 255) + 0.0722 * Double(rgb & 255)
                    < 128
            } ?? true
        for layer in floats {
            let rect = cellsRect(row: max(0, layer.row), column: max(0, layer.column), width: layer.width)
            let bottom = cellsRect(
                row: min(screen.frame.height - 1, layer.row + layer.height - 1), column: max(0, layer.column),
                width: layer.width)
            let box = rect.union(bottom).intersection(bounds)
            guard !box.isEmpty else { continue }
            context.saveGState()
            // Only outside the float: its own cells stay as Neovim drew them.
            context.addRect(bounds)
            context.addRect(box)
            context.clip(using: .evenOdd)
            context.setShadow(
                offset: CGSize(width: 0, height: geometry.cell.height * 0.25), blur: geometry.cell.height * 0.9,
                color: NSColor.black.withAlphaComponent(dark ? 0.6 : 0.3).cgColor)
            context.setFillColor(NSColor.black.cgColor)
            context.fill(box)
            context.restoreGState()
        }
    }

    private var scrollAnimation: ScrollAnimation?
    /// The screen before the animated scroll: its rows fill the gap.
    private var scrolledFrom: Screen?
    private var seenScroll = 0
    private var scrollTimer: Timer?

    /// The clock scrolling runs on. Tests hold it still with `holdScroll`.
    private var heldScrollTime: TimeInterval?
    private var scrollTime: TimeInterval { heldScrollTime ?? ProcessInfo.processInfo.systemUptime }

    /// Holds the scrolling clock at `seconds` after now, or lets it run.
    package func holdScroll(_ seconds: TimeInterval?) {
        let now = scrollTime
        heldScrollTime = seconds.map { now + $0 }
        needsDisplay = true
    }

    private func beginScrollAnimation(from old: Screen?, to next: Screen) {
        let scrolls = newScrolls(from: old, to: next)
        pendingScrolls = (pendingScrolls + scrolls).suffix(32)
        seenScroll = next.frame.sequence
        guard smoothScroll, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let old,
            old.frame.width == next.frame.width, old.frame.height == next.frame.height,
            let scroll = ScrollAnimation.latest(of: scrolls)
        else { return }
        let now = scrollTime
        var remaining = 0.0
        if usesRows, let current = scrollAnimation, GridLayers.Region(current.scroll) == GridLayers.Region(scroll) {
            remaining = current.offset(at: now)
        }
        scrollAnimation = ScrollAnimation(scroll, at: now, remaining: remaining)
        scrolledFrom = old
        guard scrollTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let animation = self.scrollAnimation else { return }
                let now = self.scrollTime
                if animation.finished(at: now) { self.endScrollAnimation() }
                if self.usesRows, self.rowsShown {
                    // The rows are drawn; only their layer moves.
                    self.gridLayers?.slide(to: animation.offset(at: now))
                } else {
                    self.needsDisplay = true
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        scrollTimer = timer
    }

    /// Scrolls since the rows' layers were last updated.
    private var pendingScrolls: [Frame.Scroll] = []

    /// The scrolls Neovim reported, and those it drew without saying so.
    private func newScrolls(from old: Screen?, to next: Screen) -> [Frame.Scroll] {
        let frame = next.frame
        var scrolls = frame.scrolls.filter { $0.sequence > seenScroll && $0.sequence <= frame.sequence }
        guard let old, rowLayers || smoothScroll else { return scrolls }
        var areas: [ScrollFinder.Area] = []
        let splits = frame.layers.filter(\.split)
        if !splits.isEmpty {
            areas = splits.map {
                ScrollFinder.Area(top: $0.row, bottom: $0.row + $0.height, left: $0.column, right: $0.column + $0.width)
            }
        } else if let workspace, workspace.state.columns == frame.width, workspace.state.rows == frame.height {
            areas = workspace.active.windows.filter { !$0.floating }.map {
                ScrollFinder.Area(top: $0.row, bottom: $0.row + $0.height, left: $0.column, right: $0.column + $0.width)
            }
        }
        if areas.isEmpty { areas = [ScrollFinder.Area(top: 0, bottom: frame.height, left: 0, right: frame.width)] }
        for area in areas {
            let reported = scrolls.contains {
                $0.top < area.bottom && $0.bottom > area.top && $0.left < area.right && $0.right > area.left
            }
            if !reported, let scroll = ScrollFinder.scroll(from: old.frame, to: frame, in: area) {
                scrolls.append(scroll)
            }
        }
        return scrolls
    }

    /// The animated scroll's current offset in rows, for tests. nil when none.
    package var scrollAnimationRows: Double? {
        scrollAnimation?.offset(at: scrollTime)
    }

    private func endScrollAnimation() {
        scrollTimer?.invalidate()
        scrollTimer = nil
        scrollAnimation = nil
        scrolledFrom = nil
        gridLayers?.endSlide()
    }

    /// Draws the scrolled region partway: the new rows shifted back toward
    /// where they were, and the rows that scrolled away in the gap.
    private func drawScrollAnimation(_ screen: Screen, context: CGContext, focused: Bool) {
        guard let animation = scrollAnimation, let previous = scrolledFrom else { return }
        let rows = animation.offset(at: scrollTime)
        let scroll = animation.scroll
        guard rows != 0, scroll.bottom <= screen.frame.height, scroll.right <= screen.frame.width else { return }
        let geometry = renderer.geometry
        let width = scroll.right - scroll.left
        let region = geometry.rect(row: scroll.top, column: scroll.left, width: width)
            .union(geometry.rect(row: scroll.bottom - 1, column: scroll.left, width: width))
        let center = CGPoint(x: region.midX, y: region.minY + geometry.cell.height / 2)
        let slice = fileLayout.slices.first { $0.source.contains(center) }?.offset ?? 0
        let shown = region.offsetBy(dx: 0, dy: slice)
        let shift = (CGFloat(rows) * geometry.cell.height * geometry.scale).rounded() / geometry.scale

        context.saveGState()
        context.clip(to: shown)
        context.translateBy(x: 0, y: slice + shift)
        renderer.draw(screen, in: context, bounds: region, focused: focused, cursor: false)
        context.restoreGState()

        let gap =
            shift > 0
            ? CGRect(x: shown.minX, y: shown.minY, width: shown.width, height: min(shift, shown.height))
            : CGRect(
                x: shown.minX, y: max(shown.minY, shown.maxY + shift), width: shown.width,
                height: min(-shift, shown.height))
        let old = slice + shift - CGFloat(scroll.rows) * geometry.cell.height
        context.saveGState()
        context.clip(to: gap)
        context.translateBy(x: 0, y: old)
        renderer.draw(previous, in: context, bounds: gap.offsetBy(dx: 0, dy: -old), focused: focused, cursor: false)
        context.restoreGState()
    }
    private var cursorTimer: Timer?
    private var cursorMoved: TimeInterval = 0
    private var cursorVisible = true
    private var cursorOffset: CGFloat = 0
    private var drawnCursor = CGRect.null
    private var cursorKey: CursorKey?

    /// What makes the cursor move or change shape.
    private struct CursorKey: Equatable {
        let row: Int
        let column: Int
        let width: Int
        let shape: Frame.CursorStyle
    }

    private var effectiveMotion: CursorMotion {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .off : cursorMotion
    }

    /// The cursor's cell in view points, moved past any file strip above it.
    private func cursorTarget(_ screen: Screen) -> (rect: CGRect, offset: CGFloat)? {
        guard let cursor = screen.cursor else { return nil }
        let rect = renderer.geometry.cursorRect(cursor)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let offset = fileLayout.slices.first { $0.source.contains(center) }?.offset ?? 0
        return (rect.offsetBy(dx: 0, dy: offset), offset)
    }

    /// A run of grid cells in this view's coordinates, below any file strip.
    package func cellsRect(row: Int, column: Int, width: Int) -> CGRect {
        let rect = renderer.geometry.rect(row: row, column: column, width: width)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let offset = fileLayout.slices.first { $0.source.contains(center) }?.offset ?? 0
        return rect.offsetBy(dx: 0, dy: offset)
    }

    /// This view's frame in `bounds` for Zen mode's size, on whole points.
    package func centered(_ zen: ZenMode, in bounds: CGRect) -> CGRect {
        let cell = renderer.geometry.cell
        let whole = renderer.geometry.grid(for: bounds.size)
        // What the grid leaves over: the padding and a part of a cell.
        let columns = ZenMode.cells(zen.width, of: whole.columns)
        let rows = ZenMode.cells(zen.height, of: whole.rows)
        let width =
            columns == whole.columns
            ? bounds.width : min(bounds.width, ceil(bounds.width - CGFloat(whole.columns - columns) * cell.width))
        let height =
            rows == whole.rows
            ? bounds.height : min(bounds.height, ceil(bounds.height - CGFloat(whole.rows - rows) * cell.height))
        return CGRect(
            x: floor((bounds.width - width) / 2), y: floor((bounds.height - height) / 2), width: width, height: height)
    }

    /// One cell's size and the grid's font, for a native field drawn over text.
    package var cellSize: CGSize { renderer.geometry.cell }
    package var gridFont: NSFont { renderer.baseFont }

    /// The cursor's cell in this view's coordinates, for anchoring native
    /// menus and fields where the user is typing.
    package var cursorRect: CGRect? {
        guard let screen else { return nil }
        return cursorTarget(screen)?.rect
    }

    private func updateCursor(jump: Bool) {
        guard let screen, let cursor = screen.cursor, let target = cursorTarget(screen) else {
            cursorKey = nil
            stopCursorTimer()
            return
        }
        let key = CursorKey(row: cursor.row, column: cursor.column, width: cursor.width, shape: cursor.style)
        let now = ProcessInfo.processInfo.systemUptime
        if key != cursorKey || target.rect != animator.target || jump {
            if cursorKey != nil, !jump, effectiveParticles != .off, let previous = animator.target {
                particles.jump(from: previous, to: target.rect, mode: effectiveParticles, at: now)
            }
            animator.move(to: target.rect, at: now, motion: effectiveMotion, jump: jump || cursorKey == nil)
            cursorKey = key
            cursorOffset = target.offset
            cursorMoved = now
            cursorVisible = true
        }
        scheduleCursor()
    }

    private func jumpCursor() { updateCursor(jump: true) }

    private func scheduleCursor() {
        let now = ProcessInfo.processInfo.systemUptime
        var delay = Double.infinity
        // Particles that died since the tick began still need one to clear them.
        let particlesLeft = particles.alive(at: now) || !drawnParticles.isNull
        if !animator.settled(at: now) || particlesLeft || shine != nil { delay = 1.0 / 120 }
        if let cursor = screen?.cursor, window?.isKeyWindow == true {
            let blink = CursorBlink(wait: cursor.style.blinkWait, on: cursor.style.blinkOn, off: cursor.style.blinkOff)
            let phase = blink.phase(after: now - cursorMoved)
            if phase.visible != cursorVisible {
                cursorVisible = phase.visible
                invalidateCursor()
            }
            delay = min(delay, phase.next)
        } else if !cursorVisible {
            cursorVisible = true
            invalidateCursor()
        }
        guard delay.isFinite else {
            stopCursorTimer()
            return
        }
        cursorTimer?.invalidate()
        let timer = Timer(timeInterval: max(delay, 1.0 / 240), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.invalidateCursor()
                self.scheduleCursor()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        cursorTimer = timer
    }

    private func stopCursorTimer() {
        cursorTimer?.invalidate()
        cursorTimer = nil
    }

    /// What an animation tick at `now` must redraw: the cursor where it was
    /// drawn and where it is, and the particles likewise.
    package func animatedAreas(at now: TimeInterval) -> [CGRect] {
        [
            drawnCursor.union(animator.quad(at: now).bounds),
            drawnParticles.union(particles.bounds(at: now) ?? .null),
            shine?.bounds ?? .null,
        ].filter { !$0.isNull }.map { $0.insetBy(dx: -2, dy: -2) }
    }

    private func invalidateCursor() {
        let now = ProcessInfo.processInfo.systemUptime
        if rowsShown, usesRows {
            showCursorLayer()
        } else {
            for area in animatedAreas(at: now) { setNeedsDisplay(area) }
        }
        if !particles.alive(at: now) { drawnParticles = .null }
        // This tick erases it.
        if shine?.alive(at: now) == false { shine = nil }
    }

    /// Focus changes redraw the outline and restart the blink.
    package func focusChanged() {
        cursorMoved = ProcessInfo.processInfo.systemUptime
        cursorVisible = true
        scheduleCursor()
        placeFolders()
        needsDisplay = true
    }

    // MARK: Background

    /// `#rrggbb` drawn where Neovim reports no default background.
    package var fallbackBackground: Int? {
        didSet { if fallbackBackground != oldValue { refreshBackground() } }
    }
    /// 1 is opaque.
    package var opacity: Double = 1 {
        didSet {
            guard opacity != oldValue else { return }
            renderer.coverOpacity = CGFloat(opacity)
            refreshBackground()
            needsDisplay = true
        }
    }
    /// Notifies the window to update its transparency and blur.
    package var backgroundChanged: (_ rgb: Int, _ opacity: Double) -> Void = { _, _ in }

    /// The editor's background as drawn, opacity included. The window
    /// paints its title bar with it.
    package private(set) var canvasColor: CGColor?

    /// The frame as Neovim sent it, before any fallback background.
    private var rawScreen: Screen?

    private func refreshBackground() {
        background = nil
        fallbackPalette = nil
        if let rawScreen { display(rawScreen) }
    }

    private var fallbackPalette: (revision: Int, background: Int, palette: Palette)?

    /// Rebuilds the palette only when highlights or the fallback change.
    private func withFallback(_ screen: Screen) -> Screen {
        guard let fallbackBackground, !hasReportedBackground(screen) else { return screen }
        let revision = screen.frame.highlightRevision
        if let cached = fallbackPalette, cached.revision == revision, cached.background == fallbackBackground {
            return Screen(screen.frame, palette: cached.palette)
        }
        let palette = Palette(screen.frame, background: fallbackBackground)
        fallbackPalette = (revision, fallbackBackground, palette)
        return Screen(screen.frame, palette: palette)
    }

    /// From the title observer. Neovim reports black or white as the default
    /// background when Normal has none, so the report alone cannot be trusted.
    package var neovimHasBackground: Bool? {
        didSet { if neovimHasBackground != oldValue { refreshBackground() } }
    }

    private func hasReportedBackground(_ screen: Screen) -> Bool {
        guard neovimHasBackground != false else { return false }
        return screen.frame.highlights[0]?.background.map { (0...0xff_ffff).contains($0) } ?? false
    }

    private func resolvedBackground(_ screen: Screen) -> (rgb: Int, explicit: Bool) {
        let reported = screen.frame.highlights[0]?.background.flatMap { (0...0xff_ffff).contains($0) ? $0 : nil }
        if let reported, hasReportedBackground(screen) { return (reported, true) }
        return (fallbackBackground ?? screen.palette.normal.background, false)
    }

    package init(demo: Bool, scale: CGFloat, typography: Typography = Typography()) {
        let renderer = GridRenderer(scale: scale)
        renderer.typography = typography
        renderer.configure(frame: nil, scale: scale)
        self.renderer = renderer
        self.demo = demo
        let size = renderer.geometry.viewport(for: GridSize(columns: 112, rows: 32))
        super.init(frame: CGRect(origin: .zero, size: size))
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { return nil }

    package override var isFlipped: Bool { true }
    package override var isOpaque: Bool { opacity >= 1 }
    package override var acceptsFirstResponder: Bool { true }
    package var fileStripCount: Int { strips.count }
    package var gridSize: GridSize {
        renderer.geometry.grid(for: CGSize(width: bounds.width, height: bounds.height - fileLayout.reserved))
    }

    private var scrollbars: [Int: ScrollMarkers] = [:]
    private var scrollStates: [ScrollWindow] = []

    /// A scrollbar asked for a window's first line to change.
    package var scrollRequested: (_ window: Int, _ top: Int) -> Void = { _, _ in }
    /// A Git mark on a scrollbar was clicked: the window, the lines the mark
    /// covers, and the mark's rect in this view. Nil leaves marks to scroll.
    package var hunkRequested: ((_ window: Int, _ lines: ClosedRange<Int>, _ rect: CGRect) -> Void)?

    /// Shows a scrollbar over each window's right edge; an empty list clears them.
    package func showScrollbars(_ windows: [ScrollWindow]) {
        scrollStates = windows
        placeScrollbars()
    }

    /// Set while native scrollbars are on. Under multigrid, every window then
    /// gets one straight from Neovim's viewport reports, before the observer
    /// has sent its marks, and its place and lines follow each frame.
    package var viewportScrollbars = false {
        didSet { if viewportScrollbars != oldValue { placeScrollbars() } }
    }

    /// The scrollbars to show: the observer's, with each window's lines and
    /// text area taken from the grid where multigrid reports them, plus any
    /// window the observer has not reported yet.
    private func effectiveScrollStates() -> [(state: ScrollWindow, grid: Int?)] {
        let layers = (screen?.frame.layers ?? []).filter { $0.split && $0.window != nil && $0.viewport != nil }
        guard viewportScrollbars, !layers.isEmpty else { return scrollStates.map { ($0, nil) } }
        let byWindow = Dictionary(layers.map { ($0.window ?? 0, $0) }) { first, _ in first }
        func state(_ layer: Frame.GridPlacement, markers: ScrollWindow?) -> ScrollWindow {
            let view = layer.viewport!
            let height = max(0, layer.height - layer.marginTop - layer.marginBottom)
            return ScrollWindow(
                window: layer.window ?? 0, row: layer.row + layer.marginTop, column: layer.column,
                width: layer.width, height: height, top: view.top, bottom: view.bottom, cursor: view.cursor,
                lines: view.lines, diagnostics: markers?.diagnostics ?? [], search: markers?.search ?? [],
                git: markers?.git ?? [])
        }
        var result = scrollStates.map { known -> (state: ScrollWindow, grid: Int?) in
            guard let layer = byWindow[known.window] else { return (known, nil) }
            return (state(layer, markers: known), layer.grid)
        }
        let reported = Set(scrollStates.map(\.window))
        for layer in layers where !reported.contains(layer.window ?? 0) {
            result.append((state(layer, markers: nil), layer.grid))
        }
        return result
    }

    private func placeScrollbars() {
        let states = quiet ? [] : effectiveScrollStates()
        let wanted = Set(states.map(\.state.window))
        for (id, view) in scrollbars where !wanted.contains(id) {
            view.removeFromSuperview()
            scrollbars[id] = nil
        }
        let geometry = renderer.geometry
        for (state, grid) in states {
            // Too narrow or short for a bar to help.
            guard state.width >= 20, state.height >= 3 else {
                scrollbars.removeValue(forKey: state.window)?.removeFromSuperview()
                continue
            }
            let view = scrollbars[state.window] ?? ScrollMarkers()
            if view.superview == nil {
                view.scrollTo = { [weak self] top in self?.scrollRequested(state.window, top) }
                addSubview(view)
                scrollbars[state.window] = view
            }
            view.scrollTo = { [weak self] top in self?.scrollRequested(state.window, top) }
            view.hunkClicked =
                hunkRequested == nil
                ? nil
                : { [weak self, weak view] lines, rect in
                    guard let self, let view else { return }
                    self.hunkRequested?(state.window, lines, self.convert(rect, from: view))
                }
            var top = fileLayout.displayPoint(geometry.rect(row: state.row, column: state.column).origin)
            var right = geometry.rect(row: state.row, column: state.column + state.width).minX
            var height = geometry.cell.height * CGFloat(state.height)
            if let (target, box) = riding(grid: grid) {
                // Keep the bar's place within its moving window.
                top.y = box.minY + top.y - target.minY
                right = box.maxX - (target.maxX - right)
                height = max(0, height + box.height - target.height)
            }
            let frame = CGRect(x: right - ScrollMarkers.width, y: top.y, width: ScrollMarkers.width, height: height)
            if view.frame != frame { view.frame = frame }
            view.show(state)
        }
    }

    private var foldGutters: [Int: FoldGutter] = [:]
    private var foldStates: [FoldWindow] = []
    private var foldCovers: [FoldSnapshot.Cover] = []

    /// A fold triangle was clicked: the window, the fold's line, and whether
    /// Option asked for the folds inside it too.
    package var foldToggled: (_ window: Int, _ line: Int, _ recursive: Bool) -> Void = { _, _, _ in }

    /// Shows fold triangles over each window's fold column; an empty list clears them.
    package func showFolds(_ windows: [FoldWindow], covers: [FoldSnapshot.Cover] = []) {
        foldStates = windows
        foldCovers = covers
        placeFolds()
    }

    /// Rows whose fold column Neovim's text is hidden in, for tests.
    package var hiddenFoldRows: [Int] { renderer.hiddenText.keys.sorted() }

    /// Cells a native view draws instead of the grid.
    private var statusCovers: [GridRenderer.Cover] = []
    private var folderCovers: [GridRenderer.Cover] = []

    private func coverCells() {
        let covers = statusCovers + folderCovers
        guard renderer.covers != covers else { return }
        renderer.covers = covers
        needsDisplay = true
    }

    /// Rows a native folder list draws over, for tests.
    var folderRows: [Int] { Set(folderCovers.map(\.row)).sorted() }

    /// What floats cover: under multigrid their place is in the frame;
    /// otherwise Neovim reports it.
    private func covers(_ reported: [FoldSnapshot.Cover]) -> [FoldSnapshot.Cover] {
        guard let frame = screen?.frame, !frame.layers.isEmpty else { return reported }
        return frame.layers.filter { $0.floating || $0.message }.map {
            FoldSnapshot.Cover(row: $0.row, column: $0.column, width: $0.width, height: $0.height)
        }
    }

    private var folderViews: [Int: any WindowContentView] = [:]
    private var folders = FolderSnapshot()
    /// The cursor is on a native list's row, which stands for it.
    private var cursorInFolder = false

    /// An entry of a native folder list was clicked, or double-clicked to open.
    package var folderEntryChosen: (_ window: Int, _ line: Int, _ open: Bool) -> Void = { _, _, _ in }

    /// Shows Oil's folders as native lists; an empty snapshot clears them.
    package func showFolders(_ snapshot: FolderSnapshot) {
        folders = snapshot
        placeFolders()
    }

    private func placeFolders() {
        guard !folders.windows.isEmpty || !folderViews.isEmpty else { return }
        let wanted = Set(folders.windows.map(\.window))
        for (id, view) in folderViews where !wanted.contains(id) {
            view.removeFromSuperview()
            folderViews[id] = nil
        }
        var drawn: [GridRenderer.Cover] = []
        var onCursor = false
        defer {
            folderCovers = drawn
            coverCells()
            if cursorInFolder != onCursor {
                cursorInFolder = onCursor
                needsDisplay = true
            }
        }
        guard let screen else { return }
        let frame = screen.frame
        let covers = covers(folders.covers)
        for state in folders.windows {
            var top = state.row
            // As for folds: under multigrid, the frame knows a new place first.
            if let layer = frame.layers.first(where: { $0.split && $0.window == state.window }) {
                top = layer.row + layer.marginTop
            }
            let columns = state.column..<(state.column + state.width)
            guard top >= 0, top + state.height <= frame.height, columns.upperBound <= frame.width else {
                folderViews.removeValue(forKey: state.window)?.removeFromSuperview()
                continue
            }
            let over = covers.filter {
                $0.row < top + state.height && $0.row + $0.height > top && $0.column < columns.upperBound
                    && $0.column + $0.width > columns.lowerBound
            }
            for row in top..<(top + state.height) {
                let floats = over.filter { row >= $0.row && row < $0.row + $0.height }
                var left = IndexSet(integersIn: columns)
                for float in floats { left.remove(integersIn: float.column..<(float.column + float.width)) }
                // The window's own background, without its guides or cursor line.
                drawn += left.rangeView.map { GridRenderer.Cover(row: row, columns: $0, background: nil) }
            }
            if let cursor = frame.cursor, state.current, (top..<(top + state.height)).contains(cursor.row),
                drawn.contains(where: { $0.row == cursor.row && $0.columns.contains(cursor.column) })
            {
                onCursor = true
            }
            if let old = folderViews[state.window], (old is ChatView) != (state.chat != nil) {
                old.removeFromSuperview()
                folderViews[state.window] = nil
            }
            let view = folderViews[state.window] ?? (state.chat == nil ? FolderListView() : ChatView())
            if view.superview == nil {
                addSubview(view)
                folderViews[state.window] = view
            }
            let window = state.window
            view.choose = { [weak self] line, open in
                guard let self else { return }
                self.window?.makeFirstResponder(self)
                self.folderEntryChosen(window, line, open)
            }
            (view as? ChatView)?.typed = { [weak self] event in
                guard let self else { return }
                self.window?.makeFirstResponder(self)
                self.keyDown(with: event)
            }
            let rects = (top..<(top + state.height)).map {
                cellsRect(row: $0, column: state.column, width: state.width)
            }
            var bounds = rects.reduce(rects[0]) { $0.union($1) }
            let origin = bounds.origin
            func local(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: -origin.x, dy: -origin.y) }
            if let (target, box) = riding(grid: grid(showing: state.window)) {
                bounds.origin.x += box.minX - target.minX
                bounds.origin.y += box.minY - target.minY
            }
            if view.frame != bounds { view.frame = bounds }
            view.show(
                state, rows: rects.map(local),
                covered: over.flatMap { cover in
                    (max(top, cover.row)..<min(top + state.height, cover.row + cover.height)).map {
                        local(cellsRect(row: $0, column: cover.column, width: cover.width))
                    }
                }, focused: self.window?.isKeyWindow == true)
        }
    }

    private func placeFolds() {
        let wanted = Set(foldStates.map(\.window))
        for (id, view) in foldGutters where !wanted.contains(id) {
            view.removeFromSuperview()
            foldGutters[id] = nil
        }
        var hidden: [Int: [Int]] = [:]
        defer {
            if renderer.hiddenText != hidden {
                renderer.hiddenText = hidden
                needsDisplay = true
            }
        }
        guard let screen else { return }
        let frame = screen.frame
        // A float over the column shows whole, with no triangles on it.
        let covers = covers(foldCovers)
        func covered(_ row: Int, _ column: Int) -> Bool {
            covers.contains {
                row >= $0.row && row < $0.row + $0.height && column >= $0.column && column < $0.column + $0.width
            }
        }
        for reported in foldStates {
            // Under multigrid, the window's place comes from its grid, which
            // is current before the observer reports a new layout.
            var state = reported
            if let layer = frame.layers.first(where: { $0.split && $0.window == reported.window }) {
                let rows = layer.row + layer.marginTop - reported.row
                state = FoldWindow(
                    window: reported.window, row: reported.row + rows, column: layer.column, height: reported.height,
                    folds: reported.folds.map {
                        FoldWindow.Fold(row: $0.row + rows, line: $0.line, closed: $0.closed, level: $0.level)
                    })
            }
            guard state.height > 0, state.row >= 0, state.row + state.height <= frame.height,
                (0..<frame.width).contains(state.column)
            else {
                foldGutters.removeValue(forKey: state.window)?.removeFromSuperview()
                continue
            }
            for row in state.row..<(state.row + state.height) where !covered(row, state.column) {
                hidden[row, default: []].append(state.column)
            }
            state = FoldWindow(
                window: state.window, row: state.row, column: state.column, height: state.height,
                folds: state.folds.filter { !covered($0.row, state.column) })
            let view = foldGutters[state.window] ?? FoldGutter()
            if view.superview == nil {
                addSubview(view)
                foldGutters[state.window] = view
            }
            view.toggle = { [weak self] line, recursive in self?.foldToggled(state.window, line, recursive) }
            let rects = (state.row..<(state.row + state.height)).map {
                cellsRect(row: $0, column: state.column, width: 1)
            }
            var bounds = rects.reduce(rects[0]) { $0.union($1) }
            let rows = rects.map { $0.offsetBy(dx: -bounds.minX, dy: -bounds.minY) }
            if let (target, box) = riding(grid: grid(showing: state.window)) {
                // Ride the moving window, keeping the column's place in it.
                bounds.origin.x += box.minX - target.minX
                bounds.origin.y += box.minY - target.minY
            }
            if view.frame != bounds { view.frame = bounds }
            view.show(state, rows: rows)
            window?.invalidateCursorRects(for: view)
        }
    }

    private var scopeHeaders: [Int: ScopeHeader] = [:]
    private var scopeStates: [ScopeWindow] = []

    /// A sticky header line was clicked: the window and the line to go to.
    package var scopeChosen: (_ window: Int, _ line: Int) -> Void = { _, _ in }

    /// Shows a sticky header over each listed window; an empty list clears them.
    package func showScopes(_ windows: [ScopeWindow]) {
        scopeStates = windows
        placeScopes()
    }

    private func placeScopes() {
        let wanted = Set(scopeStates.map(\.window))
        for (id, view) in scopeHeaders where !wanted.contains(id) {
            view.removeFromSuperview()
            scopeHeaders[id] = nil
        }
        guard let screen else { return }
        let palette = screen.palette.normal
        func color(_ rgb: Int) -> NSColor {
            NSColor(
                srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        for state in scopeStates {
            guard state.row + state.lines.count <= screen.frame.height, state.column < screen.frame.width else {
                scopeHeaders.removeValue(forKey: state.window)?.removeFromSuperview()
                continue
            }
            let view = scopeHeaders[state.window] ?? ScopeHeader()
            if view.superview == nil {
                addSubview(view)
                scopeHeaders[state.window] = view
            }
            let window = state.window
            view.jump = { [weak self] line in self?.scopeChosen(window, line) }
            var rect = cellsRect(row: state.row, column: state.column, width: state.width)
            rect.size.height = cellSize.height * CGFloat(state.lines.count)
            if let (target, box) = riding(grid: grid(showing: state.window)) {
                rect.origin.x += box.minX - target.minX
                rect.origin.y += box.minY - target.minY
            }
            if view.frame != rect { view.frame = rect }
            view.show(
                state, font: gridFont, cell: cellSize, foreground: color(palette.foreground),
                background: color(palette.background))
        }
    }

    /// The native folder lists shown, by window, for tests.
    var folderLists: [Int: FolderListView] { folderViews.compactMapValues { $0 as? FolderListView } }
    var chatViews: [Int: ChatView] { folderViews.compactMapValues { $0 as? ChatView } }

    /// The sticky headers shown, by window, for tests.
    package var scopeHeaderViews: [Int: NSView] { scopeHeaders }

    private var lightbulbButton: NSButton?
    private var lightbulb: Lightbulb?

    /// The lightbulb was clicked: the host runs code actions.
    package var lightbulbClicked: () -> Void = {}

    /// Shows a lightbulb at a screen cell, or hides it.
    package func showLightbulb(_ bulb: Lightbulb?) {
        lightbulb = bulb
        placeLightbulb()
    }

    private func placeLightbulb() {
        guard let bulb = lightbulb, let frame = screen?.frame, bulb.row < frame.height, bulb.column < frame.width
        else {
            lightbulbButton?.isHidden = true
            return
        }
        let button: NSButton
        if let existing = lightbulbButton {
            button = existing
        } else {
            let image = NSImage(systemSymbolName: "lightbulb.fill", accessibilityDescription: "Code actions")
            button = NSButton(image: image ?? NSImage(), target: self, action: #selector(lightbulbPressed))
            button.isBordered = false
            button.imageScaling = .scaleProportionallyDown
            button.contentTintColor = .systemYellow
            addSubview(button)
            lightbulbButton = button
        }
        let cell = cellsRect(row: bulb.row, column: bulb.column, width: 1)
        let side = min(cell.width * 1.4, cell.height)
        button.frame = CGRect(x: cell.minX, y: cell.midY - side / 2, width: side, height: side)
        button.toolTip = bulb.count == 1 ? "1 code action (⌘.)" : "\(bulb.count) code actions (⌘.)"
        button.setAccessibilityLabel(button.toolTip)
        button.isHidden = false
    }

    @objc private func lightbulbPressed() { lightbulbClicked() }

    /// The lightbulb's frame while shown, for tests.
    package var lightbulbFrame: CGRect? {
        lightbulbButton.flatMap { $0.isHidden ? nil : $0.frame }
    }

    private let breadcrumbs = BreadcrumbBar()
    private var breadcrumbWindow: WindowID?

    /// A breadcrumb was chosen: the symbol's index in the outline.
    package var breadcrumbChosen: (Int) -> Void = { _ in }

    /// Shows `crumbs` in the file strip of `window`, or clears them. A window
    /// with its own 'winbar' (nvim-navic, barbecue, dropbar) has no strip, so
    /// it shows none.
    package func showBreadcrumbs(_ crumbs: [Crumb], in window: WindowID?) {
        breadcrumbs.chosen = { [weak self] index in self?.breadcrumbChosen(index) }
        breadcrumbs.show(crumbs)
        breadcrumbWindow = crumbs.isEmpty ? nil : window
        attachBreadcrumbs()
    }

    private func attachBreadcrumbs() {
        for (id, strip) in strips {
            strip.trail = id == breadcrumbWindow ? breadcrumbs : (strip.trail === breadcrumbs ? nil : strip.trail)
            strip.needsLayout = true
        }
        if let breadcrumbWindow, strips[breadcrumbWindow] == nil { breadcrumbs.removeFromSuperview() }
    }

    func updateFiles(_ projection: WorkspaceProjection?) {
        workspace = projection
        layoutFiles()
    }

    /// Set by the host to show each split's file status; nil hides it.
    package var fileStatusChanged: ((WindowID, FileStatusChange) -> Void)? {
        didSet {
            guard (fileStatusChanged == nil) != (oldValue == nil) else { return }
            for (id, strip) in strips { strip.statusChange = statusChange(for: id) }
        }
    }

    private func statusChange(for window: WindowID) -> ((FileStatusChange) -> Void)? {
        guard fileStatusChanged != nil else { return nil }
        return { [weak self] change in self?.fileStatusChanged?(window, change) }
    }

    private func layoutFiles() {
        let old = fileLayout.reserved
        if let workspace, let frame = screen?.frame {
            fileLayout = FileStripLayout(
                workspace, geometry: renderer.geometry, viewport: bounds.size,
                columns: frame.width, rows: frame.height, transient: frame.mode.hasPrefix("cmdline"))
        } else {
            fileLayout = FileStripLayout()
        }
        let visible = Set(fileLayout.headers.map { $0.window.id })
        for id in strips.keys where !visible.contains(id) { strips.removeValue(forKey: id)?.removeFromSuperview() }
        for header in fileLayout.headers {
            let id = header.window.id
            let strip: TabStrip
            if let existing = strips[id] {
                strip = existing
            } else {
                strip = TabStrip()
                strip.canvas = canvasColor.flatMap(NSColor.init(cgColor:))
                strip.submit = { [weak self] in self?.workspaceAction($0) }
                strip.statusChange = statusChange(for: id)
                strip.dragOutside = { [weak self] buffer, point, commit in
                    self?.tabCarried(buffer, from: id, at: point, commit: commit) ?? false
                }
                addSubview(strip)
                strips[id] = strip
            }
            strip.frame = header.rect
            strip.update(workspace, split: header.window)
        }
        attachBreadcrumbs()
        placeScrollbars()
        placeFolds()
        updateWindowMotion()
        placeLightbulb()
        placeScopes()
        placeStatusBars()
        placeFolders()
        placeCallouts()
        placeMinimaps()
        placeTerminalBar()
        if old != fileLayout.reserved { viewportChanged(gridSize) }
        if hasMarkedText() {
            placeComposition()
            inputContext?.invalidateCharacterCoordinates()
        }
        updateCursor(jump: false)
        needsDisplay = true
    }

    // MARK: Carrying a file tab out of its strip

    /// Set by the host: whether a window point is over the workspace bar,
    /// which lights up while `highlight` is true.
    package var workspaceBarTarget: ((_ point: CGPoint?, _ highlight: Bool) -> Bool)?

    /// A file tab carried over the editor: another split shows the file, the
    /// workspace bar opens it in a new workspace. Returns whether the point
    /// is such a target; `commit` performs the drop.
    package func tabCarried(_ buffer: BufferID, from source: WindowID, at windowPoint: CGPoint?, commit: Bool)
        -> Bool
    {
        guard let windowPoint else {
            showDrop(nil)
            _ = workspaceBarTarget?(nil, false)
            return false
        }
        if workspaceBarTarget?(windowPoint, !commit) == true {
            showDrop(nil)
            if commit { workspaceAction(.newWorkspace(buffer)) }
            return true
        }
        if let target = dropTarget(at: convert(windowPoint, from: nil)), target.window != source {
            showDrop(commit ? nil : target.rect)
            if commit { workspaceAction(.show(buffer, in: target.window)) }
            return true
        }
        showDrop(nil)
        return false
    }

    // MARK: Dropping files and folders

    /// Accept files and folders dragged from Finder or another app.
    package var acceptsDrops = false {
        didSet {
            guard acceptsDrops != oldValue else { return }
            if acceptsDrops { registerForDraggedTypes([.fileURL]) } else { unregisterDraggedTypes() }
        }
    }
    /// Dropped folders, each to open in a window of its own.
    package var openFolders: ([String]) -> Void = { _ in }
    private lazy var dropHighlight: NSView = {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.cornerRadius = 4
        view.layer?.borderWidth = 2
        view.isHidden = true
        return view
    }()

    private static func isFolder(_ path: String) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue
    }

    private func droppedPaths(_ info: NSDraggingInfo) -> [String] {
        let urls =
            info.draggingPasteboard.readObjects(
                forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return (urls ?? []).map(\.path)
    }

    /// The split under `point` and its area, file strip included.
    package func dropTarget(at point: CGPoint) -> (window: WindowID, rect: CGRect)? {
        guard let workspace else { return nil }
        let geometry = renderer.geometry
        for window in workspace.active.windows where !window.floating {
            let origin = fileLayout.displayPoint(geometry.rect(row: window.row, column: window.column).origin)
            var rect = CGRect(
                x: origin.x, y: origin.y, width: geometry.cell.width * CGFloat(window.width),
                height: geometry.cell.height * CGFloat(window.height))
            if let header = fileLayout.headers.first(where: { $0.window.id == window.id }) {
                rect = rect.union(header.rect)
            }
            if rect.contains(point) { return (window.id, rect) }
        }
        return nil
    }

    package override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    package override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let paths = droppedPaths(sender)
        guard acceptsDrops, !paths.isEmpty else {
            showDrop(nil)
            return []
        }
        // Files light up the split they will open in; folders, and paths to insert, the window.
        let point = convert(sender.draggingLocation, from: nil)
        if NSEvent.modifierFlags.contains(.shift) {
            showDrop(bounds)
            return .copy
        }
        let files = paths.contains { !Self.isFolder($0) }
        showDrop(files ? dropTarget(at: point)?.rect ?? bounds : bounds)
        return .copy
    }

    package override func draggingExited(_ sender: NSDraggingInfo?) { showDrop(nil) }
    package override func draggingEnded(_ sender: NSDraggingInfo) { showDrop(nil) }

    package override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        showDrop(nil)
        let paths = droppedPaths(sender)
        guard acceptsDrops, !paths.isEmpty else { return false }
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        window?.makeKeyAndOrderFront(nil)
        // Shift inserts the paths at the cursor instead, as a terminal does.
        if NSEvent.modifierFlags.contains(.shift) {
            return sendAction(.edit(.paste(insertedPaths(paths))))
        }
        let folders = paths.filter(Self.isFolder)
        let files = paths.filter { !Self.isFolder($0) }
        if !files.isEmpty {
            let target = dropTarget(at: convert(sender.draggingLocation, from: nil))?.window
            workspaceAction(.drop(files, in: target, split: NSEvent.modifierFlags.contains(.option)))
        }
        if !folders.isEmpty { openFolders(folders) }
        return true
    }

    private func showDrop(_ rect: CGRect?) {
        guard let rect else {
            dropHighlight.isHidden = true
            return
        }
        let accent = NSColor.controlAccentColor
        dropHighlight.layer?.borderColor = accent.cgColor
        dropHighlight.layer?.backgroundColor = accent.withAlphaComponent(0.12).cgColor
        let frame = rect.insetBy(dx: 1, dy: 1)
        if subviews.last !== dropHighlight { addSubview(dropHighlight) }
        if dropHighlight.isHidden {
            dropHighlight.frame = frame
            dropHighlight.isHidden = false
        } else if dropHighlight.frame != frame {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.12
                context.allowsImplicitAnimation = true
                dropHighlight.animator().frame = frame
            }
        }
    }

    func workspaceAction(_ action: WorkspaceAction) {
        guard commitComposition() else { return }
        window?.makeFirstResponder(self)
        if !sendAction(.workspace(action)) { NSSound.beep() }
    }

    package func display(_ incoming: Screen) {
        rawScreen = incoming
        let next = withFallback(incoming)
        let moved = screen?.frame.cursor != next.frame.cursor
        let reflow =
            screen?.frame.width != next.frame.width || screen?.frame.height != next.frame.height
            || screen?.frame.mode.hasPrefix("cmdline") != next.frame.mode.hasPrefix("cmdline")
        beginScrollAnimation(from: screen, to: next)
        let previous = screen
        let cursorBefore = drawnCursor.union(animator.target ?? .null)
        screen = next
        if !next.frame.mouseEnabled {
            dragging = nil
            scroll = ScrollAccumulator()
        }
        let resolved = resolvedBackground(next)
        let rgb = resolved.rgb
        let recolored = background != rgb
        if recolored {
            background = rgb
            let r = CGFloat((rgb >> 16) & 255) / 255
            let g = CGFloat((rgb >> 8) & 255) / 255
            let b = CGFloat(rgb & 255) / 255
            let dark = 0.2126 * r + 0.7152 * g + 0.0722 * b < 0.5
            window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let alpha = CGFloat(opacity)
            window?.backgroundColor = alpha < 1 ? .clear : NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
            // Default cells take the canvas colour. Cells with their own colour stay opaque.
            let custom = !resolved.explicit && fallbackBackground != nil
            renderer.clearBackground =
                alpha < 1 || custom ? CGColor(srgbRed: r, green: g, blue: b, alpha: alpha) : nil
            canvasColor = CGColor(srgbRed: r, green: g, blue: b, alpha: alpha)
            backgroundChanged(rgb, opacity)
            for strip in strips.values { strip.canvas = canvasColor.flatMap(NSColor.init(cgColor:)) }
        }
        updateMetrics()
        if reflow && workspace != nil { layoutFiles() }
        updateWindowMotion()
        if viewportScrollbars, !next.frame.layers.isEmpty { placeScrollbars() }
        if !foldStates.isEmpty { placeFolds() }
        if !statusStates.isEmpty { placeStatusBars() }
        placeFolders()
        if shine != nil, reflow || next.frame.scrolls.contains(where: { $0.sequence > shineSequence }) { endShine() }
        if moved, hasMarkedText() {
            placeComposition()
            inputContext?.invalidateCharacterCoordinates()
        }
        updateCursor(jump: reflow)
        if usesRows || rowsShown {
            // Each row works out for itself what changed.
            needsDisplay = true
            changedAreas = nil
        } else if !reflow, !recolored, windowMotion == nil, scrollAnimation == nil,
            let rows = GridDamage.rows(from: previous, to: next, covers: renderer.covers)
        {
            var changed = rows.flatMap(areas(ofRow:))
            let cursor = cursorBefore.union(animator.target ?? .null)
            if !cursor.isNull { changed.append(cursor.insetBy(dx: -2, dy: -2)) }
            for area in changed { setNeedsDisplay(area) }
            invalidateCursor()
            changedAreas = changed
        } else {
            needsDisplay = true
            changedAreas = nil
        }
    }

    /// What the last screen redrew, for tests: nil for all of it.
    package private(set) var changedAreas: [CGRect]?

    /// Where a grid row is drawn: in one piece, or one for each window whose
    /// file strip moves it.
    private func areas(ofRow row: Int) -> [CGRect] {
        guard let width = screen?.frame.width else { return [] }
        let rect = renderer.geometry.rect(row: row, column: 0, width: width)
        guard !fileLayout.slices.isEmpty else { return [rect] }
        return fileLayout.slices.compactMap { slice in
            let part = rect.offsetBy(dx: 0, dy: slice.offset).intersection(slice.destination)
            return part.isEmpty ? nil : part
        }
    }

    /// The preferred font and zoom. `guifont` still takes priority.
    package var typography: Typography {
        get { renderer.typography }
        set {
            guard newValue != renderer.typography else { return }
            renderer.typography = newValue
            updateMetrics()
            // Another weight, or ligatures, may keep the cell size.
            needsDisplay = true
        }
    }

    // MARK: Zoom

    private var pinch: CGFloat = 0

    /// Changes the zoom by whole points, or resets it with nil. The text
    /// grows or shrinks smoothly from its old size; the grid reflows at once.
    package func zoom(by points: Double?) {
        var next = typography
        next.zoom = points.map { max(-8, min(48, next.zoom + $0)) } ?? 0
        guard next != typography else { return }
        let before = renderer.geometry.cell.height
        typography = next
        let after = renderer.geometry.cell.height
        guard after > 0, before != after, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            let layer
        else { return }
        let ratio = before / after
        // Scale about the top-left corner, where the grid starts.
        let height = bounds.height
        // The anchor is the layer's origin: the top-left in a flipped parent,
        // otherwise the bottom-left, which must move to keep the top still.
        let flipped = layer.superlayer?.isGeometryFlipped ?? false
        var start = CATransform3DMakeTranslation(0, flipped ? 0 : height * (1 - ratio), 0)
        start = CATransform3DScale(start, ratio, ratio, 1)
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = start
        animation.toValue = CATransform3DIdentity
        animation.duration = 0.16
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(animation, forKey: "zoom")
    }

    /// Trackpad pinch: one point per step, each step animated.
    package override func magnify(with event: NSEvent) {
        if event.phase.contains(.began) { pinch = 0 }
        pinch += event.magnification
        while abs(pinch) >= 0.08 {
            zoom(by: pinch > 0 ? 1 : -1)
            pinch -= pinch > 0 ? 0.08 : -0.08
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) { pinch = 0 }
    }

    private func updateMetrics() {
        guard let window else { return }
        let old = renderer.geometry
        renderer.configure(frame: screen?.frame, scale: window.backingScaleFactor)
        if renderer.geometry != old {
            if workspace != nil { layoutFiles() }
            jumpCursor()
            if hasMarkedText() {
                placeComposition()
                inputContext?.invalidateCharacterCoordinates()
            }
            viewportChanged(gridSize)
            needsDisplay = true
        }
    }

    package override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateMetrics()
    }

    package override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateMetrics()
    }

    package override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if workspace != nil { layoutFiles() }
        viewportChanged(gridSize)
        needsDisplay = true
    }

    /// View ▸ Show Frame Times.
    package var showsFrameTimes = false {
        didSet {
            guard showsFrameTimes != oldValue else { return }
            frameTimes = FrameTimes()
            if showsFrameTimes {
                addSubview(frameOverlay)
                // Above views added after it, such as the scope header.
                frameOverlay.wantsLayer = true
                frameOverlay.layer?.zPosition = 1
                placeFrameOverlay()
            } else {
                frameOverlay.removeFromSuperview()
            }
        }
    }
    private var frameTimes = FrameTimes()
    private let frameOverlay = FrameTimeOverlay()

    private func placeFrameOverlay() {
        let size = FrameTimeOverlay.size
        frameOverlay.frame = CGRect(x: bounds.maxX - size.width - 12, y: 12, width: size.width, height: size.height)
        frameOverlay.autoresizingMask = [.minXMargin, .maxYMargin]
    }

    /// The cursor and the effects around it, over everything else.
    private func drawCursor(_ screen: Screen, context: CGContext, focused: Bool) {
        drawnCursor = .null
        if cursorVisible || !focused, !cursorInFolder, screen.cursor != nil {
            let now = ProcessInfo.processInfo.systemUptime
            let shape = animator.quad(at: now)
            renderer.drawCursor(
                screen, shape: shape, landed: animator.settled(at: now), offset: cursorOffset, focused: focused,
                context: context)
            drawnCursor = shape.bounds
        }
        drawShine(screen, context: context)
        drawParticles(screen, context: context)
    }

    // MARK: Rows as layers

    /// Whether finished rows are sliding into place, for tests.
    package var rowsSliding: Bool { gridLayers?.isSliding ?? false }

    /// Whether rows may have their own layers. Tests turn it off to compare.
    package var rowLayers = true {
        didSet { if rowLayers != oldValue { needsDisplay = true } }
    }
    private var gridLayers: GridLayers?
    /// Whether the rows' layers show the grid now, rather than this view's own.
    package private(set) var rowsShown = false
    /// Set while drawing into a bitmap, which knows nothing of the layers.
    private var drawingBitmap = false

    /// What the last screen repainted, for tests.
    package var repaintedRows: (tiles: Int, columns: Int) { gridLayers?.repainted ?? (0, 0) }

    /// Effects that cross rows still draw the whole grid at once: moving
    /// windows, blur and shadows under floats, and a split taller than its neighbours' file strips.
    private var usesRows: Bool {
        guard rowLayers, !drawingBitmap, let frame = screen?.frame, windowMotion == nil,
            !fileLayout.slices.contains(where: { $0.clear != nil })
        else { return false }
        if floatBlur, !frame.underlays.isEmpty { return false }
        return !(floatShadows && frame.layers.contains(where: \.floating))
    }

    package override var wantsUpdateLayer: Bool { usesRows }

    package override func cacheDisplay(in rect: NSRect, to bitmap: NSBitmapImageRep) {
        drawingBitmap = true
        defer { drawingBitmap = false }
        super.cacheDisplay(in: rect, to: bitmap)
    }

    package override func updateLayer() {
        guard let screen, let layer else { return }
        let started = showsFrameTimes ? ProcessInfo.processInfo.systemUptime : 0
        // This view's own picture would show behind a see-through window's.
        layer.contents = nil
        let grid =
            gridLayers
            ?? GridLayers(
                in: layer,
                paint: { [weak self] context, row, area in self?.drawRow(row, area: area, context: context) },
                cursor: { [weak self] context in
                    guard let self, let screen = self.screen else { return }
                    self.drawCursor(screen, context: context, focused: self.window?.isKeyWindow == true)
                })
        gridLayers = grid
        grid.isHidden = false
        rowsShown = true
        let frame = screen.frame
        let geometry = renderer.geometry
        let offsets = frame.rows.indices.map { row in
            let rect = geometry.rect(row: row, column: 0)
            let center = CGPoint(x: rect.midX, y: rect.midY)
            return fileLayout.slices.first { $0.source.contains(center) }?.offset ?? 0
        }
        let guides = visibleGuides(frame)
        let swatches = visibleSwatches(frame)
        grid.show(
            screen,
            look: GridLayers.Look(
                geometry: geometry, columns: frame.width, typography: renderer.typography, font: frame.guiFont,
                normal: screen.palette.normal, clear: renderer.clearBackground, coverOpacity: renderer.coverOpacity),
            offsets: offsets, bounds: bounds, canvas: renderer.canvas(screen), scrolls: pendingScrolls,
            sliding: scrollAnimation.map { GridLayers.Region($0.scroll) }
        ) { row in
            GridLayers.Content(
                cells: frame.rows[row], covers: renderer.covers.filter { $0.row == row }.map(\.placed),
                hidden: renderer.hiddenText[row] ?? [], guides: guides[row] ?? [], swatches: swatches[row] ?? [])
        }
        pendingScrolls = []
        if let scrollAnimation { grid.slide(to: scrollAnimation.offset(at: scrollTime)) }
        showCursorLayer()
        if showsFrameTimes { recordFrame(since: started) }
        didDraw?(screen)
    }

    /// Draws one row and the marks within it; `area` is in grid coordinates.
    private func drawRow(_ row: Int, area: CGRect, context: CGContext) {
        guard let screen else { return }
        renderer.draw(screen, in: context, bounds: area, focused: false, cursor: false)
        let offset = cellsRect(row: row, column: 0, width: 1).minY - renderer.geometry.rect(row: row, column: 0).minY
        context.saveGState()
        context.clip(to: area)
        context.translateBy(x: 0, y: -offset)
        drawIndentGuides(screen, context: context, only: row)
        drawColors(screen, context: context, only: row)
        context.restoreGState()
    }

    private func showCursorLayer() {
        let now = ProcessInfo.processInfo.systemUptime
        var area = CGRect.null
        if screen?.cursor != nil, !cursorInFolder {
            // The outline of an unfocused window goes straight to its cell.
            area = window?.isKeyWindow == true ? animator.quad(at: now).bounds : animator.target ?? .null
        }
        if let bounds = particles.bounds(at: now) { area = area.union(bounds.insetBy(dx: -8, dy: -8)) }
        if let shine, shine.alive(at: now) { area = area.union(shine.bounds) }
        gridLayers?.showCursor(in: area.isNull ? area : area.insetBy(dx: -2, dy: -2).intersection(bounds))
    }

    /// Guide columns by row, without those a float hides.
    private func visibleGuides(_ frame: Frame) -> [Int: [Int]] {
        guard !indentGuides.rows.isEmpty else { return [:] }
        let floats = frame.layers.filter(\.floating)
        return indentGuides.rows.reduce(into: [:]) { result, entry in
            result[entry.key] = entry.value.filter { column in
                !indentGuides.covers.contains { $0.contains(row: entry.key, column: column) }
                    && !floats.contains { $0.contains(row: entry.key, column: column) }
            }
        }
    }

    private func visibleSwatches(_ frame: Frame) -> [Int: [GridLayers.Content.Swatch]] {
        let floats = frame.layers.filter(\.floating)
        var result: [Int: [GridLayers.Content.Swatch]] = [:]
        for swatch in colors.swatches {
            guard let rgb = swatch.rgb,
                !colors.covers.contains(where: { $0.contains(row: swatch.row, column: swatch.column) }),
                !floats.contains(where: { $0.contains(row: swatch.row, column: swatch.column) })
            else { continue }
            result[swatch.row, default: []].append(
                GridLayers.Content.Swatch(
                    column: swatch.column, width: swatch.width, rgb: rgb, alpha: Double(swatch.alpha)))
        }
        return result
    }

    private func recordFrame(since started: TimeInterval) {
        let now = ProcessInfo.processInfo.systemUptime
        frameTimes.record(now - started, at: now)
        frameOverlay.show(frameTimes, refresh: window?.screen?.maximumFramesPerSecond ?? 60)
    }

    package override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        if !drawingBitmap, rowsShown {
            gridLayers?.isHidden = true
            rowsShown = false
        }
        let started = showsFrameTimes ? ProcessInfo.processInfo.systemUptime : 0
        defer {
            if showsFrameTimes { recordFrame(since: started) }
        }
        if let screen {
            let focused = window?.isKeyWindow == true
            renderer.draw(screen, in: context, bounds: bounds, focused: focused, layout: fileLayout, cursor: false)
            drawScrollAnimation(screen, context: context, focused: focused)
            drawWindowMotion(screen, context: context, focused: focused)
            drawIndentGuides(screen, context: context)
            drawColors(screen, context: context)
            drawFloatBlur(screen, context: context, focused: focused)
            drawFloatShadows(screen, context: context)
            drawCursor(screen, context: context, focused: focused)
            didDraw?(screen)
        } else {
            NSColor.textBackgroundColor.setFill()
            bounds.fill()
            let label = NSAttributedString(
                string: "Starting Neovim…",
                attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor])
            let size = label.size()
            label.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
        }
    }

    /// Set while the native right-click menu is on: called with the grid cell
    /// and the point in this view of a right click, instead of sending it.
    package var contextClick: ((_ row: Int, _ column: Int, _ point: CGPoint) -> Void)?

    /// Sends a right click to Neovim, when the native menu stands aside.
    package func sendRightClick(row: Int, column: Int) {
        guard let frame = screen?.frame else { return }
        var pressed: Int?
        for action in [MouseInput.Action.press(.right), .release(.right)] {
            let input = MouseInput(action: action, modifiers: "", row: row, column: column)
            _ = sendAction(.mouse(input.routed(in: frame, pressed: &pressed)))
        }
    }

    @discardableResult
    private func pointer(_ action: MouseInput.Action, _ event: NSEvent) -> Bool {
        guard !demo, let frame = screen?.frame, frame.mouseEnabled else { return false }
        let dragging: Bool
        switch action {
        case .drag, .release: dragging = true
        case .press, .wheel: dragging = false
        }
        guard let point = fileLayout.gridPoint(convert(event.locationInWindow, from: nil), dragging: dragging)
        else { return false }
        guard
            let input = renderer.geometry.mouse(
                action, at: point, columns: frame.width, rows: frame.height,
                modifiers: KeyboardAdapter.modifiers(event.modifierFlags))
        else { return false }
        guard sendAction(.mouse(input.routed(in: frame, pressed: &pressedGrid))) else {
            NSSound.beep()
            return false
        }
        return true
    }

    /// Under multigrid, the grid a held button was pressed in.
    private var pressedGrid: Int?

    private func press(_ button: MouseInput.Button, _ event: NSEvent) {
        guard commitComposition() else { return }
        window?.makeFirstResponder(self)
        // Send every physical click. Neovim uses 'mousetime' to detect repeats.
        if pointer(.press(button), event) { dragging = button }
    }

    private func drag(_ button: MouseInput.Button, _ event: NSEvent) {
        if dragging == button { pointer(.drag(button), event) }
    }

    private func release(_ button: MouseInput.Button, _ event: NSEvent) {
        guard dragging == button else { return }
        dragging = nil
        pointer(.release(button), event)
    }

    package override func mouseDown(with event: NSEvent) {
        linkPress = openLink(event)
        if !linkPress { press(.left, event) }
    }
    package override func mouseDragged(with event: NSEvent) { if !linkPress { drag(.left, event) } }
    package override func mouseUp(with event: NSEvent) {
        if linkPress { linkPress = false } else { release(.left, event) }
    }

    /// True while a ⌘-click went to a link, so its drag and release are not sent.
    private var linkPress = false

    /// A plain ⌘-click on a URL or path-like word opens it through Neovim.
    private func openLink(_ event: NSEvent) -> Bool {
        guard !demo, event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
            let frame = screen?.frame,
            let point = fileLayout.gridPoint(convert(event.locationInWindow, from: nil), dragging: false),
            let input = renderer.geometry.mouse(
                .press(.left), at: point, columns: frame.width, rows: frame.height, modifiers: []),
            frame.rows.indices.contains(input.row)
        else { return false }
        if let swatch = colorSwatch(row: input.row, column: input.column), commitComposition() {
            colorClicked(swatch, cellsRect(row: swatch.row, column: swatch.column, width: swatch.width))
            return true
        }
        guard let text = linkText(in: frame.rows[input.row].map(\.text), at: input.column), commitComposition()
        else { return false }
        window?.makeFirstResponder(self)
        let target = frame.target(row: input.row, column: input.column)
        return sendAction(
            .link(
                text, row: input.row, column: input.column, grid: target.grid, gridRow: target.row,
                gridColumn: target.column))
    }
    package override func rightMouseDown(with event: NSEvent) {
        guard let contextClick, !demo, let frame = screen?.frame, frame.mouseEnabled,
            event.modifierFlags.intersection([.control, .option, .command, .shift]).isEmpty,
            let point = fileLayout.gridPoint(convert(event.locationInWindow, from: nil), dragging: false),
            let input = renderer.geometry.mouse(
                .press(.right), at: point, columns: frame.width, rows: frame.height,
                modifiers: KeyboardAdapter.modifiers(event.modifierFlags))
        else { return press(.right, event) }
        guard commitComposition() else { return }
        window?.makeFirstResponder(self)
        contextClick(input.row, input.column, convert(event.locationInWindow, from: nil))
    }
    package override func rightMouseDragged(with event: NSEvent) { drag(.right, event) }
    package override func rightMouseUp(with event: NSEvent) { release(.right, event) }
    package override func otherMouseDown(with event: NSEvent) { if event.buttonNumber == 2 { press(.middle, event) } }
    package override func otherMouseDragged(with event: NSEvent) { if event.buttonNumber == 2 { drag(.middle, event) } }
    package override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { release(.middle, event) } }

    package override func scrollWheel(with event: NSEvent) {
        guard !demo, screen?.frame.mouseEnabled == true else { return }
        if event.phase.contains(.cancelled) {
            scroll = ScrollAccumulator()
            return
        }
        let steps = scroll.steps(
            x: event.scrollingDeltaX, y: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
            cell: renderer.geometry.cell, began: event.phase.contains(.began))
        for step in steps {
            if !pointer(.wheel(step), event) { break }
        }
    }

    @objc package func menuCommand(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String, let action = Shortcut(rawValue: key) else { return }
        perform(action)
    }

    private func perform(_ shortcut: Shortcut) {
        if shortcut == .quit {
            NSApp.terminate(nil)
            return
        }
        if shortcut == .close {
            window?.performClose(nil)
            return
        }
        guard !demo else {
            NSSound.beep()
            return
        }
        let action: EditorAction
        guard commitComposition() else { return }
        switch shortcut {
        case .copy: action = .copy
        case .cut: action = .cut
        case .paste: action = .paste
        case .undo: action = .edit(.undo)
        case .redo: action = .edit(.redo)
        case .selectAll: action = .edit(.selectAll)
        case .save: action = .edit(.save)
        case .new: action = .edit(.new)
        case .open:
            guard let window else { return }
            let panel = NSOpenPanel()
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.beginSheetModal(for: window) { [weak self] response in
                guard let self, response == .OK, let path = panel.url?.path else { return }
                if !self.sendAction(.edit(.open(path))) { NSSound.beep() }
            }
            return
        case .quit, .close: return
        }
        if !sendAction(action) { NSSound.beep() }
    }

    package override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard !demo, window?.firstResponder === self, event.type == .keyDown,
            event.modifierFlags.contains(.command),
            case .notation(let keys) = KeyboardAdapter.stroke(event).route(nativeShortcuts: nativeShortcuts),
            mappedCommandKeys.contains(keys) || !(nativeShortcuts && MenuKeys.claims(event, in: NSApp.mainMenu))
        else { return super.performKeyEquivalent(with: event) }
        guard commitComposition() else { return true }
        if !sendInput(keys) { NSSound.beep() }
        return true
    }

    package override func keyDown(with event: NSEvent) {
        let stroke = KeyboardAdapter.stroke(event)
        if hasMarkedText() {
            if stroke.key == .escape { cancelOperation(nil) } else { interpretKeyEvents([event]) }
            return
        }
        // Device-dependent bits say which Option key is down.
        let raw = event.modifierFlags.rawValue
        let meta = optionKey.sendsMeta(left: raw & 0x20 != 0, right: raw & 0x40 != 0)
        let route = stroke.route(nativeShortcuts: nativeShortcuts, optionAsMeta: meta)
        switch route {
        case .text, .notation:
            // As Neovim's 'mousehide' asks; the pointer returns when it moves.
            if screen?.frame.mouseHide ?? true { NSCursor.setHiddenUntilMouseMoves(true) }
        default: break
        }
        switch route {
        case .text(let text):
            if demo {
                if text == " " && !sendInput(" ") { NSSound.beep() }
            } else {
                // The input context owns dead keys and printable commits.
                // Never submit event.characters as a second fallback.
                interpretKeyEvents([event])
            }
        case .notation(let keys):
            if !demo && !sendInput(keys) { NSSound.beep() }
        case .shortcut(let action): perform(action)
        case .system:
            super.keyDown(with: event)
        }
    }

    package override func cancelOperation(_ sender: Any?) {
        if hasMarkedText() {
            composition.cancel()
            inputContext?.discardMarkedText()
        } else if !demo && !sendInput("<Esc>") {
            NSSound.beep()
        }
    }

    package override func doCommand(by selector: Selector) {
        if selector == #selector(cancelOperation(_:)) {
            cancelOperation(nil)
            return
        }
        if hasMarkedText() {
            if selector == #selector(insertNewline(_:)) { unmarkText() }
            return
        }
        super.doCommand(by: selector)
    }
}

// The Xcode 16 SDK imports this Objective-C protocol without actor annotations.
// Keep the view isolated and use dynamic isolation checks at this boundary.
extension EditorView: @preconcurrency NSTextInputClient {
    package func hasMarkedText() -> Bool { !composition.text.isEmpty }
    package func markedRange() -> NSRange { composition.marked }
    package func selectedRange() -> NSRange { composition.selection }
    package func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    private func plain(_ value: Any) -> String? {
        (value as? NSAttributedString)?.string ?? value as? String
    }

    package func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard !demo, let text = plain(string),
            composition.mark(text, selected: selectedRange, replacing: replacementRange)
        else {
            NSSound.beep()
            return
        }
        inputContext?.invalidateCharacterCoordinates()
    }

    package func insertText(_ string: Any, replacementRange: NSRange) {
        guard !demo, let text = plain(string),
            let commit = composition.replacing(replacementRange, with: text)
        else {
            NSSound.beep()
            return
        }
        _ = commitText(commit)
    }

    private func commitText(_ text: String) -> Bool {
        guard text.isEmpty || sendInput(KeyRoute.literal(text)) else {
            NSSound.beep()
            return false
        }
        if hasMarkedText() { composition.cancel() }
        return true
    }

    package func unmarkText() {
        if hasMarkedText() { _ = commitText(composition.text) }
    }

    package func commitComposition() -> Bool {
        guard hasMarkedText() else { return true }
        guard commitText(composition.text) else { return false }
        inputContext?.discardMarkedText()
        return true
    }

    private var preedit: NSAttributedString {
        let attributed = NSMutableAttributedString(
            string: composition.text,
            attributes: [
                .font: renderer.compositionFont, .foregroundColor: NSColor.textColor,
            ])
        if composition.selection.length > 0 {
            attributed.addAttributes(
                [
                    .backgroundColor: NSColor.selectedTextBackgroundColor,
                    .foregroundColor: NSColor.selectedTextColor,
                ], range: composition.selection)
        }
        return attributed
    }

    package func attributedSubstring(
        forProposedRange range: NSRange, actualRange: NSRangePointer?
    ) -> NSAttributedString? {
        guard hasMarkedText(), let actual = composition.range(for: range) else {
            actualRange?.pointee = Composition.unspecified
            return nil
        }
        actualRange?.pointee = actual
        return preedit.attributedSubstring(from: actual)
    }

    private func anchor(for string: NSAttributedString) -> CGRect {
        let cursor = screen?.frame.cursor
        var rect = renderer.geometry.rect(row: cursor?.row ?? 0, column: cursor?.column ?? 0)
        rect.origin = fileLayout.displayPoint(rect.origin)
        rect.size.width = max(rect.width, string.size().width.rounded(.up))
        rect.origin.x = max(0, min(rect.minX, bounds.maxX - rect.width))
        rect.origin.y = max(0, min(rect.minY, bounds.maxY - rect.height))
        return rect
    }

    /// Where the composed text shows, for tests.
    package var compositionFrame: CGRect? { compositionView?.frame }

    private func placeComposition() {
        guard hasMarkedText() else {
            compositionView?.removeFromSuperview()
            compositionView = nil
            return
        }
        let view = compositionView ?? CompositionView()
        if compositionView == nil {
            compositionView = view
            addSubview(view)
            // Above views added later.
            view.wantsLayer = true
            view.layer?.zPosition = 2
        }
        let string = preedit
        view.show(
            string, caret: composition.selection.length == 0 ? composition.selection.location : nil,
            in: anchor(for: string))
    }

    package func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let string = preedit
        var rect = anchor(for: string)
        let actual = composition.range(for: range) ?? composition.selection
        actualRange?.pointee = actual
        if hasMarkedText() {
            let line = CTLineCreateWithAttributedString(string)
            let start = CTLineGetOffsetForStringIndex(line, actual.location, nil)
            let end = CTLineGetOffsetForStringIndex(line, NSMaxRange(actual), nil)
            rect.origin.x = min(bounds.maxX, rect.minX + min(start, end))
            rect.size.width = max(renderer.geometry.pixel, abs(end - start))
        }
        guard let window else { return rect }
        return window.convertToScreen(convert(rect, to: nil))
    }

    package func characterIndex(for point: NSPoint) -> Int {
        guard let window else { return NSNotFound }
        let local = convert(window.convertPoint(fromScreen: point), from: nil)
        let string = preedit
        let box = anchor(for: string)
        guard box.contains(local) else { return NSNotFound }
        if !hasMarkedText() { return 0 }
        let line = CTLineCreateWithAttributedString(string)
        let index = CTLineGetStringIndexForPosition(line, CGPoint(x: local.x - box.minX, y: 0))
        return composition.range(for: NSRange(location: index, length: 0))?.location ?? NSNotFound
    }
}
