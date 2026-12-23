import AppKit
import KleothCapture

/// The executable's entry point. A normal launch is exactly `KleothApp`: its
/// scenes, its menu-bar item, its `AppDelegate`. A `-KleothDemo` launch
/// (`DemoMode`) builds none of that — no menu-bar scene, no hotkey, no launch
/// sweeps — just a plain AppKit app that hands off to `DemoDirector`.
@main
enum KleothMain {
    @MainActor
    static func main() {
        if DemoMode.isOn {
            // The speech model is kept in ~/Documents, and macOS asks before a
            // copy of the app may look there.
            LocalTranscriber.staysOutOfDocuments = true
            DemoDirector.launch()
        } else {
            // The settings item, read off the main thread before any window
            // or controller exists (macOS may hold the read behind its
            // "allow access" prompt for as long as nobody answers). The app
            // comes up meanwhile; `SettingsAccess` reloads it when the read lands.
            SettingsAccess.shared.start()
            KleothApp.main()
        }
    }
}
