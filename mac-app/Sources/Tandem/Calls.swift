import AppKit
import SwiftUI

// MARK: - the call moment (top-right, with the notifications)

/// The call on a device, as a card at the top of the notification stack: incoming (Answer /
/// Decline, and a soft ring), calling, then the running timer with End.
final class CallMoment: ObservableObject {
    static let shared = CallMoment()
    @Published private(set) var phone: Phone?
    /// Hidden by the user: the call goes on; the card comes back on the next change (e.g. answered).
    @Published var hidden = false
    private var ringTimer: Timer?

    func update(_ p: Phone) {
        phone = p
        hidden = false
        HeadsUp.shared.present()
        ringTimer?.invalidate()
        if p.call?.state == "ringing" {
            ring()
            ringTimer = Timer.scheduledTimer(withTimeInterval: 2.6, repeats: true) { [weak self] _ in self?.ring() }
        }
    }

    func ended(_ p: Phone) {
        guard phone === p else { return }
        ringTimer?.invalidate()
        withAnimation(.m3) { phone = nil }
        HeadsUp.shared.settle()
    }

    /// Hide the card (and stop ringing here); the call itself isn't touched.
    func hide() {
        quiet()
        withAnimation(.m3) { hidden = true }
        HeadsUp.shared.settle()
    }

    /// Stop ringing here (the phone keeps going unless silenced there too).
    func quiet() { ringTimer?.invalidate() }

    private func ring() {
        guard phone?.call?.state == "ringing" else { ringTimer?.invalidate(); return }
        NSSound(named: "Glass")?.play()
    }
}

struct CallCard: View {
    @ObservedObject var m = CallMoment.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        if let phone = m.phone, let call = phone.call, !m.hidden {
            CallCardBody(phone: phone, call: call)
                .transition(.move(edge: .trailing).combined(with: .scale(scale: 0.9)).combined(with: .opacity))
        }
    }
}

private struct CallCardBody: View {
    @ObservedObject var phone: Phone
    let call: CallInfo
    @ObservedObject var p = Palette.shared
    @State private var hover = false

    var body: some View {
        HStack(spacing: 12) {
            PersonAvatar(text: initials(call.title), size: 46)
                .overlay(alignment: .bottomTrailing) { if call.whatsapp { WhatsAppMark(size: 18).offset(x: 3, y: 3) } }
            VStack(alignment: .leading, spacing: 2) {
                Text(call.title).font(.gs(15, .medium)).foregroundStyle(p.onSurface).lineLimit(1)
                Group {
                    let kind = call.whatsapp ? "WhatsApp \(call.video ? "video" : "voice") call" : "Call"
                    switch call.state {
                    case "ringing": Text(call.whatsapp ? "Incoming \(kind)" : "Incoming call · \(phone.name)")
                    case "dialing": Text(call.whatsapp ? "\(kind) · Calling…" : "Calling…")
                    default:
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            Text("\(call.whatsapp ? kind : "On call") · \(Self.clock(Date().timeIntervalSince(call.since)))")
                        }
                    }
                }
                .foregroundStyle(call.whatsapp ? whatsAppGreen : p.onSurfaceVariant)
                .font(.gs(12)).lineLimit(1)
            }
            Spacer(minLength: 0)
            if call.state == "ringing" {
                EndCallButton(phone: phone, help: "Decline")
                RoundAction(symbol: "phone.fill", color: .green, help: "Answer") {
                    CallMoment.shared.quiet()
                    phone.answer()
                }
            } else {
                if phone.isPrimary, HandsFree.shared.isSetUp {
                    AudioRouteButton()
                }
                EndCallButton(phone: phone)
            }
        }
        .padding(12)
        .glass(26)
        .shadow(color: .black.opacity(0.25), radius: 18, y: 6)
        .contentShape(Rectangle())
        .onTapGesture { TandemWindow.shared.show(.calls) }
        .onHover { hover = $0 }
        // Like a notification: a close button on hover hides the card (the call goes on).
        .overlay(alignment: .topLeading) {
            if hover {
                Button { CallMoment.shared.hide() } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(p.onSurface)
                        .frame(width: 20, height: 20).background(p.cardHigh, in: Circle())
                        .overlay(Circle().strokeBorder(p.outline.opacity(0.4), lineWidth: 0.5))
                }
                .buttonStyle(.plain).offset(x: -6, y: -6).help("Hide")
                .transition(.opacity)
            }
        }
    }

    static func clock(_ t: TimeInterval) -> String {
        let s = Int(t)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

private func initials(_ name: String) -> String {
    guard name.contains(where: \.isLetter) else { return "" }
    return name.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased()
}

/// A person: initials in a circle, or a person glyph for a bare number.
struct PersonAvatar: View {
    var text: String
    var size: CGFloat = 40
    @ObservedObject var p = Palette.shared

    var body: some View {
        Group {
            if text.isEmpty {
                Image(systemName: "person.fill").font(.system(size: size * 0.42))
            } else {
                Text(text).font(.gs(size * 0.38, .medium))
            }
        }
        .foregroundStyle(p.onPrimaryContainer)
        .frame(width: size, height: size)
        .background(p.primaryContainer, in: Circle())
    }
}

/// A round call button (green answer / call, red end).
struct RoundAction: View {
    var symbol: String
    var color: Color
    var help: String
    var size: CGFloat = 40
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size * 0.4, weight: .semibold)).foregroundStyle(.white)
                .frame(width: size, height: size).background(color, in: Circle())
        }
        .buttonStyle(Pressable()).help(help)
    }
}

