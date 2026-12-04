import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Browse the phone's whole shared storage from the Mac (v1.3 `fs_*` messages).
final class PhoneFiles: ObservableObject {
    static let shared = PhoneFiles()
    static let root = "/storage/emulated/0"

    struct Entry: Identifiable, Hashable {
        var id: String { path }
        let name: String
        let path: String
        let dir: Bool
        let size: Int64
        let mtime: Date
        let mime: String?
    }

    @Published var path = root
    @Published var entries: [Entry] = []
    @Published var loading = false
    @Published var error: String?
    @Published var thumbs: [String: NSImage] = [:]
    @Published var busy: [String: Double] = [:] // path → download progress

    private var nextReq = 1
    private var listReq = 0
    private var thumbWanted: Set<String> = []
    private var thumbReqs: [Int: String] = [:]
    private var downloads: [Int: (path: String, dest: URL, done: (URL?) -> Void)] = [:]
    private var actions: [Int: (Bool, String?) -> Void] = [:]

    private func req() -> Int {
        nextReq += 1
        return nextReq
    }

    // MARK: requests

    func open(_ p: String) {
        path = p
        load()
    }

    func up() {
        guard path != Self.root else { return }
        open((path as NSString).deletingLastPathComponent)
    }

    func load() {
        guard Phone.shared.connected else {
            error = "Your phone isn't connected"
            return
        }
        loading = true
        error = nil
        listReq = req()
        let asked = listReq
        Phone.shared.send(["t": "fs_list", "req": asked, "path": path])
        // Never spin forever: an older phone app ignores the request.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.loading, self.listReq == asked else { return }
            self.loading = false
            self.error = "timeout"
        }
    }

    func thumb(_ e: Entry) {
        guard !e.dir, thumbs[e.path] == nil, !thumbWanted.contains(e.path),
              e.mime?.hasPrefix("image/") == true || e.mime?.hasPrefix("video/") == true || e.mime == "application/pdf" else { return }
        thumbWanted.insert(e.path)
        let r = req()
        thumbReqs[r] = e.path
        Phone.shared.send(["t": "fs_thumb", "req": r, "path": e.path, "size": 160])
    }

    /// Download a file to `dest`, then `done` with its URL (nil if it failed).
    func download(_ e: Entry, to dest: URL, done: @escaping (URL?) -> Void) {
        let r = req()
        downloads[r] = (e.path, dest, done)
        busy[e.path] = 0
        Phone.shared.send(["t": "fs_get", "req": r, "path": e.path])
    }

    func saveToMac(_ e: Entry) {
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        var dest = dir.appendingPathComponent(e.name)
        var n = 1
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = dir.appendingPathComponent("\((e.name as NSString).deletingPathExtension) (\(n))" +
                ((e.name as NSString).pathExtension.isEmpty ? "" : ".\((e.name as NSString).pathExtension)"))
            n += 1
        }
        download(e, to: dest) { url in
            if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }

    func openOnMac(_ e: Entry) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Tandem Phone Files", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        download(e, to: dir.appendingPathComponent(e.name)) { url in
            if let url { NSWorkspace.shared.open(url) }
        }
    }

    func mkdir(_ name: String) { action(["t": "fs_mkdir", "path": join(path, name)]) }
    func delete(_ e: Entry) { action(["t": "fs_delete", "path": e.path]) }
    func rename(_ e: Entry, to name: String) { action(["t": "fs_rename", "path": e.path, "to": join(path, name)]) }

    func upload(_ urls: [URL]) {
        Phone.shared.sendFiles(urls, into: path)
    }

    private func action(_ m: [String: Any]) {
        var m = m
        let r = req()
        m["req"] = r
        actions[r] = { [weak self] ok, err in
            if !ok { self?.error = err ?? "That didn't work" }
            self?.load()
        }
        Phone.shared.send(m)
    }

    private func join(_ dir: String, _ name: String) -> String {
        (dir as NSString).appendingPathComponent(name.replacingOccurrences(of: "/", with: "_"))
    }

    // MARK: replies

    func handle(_ m: [String: Any]) {
        guard let r = m["req"] as? Int else { return }
        switch m["t"] as? String {
        case "fs_list_result":
            guard r == listReq else { return }
            loading = false
            if let e = m["error"] as? String {
                error = e
                entries = []
                return
            }
            let list = (m["entries"] as? [[String: Any]] ?? []).compactMap { d -> Entry? in
                guard let name = d["name"] as? String else { return nil }
                return Entry(name: name, path: join(m["path"] as? String ?? path, name), dir: d["dir"] as? Bool ?? false,
                             size: (d["size"] as? Int64) ?? Int64(d["size"] as? Int ?? 0),
                             mtime: Date(timeIntervalSince1970: (d["mtime"] as? Double ?? 0) / 1000), mime: d["mime"] as? String)
            }
            withAnimation(.m3) { entries = list }
        case "fs_thumb_result":
            guard let p = thumbReqs.removeValue(forKey: r) else { return }
            if let b64 = m["jpeg"] as? String, let d = Data(base64Encoded: b64), let img = NSImage(data: d) {
                thumbs[p] = img
            }
        case "fs_result":
            // An upload into a folder (`file_start` with `dir`) answers with a req we didn't make.
            if let a = actions.removeValue(forKey: r) {
                a(m["ok"] as? Bool ?? false, m["error"] as? String)
            } else {
                load()
            }
        default:
            break
        }
    }

    /// Called by Phone when a `file_start` carries `req`: where to save it.
    func destination(for req: Int) -> URL? { downloads[req]?.dest }

    func progress(_ req: Int, done: Int64, total: Int64) {
        if let d = downloads[req] { busy[d.path] = Double(done) / Double(max(total, 1)) }
    }

    func fetched(_ req: Int, url: URL, ok: Bool) {
        guard let d = downloads.removeValue(forKey: req) else { return }
        busy[d.path] = nil
        d.done(ok ? url : nil)
    }
}

