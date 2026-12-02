// swift-tools-version:6.0
// Cha7Core: the protocol and the crypto of cha7, native and dependency-free.
//
// Everything that has to be byte-exact with the web client is here, and nothing
// else: no UI. The only things it links are CryptoKit, URLSession and the
// system's SQLite. It is checked against vectors.json, which the web client
// itself generates (`npm run vectors`), so a mistake shows up as a failing test
// instead of a message that silently fails to decrypt.
//
// CryptoKit gives us Ed25519, X25519, ChaCha20-Poly1305 (12-byte nonce),
// HKDF/HMAC/SHA. It does NOT give us XChaCha20-Poly1305 (cha7's only AEAD),
// the Edwards-to-Montgomery conversion, or scrypt: those three are in here.
import PackageDescription

let package = Package(
    name: "Cha7Core",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "Cha7Core", targets: ["Cha7Core"])
    ],
    targets: [
        // The system SQLite (Apple's, from the SDK): the storage layer's only
        // dependency, and it costs nothing to ship. SwiftPM wants a
        // systemLibrary's module map at the target's root.
        .systemLibrary(name: "CSQLite"),
        .target(name: "Cha7Core", dependencies: ["CSQLite"]),
        // The app itself: SwiftUI, and nothing else. The window is the only
        // part of the port that is not a library.
        .executableTarget(name: "Cha7App", dependencies: ["Cha7Core"],
                          exclude: ["WEB-UI-SPEC.md"],
                          // The web client's own font (Inter, SIL OFL 1.1 — the
                          // licence travels with it in Resources/).
                          resources: [.copy("Resources/InterVariable.ttf"),
                                     .copy("Resources/Inter-OFL.txt")]),
        .testTarget(name: "Cha7CoreTests", dependencies: ["Cha7Core"]),
    ]
)
