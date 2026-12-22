import Foundation

struct MapData {
    var items: [Item] = []
    var groups: [String] = []
    var kinds: [Kind] = []
    var districts: [District] = []
}

enum Source {
    static let site = URL(string: "https://gta6.fbritoferreira.com/")!
    static let repo = URL(string: "https://github.com/fbritoferreira/gta6")!
    static let licence = URL(string: "https://creativecommons.org/licenses/by/4.0/")!

    static let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GTA6Map", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        var url = base
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return base
    }()
    static let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
}

enum DataLoader {
    static let files = ["categories", "districts", "places", "locations"]
    private static var updated: URL { Source.support.appendingPathComponent("data", isDirectory: true) }

    /// Downloaded data if there is a good copy, else the copy inside the app.
    static func load() -> MapData {
        if FileManager.default.fileExists(atPath: updated.appendingPathComponent("locations.json").path),
           let data = try? build(from: updated) { return data }
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Data", isDirectory: true)
        return (try? build(from: bundled)) ?? MapData()
    }

    /// Downloads the newest data. Returns nil when nothing changed. The old copy stays unless the new one loads whole.
    static func update(currentCount: Int) async throws -> MapData? {
        let fm = FileManager.default
        let fresh = Source.support.appendingPathComponent("data-new", isDirectory: true)
        try? fm.removeItem(at: fresh)
        try fm.createDirectory(at: fresh, withIntermediateDirectories: true)
        var changed = false
        for name in files {
            var req = URLRequest(url: Source.site.appendingPathComponent("data/\(name).json"))
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.timeoutInterval = 40
            let (body, response) = try await URLSession.shared.data(for: req)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            try body.write(to: fresh.appendingPathComponent("\(name).json"))
            if body != current(name) { changed = true }
        }
        guard changed else { try? fm.removeItem(at: fresh); return nil }
        let data = try build(from: fresh)
        // A half-broken upload on their side shouldn't wipe the map.
        guard data.items.count > currentCount / 2, !data.kinds.isEmpty else { throw URLError(.cannotParseResponse) }
        try? fm.removeItem(at: updated)
        try fm.moveItem(at: fresh, to: updated)
        return data
    }

