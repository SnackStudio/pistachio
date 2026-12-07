import AppKit
import PistachioCore
import LocalAuthentication
import SwiftUI

/// The menu bar icon: a click opens the main window; Option-click shows the quick panel below it; a right-click (or
/// Control-click) shows a short menu. SwiftUI's MenuBarExtra can't tell these apart, so this is an AppKit status item.
@MainActor
final class MenuBarItem: NSObject {
    private static var shared: MenuBarItem?
    private let model: AppModel
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()

    /// Called once the main window's scene is up, so the item can open that window later.
    static func install(_ model: AppModel, openWindow: OpenWindowAction) {
        model.openMainWindow = { [weak model] in AppModel.startedForRequest = false; AppModel.startedAtLogin = false; model?.allowSuddenTermination(false); NSApp.setActivationPolicy(.regular); NSApp.unhide(nil); openWindow(id: "main"); NSApp.activate() }
        guard shared == nil else { return }
        shared = MenuBarItem(model: model)
    }

    static func updateIcon() { shared?.updateIcon() }

    /// Brings the main window back, for the Dock icon and relaunching while it's closed.
    static func openMainWindow() { shared?.model.openMainWindow() }

    private func updateIcon() {
        let name = AppPreferences().icon == .key ? "MenuBarIcon" : "PistachioMenuBarIcon"
        let icon = NSImage(named: name)?.copy() as? NSImage
        if let icon {
            let ratio = icon.size.width / max(icon.size.height, 1)
            let side: CGFloat = AppPreferences().icon == .key ? 18 : 14
            icon.size = NSSize(width: side * min(ratio, 1), height: side / max(ratio, 1))
        }
        icon?.isTemplate = true
        icon?.accessibilityDescription = "Pistachio"
        item.button?.image = icon
    }

    private init(model: AppModel) {
        self.model = model
        super.init()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: MenuBarPanel(model: model) { [weak self] in
            self?.popover.performClose(nil)
        }.paletteTint())
        guard let button = item.button else { return }
        updateIcon()
        button.imageScaling = .scaleProportionallyDown
        button.toolTip = "Pistachio"
        button.target = self
        button.action = #selector(clicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    private func showPanel() {
        guard let button = item.button, !popover.isShown else { return }
        model.refresh()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            popover.performClose(nil)
            menu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
            return
        }
        if popover.isShown { popover.performClose(nil); return }
        if event?.modifierFlags.contains(.option) == true { showPanel() } else { model.openMainWindow() }
    }

    private func menu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ key: String = "", _ action: @escaping () -> Void) {
            let entry = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: key)
            let target = MenuAction(action)
            entry.target = target
            entry.representedObject = target
            menu.addItem(entry)
        }
        add("Open Pistachio") { [model] in model.openMainWindow() }
        add("Show Quick Panel") { [weak self] in self?.showPanel() }
        add("New Item…") { [model] in model.showingAdd = true; model.openMainWindow() }
        menu.addItem(.separator())
        if model.locked {
            add("Unlock…") { [model] in model.openMainWindow() }
        } else {
            add("Lock") { [model] in model.lock(byHand: true) }
        }
        add("Settings…") { [model] in model.openSettings() }
        menu.addItem(.separator())
        add("Quit Pistachio") { AppDelegate.quitting = true; NSApp.terminate(nil) }
        return menu
    }
}

/// A menu item's action as a closure; the item keeps it alive as its represented object.
private final class MenuAction: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func run() { action() }
}

struct MenuBarPanel: View {
    let model: AppModel
    var close: () -> Void = {}
    #if !PISTACHIO_APP_STORE
    @ObservedObject private var updater = AppUpdater.shared
    #endif
    @State private var query = ""
    @State private var listHeight: CGFloat = 0

    private func open(select name: String? = nil) {
        if let name { model.filter = .all; model.selection = [name] }
        close()
        model.openMainWindow()
    }

    var body: some View {
        Group {
            if model.locked { lockedBody } else { unlockedBody }
        }
        // No keyboard focus rings, here or anywhere in the app (the scenes in PistachioApp set the same).
        .focusEffectDisabled()
    }

