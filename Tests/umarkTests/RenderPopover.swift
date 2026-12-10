import AppKit
import SwiftUI
import XCTest
@testable import umark

// Local only: renders the popover from the real history to PNGs. Skipped unless UMARK_RENDER is set.
final class RenderPopover: XCTestCase {
    @MainActor func testRender() throws {
        guard let out = ProcessInfo.processInfo.environment["UMARK_RENDER"] else { throw XCTSkip("set UMARK_RENDER") }
        let model = LinksModel(store: Store(dir: Config.storeDir))
        model.reload()
        if let i = ProcessInfo.processInfo.environment["UMARK_SELECT"].flatMap(Int.init), i < model.filtered.count {
            model.selection = model.filtered[i].id
        }
        for dark in [false, true] {
            let root = LinksView(model: model)
                .background(VisualBG())
                .environment(\.colorScheme, dark ? .dark : .light)
            let host = NSHostingView(rootView: root)
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.frame = NSRect(x: 0, y: 0, width: 440, height: 520)
            let w = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.appearance = host.appearance
            w.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/popover-\(dark ? "dark" : "light").png"))
        }
    }
}

private struct VisualBG: View {
    @Environment(\.colorScheme) var scheme
    var body: some View { Color(nsColor: scheme == .dark ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.96, alpha: 1)) }
}

// Local only: renders the toast, with and without its button, to PNGs. Skipped unless UMARK_RENDER is set.
final class RenderToast: XCTestCase {
    @MainActor func testRender() throws {
        guard let out = ProcessInfo.processInfo.environment["UMARK_RENDER"] else { throw XCTSkip("set UMARK_RENDER") }
        let t = Toast()
        for (name, text, button) in [("toast-plain", "Copied: Example page", nil as String?),
                                     ("toast-share", "Copied private Dropbox link: Zone DNS Files", "Share…")] {
            for dark in [false, true] {
                t.panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                t.layout(text, button: button) {}
                let v = t.panel.contentView!
                v.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
                v.cacheDisplay(in: v.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])!
                    .write(to: URL(fileURLWithPath: "\(out)/\(name)-\(dark ? "dark" : "light").png"))
            }
        }
    }
}
