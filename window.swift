// The control window. Everything it does goes through the same functions as the menu and the commands.
import AppKit
import SwiftUI

struct Album: Identifiable { var id, title: String; var files: Int }

final class Model: ObservableObject {
    @Published var state = State_()
    @Published var config = Config()
    @Published var albums: [Album] = []
    @Published var albumError: String?
    @Published var busy = false
    @Published var error: String?
    var syncing: () -> Bool = { false }
    var startSync: () throws -> Void = {}
    @Published var isSyncing = false
    private var stamp = Date.distantPast
    let thumbs = NSCache<NSString, NSImage>()

    func refresh() {
        let now = syncing(); if now != isSyncing { isSyncing = now }
        let m = ((try? fm.attributesOfItem(atPath: stateFile.path))?[.modificationDate] as? Date) ?? .distantPast
        if m != stamp { stamp = m; state = yikeState(); config = (try? yikeConfig()) ?? config }
    }
    func loadAlbums() {
        let yike = config.yike
        DispatchQueue.global().async {
            let r = Result { try JSONSerialization.jsonObject(with: run(yike, ["albums", "--json"])) as? [[String: Any]] ?? [] }
            DispatchQueue.main.async {
                switch r {
                case .success(let rows):
                    self.albums = rows.map { Album(id: "\($0["album_id"] ?? "")", title: "\($0["title"] ?? "")", files: $0["files"] as? Int ?? 0) }.filter { $0.files > 0 }
                    self.albumError = nil
                case .failure(let e): self.albumError = (e as? Failure)?.login == true ? "Log in again: run yike login in Terminal" : "\(e)"
                }
            }
        }
    }
    func act(_ body: @escaping () throws -> Void) {
        busy = true
        // Give the buttons a moment to show as busy; setting a wallpaper has to happen on the main thread.
        DispatchQueue.main.async {
            do { try body(); self.error = nil } catch { self.error = "\(error)" }
            self.stamp = .distantPast; self.refresh(); self.busy = false
        }
    }
    func thumb(_ p: Photo, _ size: Int) -> NSImage? {
        let key = "\(p.fsid)-\(size)" as NSString
        if let i = thumbs.object(forKey: key) { return i }
        guard let c = image(library.appendingPathComponent(p.file), max: size) else { return nil }
        let i = NSImage(cgImage: c, size: .zero); thumbs.setObject(i, forKey: key); return i
    }
}

struct Thumb: View {
    let model: Model, photo: Photo, size: Int
    @SwiftUI.State var img: NSImage?
    var body: some View {
        Color.gray.opacity(0.15).overlay { if let img { Image(nsImage: img).resizable().scaledToFill() } }.clipped()
            .task(id: photo.fsid) {
                let m = model, p = photo, s = size
                img = await Task.detached { m.thumb(p, s) }.value
            }
    }
}

let libraryPhotos = Source(kind: "library", id: "library", name: "All Photos (in albums or not)", weight: 2)
func wallpaperSource(_ a: Album) -> Source { a.id == libraryPhotos.id ? libraryPhotos : Source(kind: "album", id: a.id, name: a.title, weight: 2) }
extension Source: Identifiable {}

struct Frequency: View {
    @ObservedObject var model: Model
    @SwiftUI.State var n = 1
    @SwiftUI.State var unit: Unit? = .hour  // nil = never
    var minutes: Int { unit.map { max(1, min(n, 999)) * $0.rawValue } ?? 0 }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(unit == nil ? "Change" : "Change every")
                if unit != nil {
                    TextField("Number", value: $n, format: .number).labelsHidden().frame(width: 42).multilineTextAlignment(.trailing).onSubmit(store)
                    Stepper("Number", value: $n, in: 1...999).labelsHidden()
                }
                Picker("Unit", selection: $unit) {
                    ForEach(Unit.allCases, id: \.self) { Text(n == 1 ? $0.name : $0.name + "s").tag(Unit?.some($0)) }
                    Divider()
                    Text("never").tag(Unit?.none)
                }.labelsHidden().fixedSize()
            }
            if unit == nil { Text("Stays on one photo until you choose another.").font(.callout).foregroundStyle(.secondary) }
        }
        .onAppear(perform: read)
        .onChange(of: model.config.minutes) { read() }
        .onChange(of: n) { store() }
        .onChange(of: unit) { store() }
    }
    func read() {
        let m = model.config.minutes
        if m == minutes { return }  // keep "7 days" as typed instead of turning it into "1 week"
        if m <= 0 { unit = nil } else { (n, unit) = split(m) as (Int, Unit?) }
    }
    func store() {
        let clamped = max(1, min(n, 999)); if n != clamped { n = clamped }
        let m = minutes
        if m != model.config.minutes { model.act { try editConfig { $0.minutes = m } } }
    }
}

