// yike-wallpaper - keeps a rotating set of family photos from 一刻相册 as the Mac wallpaper.
// Photos come through the `yike` command; choosing and cropping happen on this Mac with Apple's Vision.
import AppKit
import CoreImage
import SwiftUI
import Vision

// MARK: - Settings and state

struct Source: Codable { var kind: String; var id: String; var name: String; var weight: Double }

struct Config: Codable {
    var yike = NSHomeDirectory() + "/.local/bin/yike"
    var minutes = 60            // change the wallpaper this often; 0 = never by itself
    var syncHours = 24          // look for photos this often
    var keep = 60               // automatic photos kept on this Mac
    var refresh = 12            // of those, how many a sync swaps for new ones
    var minScore = 0.15         // Vision's aesthetics score, -1...1
    var favourites = ["Wallpaper", "壁纸"]  // every photo in an album with one of these titles is used
    var sources: [Source] = []
    var exclude: [Source] = []  // nothing that is also in one of these is ever used
}

struct Face: Codable { var x, y, w, h: Double }  // 0...1, origin at the bottom left

struct Photo: Codable {
    var fsid: String, taken: String, source: String, favourite: Bool
    var faces: [Face]
    var added: Date, shown = 0
    var lastShown: Date? = nil
    var pinned: Bool? = nil      // added by hand in the window
    var kept: Bool { favourite || pinned == true }  // not subject to the automatic swapping
    var file: String { fsid + ".jpg" }
}

struct State: Codable, Equatable {
    static func == (a: State, b: State) -> Bool { a.current == b.current && a.photos.count == b.photos.count && a.changed == b.changed }
    var photos: [Photo] = []
    var hidden: Set<String> = [], rejected: Set<String> = []
    var current: String?
    var changed = Date.distantPast, synced = Date.distantPast, tried = Date.distantPast
    var paused = false, problem: String?
    var note: String?            // about the last sync, when it found too little
}

let fm = FileManager.default
let home = ProcessInfo.processInfo.environment["YIKE_WALLPAPER_HOME"].map { URL(fileURLWithPath: $0) }
let support = home ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/yike-wallpaper")
let library = home?.appendingPathComponent("Photos") ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Yike Wallpaper")
let screens = support.appendingPathComponent("screens")
let configFile = support.appendingPathComponent("config.json"), stateFile = support.appendingPathComponent("state.json")

struct Failure: Error, CustomStringConvertible { var description: String; var login = false }
func log(_ s: String) { print("\(Date().formatted(.iso8601)) \(s)"); fflush(stdout) }

func load<T: Decodable>(_ type: T.Type, _ url: URL) throws -> T {
    let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
    return try d.decode(type, from: Data(contentsOf: url))
}
func save<T: Encodable>(_ value: T, _ url: URL) throws {
    let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try e.encode(value).write(to: url, options: .atomic)
}
func config() throws -> Config { try load(Config.self, configFile) }
typealias State_ = State  // SwiftUI has a State of its own
func yikeState() -> State_ { state() }
func yikeConfig() throws -> Config { try config() }
func editConfig(_ body: (inout Config) -> Void) throws {
    try locked("config") { var c = try config(); body(&c); try save(c, configFile) }
}
func state() -> State { (try? load(State.self, stateFile)) ?? State() }

func locked<T>(_ name: String, wait: Bool = true, _ body: () throws -> T) throws -> T {
    let fd = open(support.appendingPathComponent(name + ".lock").path, O_CREAT | O_RDWR, 0o600)
    defer { close(fd) }
    guard flock(fd, LOCK_EX | (wait ? 0 : LOCK_NB)) == 0 else { throw Failure(description: "\(name) is already running") }
    return try body()
}
/// The menu bar app, the sync and the commands are separate processes, so every change goes through here.
@discardableResult func change<T>(_ body: (inout State) throws -> T) throws -> T {
    try locked("state") {
        // An unreadable state file must not be replaced by an empty one: it holds the "never show" list.
        var s = fm.fileExists(atPath: stateFile.path) ? try load(State.self, stateFile) : State()
        let r = try body(&s)
        try save(s, stateFile)
        return r
    }
}

// MARK: - yike

