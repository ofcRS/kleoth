// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "KleothApp",
    platforms: [
        .macOS("14.4")
    ],
    products: [
        .executable(name: "KleothApp", targets: ["KleothApp"]),
        .library(name: "KleothCapture", targets: ["KleothCapture"]),
    ],
    dependencies: [
        // `name:` pins the dependency identity: without it SwiftPM derives it from
        // the directory name, so the app package could only build from a checkout
        // named `kleoth-app` (every worktree hit this).
        .package(name: "kleoth-app", path: ".."),
        // Vendored with a one-line patch: upstream loads its strings via `Bundle.module` (Vendor/KeyboardShortcuts/README.md).
        .package(path: "Vendor/KeyboardShortcuts"),
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", from: "0.9.0"),
        // In-app updates (docs/plans/2026-11-16-updater.md). A binary XCFramework: `make-app.sh`
        // copies Sparkle.framework into Contents/Frameworks and signs its helpers inside-out.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1"),
    ],
    targets: [
        // One Objective-C function: `KLCatchObjCException`. AVFoundation raises
        // `NSException`s (a tap installed at a stale input format, an invalid
        // connection); Swift cannot catch them, AppKit swallows them, and the
        // Swift concurrency runtime then crashes on its next main-actor check.
        .target(
            name: "KleothObjC",
            path: "Sources/KleothObjC"
        ),
        .target(
            name: "KleothCapture",
            dependencies: [
                "KleothObjC",
                .product(name: "KleothCore", package: "kleoth-app"),
                .product(name: "WhisperKit", package: "argmax-oss-swift"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // The dictation pill (panel + controller + SwiftUI view + its contract
        // types), split out so `pillsandbox` can host the real thing without
        // the app: no signing, no Keychain, no Accessibility, instant rebuilds.
        .target(
            name: "KleothPillUI",
            dependencies: [
                .product(name: "KleothCore", package: "kleoth-app"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // Apple's on-device model (Foundation Models, macOS 26) as a
        // `ChatCompleting` backend for dictation polish. Its own target so the
        // framework is weak-linked in one place and nothing else in the app
        // imports it: the app's floor is 14.4, where the framework does not exist.
        .target(
            name: "KleothOnDevice",
            dependencies: [
                .product(name: "KleothCore", package: "kleoth-app"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-weak_framework", "-Xlinker", "FoundationModels"])
            ]
        ),
        // Pill sandbox: a control window that drives the real pill through its
        // phases / edges / mic levels, and a headless `--film` mode that renders
        // a transition to PNG frames + a contact sheet (no screen-recording
        // permission needed) so an agent can SEE the motion. `swift run
        // --package-path app pillsandbox [--film <dir> --edge right]`.
        .executableTarget(
            name: "pillsandbox",
            dependencies: [
                "KleothPillUI",
                .product(name: "KleothCore", package: "kleoth-app"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "KleothApp",
            dependencies: [
                "KleothCapture",
                "KleothPillUI",
                "KleothOnDevice",
                .product(name: "KleothCore", package: "kleoth-app"),
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            // Brand assets (menu-bar template glyph + empty-state illustrations),
            // loaded at runtime via `KleothAssets.resources`, never `Bundle.module` (#17).
            resources: [
                .process("Resources")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            // `import AVKit` alone does NOT put AVKit.framework into the
            // executable's load commands under SwiftPM: only the SwiftUI
            // overlay (`_AVKit_SwiftUI`, which provides `VideoPlayer`) gets
            // linked, and at runtime the overlay's `VideoPlayerView` cannot
            // resolve its `AVPlayerView` superclass → the Swift runtime aborts
            // the moment the Recordings viewer mounts a player
            // ("failed to demangle superclass of VideoPlayerView", 2026-09-07).
            linkerSettings: [
                .linkedFramework("AVKit"),
                // Sparkle.framework is linked `@rpath/…`: SwiftPM's own rpath finds it next to the
                // binary in `.build`; the app bundle carries it in Contents/Frameworks (make-app.sh).
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
        .executableTarget(
            name: "taptest",
            dependencies: ["KleothCapture"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // Headless one-off: transcribe an existing meeting folder with the same
        // on-device WhisperKit engine the app uses. Dev/recovery utility.
        .executableTarget(
            name: "localtranscribe",
            dependencies: [
                "KleothCapture",
                .product(name: "KleothCore", package: "kleoth-app"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // Headless repair of meetings combined by 0.5.7 or earlier at the wrong rate:
        // the same `MeetingAudioRepair` the app runs at launch, on folders you
        // name. `recombine [--dry-run] <meeting-dir | folder of meetings>...`
        .executableTarget(
            name: "recombine",
            dependencies: [
                "KleothCapture",
                .product(name: "KleothCore", package: "kleoth-app"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // Headless re-attribution of a meeting's cloud transcript to You/Them, word
        // by word from its own lanes (no Scribe call); keeps the replaced file as
        // transcript.before-relabel.json. Never run by the app.
        // `relabel [--dry-run] <meeting-dir | folder of meetings>...`
        .executableTarget(
            name: "relabel",
            dependencies: [
                "KleothCapture",
                .product(name: "KleothCore", package: "kleoth-app"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // Headless "Check that" probe: two lane files (or text) through the app's
        // tail, Scribe and T3-over-ssh path, with timings. Never reads a meeting.
        // `livecheck --help`
        .executableTarget(
            name: "livecheck",
            dependencies: [
                "KleothCapture",
                .product(name: "KleothCore", package: "kleoth-app"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // Headless dictation pipeline probe: record N seconds from the mic →
        // prepare → Scribe → polish, print the result. No hotkey, no paste, no
        // Accessibility needed. `dictate [seconds] [--transcriber scribe] [--model <slug>]`
        .executableTarget(
            name: "dictate",
            dependencies: [
                "KleothCapture",
                "KleothOnDevice",
                .product(name: "KleothCore", package: "kleoth-app"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // Headless screen-recording probe: capture N seconds of a display (or a
        // region) through the same `ScreenRecorder` the app uses and print the
        // resolved pixel size, bit rate, frames appended/dropped, audio blocks,
        // mic gaps, duration, size and MB/min. The A/V-sync and file-size
        // harness — not a permission spike (a binary run from a shell is
        // TCC-attributed to the shell). `screenrec <seconds> [--display N]
        // [--region x,y,w,h] [--no-mic] [--out file] [--inspect file]`
        .executableTarget(
            name: "screenrec",
            dependencies: [
                "KleothCapture",
                .product(name: "KleothCore", package: "kleoth-app"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // Call-detection probe: prints every change in who holds the mic —
        // pid, Core Audio bundle id, the outermost .app's bundle id, resolved
        // owner + method, web-call assertion, catalog verdict, matched service
        // — and with `--detector` the offers the real `MeetingDetector` would
        // make. Bundle ids, pids, booleans and timings only: no paths, no
        // window titles. Runs the main run loop (a command-line HAL client gets
        // no notifications without one). A shell-launched probe reads titles
        // with the TERMINAL's grants.   micwatch [--seconds N] [--titles] [--detector]
        .executableTarget(
            name: "micwatch",
            dependencies: [
                "KleothCapture",
                .product(name: "KleothCore", package: "kleoth-app"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // The other half of an unattended calibration: holds the microphone
        // for N seconds from a SEPARATE process, so `micwatch` has something
        // to see. Discards every buffer; exits 3 without prompting when the
        // terminal has no microphone grant.   micopen [seconds]
        .executableTarget(
            name: "micopen",
            dependencies: ["KleothCapture"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // The updater's end-to-end probe (app/updater-e2e.sh runs it): Sparkle's real updater
        // against a COPY of the app and a feed of your choosing (a local appcast + signed DMG),
        // with a user driver that prints. It installs over the copy (not running, so at once);
        // refuses /Applications and dev.kleoth.app; never relaunches.
        //   updatecheck <copy/Kleoth.app> [--feed <url>] | --compare <a> <b>
        .executableTarget(
            name: "updatecheck",
            dependencies: [
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            // SwiftPM copies Sparkle.framework next to the binary but gives this target no rpath to it.
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path"]),
            ]
        ),
        // The capture lanes' file and format logic, on synthetic buffers: no
        // microphone, no TCC grant.   swift test --package-path app
        .testTarget(
            name: "KleothCaptureTests",
            dependencies: ["KleothCapture"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
    ]
)