struct RemoteThumb: View {
    let model: Model, item: Candidate
    @SwiftUI.State var img: NSImage?
    var body: some View {
        Color.gray.opacity(0.15).overlay { if let img { Image(nsImage: img).resizable().scaledToFill() } }.clipped()
            .task(id: item.fsid) {
                let key = "r" + item.fsid as NSString
                if let i = model.thumbs.object(forKey: key) { img = i; return }
                guard let u = URL(string: item.small), u.scheme == "https", let (d, _) = try? await URLSession.shared.data(from: u), let i = NSImage(data: d) else { return }
                model.thumbs.setObject(i, forKey: key); img = i
            }
    }
}

/// Choose photos by hand, from one album or from everything.
struct Browser: View {
    @ObservedObject var model: Model
    @SwiftUI.State var source: Source
    @SwiftUI.State var items: [Candidate] = []
    @SwiftUI.State var picked: [String: Candidate] = [:]
    @SwiftUI.State var limit = 0
    @SwiftUI.State var more = false
    @SwiftUI.State var loading = false
    @SwiftUI.State var adding = false
    @SwiftUI.State var note: String?
    @Environment(\.dismiss) var dismiss
    let step = 100
    var have: Set<String> { Set(model.state.photos.filter(\.kept).map(\.fsid)) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("From", selection: Binding(get: { source.id }, set: { id in source = id == libraryPhotos.id ? libraryPhotos : model.albums.first { $0.id == id }.map(wallpaperSource) ?? source })) {
                    Text(libraryPhotos.name).tag(libraryPhotos.id)
                    Divider()
                    if source.kind == "album" && !albums.contains(where: { $0.id == source.id }) { Text(source.name).tag(source.id) }
                    ForEach(albums) { Text("\($0.title)  (\($0.files))").tag($0.id) }
                }.frame(maxWidth: 380)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Text("\(items.count) shown, newest first").font(.callout).foregroundStyle(.secondary)
            }.padding(14)
            Divider()
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) { ForEach(items, id: \.fsid) { cell($0) } }.padding(14)
                if more { Button(loading ? "Loading…" : "Load More") { load(limit + step) }.controlSize(.large).disabled(loading).padding(.bottom, 16) }
                else if !loading && note == nil { Text(items.isEmpty ? "No photos here." : "That is everything.").foregroundStyle(.secondary).padding(.bottom, 16) }
            }
            Divider()
            HStack {
                Text(note ?? "Photos you add here stay in the rotation. Tall ones get soft, blurred sides.").font(.callout).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                if adding { ProgressView().controlSize(.small) }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(picked.isEmpty ? "Add" : "Add \(picked.count)") { add() }.buttonStyle(.borderedProminent).disabled(picked.isEmpty || adding)
            }.padding(14)
        }
        .frame(width: 780, height: 560)
        .task(id: source.id) { items = []; more = false; note = nil; load(step) }
    }
    var albums: [Album] { model.albums.filter { a in !model.config.exclude.contains { $0.id == a.id } } }

    func cell(_ x: Candidate) -> some View {
        let on = picked[x.fsid] != nil, there = have.contains(x.fsid)
        return Button { if on { picked[x.fsid] = nil } else { picked[x.fsid] = x } } label: {
            RemoteThumb(model: model, item: x).aspectRatio(1, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay { if on { RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: 4) } }
                .overlay(alignment: .topTrailing) { if on || there { Image(systemName: on ? "checkmark.circle.fill" : "pin.circle.fill").font(.title2).foregroundStyle(.white, on ? Color.accentColor : .gray).padding(5) } }
        }
        .buttonStyle(.plain).disabled(there || adding).help(there ? "Already in the rotation" : String(x.taken.prefix(10)).replacingOccurrences(of: ":", with: "-"))
        .accessibilityLabel("Photo from \(x.taken.prefix(10))\(on ? ", selected" : there ? ", already added" : "")")
    }
    func load(_ n: Int) {
        let s = source, c = model.config
        loading = true; limit = n
        DispatchQueue.global().async {
            let r = Result { try list(c, s, limit: n) }
            DispatchQueue.main.async {
                guard s.id == source.id, n == limit else { return }  // another album was chosen meanwhile
                loading = false
                switch r {
                case .success(let l): more = l.count >= n; items = l; note = nil
                case .failure(let e): note = (e as? Failure)?.login == true ? "Log in again: run yike login in Terminal" : "\(e)"; limit = max(0, n - step); more = true
                }
            }
        }
    }
    func add() {
        let l = Array(picked.values)
        adding = true; note = "Adding \(l.count)…"
        DispatchQueue.global().async {
            let r = Result { try addByHand(l) }
            DispatchQueue.main.async {
                adding = false
                switch r {
                case .success(let n): note = n == l.count ? "Added \(n) to the rotation." : "Added \(n) of \(l.count). The others could not be downloaded."; picked = [:]
                case .failure(let e): note = (e as? Failure)?.login == true ? "Log in again: run yike login in Terminal" : "\(e)"
                }
                model.refresh()
            }
        }
    }
}

