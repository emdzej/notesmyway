//
//  MermaidRenderer.swift
//  NmwUI
//
//  ```mermaid blocks as pictures (spec §3.7). mermaid.js runs in a hidden web view, offline from the
//  bundled copy; each diagram is rendered once, snapshotted to an image and kept for the session. The
//  engine asks synchronously: until the picture exists it gets nil (and the block shows as code), and
//  when it exists the revision changes and the editor restyles.
//

import MarkdownEngine
import Observation
import SwiftUI
import WebKit

/// Read by the editor's body so a finished picture re-runs the engine's update.
@MainActor @Observable
final class DiagramState {
    var revision = 0
}

final class MermaidRenderer: DiagramRenderer, @unchecked Sendable {
    static let shared = MermaidRenderer()
    @MainActor static let state = DiagramState()

    private struct Key: Hashable {
        let source: String
        let dark: Bool
    }

    private let lock = NSLock()
    private var cache: [Key: DiagramImage] = [:]
    private var failed: Set<Key> = []
    private var pending: [Key] = []
    private var queued: Set<Key> = []
    private var working = false
    private var revision = 0
    private var dark = false

    func supports(language: String) -> Bool { language.lowercased() == "mermaid" }

    func fingerprint() -> AnyHashable {
        lock.lock(); defer { lock.unlock() }
        return [revision, dark ? 1 : 0]
    }

    /// The window's current light or dark look; the diagrams are drawn to match it.
    @MainActor func update(dark: Bool) {
        lock.lock(); defer { lock.unlock() }
        self.dark = dark
    }

    func image(language: String, source: String, maxWidth: CGFloat, theme: MarkdownEditorTheme) -> DiagramImage? {
        lock.lock()
        let key = Key(source: source, dark: dark)
        if let hit = cache[key] { lock.unlock(); return hit }
        if failed.contains(key) || queued.contains(key) { lock.unlock(); return nil }
        queued.insert(key)
        pending.append(key)
        let start = !working
        working = true
        lock.unlock()
        if start { Task { @MainActor in await self.drain() } }
        return nil
    }

    private func nextPending() -> Key? {
        lock.withLock {
            guard !pending.isEmpty else { working = false; return nil }
            return pending.removeFirst()
        }
    }

    private func finish(_ key: Key, with result: DiagramImage?) {
        lock.withLock {
            queued.remove(key)
            if let result { cache[key] = result } else { failed.insert(key) }
            revision += 1
        }
    }

    @MainActor
    private func drain() async {
        let engine = MermaidWebRenderer()
        while let key = nextPending() {
            finish(key, with: await engine.render(source: key.source, dark: key.dark))
            Self.state.revision += 1
        }
    }
}

/// One hidden web view with mermaid.js loaded, used for every diagram in turn.
@MainActor
private final class MermaidWebRenderer: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var loaded: CheckedContinuation<Bool, Never>?
    #if os(macOS)
    private var window: NSWindow?
    #else
    private var window: UIWindow?
    #endif

    private func prepare() async -> WKWebView? {
        if let webView { return webView }
        guard let dir = Bundle.module.url(forResource: "Mermaid", withExtension: nil) else { return nil }
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: WKWebViewConfiguration())
        view.navigationDelegate = self
        host(view)
        let ok = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            loaded = continuation
            view.loadFileURL(dir.appendingPathComponent("index.html"), allowingReadAccessTo: dir)
        }
        guard ok else { return nil }
        webView = view
        return view
    }

    /// A web view only draws (and so only snapshots) inside a window; this one is far off screen.
    private func host(_ view: WKWebView) {
        #if os(macOS)
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: 800, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderBack(nil)
        self.window = window
        #else
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: -20000, y: -20000, width: 800, height: 600)
        window.windowLevel = .normal - 1
        window.isUserInteractionEnabled = false
        window.addSubview(view)
        window.isHidden = false
        self.window = window
        #endif
    }

    private func resize(_ view: WKWebView, to size: CGSize) {
        #if os(macOS)
        window?.setContentSize(size)
        view.frame = CGRect(origin: .zero, size: size)
        #else
        window?.frame = CGRect(x: -20000, y: -20000, width: size.width, height: size.height)
        view.frame = CGRect(origin: .zero, size: size)
        #endif
    }

    func render(source: String, dark: Bool) async -> DiagramImage? {
        guard let view = await prepare() else { return nil }
        do {
            let value = try await view.callAsyncJavaScript("return await window.nmwRender(source, dark)",
                                                           arguments: ["source": source, "dark": dark],
                                                           contentWorld: .page)
            guard let size = value as? [String: Any],
                  let width = (size["width"] as? NSNumber)?.doubleValue,
                  let height = (size["height"] as? NSNumber)?.doubleValue,
                  width > 1, height > 1 else { return nil }
            let natural = CGSize(width: min(width, 4000), height: min(height, 6000))
            resize(view, to: natural)
            // Two frames at the new size before the snapshot (the first one came out blank without). A window
            // off screen on the Mac never gets frames, so the wait gives up after 300 ms instead of hanging.
            _ = try? await view.callAsyncJavaScript(
                "await document.fonts.ready; await Promise.race([new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r))), new Promise(r => setTimeout(r, 300))])",
                contentWorld: .page)
            try? await Task.sleep(for: .milliseconds(120))
            let configuration = WKSnapshotConfiguration()
            configuration.rect = CGRect(origin: .zero, size: natural)
            // 2x, but no more than ~3200 pixels across: a wider snapshot came out blank. The editor shows it
            // at the page's width anyway.
            configuration.snapshotWidth = NSNumber(value: min(Double(natural.width) * 2, 3200))
            configuration.afterScreenUpdates = true
            let image = try await view.takeSnapshot(configuration: configuration)
            return DiagramImage(image: image, size: natural)
        } catch {
            return nil
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated { loaded?.resume(returning: true); loaded = nil }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { loaded?.resume(returning: false); loaded = nil }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { loaded?.resume(returning: false); loaded = nil }
    }
}
