// The parity harness for pasting.
//
// It runs the web client's own paste.ts (the real file, with the browser's
// DOMParser) inside the system's WebKit, and compares it with the core's
// port (Paste.htmlToMarkdown) over the same corpus of HTML.
//
// The web decides: if the two disagree, the port is the one that is wrong.
//
// It is compiled with the two core files, which only use Foundation:
//   swiftc -o /tmp/paste-parity \
//     Sources/Cha7Core/Paste.swift Sources/Cha7Core/HTMLTree.swift \
//     scripts/paste-parity/main.swift
// and run with:
//   /tmp/paste-parity [cases file]
//
// The web client lives in its own repository; point this harness at a
// checkout of it (CHA7_WEB_REPO), and run it from this repository's root:
//   CHA7_WEB_REPO=../cha7 /tmp/paste-parity
import AppKit
import WebKit

// The web client's checkout: the authority for these rules.
let repo = ProcessInfo.processInfo.environment["CHA7_WEB_REPO"] ?? "../cha7"
let casesFile = CommandLine.arguments.contains("--write")
    ? "scripts/paste-parity/cases.json"
    : (CommandLine.arguments.count > 1
        ? CommandLine.arguments[1]
        : "scripts/paste-parity/cases.json")
// The vectors, written in this repository (from its root).
let outPath = "Tests/Cha7CoreTests/PasteVectors.json"

// ---------- the cases ----------
struct Case: Decodable {
    let name: String
    let html: String
}
let raw = try! Data(contentsOf: URL(fileURLWithPath: casesFile))
let cases = try! JSONDecoder().decode([Case].self, from: raw)

// ---------- el JS del web, sin los tipos ----------
func stripTypes(_ ts: String) -> String {
    let script = """
    const m = require('node:module');
    const fs = require('fs');
    const src = m.stripTypeScriptTypes(fs.readFileSync(0, 'utf8'));
    process.stdout.write(src);
    """
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    p.arguments = ["node", "-e", script]
    let pipe = Pipe()
    let input = Pipe()
    p.standardInput = input
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    try! p.run()
    input.fileHandleForWriting.write(ts.data(using: .utf8)!)
    input.fileHandleForWriting.closeFile()
    let out = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let js = String(data: out, encoding: .utf8) ?? ""
    // The file exports its two functions: they are left as globals.
    let globals = js.replacingOccurrences(of: "export function", with: "function")
    return globals + "\nwindow.__paste = { mdFromNode: mdFromNode, htmlToMarkdown: htmlToMarkdown };\n"
}

// ---------- the web ----------
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
let nav = Nav()
web.navigationDelegate = nav
let loaded = DispatchSemaphore(value: 0)
nav.onDone = { loaded.signal() }
web.loadHTMLString("<html><body></body></html>", baseURL: nil)

func pump(_ seconds: Double) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
    }
}
pump(2)
if loaded.wait(timeout: .now()) == .timedOut {
    print("the web did not load")
    exit(2)
}

let pasteTS = try! String(contentsOfFile: "\(repo)/web/src/lib/paste.ts", encoding: .utf8)
let js = stripTypes(pasteTS)

func evalJS(_ script: String) -> Any? {
    var out: Any?
    let done = DispatchSemaphore(value: 0)
    web.evaluateJavaScript(script) { value, error in
        if let error { print("the web errored: \(error)") }
        out = value
        done.signal()
    }
    while done.wait(timeout: .now() + 0.05) == .timedOut {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
    }
    return out
}

// The web's script is injected once.
evalJS(js)
if evalJS("typeof window.__paste") as? String == "undefined" {
    print("the web's script did not load")
    exit(2)
}

// ---------- the comparison ----------
var bad = 0
// The web's answers, frozen into the core's vectors.
var webAnswers: [String?] = []
for c in cases {
    let encoded = try! JSONSerialization.data(withJSONObject: [c.html])
    let array = String(data: encoded, encoding: .utf8)!
    let script = """
    (function(){
      const cases = \(array);
      return JSON.stringify(cases.map(h => {
        try { return window.__paste.htmlToMarkdown(h); } catch (e) { return null; }
      }));
    })()
    """
    let json = (evalJS(script) as? String) ?? "[]"
    let data = json.data(using: .utf8)!
    let webResults = (try! JSONSerialization.jsonObject(with: data)) as! [String?]
    let webMd = webResults.first ?? nil
    webAnswers.append(webMd)
    let ourMd = Paste.htmlToMarkdown(c.html)
    let same = (webMd == ourMd)
    if !same {
        bad += 1
        print("FALLA \(c.name)")
        print("  web:  \(webMd.map { "\"\($0)\"" } ?? "nil")")
        print("  core: \(ourMd.map { "\"\($0)\"" } ?? "nil")")
    } else {
        print("ok    \(c.name)")
    }
}
// With --write the web's answers are written: the core's vectors
// se congelan con ellas, y el test comprueba que el port da lo mismo.
if CommandLine.arguments.contains("--write") {
    let out = cases.enumerated().map { index, c in
        ["name": c.name, "html": c.html, "md": webAnswers[index] as Any]
    }
    let data = try! JSONSerialization.data(withJSONObject: out,
                                           options: [.prettyPrinted, .sortedKeys])
    try! data.write(to: URL(fileURLWithPath: outPath))
    print("vectores escritos en \(outPath)")
}
print(bad == 0 ? "\nTodo igual." : "\n\(bad) diferentes.")
exit(bad == 0 ? 0 : 1)

final class Nav: NSObject, WKNavigationDelegate {
    var onDone: () -> Void = {}
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { onDone() }
}
