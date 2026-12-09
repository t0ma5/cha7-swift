//
//  main.swift
//  cha7
//
//  The check of the icons: the app's drawing against the web's.
//
//  The browser draws the page (the web's own fa.ts, in the same svg the web
//  uses) and the app draws the same icons with its own reader of the paths.
//  The two pictures are compared pixel by pixel, by compare.py: the ink of
//  each icon has to be in the same place, with the same shape.
//
//  Usage: swiftc -DFA_PARITY -o fa-parity \
//           Sources/Cha7App/{FA,SVGPath,FAIcon,SFSymbols}.swift \
//           scripts/fa-parity/main.swift && ./.build-c/fa-parity
//

import Foundation
import SwiftUI
import AppKit

// MARK: - The page of the browser

let cell = 128
let iconSize = 64.0
let pad = 32
let cols = 6
let chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let scratch = root.appendingPathComponent(".build-c/fa-check")
try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

let names = FA.raw.keys.sorted()
let rows = (names.count + cols - 1) / cols
let width = cols * cell
let height = rows * cell

let namesFile = scratch.appendingPathComponent("names.txt")
try names.joined(separator: "\n").write(to: namesFile, atomically: true, encoding: .utf8)

let htmlFile = scratch.appendingPathComponent("icons.html")
let node = Process()
node.executableURL = URL(fileURLWithPath: "/usr/bin/env")
node.arguments = ["node", root.appendingPathComponent("scripts/fa-parity/gen-html.mjs").path,
                  namesFile.path, htmlFile.path]
node.standardOutput = FileHandle.nullDevice
node.standardError = FileHandle.nullDevice
try node.run()
node.waitUntilExit()
guard node.terminationStatus == 0 else {
    FileHandle.standardError.write("the page could not be written\n".data(using: .utf8)!)
    exit(1)
}

// The picture of the browser.
let chromePNG = scratch.appendingPathComponent("chrome.png")
try? FileManager.default.removeItem(at: chromePNG)
let browser = Process()
browser.executableURL = URL(fileURLWithPath: chrome)
browser.arguments = ["--headless", "--disable-gpu", "--no-sandbox", "--hide-scrollbars",
                     "--force-device-scale-factor=1",
                     "--window-size=\(width),\(height)",
                     "--screenshot=\(chromePNG.path)",
                     htmlFile.absoluteString]
browser.standardOutput = FileHandle.nullDevice
browser.standardError = FileHandle.nullDevice
try browser.run()
browser.waitUntilExit()
guard FileManager.default.fileExists(atPath: chromePNG.path) else {
    FileHandle.standardError.write("the browser did not draw the page\n".data(using: .utf8)!)
    exit(1)
}

// MARK: - The picture of the app

struct Placed {
    let name: String
    let x: CGFloat
    let y: CGFloat
}

let placed: [Placed] = names.enumerated().map { index, name in
    Placed(name: name,
           x: CGFloat((index % cols) * cell + pad),
           y: CGFloat((index / cols) * cell + pad))
}

let grid = ZStack(alignment: .topLeading) {
    Color.white
    ForEach(placed, id: \.name) { item in
        // The web's own drawing: the check compares the app's drawing of
        // the web's paths with the browser's, so the system's icon is not
        // what is being measured here.
        FaIcon(item.name, size: iconSize, webOnly: true)
            .offset(x: item.x, y: item.y)
    }
}
.frame(width: CGFloat(width), height: CGFloat(height), alignment: .topLeading)

// The renderer is the main actor's (SwiftUI's), and this script runs on
// the main thread: the assumption says so out loud.
let drawn = MainActor.assumeIsolated { () -> CGImage? in
    let renderer = ImageRenderer(content: grid)
    renderer.scale = 1
    return renderer.cgImage
}
guard let drawn else {
    FileHandle.standardError.write("the app could not draw the icons\n".data(using: .utf8)!)
    exit(1)
}
let nativePNG = scratch.appendingPathComponent("native.png")
let rep = NSBitmapImageRep(cgImage: drawn)
guard let data = rep.representation(using: .png, properties: [:]) else {
    FileHandle.standardError.write("the picture of the app could not be written\n".data(using: .utf8)!)
    exit(1)
}
try data.write(to: nativePNG)

// MARK: - The comparison

print("icons: \(names.count), picture: \(width)x\(height)")
print("browser: \(chromePNG.path)")
print("app: \(nativePNG.path)")

let compare = Process()
compare.executableURL = URL(fileURLWithPath: "/usr/bin/env")
compare.arguments = ["python3", root.appendingPathComponent("scripts/fa-parity/compare.py").path,
                      chromePNG.path, nativePNG.path, namesFile.path,
                      "\(cell)", "\(cols)"]
try compare.run()
compare.waitUntilExit()
exit(compare.terminationStatus)