@discardableResult func run(_ tool: String, _ args: [String]) throws -> Data {
    let p = Process(), out = Pipe()
    let errFile = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    fm.createFile(atPath: errFile.path, contents: nil)
    defer { try? fm.removeItem(at: errFile) }
    p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
    p.standardOutput = out; p.standardInput = FileHandle.nullDevice
    p.standardError = try FileHandle(forWritingTo: errFile)
    try p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    if p.terminationStatus != 0 {
        var err = (try? String(contentsOf: errFile, encoding: .utf8)) ?? ""
        if err.isEmpty { err = String(decoding: data.prefix(400), as: UTF8.self) }  // yike lists per-file errors there
        throw Failure(description: "\((tool as NSString).lastPathComponent) \(args.first ?? ""): \(err.isEmpty ? "exit \(p.terminationStatus)" : err.trimmingCharacters(in: .whitespacesAndNewlines))",
                      login: tool.hasSuffix("yike") && p.terminationStatus == 3)
    }
    return data
}

struct Candidate { var fsid, md5, taken, thumb, source: String; var shared: String?; var size: CGSize; var favourite: Bool; var small = ""; var pinned = false }

func list(_ c: Config, _ s: Source, favourite: Bool = false, limit: Int = 0) throws -> [Candidate] {
    let what = s.kind == "person" ? ["search", "--person", s.id] : s.kind == "library" ? ["list"] : ["album", "files", s.id]
    // The whole library can be tens of thousands of photos; the automatic choice looks at the newest ones.
    let limit = s.kind == "library" && limit == 0 ? 3000 : limit
    let rows = try JSONSerialization.jsonObject(with: run(c.yike, what + ["--limit", "\(limit)", "--type", "image", "--raw"])) as? [[String: Any]] ?? []
    return rows.compactMap { r in
        guard let id = r["fsid"].map({ "\($0)" }), let thumb = (r["thumburl"] as? [String])?.last else { return nil }
        let x = r["extra_info"] as? [String: Any] ?? [:]
        func n(_ k: String) -> Double { Double("\(x[k] ?? 0)") ?? 0 }
        var size = CGSize(width: n("width"), height: n("height"))
        // Sizes are as stored; these four orientations are shown turned by 90 degrees.
        if ["RightTopOrientation", "LeftBottomOrientation", "LeftTopOrientation", "RightBottomOrientation"].contains(x["orientation"] as? String ?? "") {
            size = CGSize(width: size.height, height: size.width)
        }
        return Candidate(fsid: id, md5: r["md5"] as? String ?? "", taken: x["date_time"] as? String ?? "", thumb: thumb, source: s.name, shared: r["dlink"] as? String, size: size, favourite: favourite, small: (r["thumburl"] as? [String])?.first ?? thumb)
    }
}

// MARK: - Looking at photos

