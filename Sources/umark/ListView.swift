import AppKit
import ServiceManagement
import SwiftUI

final class LinksModel: ObservableObject {
    @Published var links: [Link] = []
    @Published var query = ""
    @Published var selection: Link.ID?
    @Published var setupIncomplete = false
    let store: Store
    var onOpen: (Link) -> Void = { _ in }
    var onSettings: () -> Void = {}

    init(store: Store) { self.store = store }

    func reload() { links = store.load() }

    var filtered: [Link] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return Array(links.prefix(300)) }
        let terms = q.split(separator: " ")
        return links.filter { l in
            let hay = "\(l.title) \(l.url) \(l.appName) \(l.path ?? "")".lowercased()
            return terms.allSatisfy { hay.contains($0) }
        }
    }

    func delete(_ l: Link) {
        store.delete(url: l.url)
        reload()
    }
}

enum Clipboard {
    /// Plain URL for text fields, an <a> for rich-text targets (Roam, Mail,
    /// Notes turn it into a titled link).
    static func copy(_ l: Link) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let esc = l.title.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        pb.setString("<a href=\"\(l.url)\">\(esc)</a>", forType: .html)
        pb.setString(l.url, forType: .string)
    }

    static func copyMarkdown(_ l: Link) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(l.markdown, forType: .string)
    }
}

struct LinksView: View {
    @ObservedObject var model: LinksModel
    @FocusState private var searchFocused: Bool
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search bookmarks", text: $model.query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onSubmit { openSelectedOrFirst() }
            }
            .padding(10)
            Divider()

            if model.setupIncomplete {
                Button { model.onSettings() } label: {
                    Label("Setup isn't finished: open Settings", systemImage: "exclamationmark.triangle.fill")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.orange)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                Divider()
            }

            if model.filtered.isEmpty {
                Spacer()
                Text(model.links.isEmpty ? "No bookmarks yet. Press ⌃H in any app." : "No matches")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                List(model.filtered, selection: $model.selection) { l in
                    LinkRow(link: l)
                        .tag(l.id)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { model.onOpen(l) }
                        .contextMenu { menu(for: l) }
                }
                .listStyle(.plain)
                .onKeyPress(.return) { openSelectedOrFirst(); return .handled }
            }

            Divider()
            HStack {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .onChange(of: launchAtLogin) { _, on in
                        try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                    }
                Spacer()
                Button {
                    NSWorkspace.shared.open(model.store.dir)
                } label: { Image(systemName: "folder") }
                    .buttonStyle(.borderless)
                    .help(model.store.dir.path)
                Button { model.onSettings() } label: { Image(systemName: "gearshape") }
                    .buttonStyle(.borderless)
                    .help("Settings and permissions")
                Button("Quit") { NSApp.terminate(nil) }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .frame(width: 440, height: 520)
        .onAppear { searchFocused = true }
    }

    private func openSelectedOrFirst() {
        let l = model.filtered.first { $0.id == model.selection } ?? model.filtered.first
        if let l { model.onOpen(l) }
    }

    @ViewBuilder private func menu(for l: Link) -> some View {
        Button("Open") { model.onOpen(l) }
        Button("Copy Link") { Clipboard.copy(l) }
        Button("Copy Markdown Link") { Clipboard.copyMarkdown(l) }
        if let f = Linker.localFile(l) {
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([f]) }
        }
        if l.kind == .cloud || l.kind == .file {
            Button("Copy umark:// Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(Linker.fileURL(l), forType: .string)
            }
        }
        Divider()
        Button("Delete", role: .destructive) { model.delete(l) }
    }
}

struct LinkRow: View {
    let link: Link

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(link.title.isEmpty ? link.url : link.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 4) {
                    if link.kind == .cloud { Image(systemName: "icloud").font(.caption2) }
                    if link.note != nil { Image(systemName: "exclamationmark.triangle").font(.caption2).help(link.note ?? "") }
                    Text(subtitle).lineLimit(1).truncationMode(.middle)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Text(link.created, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Button {
                Clipboard.copy(link)
            } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.borderless)
                .help("Copy link")
        }
        .padding(.vertical, 2)
    }

    private var subtitle: String {
        if let p = link.cloud { return "\(p.provider): \(p.path)" }
        if let p = link.path { return (p as NSString).abbreviatingWithTildeInPath }
        return link.url
    }

    private var icon: NSImage {
        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: link.app) {
            return NSWorkspace.shared.icon(forFile: u.path)
        }
        return NSImage(systemSymbolName: "link", accessibilityDescription: nil) ?? NSImage()
    }
}