    /// While locked the panel lists nothing, and unlocks right here: Touch ID in the panel, as on the lock screen, or
    /// Use Password… for the system sheet. Unlocking shows the items in place.
    private var lockedBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Pistachio is locked", systemImage: "lock.fill").font(.headline)
            if let touchID {
                VStack(spacing: 4) {
                    InlineTouchID(context: touchID,
                                  start: { model.unlockWithTouchID(touchID) { if self.touchID === touchID { self.touchID = nil } } },
                                  stop: { stopTouchID() }, needsKeyWindow: false)
                    Text("Touch ID to unlock").font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            } else {
                Text("Unlock to see your items.").foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button("Use Password…") { stopTouchID(); model.unlock() }.disabled(model.unlocking)
                Spacer()
                Button("Quit") { close(); AppDelegate.quitting = true; NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
        }
        .padding(12)
        .frame(width: 340)
        .onAppear(perform: startTouchID)
        .onDisappear(perform: stopTouchID)
    }

    /// The Touch ID request the panel shows while locked; nil when this Mac has none or it gave up.
    @State private var touchID: LAContext?

    private func startTouchID() {
        guard model.locked, !model.unlocking, touchID == nil else { return }
        let context = LAContext()
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) { touchID = context }
    }

    private func stopTouchID() {
        touchID?.invalidate()
        touchID = nil
    }

    @FocusState private var searching: Bool

    @ViewBuilder private var unlockedBody: some View {
        let q = query.lowercased()
        let list = model.items.filter { q.isEmpty || $0.name.lowercased().contains(q) }
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(model.synced ? "iCloud Keychain" : "This Mac only", systemImage: model.synced ? "icloud" : "desktopcomputer")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button { model.showingAdd = true; open() } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless).help("New item")
                Button("Open Pistachio") { open() }
                    .buttonStyle(.borderedProminent).controlSize(.small)
            }
            #if !PISTACHIO_APP_STORE
            if let version = updater.waiting {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(.tint)
                    Text("Pistachio \(version) is available").font(.callout)
                    Spacer()
                    Button("Update…") { close(); updater.checkForUpdates() }.controlSize(.small)
                }
            }
            #endif
            TextField("Search items", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($searching)
                .onSubmit { if let first = list.first { open(select: first.name) } }
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(list) { item in
                        HStack(spacing: 8) {
                            KindIcon(kind: item.kind, size: 22)
                            Text(item.name).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if item.agentSafe { Image(systemName: "person.badge.shield.checkmark.fill").foregroundStyle(.green).help("No approval") }
                            Button { model.copyReference(item.name) } label: { Image(systemName: "link") }
                                .buttonStyle(.borderless).help("Copy reference")
                            Button { Task { await model.copyValue(item.name) } } label: { Image(systemName: "doc.on.doc") }
                                .buttonStyle(.borderless).help("Copy value")
                        }
                        .padding(.vertical, 3).padding(.horizontal, 4)
                        .contentShape(Rectangle())
                        .onTapGesture { open(select: item.name) }
                        .help("Open in Pistachio")
                    }
                    if list.isEmpty {
                        Text(model.items.isEmpty ? "No items yet." : "No matches.").foregroundStyle(.secondary).padding(.vertical, 6)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            }
            // A ScrollView has no height of its own in a popover; size it to its rows, up to 240 points.
            .frame(height: min(max(listHeight, 30), 240))
            if !model.grants.isEmpty {
                section("Grants")
                ForEach(model.grants.prefix(3), id: \.id) { g in
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.shield").foregroundStyle(.secondary).frame(width: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(g.shownNames.count == 1 ? g.shownNames[0] : "\(g.shownNames.count) items").font(.callout).lineLimit(1).truncationMode(.middle)
                            Text("\(Broker.tilde(g.folder)) · until \(g.expires.formatted(date: .omitted, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button("End") { Task { await model.revoke(g.id) } }.controlSize(.small)
                    }
                }
            }
            if !model.log.isEmpty {
                section("Recent activity")
                ForEach(Array(model.log.prefix(3).enumerated()), id: \.offset) { _, e in
                    HStack(spacing: 8) {
                        Image(systemName: e.symbol).foregroundStyle(e.tint).frame(width: 22)
                        Text(e.title).font(.callout).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 6)
                        Text(e.time.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.secondary).fixedSize()
                    }
                    .help("\(e.actor): \(e.names.joined(separator: ", "))")
                }
            }
            Divider()
            HStack {
                Button("Lock") { close(); model.lock(byHand: true) }
                Button("Settings…") { close(); model.openSettings() }
                Spacer()
                Button("Quit") { close(); AppDelegate.quitting = true; NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
        }
        .padding(12)
        .frame(width: 360)
        .onAppear { model.refresh(); query = ""; searching = true }
    }

    private func section(_ title: String) -> some View {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 2)
    }
}
