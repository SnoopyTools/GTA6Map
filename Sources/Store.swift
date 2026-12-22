import SwiftUI

enum Sheet: Identifiable {
    case detail, filters, options, list([Item])
    var id: String {
        switch self {
        case .detail: return "detail"
        case .filters: return "filters"
        case .options: return "options"
        case .list(let l): return "list" + (l.first?.id ?? "")
        }
    }
}

enum Move { case item(Item), rect(CGRect), all }

private struct Progress: Codable {
    var found: [String] = []
    var favourites: [String] = []
}

@MainActor
final class Store: ObservableObject {
    @Published private(set) var data = MapData()
    @Published private(set) var loaded = false
    /// What the map shows after every filter. `version` goes up whenever it, or a pin's look, changes.
    @Published private(set) var shown: [Item] = []
    @Published private(set) var version = 0
    @Published private(set) var kindByKey: [String: Kind] = [:]
    @Published private(set) var counts: [String: Int] = [:]
    @Published private(set) var foundCounts: [String: Int] = [:]

    @Published var hiddenKinds: Set<String> = [] { didSet { save(); refilter() } }
    @Published var district: String? { didSet { refilter() } }
    @Published var mapQuery = "" { didSet { refilter() } }
    @Published var hideFound = false { didSet { save(); refilter() } }
    @Published var favouritesOnly = false { didSet { refilter() } }
    @Published var hideUltimate = false { didSet { save(); refilter() } }
    @Published var showDistricts = true { didSet { save() } }
    @Published var style: MapStyle = .day { didSet { save() } }

    @Published private(set) var found: Set<String> = []
    @Published private(set) var favourites: Set<String> = []
    @Published private(set) var selected: Item?
    @Published var sheet: Sheet?

    @Published var updateNote = ""
    @Published var updating = false
    @Published var offline: Double?
    @Published var offlineNote = ""
    private var offlineTask: Task<Void, Never>?

    private(set) var move: Move?
    @Published private(set) var moveID = 0

    private let prefs = UserDefaults.standard
    private var restoring = true
    private let progressFile = Source.documents.appendingPathComponent("progress.json")

    init() {
        hiddenKinds = Set(prefs.stringArray(forKey: "hiddenKinds") ?? [])
        hideFound = prefs.bool(forKey: "hideFound")
        hideUltimate = prefs.bool(forKey: "hideUltimate")
        showDistricts = prefs.object(forKey: "showDistricts") as? Bool ?? true
        style = MapStyle(rawValue: prefs.string(forKey: "mapStyle") ?? "") ?? .day
        if let d = try? Data(contentsOf: progressFile), let p = try? JSONDecoder().decode(Progress.self, from: d) {
            found = Set(p.found)
            favourites = Set(p.favourites)
        }
        restoring = false
    }

    private func save() {
        guard !restoring else { return }
        prefs.set(Array(hiddenKinds), forKey: "hiddenKinds")
        prefs.set(hideFound, forKey: "hideFound")
        prefs.set(hideUltimate, forKey: "hideUltimate")
        prefs.set(showDistricts, forKey: "showDistricts")
        prefs.set(style.rawValue, forKey: "mapStyle")
    }

    private func saveProgress() {
        let p = Progress(found: found.sorted(), favourites: favourites.sorted())
        try? JSONEncoder().encode(p).write(to: progressFile, options: .atomic)
    }

    // MARK: Loading

    func start() async {
        guard !loaded else { return }
        use(await Task.detached(priority: .userInitiated) { DataLoader.load() }.value)
        loaded = true
        let last = prefs.double(forKey: "lastCheck")
        if Date().timeIntervalSince1970 - last > 12 * 3600 { await update(quiet: true) }
    }

