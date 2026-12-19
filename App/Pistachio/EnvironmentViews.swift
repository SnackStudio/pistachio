import AppKit
import PistachioCore
import SwiftUI

/// What one environment contains: each variable and the item or plain value it's set to, edited together and saved with
/// one approval, as `pst env set`, `unset` and `confirm` do. Also the Git remotes its project is recognized by.
struct EnvironmentSheet: View {
    let model: AppModel
    let scope: String
    @Environment(\.dismiss) private var dismiss
    @State private var draft: EnvironmentDraft
    @State private var newName = ""
    @State private var newValue = ""
    @State private var newIsItem = true
    @State private var error: String?
    @State private var working = false
    @State private var forgetting = false

    init(model: AppModel, scope: String) {
        self.model = model
        self.scope = scope
        _draft = State(initialValue: EnvironmentDraft(scope: scope, record: model.records.first { $0.scope == scope }, items: model.items))
    }

    private var project: String { scope.split(separator: "/").first.map(String.init) ?? scope }
    private var itemIDs: Set<String> { Set(model.items.map(\.name)) }
    private var origins: [String] { model.projectRecords.filter { $0.name == project }.flatMap(\.origins).sorted() }
    /// Something typed in the Add fields and not added yet, which Save would otherwise drop.
    private var pending: Bool { !newName.isEmpty || !newValue.isEmpty }
    private var newEntry: EnvironmentEntry { newIsItem ? .credential(newValue.trimmingCharacters(in: .whitespaces)) : .literal(newValue) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                IconTile(symbol: "list.bullet.rectangle", tint: .indigo, size: 48)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Variables").font(.title2.weight(.semibold))
                    HStack(spacing: 6) {
                        Text(project).font(.callout.weight(.medium))
                        EnvBadge(environment: String(scope.split(separator: "/").last ?? ""))
                        Text("· \(draft.variables.count) variable\(draft.variables.count == 1 ? "" : "s")").foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if !draft.unconfirmed.isEmpty {
                    Button("Confirm All") { draft.confirm(draft.unconfirmed) }
                        .help("Found through the files items were imported from. Confirm that they belong here.")
                }
            }
            if !draft.hasRecord {
                Text("\(scope) has no record yet. These are its own items; saving a change makes the record.")
                    .font(.callout).foregroundStyle(.secondary)
            }

            ScrollView {
                Card {
                    let names = draft.variables.keys.sorted()
                    if names.isEmpty { Text("No variables yet.").foregroundStyle(.secondary).padding(.vertical, 12) }
                    ForEach(names, id: \.self) { name in row(name, last: name == names.last) }
                }
            }
            .frame(minHeight: 120, maxHeight: .infinity)

            Card {
                FieldRow(label: "Add") {
                    TextField("Name", text: $newName, prompt: Text("DATABASE_URL")).font(.callout.monospaced()).autocorrectionDisabled()
                    Picker("", selection: $newIsItem) {
                        Text("Item").tag(true)
                        Text("Plain value").tag(false)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                FieldRow(label: newIsItem ? "Item" : "Value", last: true) {
                    TextField("Value", text: $newValue, prompt: Text(newIsItem ? "\(scope)/DATABASE_URL" : "3000"))
                        .font(.callout.monospaced()).autocorrectionDisabled().onSubmit(add)
                    if newIsItem { itemMenu("Choose") { newValue = $0; if newName.isEmpty { newName = ItemID($0)?.name ?? "" } } }
                    Button("Add", action: add).disabled(newName.isEmpty || newValue.isEmpty)
                }
            }
            Card {
                FieldRow(label: "Git remotes", last: true) {
                    Text(origins.isEmpty ? "None. Link a checkout so fresh clones of \(project) are recognized." : origins.joined(separator: ", "))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    Spacer()
                    Button("Link Checkout…") { linkCheckout() }
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }

            SheetFooter(note: "Saving asks once. Values aren't read.") {
                if draft.hasRecord { Button("Forget Record…") { forgetting = true } }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction).disabled(working || !draft.hasChanges || pending)
                    .help(pending ? "Add or clear the variable you're typing first" : "")
            }
        }
        .padding(24)
        .frame(width: 680, height: 620)
        .disabled(working)
        .confirmationDialog("Forget the record of \(scope)?", isPresented: $forgetting) {
            Button("Forget Record", role: .destructive) { finish { await model.forgetEnvironment(scope) } }
        } message: {
            Text("Its items stay. Commands that use the environment go back to finding its items by name, and its plain values are lost.")
        }
    }

    private func row(_ name: String, last: Bool) -> some View {
        let entry = draft.variables[name]!
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(name).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                if draft.unconfirmed.contains(name) {
                    Button { draft.confirm([name]) } label: { Chip(text: "Confirm") }.buttonStyle(.plain)
                        .help("Found through an old file location. Confirm that it belongs here.")
                } else if draft.original.variables[name] != entry {
                    Chip(text: "Edited")
                }
                Spacer(minLength: 12)
                switch entry {
                case .credential(let id):
                    let found = itemIDs.contains(id)
                    Label(id, systemImage: found ? "key" : "exclamationmark.triangle")
                        .foregroundStyle(found ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                        .help(found ? id : "There's no item \(id), so commands that use this environment can't start.")
                        .font(.callout).lineLimit(1).truncationMode(.middle)
                    itemMenu("Change") { draft.set(name, .credential($0)) }
                case .literal(let value):
                    Text(value).font(.callout.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Button("Edit") { newName = name; newValue = value; newIsItem = false }
                        .controlSize(.small).help("Change it in the Add fields below")
                }
                Button { draft.remove(name) } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove \(name) from \(scope). Its item stays.")
                    .accessibilityLabel("Remove \(name)")
            }
            .padding(.vertical, 8)
            if !last { Divider() }
        }
    }

    /// This environment's items and the shared ones. Any other item can be typed.
    private func itemMenu(_ title: String, choose: @escaping (String) -> Void) -> some View {
        Menu(title) {
            let own = model.items.filter { $0.name.hasPrefix(scope + "/") }, shared = model.items.filter(\.ref.isShared)
            if !own.isEmpty { Section(scope) { ForEach(own) { i in Button(i.ref.name) { choose(i.name) } } } }
            if !shared.isEmpty { Section("Shared") { ForEach(shared) { i in Button(i.ref.name) { choose(i.name) } } } }
        }
        .controlSize(.small).fixedSize()
    }

    private func add() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        if let problem = EnvironmentDraft.problem(name: name, entry: newEntry, items: itemIDs) { error = problem; return }
        draft.set(name, newEntry)
        (newName, newValue, error) = ("", "", nil)
    }

    private func save() {
        let draft = draft
        finish { await model.saveEnvironment(draft) }
    }

    private func finish(_ action: @escaping () async -> String?) {
        working = true
        Task {
            error = await action()
            working = false
            if error == nil { dismiss() }
        }
    }

    private func linkCheckout() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Link"
        panel.message = "Choose a Git checkout of \(project). Pistachio remembers its origin, so other checkouts of it are recognized."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let remotes = GitRemotes.remotes(for: url.path)
        // As `pst project link` picks: origin, or the only remote there is.
        guard let origin = remotes["origin"] ?? (remotes.count == 1 ? remotes.values.first : nil) else {
            error = remotes.isEmpty ? "\(Broker.tilde(url.path)) isn't in a Git checkout with a remote."
                : "That checkout has no origin. Choose a remote with pst project link \(project) --remote NAME."
            return
        }
        Task { error = await model.linkProject(project, origin: origin) }
    }
}