/// Where the call's sound is: this Mac or the phone. Click to move it.
private struct AudioRouteButton: View {
    @ObservedObject var hf = HandsFree.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        let onMac = hf.state == .audio
        Button { onMac ? hf.audioToPhone() : hf.audioToMac() } label: {
            Image(systemName: onMac ? "laptopcomputer" : "iphone")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(onMac ? p.onPrimaryContainer : p.onSurface)
                .frame(width: 40, height: 40)
                .background(onMac ? p.primaryContainer : p.cardHigh, in: Circle())
        }
        .buttonStyle(Pressable())
        .help(onMac ? "Sound on this Mac. Click to move it to the phone" : "Sound on the phone. Click to move it here")
    }
}

/// "Talk from this Mac": the one-time call audio setup, until it's done.
private struct CallAudioSetup: View {
    @ObservedObject var hf = HandsFree.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        if !hf.isSetUp {
            HStack(spacing: 14) {
                Image(systemName: "waveform").font(.system(size: 18, weight: .semibold)).foregroundStyle(p.onPrimaryContainer)
                    .frame(width: 48, height: 48).background(p.primaryContainer, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("Talk from this Mac").font(.gs(15, .medium)).foregroundStyle(p.onSurface)
                    Text(hf.state == .pairing ? "Tap Pair on your phone. If this Mac asks, click Connect" : "Pair once over Bluetooth to use this Mac's mic and speakers for calls")
                        .font(.gs(13)).foregroundStyle(p.onSurfaceVariant).lineLimit(2)
                }
                Spacer(minLength: 0)
                if hf.state == .pairing {
                    LoadingIndicator(size: 30)
                } else {
                    Button("Set up") { hf.setUp() }.buttonStyle(FilledButton())
                }
            }
            .padding(14)
            .background(p.card, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
    }
}

// MARK: - the Calls page (in the style of Google's Phone app)

/// Calls: Home (search, filter chips, favourites, recents by day), Keypad, and the in-call
/// screen while a call is on. The call runs on the phone; its sound can come here.
struct CallsPage: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var moment = CallMoment.shared
    @ObservedObject var p = Palette.shared
    @State private var tab = Tab.home
    @State private var filter = Filter.all
    @State private var query = ""
    @State private var number = ""
    @State private var showCall = true

