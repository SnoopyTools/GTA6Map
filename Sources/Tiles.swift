import UIKit

enum MapStyle: String, CaseIterable, Identifiable {
    case day, night
    var id: String { rawValue }
    var sea: UIColor {
        self == .day ? UIColor(red: 0, green: 90 / 255, blue: 144 / 255, alpha: 1)
                     : UIColor(red: 9 / 255, green: 24 / 255, blue: 44 / 255, alpha: 1)
    }
}

struct TileKey: Hashable {
    let z: Int, x: Int, y: Int
    /// Side of the tile in map units.
    var side: CGFloat { 256 / CGFloat(1 << z) }
    var rect: CGRect { CGRect(x: CGFloat(x) * side, y: CGFloat(y) * side, width: side, height: side) }

    static let maxLevel = 5
    /// Levels shipped inside the app; deeper ones are downloaded once and kept.
    static let bundledLevel = 3

    /// The tiles that exist cover units 160..<832 by 160..<800; levels 0-2 are padded to whole tiles.
    static func columns(_ z: Int) -> ClosedRange<Int> { range(z, 832) }
    static func rows(_ z: Int) -> ClosedRange<Int> { range(z, 800) }
    private static func range(_ z: Int, _ end: Int) -> ClosedRange<Int> {
        let side = 256.0 / Double(1 << z)
        return Int((160 / side).rounded(.down))...(Int((Double(end) / side).rounded(.up)) - 1)
    }
}

final class TileStore {
    static let shared = TileStore()

    private let memory = NSCache<NSString, UIImage>()
    private let session: URLSession
    private let folder = Source.support.appendingPathComponent("tiles", isDirectory: true)

    init() {
        memory.totalCostLimit = 140 << 20
        let c = URLSessionConfiguration.default
        c.urlCache = nil
        c.httpMaximumConnectionsPerHost = 8
        c.timeoutIntervalForRequest = 20
        session = URLSession(configuration: c)
    }

    private func name(_ k: TileKey, _ s: MapStyle) -> String { "\(s.rawValue)/\(k.z)/\(k.z),\(k.y),\(k.x).webp" }

    func cached(_ k: TileKey, _ s: MapStyle) -> UIImage? { memory.object(forKey: name(k, s) as NSString) }

    func load(_ k: TileKey, _ s: MapStyle) async -> UIImage? {
        if let hit = cached(k, s) { return hit }
        guard let data = await bytes(k, s), let image = UIImage(data: data) else { return nil }
        let ready = await image.byPreparingForDisplay() ?? image
        memory.setObject(ready, forKey: name(k, s) as NSString, cost: 4 << 20)
        return ready
    }

    private func bytes(_ k: TileKey, _ s: MapStyle) async -> Data? {
        let path = name(k, s)
        if k.z <= TileKey.bundledLevel {
            return try? Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("Tiles/\(path)"))
        }
        let file = folder.appendingPathComponent(path)
        if let d = try? Data(contentsOf: file) { return d }
        guard let (d, r) = try? await session.data(from: Source.site.appendingPathComponent("tiles/\(path)")),
              (r as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: file, options: .atomic)
        return d
    }

    // MARK: Whole map offline

    static let detailKeys: [TileKey] = (TileKey.bundledLevel + 1...TileKey.maxLevel).flatMap { z in
        TileKey.rows(z).flatMap { y in TileKey.columns(z).map { TileKey(z: z, x: $0, y: y) } }
    }

    func missing(_ s: MapStyle) -> [TileKey] {
        var have = Set<String>()
        for z in TileKey.bundledLevel + 1...TileKey.maxLevel {
            let dir = folder.appendingPathComponent("\(s.rawValue)/\(z)")
            have.formUnion((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
        }
        return Self.detailKeys.filter { !have.contains("\($0.z),\($0.y),\($0.x).webp") }
    }

    /// Downloads every detail tile. Returns how many could not be fetched.
    func downloadAll(_ s: MapStyle, progress: @escaping @MainActor (Double) -> Void) async -> Int {
        let todo = missing(s)
        let total = Self.detailKeys.count
        var done = total - todo.count, failed = 0
        await progress(Double(done) / Double(total))
        await withTaskGroup(of: Bool.self) { group in
            var next = todo.makeIterator()
            for _ in 0..<8 { if let k = next.next() { group.addTask { await self.bytes(k, s) != nil } } }
            while let ok = await group.next() {
                if Task.isCancelled { group.cancelAll(); break }
                done += 1
                if !ok { failed += 1 }
                if done % 40 == 0 || done == total { await progress(Double(done) / Double(total)) }
                if failed > 60 { group.cancelAll(); break }
                if let k = next.next() { group.addTask { await self.bytes(k, s) != nil } }
            }
        }
        return missing(s).count
    }

    func clearDownloads() {
        try? FileManager.default.removeItem(at: folder)
        memory.removeAllObjects()
    }
}