func image(_ url: URL, max: Int) -> CGImage? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(src, CGImageSourceGetPrimaryImageIndex(src), [
        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: max, kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
}
func image(_ data: Data) -> CGImage? {
    CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
}

/// A wallpaper is seen by colleagues and in screen shares, so anything private or clinical is left out.
let unwanted: Set<String> = ["bath", "bathrobe", "bathroom", "bathroom_faucet", "bathroom_room", "bed", "bedroom", "bedding", "crib", "diaper", "swimsuit",
    "sunbathing", "jacuzzi", "shower", "toilet_seat", "hospital", "stretcher", "syringe", "medicine", "wheelchair", "document", "printed_page", "screenshot", "receipt",
    "passport", "credit_card", "currency", "money", "ticket", "computer_monitor", "whiteboard", "cigarette", "cigar", "smoking_item", "nightclub", "grave", "skeleton"]

struct Look { var score = 0.0, quality = 0.0; var faces: [Face] = []; var why: String? }

func look(_ img: CGImage, minScore: Double) throws -> Look {
    let beauty = VNCalculateImageAestheticsScoresRequest(), faces = VNDetectFaceCaptureQualityRequest(), labels = VNClassifyImageRequest()
    try VNImageRequestHandler(cgImage: img).perform([beauty, faces, labels])
    var l = Look()
    l.score = Double(beauty.results?.first?.overallScore ?? -1)
    let found = (faces.results ?? []).filter { $0.confidence > 0.5 && $0.boundingBox.height > 0.03 }
    l.faces = found.map { Face(x: $0.boundingBox.minX, y: $0.boundingBox.minY, w: $0.boundingBox.width, h: $0.boundingBox.height) }
    let big = found.max { $0.boundingBox.height < $1.boundingBox.height }
    l.quality = Double(big?.faceCaptureQuality ?? 0)
    let size = Double(big?.boundingBox.height ?? 0)
    let bad = (labels.results ?? []).filter { $0.confidence > 0.25 && unwanted.contains($0.identifier) }.map(\.identifier)
    if beauty.results?.first?.isUtility == true { l.why = "utility" }
    else if !bad.isEmpty { l.why = bad.joined(separator: ",") }
    else if l.faces.isEmpty || size < 0.07 { l.why = "no clear face" }
    else if size > 0.6 { l.why = "face too close" }
    else if l.faces.count > 9 { l.why = "crowd" }
    else if l.quality < 0.3 { l.why = "face blurred or turned away" }
    else if l.score < minScore { l.why = "score" }
    return l
}

/// The part of the photo to show on a screen of this shape, keeping faces in and clear of the menu bar.
func crop(_ size: CGSize, _ faces: [Face], aspect: Double) -> (rect: CGRect, fits: Bool) {
    let w = min(size.width, size.height * aspect), h = w / aspect
    guard !faces.isEmpty else { return (CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h), true) }
    // Vision's box stops at the forehead, so allow for hair above it.
    let x0 = faces.map { $0.x - $0.w * 0.2 }.min()! * size.width, x1 = faces.map { $0.x + $0.w * 1.2 }.max()! * size.width
    let y0 = faces.map { $0.y - $0.h * 0.15 }.min()! * size.height, y1 = faces.map { $0.y + $0.h * 1.45 }.max()! * size.height
    let fits = x1 - x0 <= w && y1 - y0 <= h
    let x = min(max((x0 + x1) / 2 - w / 2, 0), size.width - w)
    // Start from the middle of the photo and move only as far as the faces need.
    var y = (size.height - h) / 2
    y = max(y, y1 + h * 0.04 - h)
    y = min(y, max(y0, 0))
    return (CGRect(x: x, y: min(max(y, 0), size.height - h), width: w, height: h), fits)
}

let ci = CIContext()
let p3 = CGColorSpace(name: CGColorSpace.displayP3)!

func render(_ photo: Photo, for px: CGSize) throws -> URL {
    let out = screens.appendingPathComponent("\(photo.fsid)-\(Int(px.width))x\(Int(px.height)).jpg")
    if fm.fileExists(atPath: out.path) { return out }
    guard let img = image(library.appendingPathComponent(photo.file), max: 8000) else { throw Failure(description: "cannot read \(photo.file)") }
    let full = CIImage(cgImage: img), size = full.extent.size, frame = CGRect(origin: .zero, size: px), aspect = px.width / px.height
    let c = crop(size, photo.faces, aspect: aspect)
    func fill(_ r: CGRect) -> CIImage {
        full.cropped(to: r).transformed(by: .init(translationX: -r.minX, y: -r.minY))
            .applyingFilter("CILanczosScaleTransform", parameters: ["inputScale": px.height / r.height, "inputAspectRatio": (px.width / r.width) / (px.height / r.height)])
    }
    var result = fill(c.rect).clampedToExtent()
    if size.width / size.height < 1.2 {
        // Tall photo: show all of it over a soft, darker copy of itself.
        let back = result.applyingGaussianBlur(sigma: px.width / 45).applyingFilter("CIColorControls", parameters: ["inputBrightness": -0.12, "inputSaturation": 0.9])
        let k = min(px.width / size.width, px.height / size.height)
        let front = full.applyingFilter("CILanczosScaleTransform", parameters: ["inputScale": k]).transformed(by: .init(translationX: (px.width - size.width * k) / 2, y: (px.height - size.height * k) / 2))
        result = front.composited(over: back)
    }
    try ci.writeJPEGRepresentation(of: result.cropped(to: frame), to: out, colorSpace: p3, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.93])
    return out
}

// MARK: - Sync