// MARK: - UI

struct PhoneFilesPage: View {
    @ObservedObject var fs = PhoneFiles.shared
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared
    @State private var targeted = false
    @State private var newFolder = false
    @State private var folderName = ""
    @State private var renaming: PhoneFiles.Entry?
    @State private var renameTo = ""
    @State private var confirmDelete: PhoneFiles.Entry?

    private let places: [(String, String, String)] = [
        ("Internal storage", "internaldrive", ""), ("Download", "arrow.down.circle", "/Download"),
        ("Camera", "camera", "/DCIM/Camera"), ("Pictures", "photo", "/Pictures"), ("Documents", "doc", "/Documents"),
        ("Music", "music.note", "/Music"), ("Movies", "film", "/Movies"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageTitle(title: "Phone files", subtitle: "Everything on \(phone.name), right here")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(places, id: \.0) { pl in
                        let target = PhoneFiles.root + pl.2
                        Button { fs.open(target) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: pl.1).font(.system(size: 12, weight: .semibold))
                                Text(pl.0).font(.gs(13, .medium))
                            }
                            .foregroundStyle(fs.path == target ? p.onPrimaryContainer : p.onSurface)
                            .padding(.horizontal, 14).frame(height: 34)
                            .background(fs.path == target ? p.primaryContainer : p.card, in: Capsule())
                        }
                        .buttonStyle(Pressable())
                    }
                }
            }
            HStack(spacing: 8) {
                CircleButton(symbol: "chevron.up", help: "Up") { fs.up() }.disabled(fs.path == PhoneFiles.root)
                Breadcrumbs()
                Spacer()
                CircleButton(symbol: "folder.badge.plus", help: "New folder") { newFolder = true }
                CircleButton(symbol: "arrow.up.doc", help: "Upload here") {
                    let panel = NSOpenPanel()
                    panel.allowsMultipleSelection = true
                    if panel.runModal() == .OK { fs.upload(panel.urls) }
                }
                CircleButton(symbol: "arrow.clockwise", help: "Refresh") { fs.load() }
            }
            if newFolder {
                HStack(spacing: 8) {
                    TextField("Folder name", text: $folderName).textFieldStyle(.plain).font(.gs(14))
                        .padding(.horizontal, 16).frame(height: 40).background(p.cardHigh, in: Capsule())
                        .onSubmit(makeFolder)
                    Button("Create", action: makeFolder).buttonStyle(FilledButton())
                    Button("Cancel") { newFolder = false }.buttonStyle(FilledButton(tonal: true))
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            Group {
                if !phone.connected {
                    ConnectionStatePanel(compact: true) { (NSApp.delegate as? AppDelegate)?.openSetupFromWindow() }
                } else if let err = fs.error {
                    if err == "no_access" {
                        StatePanel(tone: .attention, symbol: "lock.shield", title: "Allow All files access on \(phone.name)",
                                   message: "In Tandem on the phone: Settings → All files access. With Wireless debugging on, Tandem grants it for you.",
                                   actions: [StateAction(title: "Try again") { fs.load() }])
                    } else {
                        StatePanel(tone: .error, symbol: "exclamationmark", title: "Couldn't open this folder",
                                   message: "It may have been moved or deleted on the phone.",
                                   actions: [StateAction(title: "Try again") { fs.load() }, StateAction(title: "Go to Internal storage", primary: false) { fs.open(PhoneFiles.root) }])
                    }
                } else if fs.loading && fs.entries.isEmpty {
                    StatePanel(tone: .working, symbol: nil, title: "Opening \((fs.path as NSString).lastPathComponent == "0" ? "Internal storage" : (fs.path as NSString).lastPathComponent)…")
                } else if fs.entries.isEmpty {
                    StatePanel(tone: .idle, symbol: "folder", title: "This folder is empty", message: "Drop files here to put them on \(phone.name).")
                }
            }
            .background(p.card.opacity(fs.entries.isEmpty || fs.error != nil || !phone.connected ? 1 : 0), in: RoundedRectangle(cornerRadius: 28, style: .continuous))

            VStack(spacing: 3) {
                ForEach(Array(fs.entries.enumerated()), id: \.element.id) { i, e in
                    FileRow(e: e, first: i == 0, last: i == fs.entries.count - 1,
                            rename: { renaming = e; renameTo = e.name }, delete: { confirmDelete = e })
                }
            }
        }
        .padding(4)
        .background(targeted ? p.primaryContainer.opacity(0.35) : .clear, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            for pr in providers {
                _ = pr.loadObject(ofClass: URL.self) { url, _ in
                    if let url { DispatchQueue.main.async { fs.upload([url]) } }
                }
            }
            return true
        }
        .animation(.m3, value: newFolder)
        .animation(.m3, value: targeted)
        .onAppear { if fs.entries.isEmpty { fs.load() } }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameTo)
            Button("Rename") { if let e = renaming, !renameTo.isEmpty { fs.rename(e, to: renameTo) } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Delete \(confirmDelete?.name ?? "")?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete", role: .destructive) { if let e = confirmDelete { fs.delete(e) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirmDelete?.dir == true ? "The folder and everything in it will be deleted from your phone." : "It will be deleted from your phone.")
        }
    }

    private func makeFolder() {
        guard !folderName.isEmpty else { return }
        fs.mkdir(folderName)
        folderName = ""
        newFolder = false
    }
}