    private static func current(_ name: String) -> Data? {
        (try? Data(contentsOf: updated.appendingPathComponent("\(name).json")))
            ?? (try? Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("Data/\(name).json")))
    }

    // MARK: Building

    static func build(from dir: URL) throws -> MapData {
        func read<T: Decodable>(_ name: String, _ type: T.Type) throws -> T {
            try JSONDecoder().decode(T.self, from: Data(contentsOf: dir.appendingPathComponent("\(name).json")))
        }
        let cats = try read("categories", CategoryFile.self)
        let districts = try read("districts", [District].self)
        let raw = merge(locations: try read("locations", [RawPlace].self), places: try read("places", [RawPlace].self))
        let kindNames = Dictionary(cats.kinds.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let pins = PinNames(raw: raw)

        var items: [Item] = []
        items.reserveCapacity(raw.count)
        for r in raw {
            guard let kind = kindNames[r.kind] else { continue }
            let district = districts.first { $0.contains(r.x, r.y) }?.name ?? ""
            let (text, facts) = splitFacts(r.description ?? "")
            let area = r.area ?? "", real = r.real_life ?? "", type = r.type ?? r.service ?? ""
            let foldedName = r.name.folded
            let hay = [foldedName, type.folded, kind.name.folded, area.folded, district.folded,
                       real.folded, (r.description ?? "").folded].joined(separator: " \u{1} ")
            items.append(Item(id: r.id, index: items.count, kind: r.kind, x: r.x, y: r.y, name: r.name,
                              type: type.isEmpty ? kind.name : type, text: text, facts: facts,
                              screenshot: r.screenshot, area: area, district: district, realLife: real,
                              ultimate: r.edition == "ultimate", areas: r.areas ?? [],
                              pin: pins.pin(for: r), foldedName: foldedName, haystack: hay))
        }
        return MapData(items: items, groups: cats.groups, kinds: cats.kinds, districts: districts)
    }

    /// places.json repeats some entries of locations.json; fold those together (same rules as the source site).
    private static func merge(locations: [RawPlace], places: [RawPlace]) -> [RawPlace] {
        var out = locations
        var byID: [String: Int] = [:], byName: [String: [Int]] = [:], byKind: [String: [Int]] = [:]
        for (i, l) in locations.enumerated() {
            byID[l.id] = i
            byName[l.name.plain, default: []].append(i)
            byKind[l.kind, default: []].append(i)
        }
        func words(_ s: String) -> Set<String> {
            Set(s.plain.split(separator: " ").filter { $0.count > 2 && $0 != "the" && $0 != "and" }
                .map { $0.hasSuffix("s") ? String($0.dropLast()) : String($0) })
        }
        for p in places {
            func dist(_ i: Int) -> Double { hypot(locations[i].x - p.x, locations[i].y - p.y) }
            var twin = p.same_as.flatMap { byID[$0] }
            if twin == nil { twin = byName[p.name.plain]?.filter { dist($0) < 1 }.min { dist($0) < dist($1) } }
            if twin == nil {
                let near = (byKind[p.kind] ?? []).filter { dist($0) < 0.5 }
                let mine = words(p.name + " " + (p.service ?? ""))
                twin = near.first { dist($0) < 0.05 }
                    ?? near.filter { !words(locations[$0].name + " " + (locations[$0].type ?? "")).isDisjoint(with: mine) }
                        .min { dist($0) < dist($1) }
            }
            guard let t = twin else { out.append(p); continue }
            if let a = p.area, !a.isEmpty { out[t].area = a }
            if (out[t].real_life ?? "").isEmpty { out[t].real_life = p.real_life }
        }
        return out
    }

    private static let labels: Set<String> = [
        "Take value", "Security", "Style", "Gang", "Inventory", "Robbery", "Unlocked", "Specialty", "Parking spots",
        "Code", "Price", "Key valuables", "Narcotics", "Jewelry", "Marked bills", "Computer password", "Set", "Missable",
    ]

    /// Descriptions carry details as "; Label: value" parts. Split them out so they can be shown as rows.
    static func splitFacts(_ description: String) -> (String, [Fact]) {
        var prose: [String] = [], facts: [Fact] = []
        for part in description.components(separatedBy: "; ") {
            if let r = part.range(of: ": ") {
                let label = part[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
                if labels.contains(label) || label == "Challenge" {
                    facts.append(Fact(label: label, value: part[r.upperBound...].trimmingCharacters(in: .whitespaces)))
                    continue
                }
            }
            prose.append(part)
        }
        return (prose.joined(separator: "; ").trimmingCharacters(in: .whitespacesAndNewlines), facts)
    }
}

/// Which pin picture an entry gets (same rules as the source site).
private struct PinNames {
    private static let aliases = [
        "comics": "magazine", "cafe-takeout": "street-food", "food-and-drink": "bar", "phone-store": "electronics",
        "parachuting": "base-jump", "gang-compound": "gang-operation", "vehicle-mod-shop": "pay-n-spray",
    ]
    private static let kindPins = [
        "card": "collectible-card", "magazine": "magazine", "bookswap": "book-swap", "waink": "waink-curiosity",
        "food": "bar", "transport": "bus-stop", "safehouse": "safehouse", "fence": "fence", "loot": "yellow-loot-box",
        "watch": "luxury-watch", "easteregg": "easter-egg",
    ]
    private let names: Set<String>
    private var usual: [String: String] = [:]

    init(raw: [RawPlace]) {
        let url = Bundle.main.bundleURL.appendingPathComponent("Pins/index.json")
        names = Set((try? JSONDecoder().decode([String].self, from: Data(contentsOf: url))) ?? [])
        var tally: [String: [String: Int]] = [:]
        for r in raw { tally[Self.type(r.id), default: [:]][r.kind, default: 0] += 1 }
        for (type, counts) in tally { usual[type] = counts.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key }
    }

    private static func type(_ id: String) -> String {
        guard let dash = id.lastIndex(of: "-"), id[id.index(after: dash)...].allSatisfy(\.isNumber) else { return id }
        return String(id[..<dash])
    }

    func pin(for r: RawPlace) -> String? {
        let type = Self.type(r.id)
        let want = Self.aliases[type] ?? (type.hasPrefix("card-") ? "collectible-card" : type)
        if usual[type] == r.kind, names.contains(want) { return want }
        if let fallback = Self.kindPins[r.kind], names.contains(fallback) { return fallback }
        return nil
    }
}
