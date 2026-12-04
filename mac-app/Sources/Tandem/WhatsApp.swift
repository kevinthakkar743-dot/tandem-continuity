import AppKit
import SwiftUI

/// WhatsApp on this Mac: whether its app is installed, its icon (to mark WhatsApp calls
/// everywhere), and opening a chat in it, where the call button is one click.
enum WhatsApp {
    static let macApp: URL? = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "net.whatsapp.WhatsApp")
        ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "WhatsApp")
        ?? (FileManager.default.fileExists(atPath: "/Applications/WhatsApp.app") ? URL(fileURLWithPath: "/Applications/WhatsApp.app") : nil)

    /// WhatsApp's own icon: the Mac app's, else the phone's (sent with its notifications).
    static var icon: NSImage? {
        if let url = macApp { return NSWorkspace.shared.icon(forFile: url.path) }
        return Phone.shared.icons["com.whatsapp"]
    }

    /// Opens the chat with this number in WhatsApp for Mac. Needs the full international
    /// number; a local one (no country code) can't be matched, so it returns false.
    static func openChat(_ number: String) -> Bool {
        let digits = number.filter(\.isNumber)
        guard number.trimmingCharacters(in: .whitespaces).hasPrefix("+") || digits.count >= 11,
              let url = URL(string: "whatsapp://send?phone=\(digits)") else { return false }
        return NSWorkspace.shared.open(url)
    }
}

/// The WhatsApp mark: its real app icon, small. Shown on every WhatsApp call and contact.
struct WhatsAppMark: View {
    var size: CGFloat = 16
    var body: some View {
        if let icon = WhatsApp.icon {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            Image(systemName: "phone.bubble.fill").font(.system(size: size * 0.6)).foregroundStyle(.white)
                .frame(width: size, height: size).background(Color(red: 0.15, green: 0.83, blue: 0.4), in: Circle())
        }
    }
}

/// "WhatsApp" in its green, for labels.
let whatsAppGreen = Color(red: 0.15, green: 0.78, blue: 0.38)