    private func use(_ d: MapData) {
        data = d
        kindByKey = Dictionary(d.kinds.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        counts = Dictionary(d.items.map { ($0.kind, 1) }, uniquingKeysWith: +)
        recountFound()
        refilter()
    }

    func update(quiet: Bool = false) async {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        let before = data.items.count
        do {
            let fresh = try await Task.detached(priority: .utility) { try await DataLoader.update(currentCount: before) }.value
            prefs.set(Date().timeIntervalSince1970, forKey: "lastCheck")
            if let fresh {
                use(fresh)
                updateNote = "Updated: \(fresh.items.count.formatted()) places (was \(before.formatted()))."
            } else {
                updateNote = "Already up to date."
            }
        } catch {
            if !quiet { updateNote = "Couldn't update: \(error.localizedDescription)" }
        }
    }

    func toggleOffline() {
        if let t = offlineTask { t.cancel(); offlineTask = nil; offline = nil; offlineNote = "Paused. What's downloaded is kept."; return }
        offline = 0
        offlineNote = ""
        let s = style
        offlineTask = Task {
            let left = await TileStore.shared.downloadAll(s) { [weak self] p in
                guard let self, self.offlineTask != nil else { return }
                self.offline = p
            }
            guard !Task.isCancelled else { return }
            offlineTask = nil
            offline = nil
            offlineNote = left == 0 ? "The \(s.rawValue) map is saved for offline use."
                                    : "\(left) tiles didn't download. Try again to fetch the rest."
        }
    }

    // MARK: Filters

    private func refilter() {
        guard !restoring else { return }
        let tokens = Self.tokens(mapQuery)
        shown = data.items.filter { i in
            !hiddenKinds.contains(i.kind)
                && (district == nil || i.district == district)
                && !(hideFound && found.contains(i.id))
                && !(hideUltimate && i.ultimate)
                && (!favouritesOnly || favourites.contains(i.id))
                && tokens.allSatisfy { i.haystack.contains($0) }
        }
        version += 1
    }

    func isOn(_ group: String) -> Bool { data.kinds.contains { $0.group == group && !hiddenKinds.contains($0.key) } }

    func setGroup(_ group: String, on: Bool) {
        let keys = data.kinds.filter { $0.group == group }.map(\.key)
        if on { hiddenKinds.subtract(keys) } else { hiddenKinds.formUnion(keys) }
    }
    func only(kinds keep: Set<String>) { hiddenKinds = Set(data.kinds.map(\.key)).subtracting(keep) }
    func showEverything() {
        district = nil
        mapQuery = ""
        favouritesOnly = false
        hiddenKinds = []
    }

    // MARK: Search

    nonisolated static func tokens(_ q: String) -> [String] {
        q.folded.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
    }

    /// Every word must appear somewhere; matches in the name come first.
    nonisolated static func search(_ q: String, in items: [Item]) -> [Item] {
        let tokens = tokens(q)
        guard !tokens.isEmpty else { return [] }
        let whole = tokens.joined(separator: " ")
        var ranked: [(Int, Item)] = []
        for i in items where tokens.allSatisfy({ i.haystack.contains($0) }) {
            let n = i.foldedName
            let rank = n == whole ? 0 : n.hasPrefix(whole) ? 1 : n.contains(whole) ? 2
                : tokens.allSatisfy({ n.contains($0) }) ? 3 : 4
            ranked.append((rank, i))
        }
        return ranked.sorted { ($0.0, $0.1.index) < ($1.0, $1.1.index) }.map(\.1)
    }

    // MARK: Selecting and tracking

    func tapped(_ item: Item?) {
        guard let item else { select(nil); return }
        select(item, fly: false)
    }

    func select(_ item: Item?, fly: Bool = true) {
        selected = item
        if let item {
            sheet = .detail
            if fly { go(.item(item)) }
        } else if case .detail = sheet {
            sheet = nil
        }
    }

    /// The detail card was swiped away.
    func sheetClosed() { if sheet == nil { selected = nil } }

    func go(_ m: Move) { move = m; moveID += 1 }

    func toggleFound(_ item: Item) {
        if found.remove(item.id) == nil { found.insert(item.id) }
        saveProgress()
        recountFound()
        refilter()
    }

    func toggleFavourite(_ item: Item) {
        if favourites.remove(item.id) == nil { favourites.insert(item.id) }
        saveProgress()
        if favouritesOnly { refilter() }
    }

    func resetFound() {
        found = []
        saveProgress()
        recountFound()
        refilter()
    }

    private func recountFound() {
        foundCounts = Dictionary(data.items.lazy.filter { self.found.contains($0.id) }.map { ($0.kind, 1) }, uniquingKeysWith: +)
    }

    /// The closest entry of the same category that isn't ticked off yet.
    func next(after item: Item) -> Item? {
        data.items.lazy
            .filter { $0.kind == item.kind && $0.id != item.id && !self.found.contains($0.id)
                && (self.district == nil || $0.district == self.district) }
            .min { hypot($0.x - item.x, $0.y - item.y) < hypot($1.x - item.x, $1.y - item.y) }
    }

    func total(_ kinds: [Kind]) -> (found: Int, all: Int) {
        kinds.reduce((0, 0)) { ($0.0 + (foundCounts[$1.key] ?? 0), $0.1 + (counts[$1.key] ?? 0)) }
    }

    func showDistrict(_ d: District) {
        district = d.name
        let pts = d.rings.flatMap { $0 }
        let xs = pts.map { $0[0] }, ys = pts.map { $0[1] }
        if let a = xs.min(), let b = xs.max(), let c = ys.min(), let e = ys.max() {
            go(.rect(CGRect(x: a, y: c, width: b - a, height: e - c)))
        }
    }

    /// Zooms to whatever the filters currently show.
    func frameShown() {
        guard let f = shown.first else { return }
        var r = CGRect(x: f.x, y: f.y, width: 0, height: 0)
        for i in shown { r = r.union(CGRect(x: i.x, y: i.y, width: 0.01, height: 0.01)) }
        go(.rect(r))
    }
}