    enum Tab: String, CaseIterable { case home = "Home", keypad = "Keypad" }
    enum Filter: String, CaseIterable { case all = "All", missed = "Missed", whatsapp = "WhatsApp", contacts = "Contacts" }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !phone.connected {
                PageTitle(title: "Calls")
                ConnectionStatePanel(compact: true) { (NSApp.delegate as? AppDelegate)?.openSetupFromWindow() }
                    .background(p.card, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            } else if let call = phone.call, showCall {
                InCallView(phone: phone, call: call) { withAnimation(.m3) { showCall = false } }
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            } else {
                if phone.call != nil { returnToCall }
                header
                CallAudioSetup()
                if !query.isEmpty {
                    contactsList(searchResults)
                } else if tab == .keypad {
                    KeypadView(phone: phone, number: $number)
                } else {
                    chips
                    switch filter {
                    case .all:
                        favorites
                        recentsGroups(phone.recents)
                    case .missed: recentsGroups(phone.recents.filter { $0.type == "missed" })
                    case .whatsapp: recentsGroups(phone.recents.filter(\.whatsapp))
                    case .contacts: contactsList(phone.contacts.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
                    }
                }
            }
        }
        .animation(.m3, value: phone.call)
        .animation(.m3, value: tab)
        .animation(.m3, value: filter)
        .onChange(of: phone.call?.state) { _, s in if s != nil { showCall = true } }
    }

    // Header: the search pill, and Home / Keypad.

