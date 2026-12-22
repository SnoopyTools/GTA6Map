import SwiftUI

/// The map itself: a scroll view of image tiles with pins drawn over it at a constant size.
final class MapCanvas: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    /// The part of the 1024-unit map square that is shown. Everything outside is open sea.
    static let area = CGRect(x: 160, y: 192, width: 512, height: 608)
    private static let land = CGRect(x: 172, y: 214, width: 464, height: 566)
    private static let maxZoom: CGFloat = 96

    var onSelect: ((Item?) -> Void)?
    var onList: (([Item]) -> Void)?

    private let scroll = UIScrollView()
    private let content = UIView()
    private let tileRoot = CALayer()
    private let shapes = CALayer()
    private let overlay = UIView()
    private let labelRoot = CALayer()
    private let pinRoot = CALayer()

    private var style: MapStyle = .day
    private var tiles: [TileKey: CALayer] = [:]
    private var loading: [TileKey: Task<Void, Never>] = [:]
    private var failed: [TileKey: Date] = [:]

    private var items: [Item] = []
    private var kinds: [String: Kind] = [:]
    private var found: Set<String> = []
    private var selected: Item?
    private var districts: [District] = []
    private var showDistricts = false
    private var highlightDistrict: String?

    private struct Mark {
        let layer: CALayer
        var x: CGFloat
        var y: CGFloat
        let members: [Int]
    }
    private var marks: [String: Mark] = [:]
    private var labels: [(layer: CATextLayer, x: CGFloat, y: CGFloat)] = []
    private var clusterStep = Int.min
    private var clusterRect = CGRect.null
    private var ready = false
    private var lastSize = CGSize.zero

    private var link: CADisplayLink?
    private var flight: (from: CGPoint, to: CGPoint, z0: CGFloat, z1: CGFloat, start: CFTimeInterval, time: CFTimeInterval)?

    // MARK: Set-up

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        content.frame = CGRect(origin: .zero, size: Self.area.size)
        scroll.delegate = self
        scroll.contentSize = Self.area.size
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.bouncesZoom = false
        scroll.bounces = false
        scroll.scrollsToTop = false
        scroll.decelerationRate = .normal
        scroll.maximumZoomScale = Self.maxZoom
        scroll.addSubview(content)
        addSubview(scroll)
        content.layer.addSublayer(tileRoot)
        content.layer.addSublayer(shapes)
        overlay.isUserInteractionEnabled = false
        overlay.layer.addSublayer(labelRoot)
        overlay.layer.addSublayer(pinRoot)
        addSubview(overlay)
        backgroundColor = style.sea

        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTap))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: self, action: #selector(tap))
        single.require(toFail: double)
        scroll.addGestureRecognizer(double)
        scroll.addGestureRecognizer(single)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 10, bounds.size != lastSize else { return }
        let keep = ready ? centre : CGPoint(x: Self.land.midX, y: Self.land.midY)
        lastSize = bounds.size
        scroll.frame = bounds
        overlay.frame = bounds
        // Half a screen of slack on every side, so any spot can sit in the middle.
        scroll.contentInset = UIEdgeInsets(top: bounds.height / 2, left: bounds.width / 2,
                                           bottom: bounds.height / 2, right: bounds.width / 2)
        scroll.minimumZoomScale = fitZoom * 0.9
        let first = !ready
        ready = true
        move(to: keep, zoom: first ? fitZoom : zoom)
    }

    private var fitZoom: CGFloat {
        min(bounds.width / Self.land.width, bounds.height * 0.8 / Self.land.height)
    }
    private var zoom: CGFloat { scroll.zoomScale }
    /// The map point in the middle of the screen.
    private var centre: CGPoint { unit(at: CGPoint(x: bounds.midX, y: bounds.midY)) }

    private func unit(at p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x + scroll.contentOffset.x) / zoom + Self.area.minX,
                y: (p.y + scroll.contentOffset.y) / zoom + Self.area.minY)
    }
    private func screen(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: (x - Self.area.minX) * zoom - scroll.contentOffset.x,
                y: (y - Self.area.minY) * zoom - scroll.contentOffset.y)
    }
    private var visible: CGRect {
        let a = unit(at: .zero)
        return CGRect(x: a.x, y: a.y, width: bounds.width / zoom, height: bounds.height / zoom)
    }

    // MARK: State from the app

    func setStyle(_ s: MapStyle) {
        guard s != style else { return }
        style = s
        backgroundColor = s.sea
        loading.values.forEach { $0.cancel() }
        loading = [:]
        failed = [:]
        tiles.values.forEach { $0.removeFromSuperlayer() }
        tiles = [:]
        rebuildDistricts()
        refresh()
    }

    func setItems(_ new: [Item], kinds: [String: Kind], found: Set<String>) {
        items = new
        self.kinds = kinds
        self.found = found
        clearMarks()
        refresh()
    }

    func setSelected(_ item: Item?) {
        guard item != selected else { return }
        selected = item
        clearMarks()
        rebuildDistricts()
        refresh()
    }

    func setDistricts(_ d: [District], visible: Bool, highlight: String?) {
        districts = d
        showDistricts = visible
        highlightDistrict = highlight
        rebuildDistricts()
        refresh()
    }

    // MARK: Moving

    private func move(to c: CGPoint, zoom z: CGFloat) {
        let z = min(max(z, scroll.minimumZoomScale), Self.maxZoom)
        scroll.zoomScale = z
        let x = (c.x - Self.area.minX) * z - bounds.width / 2
        let y = (c.y - Self.area.minY) * z - bounds.height / 2
        scroll.contentOffset = CGPoint(
            x: min(max(x, -scroll.contentInset.left), Self.area.width * z - bounds.width / 2),
            y: min(max(y, -scroll.contentInset.top), Self.area.height * z - bounds.height / 2))
        refresh()
    }

    func fly(to c: CGPoint, zoom z: CGFloat) {
        guard ready else { return }
        scroll.setContentOffset(scroll.contentOffset, animated: false) // stop any glide
        let z = min(max(z, scroll.minimumZoomScale), Self.maxZoom)
        flight = (centre, c, zoom, z, CACurrentMediaTime(), 0.5)
        guard link == nil else { return }
        let l = CADisplayLink(target: self, selector: #selector(step))
        l.add(to: .main, forMode: .common)
        link = l
    }

    /// Centre an entry above the detail card.
    func show(_ item: Item) {
        let z = max(zoom, 14)
        fly(to: CGPoint(x: CGFloat(item.x), y: CGFloat(item.y) + bounds.height * 0.18 / z), zoom: z)
    }

    func show(_ rect: CGRect) {
        let w = max(rect.width, 0.6), h = max(rect.height, 0.6)
        let z = min(bounds.width * 0.8 / w, bounds.height * 0.6 / h)
        fly(to: CGPoint(x: rect.midX, y: rect.midY), zoom: z)
    }

    func showAll() { fly(to: CGPoint(x: Self.land.midX, y: Self.land.midY), zoom: fitZoom) }

    @objc private func step() {
        guard let f = flight else { stopFlight(); return }
        let t = CGFloat(min(1, (CACurrentMediaTime() - f.start) / f.time))
        let e = t * t * (3 - 2 * t)
        let z = f.z0 * pow(f.z1 / f.z0, e)
        // Move in step with the zoom so the target glides in rather than swinging.
        let k = abs(f.z1 - f.z0) < 0.01 ? e : (1 / f.z0 - 1 / z) / (1 / f.z0 - 1 / f.z1)
        move(to: CGPoint(x: f.from.x + (f.to.x - f.from.x) * k, y: f.from.y + (f.to.y - f.from.y) * k), zoom: z)
        if t >= 1 { stopFlight() }
    }

    private func stopFlight() {
        flight = nil
        link?.invalidate()
        link = nil
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }
    func scrollViewDidScroll(_ s: UIScrollView) { if flight == nil { refresh() } }
    func scrollViewDidZoom(_ s: UIScrollView) { if flight == nil { refresh() } }
    func scrollViewWillBeginDragging(_ s: UIScrollView) { stopFlight() }
    func scrollViewWillBeginZooming(_ s: UIScrollView, with view: UIView?) { stopFlight() }

    // MARK: Taps

    @objc private func doubleTap(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self), u = unit(at: p), z = min(zoom * 2.2, Self.maxZoom)
        fly(to: CGPoint(x: u.x - (p.x - bounds.midX) / z, y: u.y - (p.y - bounds.midY) / z), zoom: z)
    }

    @objc private func tap(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        var best: (Mark, CGFloat)?
        for m in marks.values {
            let f = m.layer.frame.insetBy(dx: -6, dy: -6)
            guard f.contains(p) else { continue }
            let d = hypot(f.midX - p.x, f.midY - p.y)
            if best == nil || d < best!.1 { best = (m, d) }
        }
        guard let mark = best?.0 else { onSelect?(nil); return }
        if mark.members.isEmpty { return }
        let members = mark.members.map { items[$0] }
        if members.count == 1 { onSelect?(members[0]); return }
        var box = CGRect.null
        for i in members { box = box.union(CGRect(x: i.x, y: i.y, width: 0, height: 0)) }
        // Too tight to separate by zooming: offer them as a list.
        if zoom >= Self.maxZoom * 0.9 || max(box.width, box.height) * Self.maxZoom < 40 {
            onList?(members)
        } else {
            show(box)
        }
    }

    // MARK: Drawing

    private func refresh() {
        guard ready, zoom > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateTiles()
        updateMarks()
        updateLabels()
        CATransaction.commit()
    }

    private func updateTiles() {
        let sharp = Double(zoom * (window?.screen.scale ?? 3)) / 4
        let level = min(max(Int(log2(max(sharp, 0.01)).rounded()), 0), TileKey.maxLevel)
        let view = visible.intersection(Self.area)
        guard !view.isNull, !view.isEmpty else { return }
        var needed = keys(level, view)
        // A shipped level underneath keeps the map whole while detail downloads, or with no signal.
        if level > TileKey.bundledLevel { needed += keys(TileKey.bundledLevel, view) }
        let set = Set(needed)

        for (k, task) in loading where !set.contains(k) {
            task.cancel()
            loading[k] = nil
        }
        for k in needed where tiles[k] == nil && loading[k] == nil {
            if let hit = TileStore.shared.cached(k, style) { place(hit, k); continue }
            if let t = failed[k], t.timeIntervalSinceNow > -20 { continue }
            let s = style
            loading[k] = Task { [weak self] in
                let image = await TileStore.shared.load(k, s)
                guard let self, !Task.isCancelled, self.style == s else { return }
                self.loading[k] = nil
                if let image {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    self.place(image, k)
                    self.prune()
                    CATransaction.commit()
                } else {
                    self.failed[k] = Date()
                }
            }
        }
        wanted = set
        prune()
    }

    private var wanted: Set<TileKey> = []

    /// Old tiles stay until everything on screen has loaded, so zooming never flashes empty sea.
    private func prune() {
        let waiting = wanted.contains { tiles[$0] == nil && loading[$0] != nil }
        if waiting && tiles.count < 60 { return }
        for (k, l) in tiles where !wanted.contains(k) {
            l.removeFromSuperlayer()
            tiles[k] = nil
        }
    }

    private func keys(_ z: Int, _ r: CGRect) -> [TileKey] {
        let side = TileKey(z: z, x: 0, y: 0).side
        let cols = TileKey.columns(z), rows = TileKey.rows(z)
        let x0 = max(Int(r.minX / side), cols.lowerBound), x1 = min(Int(r.maxX / side), cols.upperBound)
        let y0 = max(Int(r.minY / side), rows.lowerBound), y1 = min(Int(r.maxY / side), rows.upperBound)
        guard x0 <= x1, y0 <= y1 else { return [] }
        return (y0...y1).flatMap { y in (x0...x1).map { TileKey(z: z, x: $0, y: y) } }
    }

    private func place(_ image: UIImage, _ k: TileKey) {
        guard tiles[k] == nil else { return }
        let l = CALayer()
        l.contents = image.cgImage
        l.frame = k.rect.offsetBy(dx: -Self.area.minX, dy: -Self.area.minY)
        l.zPosition = CGFloat(k.z)
        l.minificationFilter = .trilinear
        tileRoot.addSublayer(l)
        tiles[k] = l
    }

    // MARK: Pins

    private func clearMarks() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        marks.values.forEach { $0.layer.removeFromSuperlayer() }
        marks = [:]
        CATransaction.commit()
        clusterStep = .min
        clusterRect = .null
    }

    private func updateMarks() {
        let step = Int((log2(zoom) * 2).rounded(.down))
        let view = visible
        if step != clusterStep || !clusterRect.contains(view) { cluster(step, view) }
        for m in marks.values { m.layer.position = screen(m.x, m.y) }
    }

    private func cluster(_ step: Int, _ view: CGRect) {
        clusterStep = step
        let cell = 54 / pow(2, CGFloat(step) / 2) // map units
        let pad = max(view.width, view.height) * 0.35
        let want = view.insetBy(dx: -pad, dy: -pad)
        // Whole cells only, so a cluster's count doesn't depend on where the screen edge is.
        let x0 = (want.minX / cell).rounded(.down), y0 = (want.minY / cell).rounded(.down)
        let x1 = (want.maxX / cell).rounded(.up), y1 = (want.maxY / cell).rounded(.up)
        clusterRect = CGRect(x: x0 * cell, y: y0 * cell, width: (x1 - x0) * cell, height: (y1 - y0) * cell)

        struct Cell: Hashable { let x: Int, y: Int }
        var groups: [Cell: [Int]] = [:]
        var alone: Int?
        // Zoomed right in, only things on the very same spot stay together.
        let size: Double = zoom > 55 ? 0.12 : Double(cell)
        let left = Double(clusterRect.minX), right = Double(clusterRect.maxX)
        let top = Double(clusterRect.minY), bottom = Double(clusterRect.maxY)
        for (n, i) in items.enumerated() {
            guard i.x >= left, i.x < right, i.y >= top, i.y < bottom else { continue }
            if i.id == selected?.id { alone = n; continue }
            groups[Cell(x: Int((i.x / size).rounded(.down)), y: Int((i.y / size).rounded(.down))), default: []].append(n)
        }

        var next: [String: Mark] = [:]
        func reuse(_ key: String, _ x: CGFloat, _ y: CGFloat, _ members: [Int], _ make: () -> CALayer) {
            let layer: CALayer
            if let old = marks.removeValue(forKey: key) { layer = old.layer } else {
                layer = make()
                layer.contentsScale = 3
                pinRoot.addSublayer(layer)
            }
            next[key] = Mark(layer: layer, x: x, y: y, members: members)
        }
        for (c, members) in groups {
            if members.count == 1 {
                let i = items[members[0]]
                reuse("i" + i.id, CGFloat(i.x), CGFloat(i.y), members) { pinLayer(i, big: false) }
            } else {
                var sx = 0.0, sy = 0.0
                var tally: [String: Int] = [:]
                for m in members { sx += items[m].x; sy += items[m].y; tally[items[m].kind, default: 0] += 1 }
                let n = Double(members.count)
                let main = tally.max { ($0.value, $0.key) < ($1.value, $1.key) }!
                // Coloured when one category makes up most of it.
                let hex = main.value * 2 > members.count ? (kinds[main.key]?.colour ?? "#ff5fa2") : "#ff5fa2"
                reuse("c\(step)/\(c.x)/\(c.y)/\(members.count)\(hex)", CGFloat(sx / n), CGFloat(sy / n), members) {
                    let l = CALayer()
                    let d = PinArt.clusterSize(members.count)
                    l.bounds = CGRect(x: 0, y: 0, width: d, height: d)
                    l.contents = PinArt.cluster(count: members.count, colour: UIColor(hex: hex), hex: hex)
                    l.zPosition = 1
                    return l
                }
            }
        }
        if let n = alone {
            let i = items[n]
            reuse("s" + i.id, CGFloat(i.x), CGFloat(i.y), [n]) { pinLayer(i, big: true) }
        } else if let s = selected, clusterRect.contains(CGPoint(x: s.x, y: s.y)) {
            // Opened from search while its category is filtered out: still show where it is.
            reuse("s" + s.id, CGFloat(s.x), CGFloat(s.y), []) { pinLayer(s, big: true) }
        }
        marks.values.forEach { $0.layer.removeFromSuperlayer() }
        marks = next
    }

    private func pinLayer(_ i: Item, big: Bool) -> CALayer {
        let l = CALayer()
        let done = found.contains(i.id), s: CGFloat = big ? 1.5 : 1
        l.bounds = CGRect(x: 0, y: 0, width: PinArt.pinSize.width * s, height: PinArt.pinSize.height * s)
        l.anchorPoint = CGPoint(x: 0.5, y: 1)
        l.contents = PinArt.pin(slug: i.pin, kind: kinds[i.kind], found: done)
        l.opacity = done && !big ? 0.55 : 1
        l.zPosition = big ? 5 : 2
        if big {
            l.shadowColor = UIColor.black.cgColor
            l.shadowOpacity = 0.5
            l.shadowRadius = 6
            l.shadowOffset = CGSize(width: 0, height: 3)
        }
        return l
    }

    // MARK: Districts and search areas

    private func rebuildDistricts() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        shapes.sublayers?.forEach { $0.removeFromSuperlayer() }
        labels.forEach { $0.layer.removeFromSuperlayer() }
        labels = []
        shapes.zPosition = 50
        let ink: UIColor = style == .day ? UIColor(red: 0.35, green: 0.1, blue: 0.4, alpha: 1) : UIColor(red: 1, green: 0.75, blue: 0.9, alpha: 1)
        for d in districts where showDistricts || d.name == highlightDistrict {
            let path = CGMutablePath()
            for ring in d.rings where ring.count > 2 {
                path.addLines(between: ring.map { CGPoint(x: CGFloat($0[0]) - Self.area.minX, y: CGFloat($0[1]) - Self.area.minY) })
                path.closeSubpath()
            }
            let hot = d.name == highlightDistrict
            shape(path, stroke: hot ? UIColor.systemPink : ink.withAlphaComponent(0.6),
                  fill: hot ? UIColor.systemPink.withAlphaComponent(0.12) : .clear)
            let t = CATextLayer()
            let text = NSAttributedString(string: d.name.uppercased(), attributes: [
                .font: UIFont.systemFont(ofSize: 13, weight: .heavy), .foregroundColor: ink, .kern: 1.2,
                .strokeColor: style == .day ? UIColor.white : UIColor.black, .strokeWidth: -3])
            t.string = text
            t.contentsScale = 3
            t.alignmentMode = .center
            let size = text.size()
            t.bounds = CGRect(x: 0, y: 0, width: ceil(size.width) + 6, height: ceil(size.height) + 2)
            labelRoot.addSublayer(t)
            labels.append((layer: t, x: CGFloat(d.x), y: CGFloat(d.y)))
        }
        if let s = selected {
            for a in s.areas where a.count >= 3 {
                let r = CGFloat(a[2])
                let c = CGRect(x: CGFloat(a[0]) - r - Self.area.minX, y: CGFloat(a[1]) - r - Self.area.minY, width: r * 2, height: r * 2)
                let col = kinds[s.kind]?.uiColor ?? .systemPink
                shape(CGPath(ellipseIn: c, transform: nil), stroke: col, fill: col.withAlphaComponent(0.2))
            }
        }
    }

    private func shape(_ path: CGPath, stroke: UIColor, fill: UIColor) {
        let l = CAShapeLayer()
        l.path = path
        l.fillRule = .evenOdd
        l.strokeColor = stroke.cgColor
        l.fillColor = fill.cgColor
        l.contentsScale = 3
        shapes.addSublayer(l)
    }

    private func updateLabels() {
        shapes.sublayers?.forEach { ($0 as? CAShapeLayer)?.lineWidth = 1.8 / zoom }
        for l in labels {
            l.layer.position = screen(l.x, l.y)
            l.layer.isHidden = zoom > 22
        }
    }
}

struct MapView: UIViewRepresentable {
    @ObservedObject var store: Store

    final class Coordinator {
        var items = -1, move = -1
        var districts = ""
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MapCanvas {
        let v = MapCanvas()
        v.onSelect = { [weak store] item in store?.tapped(item) }
        v.onList = { [weak store] list in store?.sheet = .list(list) }
        return v
    }

    func updateUIView(_ v: MapCanvas, context: Context) {
        let c = context.coordinator
        v.setStyle(store.style)
        if c.items != store.version {
            c.items = store.version
            v.setItems(store.shown, kinds: store.kindByKey, found: store.found)
        }
        let key = "\(store.showDistricts)|\(store.district ?? "")|\(store.data.items.count)"
        if c.districts != key {
            c.districts = key
            v.setDistricts(store.data.districts, visible: store.showDistricts, highlight: store.district)
        }
        v.setSelected(store.selected)
        if c.move != store.moveID {
            c.move = store.moveID
            switch store.move {
            case .item(let i): v.show(i)
            case .rect(let r): v.show(r)
            case .all: v.showAll()
            case nil: break
            }
        }
    }
}
