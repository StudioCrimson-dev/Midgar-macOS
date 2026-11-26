#if !os(macOS)
// The app is macOS-only. On Linux this stub lets `swift build` / `swift test` run the core.
@main
struct MidgarUnsupported {
    static func main() {
        print("Midgar for macOS must be built and run on macOS. The MidgarCore library and tests work everywhere.")
    }
}
#endif