    private var header: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                TextField("Search contacts", text: $query).textFieldStyle(.plain).font(.gs(16))
                if query.isEmpty {
                    Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .medium)).foregroundStyle(p.onSurface)
                } else {
                    Button { query = "" } label: { Image(systemName: "xmark").foregroundStyle(p.onSurfaceVariant) }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 22).frame(height: 56)
            .background(p.cardHigh, in: Capsule())
            HStack(spacing: 4) {
                ForEach(Tab.allCases, id: \.self) { t in
                    Button { tab = t; query = "" } label: {
                        Label(t.rawValue, systemImage: t == .home ? "house.fill" : "circle.grid.3x3.fill")
                            .font(.gs(14, .medium))
                            .foregroundStyle(tab == t ? p.onSecondaryContainer : p.onSurfaceVariant)
                            .padding(.horizontal, 16).frame(height: 40)
                            .background(tab == t ? p.secondaryContainer : .clear, in: Capsule())
                    }
                    .buttonStyle(Pressable())
                }
            }
            .padding(4)
            .background(p.card, in: Capsule())
        }
    }

    private var returnToCall: some View {
        Button { withAnimation(.m3) { showCall = true } } label: {
            HStack(spacing: 10) {
                Image(systemName: "phone.fill").foregroundStyle(.white)
                Text("Return to call · \(phone.call?.title ?? "")").font(.gs(14, .medium)).foregroundStyle(.white)
                Spacer()
            }
            .padding(.horizontal, 18).frame(height: 44)
            .background(Color(red: 0.12, green: 0.55, blue: 0.27), in: Capsule())
        }
        .buttonStyle(Pressable())
    }

    private var chips: some View {
        HStack(spacing: 8) {
            ForEach(Filter.allCases, id: \.self) { f in
                Button { filter = f } label: {
                    HStack(spacing: 6) {
                        if f == .whatsapp { WhatsAppMark(size: 16) }
                        Text(f.rawValue)
                    }
                    .font(.gs(14, .medium))
                        .foregroundStyle(filter == f ? p.onPrimaryContainer : p.onSurface)
                        .padding(.horizontal, 16).frame(height: 36)
                        .background(filter == f ? p.primaryContainer : p.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(Pressable())
            }
        }
    }

    // Favourites: starred contacts (or the people you call most), as big faces.

    private var favoritePeople: [Contact] {
        let starred = phone.contacts.filter(\.starred)
        if !starred.isEmpty { return Array(starred.prefix(6)) }
        var seen = Set<String>()
        var out: [Contact] = []
        for r in phone.recents where r.type == "out" {
            guard let name = r.name ?? phone.contactName(for: r.number), seen.insert(name).inserted,
                  let c = phone.contacts.first(where: { $0.name == name }) else { continue }
            out.append(c)
            if out.count == 6 { break }
        }
        return out
    }

    @ViewBuilder private var favorites: some View {
        let people = favoritePeople
        if !people.isEmpty {
            SectionLabel("Favorites")
            HStack(alignment: .top, spacing: 18) {
                ForEach(people) { c in
                    Button { if let n = c.numbers.first { phone.dial(n.number) } } label: {
                        VStack(spacing: 8) {
                            PersonAvatar(text: c.initials, size: 68)
                            Text(c.name.split(separator: " ").first.map(String.init) ?? c.name)
                                .font(.gs(13)).foregroundStyle(p.onSurface).lineLimit(1)
                        }
                        .frame(width: 80)
                    }
                    .buttonStyle(Pressable()).help("Call \(c.name)")
                }
                Spacer(minLength: 0)
            }
        }
    }

    // Recents, by day, as segmented rows.

    @ViewBuilder private func recentsGroups(_ calls: [RecentCall]) -> some View {
        if calls.isEmpty {
            StatePanel(tone: .idle, symbol: filter == .missed ? "phone.arrow.down.left" : "phone",
                       title: filter == .missed ? "No missed calls" : filter == .whatsapp ? "No WhatsApp calls yet" : "No calls yet",
                       message: filter == .whatsapp ? "WhatsApp calls show here from now on." : nil, orbSize: 64)
                .background(p.card, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        } else {
            let cal = Calendar.current
            let groups: [(String, [RecentCall])] = [
                ("Today", calls.filter { cal.isDateInToday($0.at) }),
                ("Yesterday", calls.filter { cal.isDateInYesterday($0.at) }),
                ("Earlier", calls.filter { !cal.isDateInToday($0.at) && !cal.isDateInYesterday($0.at) }),
            ].filter { !$0.1.isEmpty }
            ForEach(groups, id: \.0) { title, list in
                SectionLabel(title)
                VStack(spacing: 2) {
                    ForEach(list.prefix(40)) { r in RecentRow(call: r, phone: phone) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            }
        }
    }

    // Contacts.

    private var searchResults: [Contact] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let digits = q.filter(\.isNumber)
        return phone.contacts.filter { c in
            c.name.lowercased().contains(q) || (!digits.isEmpty && c.numbers.contains { $0.number.filter(\.isNumber).contains(digits) })
        }
    }

    @ViewBuilder private func contactsList(_ list: [Contact]) -> some View {
        if list.isEmpty {
            StatePanel(tone: .idle, symbol: "person.2", title: phone.contacts.isEmpty ? "No contacts yet" : "No matches",
                       message: phone.contacts.isEmpty ? "Allow Contacts for Tandem on your phone." : nil, orbSize: 64)
                .background(p.card, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        } else {
            LazyVStack(spacing: 2) {
                ForEach(list.prefix(400)) { c in ContactRow(contact: c, phone: phone) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
    }
}

private struct SectionLabel: View {
    let text: String
    @ObservedObject var p = Palette.shared
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.gs(14, .medium)).foregroundStyle(p.primary).padding(.leading, 8).padding(.top, 4)
    }
}

/// A recent call: who, which way and when, and a call-back button.
private struct RecentRow: View {
    let call: RecentCall
    @ObservedObject var phone: Phone
    @ObservedObject var p = Palette.shared
    @State private var hover = false

    var body: some View {
        let name = call.name ?? phone.contactName(for: call.number)
        let missed = call.type == "missed" || call.type == "rejected"
        HStack(spacing: 14) {
            PersonAvatar(text: name.map(Contact.initialsOf) ?? "", size: 44)
                .overlay(alignment: .bottomTrailing) { if call.whatsapp { WhatsAppMark(size: 18).offset(x: 3, y: 3) } }
            VStack(alignment: .leading, spacing: 2) {
                Text(name ?? call.number).font(.gs(16)).foregroundStyle(p.onSurface).lineLimit(1)
                HStack(spacing: 6) {
                    if call.whatsapp {
                        Text("WhatsApp").foregroundStyle(whatsAppGreen).fontWeight(.medium)
                        if call.video { Image(systemName: "video.fill").font(.system(size: 10)).foregroundStyle(whatsAppGreen) }
                        Text("·")
                    }
                    Image(systemName: call.type == "out" ? "arrow.up.right" : "arrow.down.left").font(.system(size: 11, weight: .bold))
                    Text([kind, call.at.formatted(date: .omitted, time: .shortened)].joined(separator: " • "))
                }
                .font(.gs(13))
                .foregroundStyle(missed ? Color.red : p.onSurfaceVariant)
            }
            Spacer(minLength: 0)
            CallOptions(phone: phone, contact: phone.contact(for: call), number: call.number.isEmpty ? nil : call.number, hover: hover)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(hover ? p.cardHigh.opacity(0.6) : p.card)
        .onHover { hover = $0 }
    }


    private var kind: String {
        switch call.type {
        case "out": "Outgoing"
        case "missed": "Missed"
        case "rejected": "Declined"
        default: "Incoming"
        }
    }
}

private struct ContactRow: View {
    let contact: Contact
    @ObservedObject var phone: Phone
    @ObservedObject var p = Palette.shared
    @State private var hover = false

    var body: some View {
        HStack(spacing: 14) {
            PersonAvatar(text: contact.initials, size: 44)
                .overlay(alignment: .bottomTrailing) { if contact.onWhatsApp { WhatsAppMark(size: 16).offset(x: 2, y: 2) } }
            VStack(alignment: .leading, spacing: 2) {
                Text(contact.name).font(.gs(16)).foregroundStyle(p.onSurface).lineLimit(1)
                HStack(spacing: 6) {
                    if contact.onWhatsApp {
                        Text("WhatsApp").foregroundStyle(whatsAppGreen).fontWeight(.medium)
                        Text("·")
                    }
                    Text(contact.numbers.first.map { [$0.label, $0.number].filter { !$0.isEmpty }.joined(separator: " • ") } ?? "")
                }
                .font(.gs(13)).foregroundStyle(p.onSurfaceVariant).lineLimit(1)
            }
            Spacer(minLength: 0)
            CallOptions(phone: phone, contact: contact, number: nil, hover: hover)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(hover ? p.cardHigh.opacity(0.6) : p.card)
        .onHover { hover = $0 }
    }

}

/// The keypad: the number big, the matching contact, round keys, and the green call pill.
private struct KeypadView: View {
    @ObservedObject var phone: Phone
    @Binding var number: String
    @ObservedObject var p = Palette.shared

    private static let keys: [(String, String)] = [
        ("1", ""), ("2", "ABC"), ("3", "DEF"), ("4", "GHI"), ("5", "JKL"), ("6", "MNO"),
        ("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ"), ("*", ""), ("0", "+"), ("#", ""),
    ]

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Spacer().frame(width: 30)
                TextField("", text: $number).textFieldStyle(.plain).font(.gs(36)).multilineTextAlignment(.center)
                    .onSubmit(call)
                Button { if !number.isEmpty { number.removeLast() } } label: {
                    Image(systemName: "delete.left").font(.system(size: 18)).foregroundStyle(p.onSurfaceVariant)
                }
                .buttonStyle(.plain).frame(width: 30).opacity(number.isEmpty ? 0 : 1)
            }
            .frame(height: 48)
            Text(phone.contactName(for: number) ?? " ").font(.gs(14)).foregroundStyle(p.primary)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(84), spacing: 18), count: 3), spacing: 12) {
                ForEach(Self.keys, id: \.0) { key in
                    Button { number += key.0 } label: {
                        VStack(spacing: 0) {
                            Text(key.0).font(.gs(28))
                            Text(key.1).font(.gs(10, .medium)).foregroundStyle(p.onSurfaceVariant).frame(height: 12)
                        }
                        .foregroundStyle(p.onSurface)
                        .frame(width: 76, height: 76)
                        .background(p.cardHigh, in: Circle())
                    }
                    .buttonStyle(Pressable())
                }
            }
            Button(action: call) {
                Image(systemName: "phone.fill").font(.system(size: 24)).foregroundStyle(.white)
                    .frame(width: 96, height: 60)
                    .background(Color(red: 0.12, green: 0.55, blue: 0.27), in: Capsule())
            }
            .buttonStyle(Pressable())
            .opacity(number.filter(\.isNumber).isEmpty ? 0.45 : 1)
            .disabled(number.filter(\.isNumber).isEmpty)
            .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(p.card, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
    }

    private func call() {
        guard !number.filter(\.isNumber).isEmpty else { return }
        phone.dial(number)
    }
}

/// The call, full page: status, the name big, the number, the person in a cookie, the
/// controls and the end pill; or, while it rings, Decline ⟵ 📞 ⟶ Answer.
private struct InCallView: View {
    @ObservedObject var phone: Phone
    let call: CallInfo
    var hide: () -> Void
    @ObservedObject var hf = HandsFree.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Spacer()
                Button(action: hide) {
                    Image(systemName: "chevron.down").font(.system(size: 14, weight: .semibold)).foregroundStyle(p.onSurface)
                        .frame(width: 40, height: 40).background(p.card, in: Circle())
                }
                .buttonStyle(Pressable()).help("Back to Calls (the call goes on)")
            }
            if call.whatsapp {
                HStack(spacing: 8) {
                    WhatsAppMark(size: 22)
                    Text("WhatsApp \(call.video ? "video" : "voice") call").font(.gs(15, .medium)).foregroundStyle(whatsAppGreen)
                }
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(whatsAppGreen.opacity(0.14), in: Capsule())
            }
            Group {
                switch call.state {
                case "ringing": Text("Incoming call")
                case "dialing": Text("Calling…")
                default:
                    TimelineView(.periodic(from: .now, by: 1)) { _ in Text(CallCardBody.clock(Date().timeIntervalSince(call.since))) }
                }
            }
            .font(.gs(17)).foregroundStyle(p.onSurfaceVariant)
            Text(call.title).font(.gs(46)).foregroundStyle(p.onSurface).lineLimit(1).minimumScaleFactor(0.6)
            if let n = call.number, call.name != nil {
                Text(n).font(.gs(16)).foregroundStyle(p.onSurfaceVariant)
            }
            ZStack {
                MShape.cookie9.shape.fill(p.primaryContainer)
                if let i = Optional(Contact.initialsOf(call.title)), !i.isEmpty {
                    Text(i).font(.gs(64, .medium)).foregroundStyle(p.onPrimaryContainer)
                } else {
                    Image(systemName: "person.fill").font(.system(size: 70)).foregroundStyle(p.onPrimaryContainer)
                }
            }
            .frame(width: 200, height: 200)
            .padding(.vertical, 18)
            if call.state == "ringing" {
                AnswerPill(decline: { phone.endCall() }, answer: { CallMoment.shared.quiet(); phone.answer() })
            } else {
                HStack(spacing: 16) {
                    CallControl(symbol: hf.muted ? "mic.slash.fill" : "mic.fill", label: hf.muted ? "Unmute" : "Mute", on: hf.muted,
                                enabled: hf.state == .audio) { hf.setMuted(!hf.muted) }
                    CallControl(symbol: hf.state == .audio ? "laptopcomputer" : "iphone", label: hf.state == .audio ? "On Mac" : "On phone",
                                on: hf.state == .audio, enabled: hf.isSetUp && phone.isPrimary) {
                        hf.state == .audio ? hf.audioToPhone() : hf.audioToMac()
                    }
                    CallControl(symbol: "speaker.wave.2.fill", label: "Sound", on: false, enabled: true) {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!)
                    }
                }
                EndCallButton(phone: phone, wide: true).padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24).padding(.bottom, 30).padding(.top, 10)
        .background(p.card, in: RoundedRectangle(cornerRadius: 36, style: .continuous))
    }
}