struct Panel: View {
    @ObservedObject var model: Model
    let tick = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    var current: Photo? { model.state.photos.first { $0.fsid == model.state.current } }
    @SwiftUI.State var browse: Source?

    var body: some View {
        HStack(spacing: 0) {
            left.frame(minWidth: 520)
            Divider()
            right.frame(width: 290)
        }
        .frame(minWidth: 811, minHeight: 560)
        .onReceive(tick) { _ in model.refresh() }
        .sheet(item: $browse) { Browser(model: model, source: $0) }
    }

    var left: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let p = current {
                    Thumb(model: model, photo: p, size: 1400).aspectRatio(1.54, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 10))
                    Text("\(p.taken.prefix(10).replacingOccurrences(of: ":", with: "-"))  ·  \(p.source)").foregroundStyle(.secondary)
                } else {
                    Text(model.isSyncing ? "Looking for photos. The first ones take a few minutes." : "No photos yet. Tick an album on the right and press Sync Now, or use Add Photos….")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 200)
                }
                HStack {
                    Button { model.act { try next() } } label: { Label("Next Photo", systemImage: "forward.fill") }.buttonStyle(.borderedProminent)
                    Button { model.act { try hide() } } label: { Label("Never Show This", systemImage: "eye.slash") }.disabled(current == nil)
                    Button { model.act { try change { $0.paused.toggle() } } } label: {
                        Label(model.state.paused ? "Resume" : "Pause", systemImage: model.state.paused ? "play.fill" : "pause.fill")
                    }
                }.disabled(model.busy)
                if let e = model.error { Text(e).foregroundStyle(.red).font(.callout) }
                Divider()
                HStack {
                    Text("In rotation: \(model.state.photos.count) photos").font(.headline)
                    Spacer()
                    Button { model.act { try editConfig { $0.keep += 20 }; if !model.isSyncing { try model.startSync() } } } label: { Label("20 More", systemImage: "sparkles") }
                        .disabled(model.isSyncing || model.config.sources.isEmpty).help("Picks 20 more photos automatically from the ticked albums")
                    Button { browse = libraryPhotos } label: { Label("Add Photos…", systemImage: "plus") }.help("Choose photos yourself, from an album or from all your photos")
                }
                Text("Click a photo to show it now. Right-click for more.").font(.callout).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 8)], spacing: 8) {
                    ForEach(model.state.photos.reversed(), id: \.fsid) { p in
                        Button { model.act { try next(p.fsid) } } label: {
                            Thumb(model: model, photo: p, size: 300).aspectRatio(1.54, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(alignment: .bottomTrailing) { if p.pinned == true { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.white).padding(4).background(.black.opacity(0.45), in: Circle()).padding(4) } }
                                .overlay { if p.fsid == model.state.current { RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: 3) } }
                        }
                        .buttonStyle(.plain).disabled(model.busy)
                        .accessibilityLabel("Photo from \(p.taken.prefix(10)), \(p.source)")
                        .contextMenu {
                            Button("Show Now") { model.act { try next(p.fsid) } }
                            Button(p.pinned == true ? "Stop Keeping" : "Always Keep") { model.act { try change { s in if let i = s.photos.firstIndex(where: { $0.fsid == p.fsid }) { s.photos[i].pinned = p.pinned == true ? nil : true } } } }
                            Button("Never Show This Photo") { model.act { try hide(p.fsid) } }
                        }
                    }
                }
            }.padding(18)
        }
    }

    var right: some View {
        VStack(alignment: .leading, spacing: 12) {
            Frequency(model: model)
            HStack {
                Button(model.isSyncing ? "Syncing…" : "Sync Now") { model.act { try model.startSync() } }.disabled(model.isSyncing)
                if model.isSyncing { ProgressView().controlSize(.small) }
                Spacer()
                Text(model.state.synced == .distantPast ? "Not synced yet" : "Synced " + model.state.synced.formatted(.relative(presentation: .named))).font(.callout).foregroundStyle(.secondary)
            }
            if let p = model.state.problem { Label(p, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout).lineLimit(4) }
            else if let n = model.state.note { Label(n, systemImage: "info.circle").foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true) }
            Divider()
            Text("Automatic photos from").font(.headline)
            Text("Turning one off removes its photos right away. Turning one on brings photos in with the next sync.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let e = model.albumError { Text(e).foregroundStyle(.orange).font(.callout) }
            if model.albums.isEmpty && model.albumError == nil { ProgressView("Loading albums…").controlSize(.small) }
            ScrollView {
                VStack(alignment: .leading, spacing: 7) { if !model.albums.isEmpty { row(Album(id: libraryPhotos.id, title: libraryPhotos.name, files: 0)); Divider() }; ForEach(sorted) { row($0) } }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(18)
    }
    var sorted: [Album] {
        func rank(_ a: Album) -> Int { on(a) ? 0 : model.config.exclude.contains { $0.id == a.id } ? 2 : 1 }
        return model.albums.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }
    func on(_ a: Album) -> Bool { model.config.sources.contains { $0.id == a.id } }
    @ViewBuilder func row(_ a: Album) -> some View {
        let never = model.config.exclude.contains { $0.id == a.id }
        HStack {
            if never { Image(systemName: "lock.fill").foregroundStyle(.secondary).frame(width: 14) }
            Toggle(isOn: Binding(get: { on(a) }, set: { v in model.act { try setAlbum(a, v) } })) { Text(a.title).lineLimit(1) }.disabled(never || model.busy)
            Spacer()
            Text(never ? "never" : a.files > 0 ? "\(a.files)" : "").font(.callout).foregroundStyle(.secondary)
        }
        .help(a.id == libraryPhotos.id ? "Your newest 3,000 photos, whether or not they are in an album" : a.title)
        .contextMenu {
            if !never { Button("Add Photos from Here…") { browse = wallpaperSource(a) } }
            if a.id == libraryPhotos.id { EmptyView() }
            else if never { Button("Allow This Album Again") { model.act { try editConfig { $0.exclude.removeAll { $0.id == a.id } } } } }
            else { Button("Never Use This Album") { model.act { try setAlbum(a, false); try editConfig { $0.exclude.append(Source(kind: "album", id: a.id, name: a.title, weight: 0)) } } } }
        }
    }
}

func setAlbum(_ a: Album, _ on: Bool) throws {
    try editConfig { c in
        c.sources.removeAll { $0.id == a.id }
        if on { c.sources.append(wallpaperSource(a)) }
    }
    if !on { try prune() }  // photos added by hand stay
}