struct Breadcrumbs: View {
    @ObservedObject var fs = PhoneFiles.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        let rel = String(fs.path.dropFirst(PhoneFiles.root.count))
        let parts = rel.split(separator: "/").map(String.init)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                crumb("Internal storage", PhoneFiles.root, last: parts.isEmpty)
                ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(p.onSurfaceVariant)
                    crumb(part, PhoneFiles.root + "/" + parts[0 ... i].joined(separator: "/"), last: i == parts.count - 1)
                }
            }
        }
    }

    private func crumb(_ title: String, _ target: String, last: Bool) -> some View {
        Button { fs.open(target) } label: {
            Text(title).font(.gs(14, last ? .medium : .regular))
                .foregroundStyle(last ? p.onSurface : p.onSurfaceVariant)
                .padding(.horizontal, 8).frame(height: 30)
        }
        .buttonStyle(Pressable())
    }
}

struct FileRow: View {
    let e: PhoneFiles.Entry
    let first: Bool
    let last: Bool
    let rename: () -> Void
    let delete: () -> Void
    @ObservedObject var fs = PhoneFiles.shared
    @ObservedObject var p = Palette.shared
    @State private var hover = false

    var body: some View {
        HStack(spacing: 14) {
            icon.frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(e.name).font(.gs(14, .medium)).lineLimit(1)
                Text(detail).font(.gs(12)).foregroundStyle(p.onSurfaceVariant)
            }
            Spacer()
            if let prog = fs.busy[e.path] {
                WavyProgress(progress: prog).frame(width: 90, height: 12)
            } else if hover {
                HStack(spacing: 8) {
                    if !e.dir {
                        ShapeButton(symbol: "arrow.up.forward.app", help: "Open on Mac", hoverShape: .cookie9) { fs.openOnMac(e) }
                        ShapeButton(symbol: "arrow.down.to.line", help: "Save to Downloads", hoverShape: .clover4) { fs.saveToMac(e) }
                    }
                    ShapeButton(symbol: "pencil", help: "Rename", hoverShape: .sunny, action: rename)
                    ShapeButton(symbol: "trash", help: "Delete", hoverShape: .softBurst, destructive: true, action: delete)
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(hover ? p.cardHigh : p.card, in: UnevenRoundedRectangle(topLeadingRadius: first ? 24 : 6, bottomLeadingRadius: last ? 24 : 6,
                                                                           bottomTrailingRadius: last ? 24 : 6, topTrailingRadius: first ? 24 : 6, style: .continuous))
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.m3Fast) { hover = h } }
        .onTapGesture(count: 2) { e.dir ? fs.open(e.path) : fs.openOnMac(e) }
        .onAppear { fs.thumb(e) }
        .onDrag {
            // Dragging a phone file out to Finder downloads it on drop.
            let provider = NSItemProvider()
            guard !e.dir else { return provider }
            provider.suggestedName = e.name
            let type = (e.mime.flatMap { UTType(mimeType: $0) } ?? .data).identifier
            provider.registerFileRepresentation(forTypeIdentifier: type, fileOptions: [], visibility: .all) { completion in
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Tandem Drag \(UUID().uuidString)", isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                DispatchQueue.main.async {
                    fs.download(e, to: dir.appendingPathComponent(e.name)) { url in completion(url, false, url == nil ? CocoaError(.fileReadUnknown) : nil) }
                }
                return nil
            }
            return provider
        }
    }

    @ViewBuilder private var icon: some View {
        if let t = fs.thumbs[e.path] {
            Image(nsImage: t).resizable().scaledToFill().frame(width: 44, height: 44).clipShape(MShape.cookie4.shape)
        } else {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                .foregroundStyle(e.dir ? p.onPrimaryContainer : p.onSecondaryContainer)
                .frame(width: 44, height: 44)
                .background(e.dir ? p.primaryContainer : p.secondaryContainer, in: e.dir ? AnyShape(RoundedRectangle(cornerRadius: 14, style: .continuous)) : AnyShape(Circle()))
        }
    }

    private var symbol: String {
        if e.dir { return "folder.fill" }
        let m = e.mime ?? ""
        if m.hasPrefix("image/") { return "photo" }
        if m.hasPrefix("video/") { return "film" }
        if m.hasPrefix("audio/") { return "music.note" }
        if m == "application/pdf" { return "doc.richtext" }
        if m.contains("zip") || m.contains("compressed") { return "doc.zipper" }
        if m == "application/vnd.android.package-archive" { return "shippingbox" }
        return "doc"
    }

    private var detail: String {
        let date = e.mtime.formatted(date: .abbreviated, time: .shortened)
        return e.dir ? date : "\(ByteCountFormatter.string(fromByteCount: e.size, countStyle: .file)) · \(date)"
    }

}
