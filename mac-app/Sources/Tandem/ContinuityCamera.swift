import AppKit
import SwiftUI

/// Continuity Camera (PLAN.md v1.12): asks the phone to take a photo or scan a document,
/// receives the result on ~/Desktop, copies it to the Mac clipboard, and shows a heads-up card.
final class ContinuityCamera: ObservableObject {
    static let shared = ContinuityCamera()

    enum Mode: String {
        case photo
        case document
    }

    @Published private(set) var activeMode: Mode?

    private struct Pending {
        let mode: Mode
        let asked: Date
    }

    private var pending: [Int: Pending] = [:]

    func request(_ mode: Mode, phone: Phone = .shared) {
        guard phone.connected else {
            HeadsUp.shared.info("Your phone isn't connected", "Connect \(phone.name) to use its camera.", action: nil, run: nil)
            return
        }
        let req = Int.random(in: 1_000_000 ... 9_999_999)
        pending[req] = Pending(mode: mode, asked: Date())
        withAnimation(.m3) { activeMode = mode }
        phone.send(["t": "camera_request", "req": req, "mode": mode.rawValue])
        // Clear the waiting indicator if the phone never replies.
        DispatchQueue.main.asyncAfter(deadline: .now() + 180) { [weak self] in
            guard let self, self.pending.removeValue(forKey: req) != nil else { return }
            if self.pending.isEmpty { withAnimation(.m3) { self.activeMode = nil } }
        }
    }

    func handleResult(_ m: [String: Any]) {
        guard let req = m["req"] as? Int else { return }
        let status = m["status"] as? String ?? ""
        log("camera ← \(status) (req \(req))")
        switch status {
        case "opened":
            break
        case "cancelled":
            pending.removeValue(forKey: req)
            if pending.isEmpty { withAnimation(.m3) { activeMode = nil } }
        default:
            pending.removeValue(forKey: req)
            if pending.isEmpty { withAnimation(.m3) { activeMode = nil } }
            let detail = (m["error"] as? String) ?? "Try again on your phone."
            HeadsUp.shared.info("Couldn't capture from phone", detail, action: nil, run: nil)
        }
    }

    /// Destination on ~/Desktop when an incoming transfer matches a pending camera request.
    func destination(for req: Int, name: String) -> URL? {
        guard pending[req] != nil else { return nil }
        let desk = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        let base = (name as NSString).lastPathComponent
        return unique(desk.appendingPathComponent(base))
    }

    func finished(req: Int, url: URL, ok: Bool, phone: Phone = .shared) {
        let entry = pending.removeValue(forKey: req)
        if pending.isEmpty { withAnimation(.m3) { activeMode = nil } }
        guard ok else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        NSSound(named: "Grab")?.play()
        let isDoc = entry?.mode == .document || url.pathExtension.lowercased() == "pdf"
        if isDoc {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([url as NSURL])
            HeadsUp.shared.info("Scan from \(phone.name)", "Saved to Desktop & copied", action: "Open") {
                NSWorkspace.shared.open(url)
            }
        } else {
            if let img = NSImage(contentsOf: url) {
                phone.putImageOnPasteboard(img)
                phone.photo = img
            }
            HeadsUp.shared.info("Photo from \(phone.name)", "Saved to Desktop & copied", action: "Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }

    private func unique(_ url: URL) -> URL {
        var u = url
        var n = 1
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        while FileManager.default.fileExists(atPath: u.path) {
            u = url.deletingLastPathComponent().appendingPathComponent("\(base) (\(n))" + (ext.isEmpty ? "" : ".\(ext)"))
            n += 1
        }
        return u
    }
}