func fetch(_ c: Config, _ x: Candidate) throws -> Photo {
    let tmp = fm.temporaryDirectory.appendingPathComponent("yike-wallpaper-" + UUID().uuidString)
    try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tmp) }
    if let u = x.shared, u.hasPrefix("https://photo.baidu.com/youai/album/v1/download?") {
        // Other people's photos in a shared album: `yike download` only reaches the user's own files.
        let jar = (ProcessInfo.processInfo.environment["YIKE_HOME"] ?? NSHomeDirectory() + "/.config/yike") + "/session.cookies"
        try run("/usr/bin/curl", ["-fsSL", "--proto", "=https", "--proto-redir", "=https", "--retry", "2", "-m", "180", "-A", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36",
                                  "-e", "https://photo.baidu.com/", "-b", jar, "-o", tmp.appendingPathComponent("photo").path, u])
    } else {
        try run(c.yike, ["download", x.fsid, "-o", tmp.path])
    }
    func files() -> [URL] { (try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? [] }
    // A Live Photo arrives as a zip with the still and the video.
    for z in files() where (try? FileHandle(forReadingFrom: z).read(upToCount: 2)) == Data("PK".utf8) {
        try run("/usr/bin/unzip", ["-qqjo", z.path, "-x", "*.mov", "*.MOV", "-d", tmp.path])
        try fm.removeItem(at: z)
    }
    guard let img = files().lazy.compactMap({ image($0, max: 3840) }).first else { throw Failure(description: "\(x.fsid): no picture in the download") }
    let faces = try look(img, minScore: -1).faces
    try ci.writeJPEGRepresentation(of: CIImage(cgImage: img), to: library.appendingPathComponent(x.fsid + ".jpg"), colorSpace: p3,
                                   options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.92])
    return Photo(fsid: x.fsid, taken: x.taken, source: x.source, favourite: x.favourite, faces: faces, added: Date(), pinned: x.pinned ? true : nil)
}

/// Downloads four at a time and returns how many worked. Only an expired login stops the sync.
func fetchAll(_ c: Config, _ list: [Candidate]) throws -> Int {
    let q = OperationQueue(), m = NSLock()
    q.maxConcurrentOperationCount = 4
    var done = 0, stop: Failure?
    for x in list {
        q.addOperation {
            if m.withLock({ stop != nil }) { return }
            autoreleasepool {
                do {
                    let p = try fetch(c, x)
                    try change { s in if !s.photos.contains(where: { $0.fsid == p.fsid }) { s.photos.append(p) } }
                    m.withLock { done += 1 }
                } catch let f as Failure where f.login { m.withLock { stop = f } } catch { log("skipped \(x.fsid): \(error)") }
            }
        }
    }
    q.waitUntilAllOperationsAreFinished()
    if let stop { throw stop }
    return done
}

/// Photos the user picked in the window. Picking one also takes it off the "never show" list.
func addByHand(_ list: [Candidate]) throws -> Int {
    let ids = Set(list.map(\.fsid))
    let have = try change { s -> Set<String> in
        s.hidden.subtract(ids)
        for i in s.photos.indices where ids.contains(s.photos[i].fsid) { s.photos[i].pinned = true }
        return Set(s.photos.map(\.fsid))
    }
    let new = list.filter { !have.contains($0.fsid) }.map { x in var y = x; y.pinned = true; return y }
    return try fetchAll(config(), new) + list.count - new.count
}

func syncPhotos() throws {
    try locked("sync", wait: false) {
        let c = try config()
        do {
            try syncNow(c)
            try change { $0.synced = Date(); $0.problem = nil }
        } catch {
            let f = error as? Failure
            let text = f?.login == true ? "一刻相册 needs you to log in again: run yike login" : "\(error)"
            let isNew = try change { s in defer { s.problem = text }; return s.problem != text }
            if f?.login == true && isNew { _ = try? run("/usr/bin/osascript", ["-e", "display notification \"Run yike login in Terminal. Your current photos keep rotating.\" with title \"Yike Wallpaper\""]) }
            throw error
        }
    }
}

let cameraTime: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy:MM:dd HH:mm:ss"; return f }()
func when(_ taken: String) -> Date? { cameraTime.date(from: taken) }