/// Google's answer pill: Decline on the left, the green phone in the middle, Answer on the right.
private struct AnswerPill: View {
    var decline: () -> Void
    var answer: () -> Void
    @ObservedObject var p = Palette.shared
    @State private var bob = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: decline) {
                Text("Decline").font(.gs(18)).foregroundStyle(p.onSurface).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(Pressable())
            Button(action: answer) {
                Image(systemName: "phone.fill").font(.system(size: 26)).foregroundStyle(Color(red: 0.12, green: 0.55, blue: 0.27))
                    .frame(width: 110, height: 76).background(p.cardHigh.opacity(1), in: Capsule())
                    .background(Color.white.opacity(p.dark ? 0.12 : 0.9), in: Capsule())
                    .offset(y: bob ? -3 : 3)
            }
            .buttonStyle(Pressable())
            Button(action: answer) {
                Text("Answer").font(.gs(18)).foregroundStyle(p.onSurface).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(Pressable())
        }
        .frame(width: 440, height: 92)
        .background(p.cardHigh, in: Capsule())
        .onAppear { withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { bob = true } }
    }
}

/// One in-call control: a round tonal button with its label under it.
private struct CallControl: View {
    var symbol: String
    var label: String
    var on: Bool
    var enabled: Bool
    var action: () -> Void
    @ObservedObject var p = Palette.shared

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 20, weight: .medium))
                    .foregroundStyle(on ? p.onPrimaryContainer : p.onSurface)
                    .frame(width: 84, height: 64)
                    .background(on ? p.primaryContainer : p.cardHigh, in: Capsule())
                Text(label).font(.gs(13)).foregroundStyle(p.onSurfaceVariant)
            }
        }
        .buttonStyle(Pressable())
        .disabled(!enabled).opacity(enabled ? 1 : 0.45)
    }
}



