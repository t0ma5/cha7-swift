// The share extension: another app shares a photo (or a file, or a text)
// into cha7.
//
// On the web the manifest's `share_target` takes the POST of the other app
// and the service worker keeps the files and the text in a cache of its own
// on this device. Here this extension is the one that receives them: it
// writes them in the folder the app and the extension share, and opens the
// app, which asks which chat it is for. Nothing is sent anywhere before
// that.
//
// The files are as the other app gave them (not sealed by the app lock: this
// extension has no key). They are gone once the app takes them, and after
// SHARE_KEEP_MS if it never does.

import Cocoa
import UniformTypeIdentifiers
import Cha7Core

/// The controller of the extension: it takes what was shared and leaves it
/// where the app will find it.
final class ShareViewController: NSViewController {

    override func viewDidLoad() {
        super.viewDidLoad()
        Task { await takeTheShare() }
    }

    /// The share, taken and left where the app looks for it.
    private func takeTheShare() async {
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        var title = ""
        var text = ""
        var url = ""
        var files: [(name: String, mime: String, data: Data)] = []

        for item in items {
            if let given = item.attributedContentText?.string, !given.isEmpty, title.isEmpty {
                title = given
            }
            for provider in item.attachments ?? [] {
                if let file = await file(of: provider) {
                    files.append(file)
                    continue
                }
                if let given = await plainText(of: provider) {
                    text = text.isEmpty ? given : text + "\n" + given
                    continue
                }
                if let given = await webAddress(of: provider) {
                    url = given
                }
            }
        }

        guard !files.isEmpty || !text.isEmpty || !url.isEmpty else {
            finish()
            return
        }
        write(files: files, title: title, text: text, url: url)
        openTheApp()
        finish()
    }

    /// The file of a provider, with its bytes: the url the system gives is
    /// temporary, so the bytes are read there and then.
    private func file(of provider: NSItemProvider) async -> (name: String, mime: String, data: Data)? {
        for type in provider.registeredTypeIdentifiers {
            guard let ut = UTType(type) else { continue }
            if let found = await loadFile(provider, ut) { return found }
        }
        return nil
    }

    /// The bytes of a file of a provider.
    private func loadFile(_ provider: NSItemProvider, _ type: UTType) async -> (name: String, mime: String, data: Data)? {
        let identifier = type.identifier
        let mime = type.preferredMIMEType ?? type.identifier
        return await withCheckedContinuation { cont in
            provider.loadFileRepresentation(forTypeIdentifier: identifier) { url, _ in
                guard let url else {
                    cont.resume(returning: nil)
                    return
                }
                let name = url.lastPathComponent
                let data = try? Data(contentsOf: url)
                guard let data else {
                    cont.resume(returning: nil)
                    return
                }
                cont.resume(returning: (name, mime, data))
            }
        }
    }

    /// The text of a provider.
    private func plainText(of provider: NSItemProvider) async -> String? {
        guard provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) else { return nil }
        let identifier = UTType.plainText.identifier
        return await withCheckedContinuation { cont in
            provider.loadItem(forTypeIdentifier: identifier) { item, _ in
                if let text = item as? String {
                    cont.resume(returning: text)
                    return
                }
                if let attributed = item as? NSAttributedString {
                    cont.resume(returning: attributed.string)
                    return
                }
                cont.resume(returning: nil)
            }
        }
    }

    /// The address of a provider.
    private func webAddress(of provider: NSItemProvider) async -> String? {
        guard provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) else { return nil }
        let identifier = UTType.url.identifier
        return await withCheckedContinuation { cont in
            provider.loadItem(forTypeIdentifier: identifier) { item, _ in
                if let url = item as? URL {
                    cont.resume(returning: url.absoluteString)
                    return
                }
                if let text = item as? String {
                    cont.resume(returning: text)
                    return
                }
                cont.resume(returning: nil)
            }
        }
    }

    /// The share is left in the folder the app reads.
    private func write(files: [(name: String, mime: String, data: Data)],
                      title: String, text: String, url: String) {
        guard let folder = ShareFolder.url() else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var entries: [JSONValue] = []
        for (i, file) in files.enumerated() {
            let target = folder.appendingPathComponent("file-\(i)")
            do {
                try file.data.write(to: target, options: .atomic)
            } catch {
                continue
            }
            entries.append(.object([("name", .string(file.name)),
                                    ("mime", .string(file.mime)),
                                    ("path", .string(target.path))]))
        }
        let meta = JSONValue.object([("at", .number(Date().millisSinceEpoch)),
                                     ("title", .string(title)),
                                     ("text", .string(text)),
                                     ("url", .string(url)),
                                     ("more", .number(0)),
                                     ("files", .array(entries))])
        let note = folder.appendingPathComponent("meta.json")
        try? JSONValue.stringify(meta).write(to: note, atomically: true, encoding: .utf8)
    }

    /// The app comes to the front: it asks which chat the share is for.
    private func openTheApp() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "app.cha7.mac")
        else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    /// The share is done: the panel of the extension goes away.
    private func finish() {
        extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
    }
}