func syncNow(_ c: Config) throws {
    var barred: Set<String> = []
    for x in c.exclude { for f in try list(c, x) { barred.insert(f.fsid); if !f.md5.isEmpty { barred.insert(f.md5) } } }
    let isBarred = { (x: Candidate) in barred.contains(x.fsid) || barred.contains(x.md5) }

    // 1. Albums the user picked by hand: mirror them, whatever the photos look like.
    let albums = try JSONSerialization.jsonObject(with: run(c.yike, ["albums", "--json"])) as? [[String: Any]] ?? []
    var picked: [Candidate] = []
    for a in albums where c.favourites.contains(where: { $0.caseInsensitiveCompare("\(a["title"] ?? "")") == .orderedSame }) {
        picked += try list(c, Source(kind: "album", id: "\(a["album_id"] ?? "")", name: "\(a["title"] ?? "")", weight: 0), favourite: true)
    }
    let pickedIds = Set(picked.map(\.fsid))
    try change { s in
        for i in s.photos.indices { s.photos[i].favourite = pickedIds.contains(s.photos[i].fsid) }
    }
    let known = state()
    _ = try fetchAll(c, picked.filter { x in !known.hidden.contains(x.fsid) && !isBarred(x) && !known.photos.contains { $0.fsid == x.fsid } })

    // 2. Family photos chosen automatically.
    var s = state()
    let auto = s.photos.filter { !$0.kept }
    let want = max(c.keep - auto.count, c.refresh)
    var pools: [(weight: Double, items: [Candidate])] = []
    var seen = s.hidden.union(s.rejected).union(s.photos.map(\.fsid))
    for src in c.sources {
        let all = try list(c, src)
        let ok = all.filter { $0.size.width >= 2400 && $0.size.width / max($0.size.height, 1) >= 1.3 && $0.size.width / $0.size.height < 2.1 && !seen.contains($0.fsid) && !isBarred($0) }
        seen.formUnion(ok.map(\.fsid))
        log("\(src.name): \(all.count) photos, \(ok.count) new landscape ones")
        if !ok.isEmpty { pools.append((src.weight, ok.shuffled())) }
    }
    // Spread the choice out in time: at first two photos a day, hours apart. When that is not enough, allow more
    // from the same day, but never near-identical shots taken moments apart.
    let spacing: [(hours: Double, perDay: Int)] = [(3, 2), (0.5, 5), (1.0 / 12, 15)]
    var step = 0, later: [(weight: Double, items: [Candidate])] = []
    var times: [Date] = auto.compactMap { when($0.taken) }
    func crowded(_ x: Candidate) -> Bool {
        guard let t = when(x.taken) else { return false }
        return times.contains { abs($0.timeIntervalSince(t)) < spacing[step].hours * 3600 } || times.filter { abs($0.timeIntervalSince(t)) < 12 * 3600 }.count >= spacing[step].perDay
    }
    func postpone(_ x: Candidate) {
        if let i = later.firstIndex(where: { $0.items[0].source == x.source }) { later[i].items.append(x) }
        else { later.append((c.sources.first { $0.name == x.source }?.weight ?? 1, [x])) }
    }
    var got = 0, tried = 0, failures = 0
    while got < want, tried < 1200 {
        if pools.isEmpty {
            if later.isEmpty || step == spacing.count - 1 { break }
            step += 1; pools = later; later = []
            log("allowing photos closer together")
        }
        var batch: [Candidate] = []
        while batch.count < 8, !pools.isEmpty {
            var r = Double.random(in: 0..<pools.map(\.weight).reduce(0, +)), i = 0
            while i < pools.count - 1, r >= pools[i].weight { r -= pools[i].weight; i += 1 }
            let x = pools[i].items.removeLast()
            if pools[i].items.isEmpty { pools.remove(at: i) }
            if crowded(x) { postpone(x) } else { batch.append(x) }
        }
        tried += batch.count
        var looks = [Look?](repeating: nil, count: batch.count)
        let m = NSLock()
        DispatchQueue.concurrentPerform(iterations: batch.count) { i in
            autoreleasepool {
                guard let u = URL(string: batch[i].thumb), u.scheme == "https", let d = try? Data(contentsOf: u), let img = image(d), var l = try? look(img, minScore: c.minScore) else { return }
                if l.why == nil, !crop(CGSize(width: img.width, height: img.height), l.faces, aspect: 1.6).fits { l.why = "faces do not fit" }
                m.withLock { looks[i] = l }
            }
        }
        if !batch.isEmpty, looks.allSatisfy({ $0 == nil }) { failures += 1; if failures == 3 { throw Failure(description: "previews are not loading") } }
        var no: [String] = [], good: [Candidate] = []
        for (x, l) in zip(batch, looks) {
            guard let l else { continue }
            if l.why != nil { no.append(x.fsid); continue }
            if crowded(x) { postpone(x) }
            else if got + good.count < want { good.append(x); if let t = when(x.taken) { times.append(t) } }
        }
        got += try fetchAll(c, good)
        try change { $0.rejected.formUnion(no) }
    }
    log("looked at \(tried) photos, added \(got)")
    let short = !c.sources.isEmpty && auto.count + got < c.keep
    try change { $0.note = short ? "The ticked albums have no more suitable photos that differ enough. Tick another album, or use Add Photos…" : nil }

    // 3. Make room: drop the ones seen most, never the current one or album photos.
    let gone: [Photo] = try change { s in
        let old = s.photos.filter { !$0.kept && $0.fsid != s.current }.sorted { ($0.shown, $1.added) > ($1.shown, $0.added) }
        let drop = Array(old.prefix(max(0, s.photos.filter { !$0.kept }.count - c.keep)))
        let ids = Set(drop.map(\.fsid))
        s.photos.removeAll { ids.contains($0.fsid) }
        return drop
    }
    for p in gone { try? fm.removeItem(at: library.appendingPathComponent(p.file)) }
    try prune()  // an album may have been turned off while this ran
    s = state()
    log("\(s.photos.count) photos ready")
}