/// End (or decline) a call. Reacts on the click itself: the button turns into a loader at
/// once and ignores repeat clicks until the phone confirms the call is over.
struct EndCallButton: View {
    @ObservedObject var phone: Phone
    var wide = false
    var help = "End call"
    @State private var ending = false

    var body: some View {
        Button {
            guard !ending else { return }
            ending = true
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            phone.endCall()
            // If the phone never answers, let it be tried again.
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { ending = false }
        } label: {
            ZStack {
                if ending {
                    LoadingIndicator(size: wide ? 40 : 26, color: .white)
                } else {
                    Image(systemName: "phone.down.fill").font(.system(size: wide ? 26 : 16, weight: .semibold)).foregroundStyle(.white)
                }
            }
            .frame(width: wide ? 180 : 40, height: wide ? 68 : 40)
            .background(Color(red: 0.86, green: 0.2, blue: 0.16).opacity(ending ? 0.75 : 1), in: Capsule())
            .contentShape(Capsule())
            .animation(.m3Fast, value: ending)
        }
        .buttonStyle(Pressable())
        .help(help)
        .onChange(of: phone.call?.state) { _, _ in ending = false }
    }
}


/// The three ways to reach someone, side by side on every row: a phone call, a WhatsApp
/// voice call and a WhatsApp video call (those two when they use WhatsApp). A contact with
/// several numbers gets a menu on the phone button.
struct CallOptions: View {
    @ObservedObject var phone: Phone
    let contact: Contact?
    let number: String?
    var hover = false
    @ObservedObject var p = Palette.shared

