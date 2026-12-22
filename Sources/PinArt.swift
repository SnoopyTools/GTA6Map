import UIKit

/// Draws and caches the pin and cluster pictures.
@MainActor
enum PinArt {
    static let pinSize = CGSize(width: 32, height: 36.5)
    private static var cache: [String: CGImage] = [:]
    private static var pictures: [String: UIImage] = [:]

    static func picture(_ slug: String) -> UIImage? {
        if let p = pictures[slug] { return p }
        let url = Bundle.main.bundleURL.appendingPathComponent("Pins/\(slug).webp")
        guard let data = try? Data(contentsOf: url), let img = UIImage(data: data) else { return nil }
        pictures[slug] = img
        return img
    }

    static func image(for item: Item, kind: Kind?) -> UIImage {
        if let slug = item.pin, let p = picture(slug) { return p }
        return UIImage(cgImage: pin(slug: nil, kind: kind, found: false), scale: 3, orientation: .up)
    }

    static func pin(slug: String?, kind: Kind?, found: Bool) -> CGImage {
        let key = "\(slug ?? "k:" + (kind?.key ?? ""))|\(found)"
        if let hit = cache[key] { return hit }
        let img = render(pinSize) { ctx in
            if let slug, let p = picture(slug) {
                p.draw(in: CGRect(origin: .zero, size: pinSize))
            } else {
                // Category badge: rounded square with a tail, in the category's colour, holding its emoji.
                let box = CGRect(x: 1.5, y: 1.5, width: 29, height: 28)
                let path = UIBezierPath(roundedRect: box, cornerRadius: 8)
                let tail = UIBezierPath()
                tail.move(to: CGPoint(x: 11, y: 28)); tail.addLine(to: CGPoint(x: 16, y: 35.5))
                tail.addLine(to: CGPoint(x: 21, y: 28)); tail.close()
                UIColor(white: 0.08, alpha: 1).setFill(); UIColor(white: 0.08, alpha: 1).setStroke()
                tail.lineWidth = 3; tail.stroke()
                path.lineWidth = 3; path.stroke()
                (kind?.uiColor ?? .white).setFill()
                tail.fill(); path.fill()
                let s = (kind?.icon ?? "📍") as NSString
                let a: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 17)]
                let size = s.size(withAttributes: a)
                s.draw(at: CGPoint(x: 16 - size.width / 2, y: 15.5 - size.height / 2), withAttributes: a)
            }
            if found {
                let r = CGRect(x: 19, y: 0, width: 13, height: 13)
                UIColor.white.setFill(); UIBezierPath(ovalIn: r).fill()
                UIColor(red: 0.1, green: 0.7, blue: 0.35, alpha: 1).setFill()
                UIBezierPath(ovalIn: r.insetBy(dx: 1.2, dy: 1.2)).fill()
                let t = UIBezierPath()
                t.move(to: CGPoint(x: 22.6, y: 6.7)); t.addLine(to: CGPoint(x: 24.8, y: 8.9)); t.addLine(to: CGPoint(x: 28.6, y: 4.6))
                t.lineWidth = 1.7; t.lineCapStyle = .round; UIColor.white.setStroke(); t.stroke()
            }
        }
        cache[key] = img
        return img
    }

    static func clusterSize(_ count: Int) -> CGFloat { count < 10 ? 32 : count < 100 ? 38 : count < 1000 ? 46 : 54 }

    static func cluster(count: Int, colour: UIColor, hex: String) -> CGImage {
        let key = "c\(count)|\(hex)"
        if let hit = cache[key] { return hit }
        let d = clusterSize(count)
        let img = render(CGSize(width: d, height: d)) { _ in
            let r = CGRect(x: 0, y: 0, width: d, height: d)
            colour.withAlphaComponent(0.35).setFill(); UIBezierPath(ovalIn: r).fill()
            UIColor(red: 0.09, green: 0.08, blue: 0.15, alpha: 0.95).setFill()
            let inner = UIBezierPath(ovalIn: r.insetBy(dx: 4, dy: 4)); inner.fill()
            colour.setStroke(); inner.lineWidth = 2; inner.stroke()
            let text = count >= 10000 ? "\(count / 1000)k" : "\(count)"
            let a: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: count < 1000 ? 13 : 14, weight: .bold), .foregroundColor: UIColor.white]
            let size = (text as NSString).size(withAttributes: a)
            (text as NSString).draw(at: CGPoint(x: (d - size.width) / 2, y: (d - size.height) / 2), withAttributes: a)
        }
        if cache.count > 1500 { cache.removeAll() }
        cache[key] = img
        return img
    }

    private static func render(_ size: CGSize, _ draw: (CGContext) -> Void) -> CGImage {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 3; f.opaque = false
        return UIGraphicsImageRenderer(size: size, format: f).image { draw($0.cgContext) }.cgImage!
    }
}
