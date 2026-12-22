import SwiftUI

struct FiltersView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss

    private var checklist: [Kind] { store.data.kinds.filter(\.countsFor100) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 8) {
                        preset("Everything") { store.showEverything() }
                        preset("Nothing") { store.hiddenKinds = Set(store.data.kinds.map(\.key)) }
                        preset("100% list") { store.only(kinds: Set(checklist.map(\.key))) }
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
                Section {
                    Picker("District", selection: $store.district) {
                        Text("All of Leonida").tag(String?.none)
                        ForEach(store.data.districts) { Text($0.name).tag(String?.some($0.name)) }
                    }
                    Toggle("Hide found", isOn: $store.hideFound)
                    Toggle("Favourites only", isOn: $store.favouritesOnly)
                    Toggle("Hide Ultimate Edition extras", isOn: $store.hideUltimate)
                }
                ForEach(store.data.groups, id: \.self) { group in
                    Section {
                        ForEach(store.data.kinds.filter { $0.group == group }) { row($0) }
                    } header: { header(group) }
                }
            }
            .navigationTitle("\(store.shown.count.formatted()) shown")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func preset(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 11)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }

    private func header(_ group: String) -> some View {
        let t = store.total(store.data.kinds.filter { $0.group == group && $0.trackable })
        return HStack {
            Text(t.all > 0 ? "\(group)  \(t.found)/\(t.all.formatted())" : group)
            Spacer()
            Button(store.isOn(group) ? "Hide all" : "Show all") { store.setGroup(group, on: !store.isOn(group)) }
                .font(.footnote.weight(.semibold))
        }
        .textCase(nil)
    }

    private func row(_ k: Kind) -> some View {
        let on = !store.hiddenKinds.contains(k.key)
        let all = store.counts[k.key] ?? 0, done = store.foundCounts[k.key] ?? 0
        return Button {
            if on { store.hiddenKinds.insert(k.key) } else { store.hiddenKinds.remove(k.key) }
        } label: {
            HStack(spacing: 12) {
                Text(k.icon).font(.title3).frame(width: 30)
                VStack(alignment: .leading, spacing: 4) {
                    Text(k.name)
                    if done > 0 { ProgressView(value: Double(done), total: Double(max(all, 1))).tint(k.color) }
                }
                Spacer(minLength: 4)
                Text(done > 0 ? "\(done)/\(all)" : "\(all)").font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3)
                    .foregroundStyle(on ? Theme.pink : .secondary)
            }
            .opacity(on ? 1 : 0.6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .contextMenu { Button("Show only this") { store.only(kinds: [k.key]) } }
        .swipeActions { Button("Only") { store.only(kinds: [k.key]) }.tint(Theme.pink) }
    }
}

struct OptionsView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var askReset = false

    var body: some View {
        NavigationStack {
            List {
                progress
                Section("Map") {
                    Picker("Style", selection: $store.style) {
                        ForEach(MapStyle.allCases) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    Toggle("District names and borders", isOn: $store.showDistricts)
                }
                Section {
                    Button { Task { await store.update() } } label: {
                        HStack {
                            Text("Check for new locations")
                            Spacer()
                            if store.updating { ProgressView() }
                        }
                    }
                    .disabled(store.updating)
                    if !store.updateNote.isEmpty { Text(store.updateNote).font(.footnote).foregroundStyle(.secondary) }
                    Button(store.offline == nil ? "Save \(store.style.rawValue) map for offline" : "Pause download") { store.toggleOffline() }
                    if let p = store.offline { ProgressView(value: p) { Text("\(Int(p * 100))%").font(.footnote) } }
                    if !store.offlineNote.isEmpty { Text(store.offlineNote).font(.footnote).foregroundStyle(.secondary) }
                } header: { Text("Data") } footer: {
                    Text("Every location and the main map work offline already. Saving adds the closest zoom levels, about 80 MB per style. Screenshots need a connection.")
                }
                Section {
                    Button("Reset found progress", role: .destructive) { askReset = true }.disabled(store.found.isEmpty)
                }
                credits
            }
            .navigationTitle("Options")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Untick all \(store.found.count) found items?", isPresented: $askReset, titleVisibility: .visible) {
                Button("Reset progress", role: .destructive) { store.resetFound() }
            }
        }
    }

    private var progress: some View {
        let hundred = store.total(store.data.kinds.filter(\.countsFor100))
        let every = store.total(store.data.kinds.filter(\.trackable))
        return Section {
            bar("100% checklist categories", hundred)
            bar("Everything trackable", every)
        } header: { Text("Progress") } footer: {
            Text("Counts what's on this map. The game asks for fewer in some categories, so you can hit 100% before these bars fill.")
        }
    }

    private func bar(_ title: String, _ t: (found: Int, all: Int)) -> some View {
        ProgressView(value: Double(t.found), total: Double(max(t.all, 1))) {
            HStack {
                Text(title)
                Spacer()
                Text("\(t.found)/\(t.all.formatted())").foregroundStyle(.secondary).monospacedDigit()
            }
            .font(.subheadline)
        }
        .padding(.vertical, 4)
    }

    private var credits: some View {
        Section {
            Link("Map data from Open GTA 6 Map (fbritoferreira)", destination: Source.repo)
            Link("Licence: CC BY 4.0", destination: Source.licence)
            HStack {
                Text("GTA6Map")
                Spacer()
                Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "").foregroundStyle(.secondary)
            }
        } header: { Text("About") } footer: {
            Text("Built by gremlin247 with Claude. Places that appear twice in the source are merged here. Unofficial fan app, not affiliated with or endorsed by Rockstar Games or Take-Two Interactive. Game names and screenshots belong to their owners.")
        }
    }
}