// MARK: - Showing

func apply() throws {
    let s = state()
    guard home == nil, let p = s.photos.first(where: { $0.fsid == s.current }) else { return }  // a test copy leaves the desktop alone
    for screen in NSScreen.screens {
        let px = CGSize(width: screen.frame.width * screen.backingScaleFactor, height: screen.frame.height * screen.backingScaleFactor)
        let url = try render(p, for: px)
        if NSWorkspace.shared.desktopImageURL(for: screen)?.path != url.path {
            try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [.imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue, .allowClipping: true])
        }
    }
    // Other desktops may still point at recent pictures, so keep a few.
    let old = ((try? fm.contentsOfDirectory(at: screens, includingPropertiesForKeys: [.creationDateKey])) ?? [])
        .sorted { ((try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) }
    for f in old.dropFirst(20) where !f.lastPathComponent.hasPrefix(p.fsid) { try? fm.removeItem(at: f) }
}

/// Drops photos from sources that are no longer used.
func prune() throws {
    let names = Set(try config().sources.map(\.name))
    let (gone, showing) = try change { s -> ([Photo], Bool) in
        let g = s.photos.filter { !$0.kept && !names.contains($0.source) }
        let ids = Set(g.map(\.fsid)), showing = s.current.map(ids.contains) ?? false
        s.photos.removeAll { ids.contains($0.fsid) }
        if showing { s.current = nil }
        return (g, showing)
    }
    if showing { try next() }
    for p in gone { remove(p.fsid) }
}
func remove(_ id: String) {
    try? fm.removeItem(at: library.appendingPathComponent(id + ".jpg"))
    for f in (try? fm.contentsOfDirectory(at: screens, includingPropertiesForKeys: nil)) ?? [] where f.lastPathComponent.hasPrefix(id + "-") { try? fm.removeItem(at: f) }
}

func next(_ which: String? = nil) throws {
    try change { s in
        // Least shown first, in random order, so everything gets a turn before anything repeats.
        let rest = s.photos.filter { $0.fsid != s.current && fm.fileExists(atPath: library.appendingPathComponent($0.file).path) }
        guard let least = rest.map(\.shown).min(), let pick = rest.first(where: { $0.fsid == which }) ?? rest.filter({ $0.shown == least }).randomElement(),
              let i = s.photos.firstIndex(where: { $0.fsid == pick.fsid }) else { s.changed = Date(); return }
        s.photos[i].shown += 1; s.photos[i].lastShown = Date()
        s.current = pick.fsid; s.changed = Date()
    }
    try apply()
}

func hide(_ which: String? = nil) throws {
    let (gone, wasShowing) = try change { s -> (String?, Bool) in
        guard let id = which ?? s.current else { return (nil, false) }
        let showing = s.current == id
        s.hidden.insert(id); s.photos.removeAll { $0.fsid == id }
        if showing { s.current = nil }
        return (id, showing)
    }
    guard let gone else { return }
    if wasShowing { try next() }
    remove(gone)
}

