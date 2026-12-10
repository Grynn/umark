import AppKit
import SwiftUI

final class LinksModel: ObservableObject {
    @Published var links: [Link] = []
    @Published var query = ""
    @Published var selection: Link.ID?
    @Published var setupIncomplete = false
    let store: Store
    var onOpen: (Link) -> Void = { _ in }
    var onShareLink: (Link) -> Void = { _ in }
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
    /// Rows draw their highlight this far outside the text and icon edges.
    static let rowPad: CGFloat = 6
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
                    .onKeyPress(.downArrow) { move(1); return .handled }
                    .onKeyPress(.upArrow) { move(-1); return .handled }
                    .onChange(of: model.query) { model.selection = nil }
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
                // A plain scroll view, not a List: List adds its own gutters, so
                // rows never shared the search field's and footer's edges, and it
                // took arrow keys only when it had focus. Here the search field
                // keeps focus and ↑/↓/Return drive the selection.
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(model.filtered) { l in
                                LinkRow(link: l, selected: model.selection == l.id)
                                    .padding(.horizontal, Metrics.inset - Metrics.rowPad)
                                    .id(l.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture(count: 2) { model.onOpen(l) }
                                    .simultaneousGesture(TapGesture().onEnded { model.selection = l.id })
                                    .contextMenu { menu(for: l) }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    // With a mouse attached macOS shows legacy scroll bars, which
                    // take a permanent lane and pull every row's right edge in.
                    .scrollIndicators(.never)
                    .onChange(of: model.selection) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                }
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

    private func move(_ step: Int) {
        let rows = model.filtered
        guard !rows.isEmpty else { return }
        let i = rows.firstIndex { $0.id == model.selection }.map { $0 + step } ?? (step > 0 ? 0 : rows.count - 1)
        model.selection = rows[min(max(i, 0), rows.count - 1)].id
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
        if let page = Linker.dropboxPage(l) {
            Button("Copy Share Link") { model.onShareLink(l) }
            Button("Open on dropbox.com") { NSWorkspace.shared.open(page) }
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
                // The time sits on the title's baseline at the right edge, the
                // same edge as the search field and Quit. On hover or selection
                // the copy button takes its place, so no column sits empty.
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(link.title.isEmpty ? link.url : link.title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                    Spacer(minLength: 0)
                    ZStack(alignment: .trailing) {
                        Text(link.created, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(secondary)
                            .opacity(showCopy ? 0 : 1)
                        Button { Clipboard.copy(link) } label: { Image(systemName: "doc.on.doc") }
                            .buttonStyle(.borderless)
                            .help("Copy link")
                            .accessibilityLabel("Copy link")
                            .opacity(showCopy ? 1 : 0)
                            .allowsHitTesting(showCopy)
                    }
                    .fixedSize()
                }
                HStack(spacing: 4) {
                    if link.kind == .cloud { Image(systemName: "icloud") }
                    if link.note != nil { Image(systemName: "exclamationmark.triangle").help(link.note ?? "") }
                    Text(Self.source(link))
                        .lineLimit(1)
                        .truncationMode(link.path != nil || link.cloud != nil ? .middle : .tail)
                }
                .font(.caption)
                .foregroundStyle(secondary)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, Metrics.rowPad)
        .foregroundStyle(selected ? Color.white : Color.primary)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(selected ? AnyShapeStyle(Color.accentColor) : hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear))
        )
        .onHover { hovering = $0 }
    }

    private var showCopy: Bool { hovering || selected }
    private var secondary: AnyShapeStyle { selected ? AnyShapeStyle(Color.white.opacity(0.8)) : AnyShapeStyle(.secondary) }

    /// Where the item lives, not its full address: the host for web pages,
    /// the path for files, the app for app links. Full URLs were mostly ids
    /// and query strings that didn't help pick a row; search still matches them.
    static func source(_ link: Link) -> String {
        if let p = link.cloud { return "\(p.provider): \(p.path)" }
        if let p = link.path { return (p as NSString).abbreviatingWithTildeInPath }
        if let u = URL(string: link.url), let scheme = u.scheme?.lowercased(), ["http", "https"].contains(scheme),
           var host = u.host?.lowercased() {
            if host.hasPrefix("www.") { host.removeFirst(4) }
            return host
        }
        return link.appName.isEmpty ? link.url : link.appName
    }

    private var icon: NSImage {
        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: link.app) {
            return NSWorkspace.shared.icon(forFile: u.path)
        }
        return NSImage(systemSymbolName: "link", accessibilityDescription: nil) ?? NSImage()
    }
}
