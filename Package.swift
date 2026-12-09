// swift-tools-version:6.2
// Cha7Core: the protocol and the crypto of cha7, native and dependency-free.
//
// Everything that has to be byte-exact with the web client is here, and nothing
// else: no UI. The only things it links are CryptoKit, URLSession and the
// system's SQLite. It is checked against vectors.json, which the web client
// itself generates (`npm run vectors`), so a mistake shows up as a failing test
// instead of a message that silently fails to decrypt.
//
// CryptoKit gives us Ed25519, X25519, ChaCha20-Poly1305 (12-byte nonce),
// HKDF/HMAC/SHA and, since macOS 26, ML-KEM-768 (the post-quantum half of
// every envelope). It does NOT give us XChaCha20-Poly1305 (cha7's only AEAD),
// the Edwards-to-Montgomery conversion, or scrypt: those three are in here.
import PackageDescription

let package = Package(
    name: "Cha7Core",
    // macOS 26: CryptoKit's ML-KEM-768 is what protocol v4 seals with, and
    // there is no fallback to an older system for it.
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "Cha7Core", targets: ["Cha7Core"])
    ],
    // The calls need WebRTC, and macOS does not have it: the browser's own
    // implementation is the one to use, and Google publishes it for macOS
    // (the xcframework, 46 MB). This is the one dependency of this package,
    // and it is in the app's target only: the core stays free of it.
    dependencies: [
        .package(url: "https://github.com/stasel/WebRTC.git", branch: "latest")
    ],
    targets: [
        // The system SQLite (Apple's, from the SDK): the storage layer's only
        // dependency, and it costs nothing to ship. SwiftPM wants a
        // systemLibrary's module map at the target's root.
        .systemLibrary(name: "CSQLite"),
        .target(name: "Cha7Core", dependencies: ["CSQLite"]),
        // The app itself: SwiftUI, and nothing else. The window is the only
        // part of the port that is not a library.
        //
        // The calls bring WebRTC in: the peer connections, the camera and the
        // microphone (see Sources/Cha7App/RTC.swift). The framework travels
        // inside the app (make-app.sh copies and signs it), so the app works
        // the same as it does without it.
        .executableTarget(name: "Cha7App", dependencies: ["Cha7Core",
                                                          .product(name: "WebRTC", package: "WebRTC")],
                          exclude: ["WEB-UI-SPEC.md"],
                          // The web client's own font (Inter, SIL OFL 1.1 — the
                          // licence travels with it in Resources/).
                          resources: [.copy("Resources/InterVariable.ttf"),
                                     .copy("Resources/Inter-OFL.txt")]),
        // The share extension: another app can share a photo (or a file,
        // or a text) into cha7. The system runs it when the share happens, and
        // it leaves what was shared in the folder the app reads.
        .executableTarget(name: "Cha7Share", dependencies: ["Cha7Core"]),
        .testTarget(name: "Cha7CoreTests", dependencies: ["Cha7Core"]),
        // The app's own pieces that can be checked without a window: the
        // backup file, which is sealed with a key the automatic backup keeps.
        .testTarget(name: "Cha7AppTests", dependencies: ["Cha7App", "Cha7Core"]),
    ]
)