func every(_ m: Int) -> String {
    if m <= 0 { return "never by itself" }
    let (n, u) = split(m)
    return "every " + (n == 1 ? u.name : "\(n) \(u.name)s")
}
enum Unit: Int, CaseIterable { case minute = 1, hour = 60, day = 1440, week = 10080; var name: String { "\(self)" } }
func split(_ m: Int) -> (Int, Unit) { let u = Unit.allCases.last { m % $0.rawValue == 0 } ?? .minute; return (m / u.rawValue, u) }

func status() {
    let s = state()
    print("photos ready: \(s.photos.count) (\(s.photos.filter(\.favourite).count) from your Wallpaper album)")
    print("never show:   \(s.hidden.count)")
    if let p = s.photos.first(where: { $0.fsid == s.current }) { print("now showing:  \(p.fsid), taken \(p.taken), from \(p.source)") }
    if let c = try? config() { print("changes:      \(every(c.minutes))") }
    print("last change:  \(s.changed == .distantPast ? "never" : s.changed.formatted())\(s.paused ? " (paused)" : "")")
    print("last sync:    \(s.synced == .distantPast ? "never" : s.synced.formatted())")
    if let e = s.problem { print("problem:      \(e)") } else if let n = s.note { print("note:         \(n)") }
}

// MARK: - Menu bar app

