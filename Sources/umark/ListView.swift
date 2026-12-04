import AppKit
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

/// One grid for the popover: the search field, the rows and the footer share
/// a leading edge, and rows keep a fixed trailing column for time and copy.
private enum Metrics {
    static let inset: CGFloat = 12
    static let icon: CGFloat = 20
    static let gap: CGFloat = 10
}

struct LinksView: View {
    @ObservedObject var model: LinksModel
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Metrics.gap) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .frame(width: Metrics.icon)
                TextField("Search bookmarks", text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($searchFocused)
                    .onSubmit { openSelectedOrFirst() }
            }
            .padding(.horizontal, Metrics.inset)
            .padding(.vertical, 10)
            Divider()

            if model.setupIncomplete {
                Button { model.onSettings() } label: {
                    Label("Setup isn't finished: open Settings", systemImage: "exclamationmark.triangle.fill")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.orange)
                .padding(.horizontal, Metrics.inset)
                .padding(.vertical, 6)
                Divider()
            }

            if model.filtered.isEmpty {
                Spacer()
                Text(model.links.isEmpty ? "No bookmarks yet. Press ⌃H in any app." : "No matches")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                // The plain list's own insets differ from the search field's, so
                // set them: icons line up under the magnifying glass.
                List(model.filtered, selection: $model.selection) { l in
                    LinkRow(link: l, selected: model.selection == l.id)
                        .tag(l.id)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { model.onOpen(l) }
                        .contextMenu { menu(for: l) }
                        .listRowInsets(EdgeInsets(top: 5, leading: Metrics.inset - 6, bottom: 5, trailing: Metrics.inset - 6))
                        .listRowSeparator(.hidden)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onKeyPress(.return) { openSelectedOrFirst(); return .handled }
            }

            Divider()
            // Launch at login lives in Settings; the footer keeps to actions.
            HStack(spacing: 14) {
                Text(model.links.count == 1 ? "1 bookmark" : "\(model.links.count) bookmarks")
                    .foregroundStyle(.secondary)
                Spacer()
                Button { NSWorkspace.shared.open(model.store.dir) } label: { Image(systemName: "folder") }
                    .help("Show the history folder")
                    .accessibilityLabel("Show the history folder")
                Button { model.onSettings() } label: { Image(systemName: "gearshape") }
                    .help("Settings and permissions")
                    .accessibilityLabel("Settings")
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
            .font(.callout)
            .padding(.horizontal, Metrics.inset)
            .padding(.vertical, 8)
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
    var selected = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: Metrics.gap) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: Metrics.icon, height: Metrics.icon)
            VStack(alignment: .leading, spacing: 2) {
                // Time sits on the title's baseline, right-aligned, so the
                // column reads straight down the list.
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(link.title.isEmpty ? link.url : link.title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                    Spacer(minLength: 0)
                    Text(link.created, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                HStack(spacing: 4) {
                    if link.kind == .cloud { Image(systemName: "icloud") }
                    if link.note != nil { Image(systemName: "exclamationmark.triangle").help(link.note ?? "") }
                    Text(subtitle)
                        .lineLimit(1)
                        .truncationMode(link.path != nil || link.cloud != nil ? .middle : .tail)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            // A fixed column, shown on hover or selection: a copy icon on every
            // row was noise, and reserving the space keeps the times aligned.
            Button { Clipboard.copy(link) } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.borderless)
                .help("Copy link")
                .accessibilityLabel("Copy link")
                .frame(width: 20)
                .opacity(hovering || selected ? 1 : 0)
        }
        .padding(.vertical, 2)
        .onHover { hovering = $0 }
    }

    private var subtitle: String {
        if let p = link.cloud { return "\(p.provider): \(p.path)" }
        if let p = link.path { return (p as NSString).abbreviatingWithTildeInPath }
        return Self.display(link.url)
    }

    /// "https://www.example.com/a/b?q" -> "example.com/a/b?q": the scheme and
    /// "www." are the same on almost every row and push the useful part out.
    static func display(_ url: String) -> String {
        guard let r = url.range(of: "://"), ["http", "https"].contains(url[..<r.lowerBound].lowercased()) else { return url }
        var rest = String(url[r.upperBound...])
        if rest.lowercased().hasPrefix("www.") { rest.removeFirst(4) }
        if rest.hasSuffix("/"), rest.filter({ $0 == "/" }).count == 1 { rest.removeLast() }
        return rest
    }

    private var icon: NSImage {
        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: link.app) {
            return NSWorkspace.shared.icon(forFile: u.path)
        }
        return NSImage(systemSymbolName: "link", accessibilityDescription: nil) ?? NSImage()
    }
}
