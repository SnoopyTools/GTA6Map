import SwiftUI

struct DetailView: View {
    @EnvironmentObject private var store: Store
    let item: Item
    @State private var photo: UIImage?
    @State private var photoFailed = false
    @State private var fullScreen = false

    private var kind: Kind? { store.kindByKey[item.kind] }
    private var found: Bool { store.found.contains(item.id) }
    private var favourite: Bool { store.favourites.contains(item.id) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                buttons
                if !item.text.isEmpty { Text(item.text).fixedSize(horizontal: false, vertical: true) }
                if item.ultimate {
                    Label("Ultimate Edition only", systemImage: "star.fill").font(.subheadline).foregroundStyle(.yellow)
                }
                picture
                rows
            }
            .padding(.horizontal, 18)
            .padding(.top, 22)
            .padding(.bottom, 24)
        }
        .task(id: item.id) {
            photo = nil
            photoFailed = false
            guard let path = item.screenshot else { return }
            let image = await Photos.load(path)
            guard !Task.isCancelled else { return }
            photo = image
            photoFailed = image == nil
        }
        .fullScreenCover(isPresented: $fullScreen) {
            if let photo {
                ZStack(alignment: .topTrailing) {
                    Color.black.ignoresSafeArea()
                    Image(uiImage: photo).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
                    Button { fullScreen = false } label: {
                        Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .padding().accessibilityLabel("Close")
                }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(uiImage: PinArt.image(for: item, kind: kind)).resizable().scaledToFit().frame(width: 40, height: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                Text([kind?.name ?? "", item.place].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button { store.toggleFavourite(item) } label: {
                Image(systemName: favourite ? "heart.fill" : "heart").font(.title3).frame(width: 40, height: 40)
            }
            .accessibilityLabel(favourite ? "Remove favourite" : "Add favourite")
        }
    }

    @ViewBuilder private var buttons: some View {
        if kind?.trackable == true {
            HStack(spacing: 10) {
                Button { store.toggleFound(item) } label: {
                    Label(found ? "Found" : "Mark found", systemImage: found ? "checkmark.circle.fill" : "circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(found ? .green : Theme.pink)
                if let next = store.next(after: item) {
                    Button { store.select(next) } label: {
                        Label("Next nearest", systemImage: "location.north.line").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .controlSize(.large)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
        }
    }

    @ViewBuilder private var picture: some View {
        if let photo {
            Button { fullScreen = true } label: {
                Image(uiImage: photo).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .accessibilityLabel("Screenshot, tap to enlarge")
        } else if item.screenshot != nil {
            RoundedRectangle(cornerRadius: 12).fill(Theme.card).frame(height: 180)
                .overlay {
                    if photoFailed {
                        Text("Screenshot needs an internet connection").font(.footnote).foregroundStyle(.secondary)
                    } else { ProgressView() }
                }
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(item.facts, id: \.self) { row($0.label, $0.value) }
            if !item.realLife.isEmpty { row("Real-life place", item.realLife) }
            row("Game coordinates", "\(item.gameX), \(item.gameY)")
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline).textSelection(.enabled)
        }
    }
}

/// Screenshots are fetched when an entry is opened, then kept by the system cache.
enum Photos {
    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.urlCache = URLCache(memoryCapacity: 20 << 20, diskCapacity: 400 << 20,
                              directory: Source.support.appendingPathComponent("photos"))
        c.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: c)
    }()

    static func load(_ path: String) async -> UIImage? {
        guard let (d, r) = try? await session.data(from: Source.site.appendingPathComponent(path)),
              (r as? HTTPURLResponse)?.statusCode == 200, let image = UIImage(data: d) else { return nil }
        return await image.byPreparingForDisplay() ?? image
    }
}