    var body: some View {
        HStack(spacing: 2) {
            if let c = contact, c.numbers.count > 1, number == nil {
                Menu {
                    ForEach(c.numbers, id: \.number) { n in
                        Button("\(n.label.isEmpty ? "Call" : n.label) • \(n.number)") { phone.dial(n.number) }
                    }
                } label: { glyph("phone") }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Call")
            } else if let n = number ?? contact?.numbers.first?.number {
                Button { phone.dial(n) } label: { glyph("phone") }.buttonStyle(Pressable()).help("Call \(n)")
            }
            if let c = contact, c.waVoice != nil {
                Button { phone.whatsAppCall(c, onPhone: true) } label: { glyph("phone", whatsApp: true) }
                    .buttonStyle(Pressable()).help("WhatsApp voice call")
                    .contextMenu { if WhatsApp.macApp != nil { Button("Open in WhatsApp for Mac") { phone.whatsAppCall(c) } } }
            }
            if let c = contact, c.waVideo != nil {
                Button { phone.whatsAppCall(c, video: true, onPhone: true) } label: { glyph("video", whatsApp: true) }
                    .buttonStyle(Pressable()).help("WhatsApp video call")
            }
        }
    }

    private func glyph(_ symbol: String, whatsApp: Bool = false) -> some View {
        Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(p.onSurface)
            .frame(width: 40, height: 40)
            .background(hover ? p.cardHigh : .clear, in: Circle())
            .overlay(alignment: .bottomTrailing) { if whatsApp { WhatsAppMark(size: 14).offset(x: -3, y: -3) } }
    }
}
