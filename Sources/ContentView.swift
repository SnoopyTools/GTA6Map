import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var store: Store
    @State private var query = ""
    @State private var results: [Item] = []
    @FocusState private var typing: Bool
    @State private var searching = false

    var body: some View {
        ZStack(alignment: .top) {
            MapView(store: store).ignoresSafeArea()
            if searching {
                Theme.ink.ignoresSafeArea()
            }
            VStack(spacing: 8) {
                searchBar
                if searching { searchResults } else { chips; Spacer(); bottomRow }
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            if !store.loaded {
                ProgressView("Loading the map…").padding(24)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .frame(maxHeight: .infinity)
            }
        }
        .ignoresSafeArea(.keyboard, edges: searching ? [] : .bottom)
        .sheet(item: $store.sheet, onDismiss: store.sheetClosed) { sheet in
            Group {
                switch sheet {
                case .detail:
                    if let item = store.selected {
                        DetailView(item: item)
                            .presentationDetents([.height(310), .large])
                            .presentationBackgroundInteraction(.enabled(upThrough: .height(310)))
                    }
                case .filters: FiltersView().presentationDetents([.medium, .large])
                case .options: OptionsView().presentationDetents([.medium, .large])
                case .list(let items): SpotList(items: items).presentationDetents([.medium, .large])
                }
            }
            .presentationDragIndicator(.visible)
            .environmentObject(store)
            .tint(Theme.pink)
            .preferredColorScheme(.dark)
        }
        .task(id: query) {
            if query.isEmpty { results = []; return }
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            let q = query, items = store.data.items
            let r = await Task.detached(priority: .userInitiated) { Store.search(q, in: items) }.value
            if !Task.isCancelled { results = r }
        }
        .onAppear {
            if let q = UserDefaults.standard.string(forKey: "demoSearch") {
                query = q
                searching = true
            }
        }
    }

    // MARK: Search

    private var searchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search items, places, districts", text: $query)
                    .focused($typing)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { typing = false }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 46)
            .background(searching ? AnyShapeStyle(Theme.card) : AnyShapeStyle(.regularMaterial), in: Capsule())
            .onChange(of: typing) { on in
                guard on else { return }
                store.select(nil)
                searching = true
            }
            if searching {
                Button("Cancel") { endSearch(clear: true) }
            } else {
                roundButton("line.3.horizontal.decrease", "Filters", badge: !store.hiddenKinds.isEmpty) { store.sheet = .filters }
            }
        }
    }

    private func endSearch(clear: Bool) {
        typing = false
        searching = false
        if clear { query = "" }
    }

    private var searchResults: some View {
        let words = Store.tokens(query)
        let districts = store.data.districts.filter { d in words.isEmpty || words.allSatisfy { d.name.folded.contains($0) } }
        let kinds = store.data.kinds.filter { k in !words.isEmpty && words.allSatisfy { k.name.folded.contains($0) } }
        return List {
            if !kinds.isEmpty {
                Section("Categories") {
                    ForEach(kinds) { k in
                        Button {
                            store.showEverything()
                            store.only(kinds: [k.key])
                            store.frameShown()
                            endSearch(clear: true)
                        } label: {
                            HStack(spacing: 12) {
                                Text(k.icon).frame(width: 30)
                                Text(k.name)
                                Spacer()
                                Text("\(store.counts[k.key] ?? 0)").foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    }
                }
            }
            if !districts.isEmpty {
                Section("Districts") {
                    ForEach(districts) { d in
                        Button {
                            store.showDistrict(d)
                            endSearch(clear: true)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "map").frame(width: 30)
                                Text(d.name)
                            }
                        }
                    }
                }
            }
            if !results.isEmpty {
                Section {
                    Button {
                        let q = query
                        store.showEverything()
                        store.mapQuery = q
                        store.frameShown()
                        endSearch(clear: true)
                    } label: {
                        Label("Show all \(results.count.formatted()) on the map", systemImage: "mappin.and.ellipse")
                            .foregroundStyle(Theme.pink)
                    }
                    ForEach(results.prefix(150)) { i in
                        Button {
                            endSearch(clear: false)
                            store.select(i)
                        } label: { ItemRow(item: i) }
                    }
                } header: {
                    Text(results.count > 150 ? "First 150 of \(results.count.formatted())" : "\(results.count) found")
                }
            } else if !query.isEmpty && kinds.isEmpty && districts.isEmpty {
                Text("Nothing matches “\(query)”. Try fewer words.").foregroundStyle(.secondary)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .buttonStyle(.plain)
        .padding(.horizontal, -12)
    }

    // MARK: Over the map

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if !store.mapQuery.isEmpty { active("“\(store.mapQuery)”") { store.mapQuery = "" } }
                if let d = store.district { active(d) { store.district = nil } }
                if store.favouritesOnly { active("Favourites") { store.favouritesOnly = false } }
                ForEach(store.data.groups, id: \.self) { g in
                    let on = store.isOn(g)
                    Button { store.setGroup(g, on: !on) } label: {
                        Text(g).font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 13).padding(.vertical, 8)
                            .foregroundStyle(on ? Color.white : Color.secondary)
                            .background(Theme.ink.opacity(on ? 0.92 : 0.6), in: Capsule())
                            .overlay(Capsule().strokeBorder(on ? Theme.pink : .clear, lineWidth: 1.5))
                    }
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12)
        }
        .padding(.horizontal, -12)
    }

    private func active(_ text: String, clear: @escaping () -> Void) -> some View {
        Button(action: clear) {
            HStack(spacing: 6) {
                Text(text).lineLimit(1)
                Image(systemName: "xmark").font(.caption.bold())
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 13).padding(.vertical, 8)
            .foregroundStyle(Theme.ink)
            .background(Theme.pink, in: Capsule())
        }
        .accessibilityLabel("Remove filter \(text)")
    }

    private var bottomRow: some View {
        HStack(alignment: .bottom) {
            Text("\(store.shown.count.formatted()) shown")
                .font(.footnote.weight(.semibold)).monospacedDigit()
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
            Spacer()
            VStack(spacing: 10) {
                roundButton(store.style == .day ? "moon.fill" : "sun.max.fill",
                            store.style == .day ? "Night map" : "Day map") {
                    store.style = store.style == .day ? .night : .day
                }
                roundButton("arrow.up.left.and.arrow.down.right", "Whole map") { store.go(.all) }
                roundButton("ellipsis", "Options") { store.sheet = .options }
            }
        }
        .padding(.bottom, 10)
    }

    private func roundButton(_ icon: String, _ label: String, badge: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 17, weight: .semibold))
                .frame(width: 46, height: 46)
                .background(.regularMaterial, in: Circle())
                .overlay(alignment: .topTrailing) {
                    if badge { Circle().fill(Theme.pink).frame(width: 11, height: 11) }
                }
        }
        .foregroundStyle(.primary)
        .accessibilityLabel(label)
    }
}

struct ItemRow: View {
    @EnvironmentObject private var store: Store
    let item: Item

    var body: some View {
        HStack(spacing: 12) {
            Image(uiImage: PinArt.image(for: item, kind: store.kindByKey[item.kind]))
                .resizable().scaledToFit().frame(width: 30, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(2)
                Text([item.type == item.name ? "" : item.type, item.place].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if store.found.contains(item.id) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Found")
            }
        }
        .contentShape(Rectangle())
    }
}

/// Several things on the same spot.
struct SpotList: View {
    @EnvironmentObject private var store: Store
    let items: [Item]

    var body: some View {
        NavigationStack {
            List(items) { i in
                Button { store.select(i) } label: { ItemRow(item: i) }.buttonStyle(.plain)
            }
            .navigationTitle("\(items.count) things here")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