let showWindow = Notification.Name("com.leaver.yike-wallpaper.show")
func isLocked(_ name: String) -> Bool {
    let fd = open(support.appendingPathComponent(name + ".lock").path, O_CREAT | O_RDWR, 0o600)
    defer { close(fd) }
    return flock(fd, LOCK_EX | LOCK_NB) != 0
}
/// Standard shortcuts (close, quit, copy) need a menu even in a small app.
func mainMenu() -> NSMenu {
    let bar = NSMenu(), app = NSMenu()
    app.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    app.addItem(withTitle: "Quit and Stop Rotating Until Next Login", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    bar.addItem(withTitle: "Yike Wallpaper", action: nil, keyEquivalent: "").submenu = app
    return bar
}

final class Agent: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    var syncing: Process?
    var window: NSWindow?
    var showAtLaunch = false
    let model = Model()

    func applicationDidFinishLaunching(_ n: Notification) {
        item.button?.image = NSImage(systemSymbolName: "photo.on.rectangle.angled", accessibilityDescription: "Yike Wallpaper")
        let menu = NSMenu(); menu.delegate = self; item.menu = menu
        let w = NSWorkspace.shared.notificationCenter
        // macOS sets a wallpaper per desktop, so catch up whenever another one comes to the front.
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            w.addObserver(self, selector: #selector(tick), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(tick), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let t = Timer(timeInterval: 20, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(doWindow), name: showWindow, object: nil, suspensionBehavior: .deliverImmediately)
        model.syncing = { [weak self] in self?.syncing?.isRunning == true || isLocked("sync") }
        model.startSync = { [weak self] in try self?.startSync() }
        tick()
        if showAtLaunch { doWindow() }
    }

    @objc func tick() {
        attempt {
            let c = try config(), s = state(), now = Date()
            if !s.photos.isEmpty && !s.paused && (c.minutes > 0 || s.current == nil) && now.timeIntervalSince(s.changed) >= Double(c.minutes) * 60 { try next() } else { try apply() }
            // After a failure wait an hour before trying again.
            if now.timeIntervalSince(s.synced) >= Double(c.syncHours) * 3600, now.timeIntervalSince(s.tried) >= 3600 { try startSync() }
        }
    }
    func startSync() throws {
        if syncing?.isRunning == true { return }
        try change { $0.tried = Date() }
        let p = Process()
        p.executableURL = Bundle.main.executableURL; p.arguments = ["sync"]; p.qualityOfService = .utility
        try p.run()
        syncing = p
    }
    func attempt(_ body: () throws -> Void) { do { try body() } catch { log("error: \(error)") } }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let s = state()
        func add(_ title: String, _ action: Selector?) { let i = menu.addItem(withTitle: title, action: action, keyEquivalent: ""); i.target = self }
        if let p = s.photos.first(where: { $0.fsid == s.current }) { add("Taken \(p.taken.prefix(10).replacingOccurrences(of: ":", with: "-"))", nil) }
        add("Open Yike Wallpaper…", #selector(doWindow))
        menu.addItem(.separator())
        add("Next Photo", #selector(doNext))
        add("Never Show This Photo", #selector(doHide))
        add(s.paused ? "Resume" : "Pause", #selector(doPause))
        menu.addItem(.separator())
        add(syncing?.isRunning == true ? "Syncing…" : "Sync Now", syncing?.isRunning == true ? nil : #selector(doSync))
        add("\(s.photos.count) photos ready", #selector(doOpen))
        if let e = s.problem { add("⚠️ " + String(e.prefix(80)), nil) }
        menu.addItem(.separator())
        add("Quit Until Next Login", #selector(doQuit))
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { doWindow(); return true }
    @objc func doWindow() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 700), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.title = "Yike Wallpaper"; w.isReleasedWhenClosed = false; w.delegate = self
            w.contentView = NSHostingView(rootView: Panel(model: model))
            w.center(); w.setFrameAutosaveName("main"); window = w
        }
        model.refresh(); model.loadAlbums()
        if home != nil { window?.title = "Yike Wallpaper (test copy)"; window?.orderBack(nil); return }  // do not get in the way
        NSApp.setActivationPolicy(.regular)  // a Dock icon while the window is open
        window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    func windowWillClose(_ n: Notification) { NSApp.setActivationPolicy(.accessory) }
    @objc func doNext() { attempt { try next() } }
    @objc func doHide() { attempt { try hide() } }
    @objc func doPause() { attempt { try change { $0.paused.toggle() } } }
    @objc func doSync() { attempt(startSync) }
    @objc func doOpen() { NSWorkspace.shared.open(library) }
    @objc func doQuit() { NSApp.terminate(nil) }
}

// MARK: - Commands

let args = Array(CommandLine.arguments.dropFirst())
do {
    for d in [support, library, screens] { try fm.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
    let inApp = Bundle.main.bundlePath.hasSuffix(".app")
    if !fm.fileExists(atPath: configFile.path) { try save(Config(), configFile) }
    switch args.first ?? (inApp ? "agent" : "help") {
    case "agent":
        if isLocked("agent") {  // already running: ask that one for its window, unless this is the login item
            if args.isEmpty { DistributedNotificationCenter.default().postNotificationName(showWindow, object: nil, userInfo: nil, deliverImmediately: true) }
            break
        }
        try locked("agent", wait: false) {
            let app = NSApplication.shared, agent = Agent()
            app.setActivationPolicy(.accessory); app.delegate = agent; app.mainMenu = mainMenu(); agent.showAtLaunch = args.isEmpty || args.contains("window")
            withExtendedLifetime(agent) { app.run() }
        }
    case "sync": try syncPhotos()
    case "next": try next()
    case "hide": if args.count > 1 { for id in args.dropFirst() { try hide(id) } } else { try hide() }
    case "pause", "resume": try change { $0.paused = args[0] == "pause" }
    case "every":  // every 30 minutes, every 2 weeks, every never
        let n = args.count > 1 ? args[1] : "", u = args.count > 2 ? args[2] : ""
        if n == "never" { try editConfig { $0.minutes = 0 } }
        else if let k = Int(n), (1...999).contains(k), let unit = Unit.allCases.first(where: { u == $0.name || u == $0.name + "s" }) { try editConfig { $0.minutes = k * unit.rawValue } }
        else { throw Failure(description: "use: every NUMBER minutes|hours|days|weeks, or: every never") }
        print("Changes \(every(try config().minutes))")
    case "status": status()
    case "preview":  // writes every photo as it would appear on the main screen
        guard let screen = NSScreen.main else { throw Failure(description: "no screen") }
        for p in state().photos { print(try render(p, for: CGSize(width: screen.frame.width * screen.backingScaleFactor, height: screen.frame.height * screen.backingScaleFactor)).path) }
    case "look":  // explains what the automatic choice thinks of picture files
        for f in args.dropFirst() { if let i = image(URL(fileURLWithPath: f), max: 1600) { let l = try look(i, minScore: config().minScore); print((f as NSString).lastPathComponent, String(format: "score %.2f face %.2f", l.score, l.quality), l.faces.count, l.why ?? "OK") } }
    default:
        print("yike-wallpaper next | hide | pause | resume | sync | status\n  every NUMBER minutes|hours|days|weeks, or: every never\n  hide = never show the current photo again (nothing is deleted from 一刻相册)")
    }
} catch { FileHandle.standardError.write(Data("yike-wallpaper: \(error)\n".utf8)); exit(1) }
