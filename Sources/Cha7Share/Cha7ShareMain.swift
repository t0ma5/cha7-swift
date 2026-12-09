// The entry point of the extension: the system reads the principal class of
// the Info.plist and gives it the context of the share.

import Cocoa

/// The system's own entry point of an extension.
///
/// It is in Foundation, but it is not in any public header, so it is declared
/// here: the framework exports the symbol and the extension needs it (the
/// Xcode template of an extension calls it the same way).
@_silgen_name("NSExtensionMain")
func cha7ExtensionMain(_ argc: Int32, _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?)

@main
struct Cha7ShareMain {
    static func main() {
        cha7ExtensionMain(CommandLine.argc, CommandLine.unsafeArgv)
    }
}
