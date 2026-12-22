import SwiftUI

struct Kind: Decodable, Identifiable, Hashable {
    let key: String
    let name: String
    let colour: String
    let icon: String
    let group: String
    var pinnable: Bool?
    var completion: Bool?

    var id: String { key }
    var trackable: Bool { pinnable ?? false }
    var countsFor100: Bool { completion ?? false }
    var uiColor: UIColor { UIColor(hex: colour) }
    var color: Color { Color(uiColor) }
}

struct CategoryFile: Decodable {
    let groups: [String]
    let kinds: [Kind]
}

/// One row of locations.json or places.json, as the Open GTA 6 Map publishes it.
struct RawPlace: Decodable {
    let id: String
    let kind: String
    let x: Double
    let y: Double
    let name: String
    var type: String?
    var description: String?
    var screenshot: String?
    var area: String?
    var edition: String?
    var real_life: String?
    var service: String?
    var same_as: String?
    var areas: [[Double]]?
}

struct District: Decodable, Identifiable {
    let name: String
    let x: Double
    let y: Double
    let rings: [[[Double]]]
    var id: String { name }

    /// Even-odd test over every ring.
    func contains(_ px: Double, _ py: Double) -> Bool {
        var inside = false
        for ring in rings where ring.count > 2 {
            var j = ring.count - 1
            for i in 0..<ring.count {
                let ax = ring[i][0], ay = ring[i][1], bx = ring[j][0], by = ring[j][1]
                if (ay > py) != (by > py), px < (bx - ax) * (py - ay) / (by - ay) + ax { inside.toggle() }
                j = i
            }
        }
        return inside
    }
}

struct Fact: Hashable {
    let label: String
    let value: String
}

struct Item: Identifiable, Hashable {
    let id: String
    let index: Int
    let kind: String
    let x: Double
    let y: Double
    let name: String
    let type: String
    let text: String
    let facts: [Fact]
    let screenshot: String?
    let area: String
    let district: String
    let realLife: String
    let ultimate: Bool
    let areas: [[Double]]
    let pin: String?
    /// Folded text for searching.
    let foldedName: String
    let haystack: String

    static func == (a: Item, b: Item) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    /// Game coordinates (0,0 is the centre of the 32,768 unit world).
    var gameX: Int { Int((x * 32 - 16384).rounded()) }
    var gameY: Int { Int((16384 - y * 32).rounded()) }

    var place: String {
        if area.isEmpty { return district }
        if district.isEmpty || area.contains(district) { return area }
        return "\(area), \(district)"
    }
}

extension String {
    var folded: String {
        folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en"))
            .replacingOccurrences(of: "’", with: "'")
    }
    /// Lower-case words only, for comparing names.
    var plain: String {
        folded.map { $0.isLetter || $0.isNumber ? String($0) : " " }.joined()
            .split(separator: " ").joined(separator: " ")
    }
}

extension UIColor {
    convenience init(hex: String) {
        let v = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0xffffff
        self.init(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255,
                  blue: CGFloat(v & 255) / 255, alpha: 1)
    }
}
