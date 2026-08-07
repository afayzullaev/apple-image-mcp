import AppKit
import ImagePlayground
import Foundation

// MARK: - Style resolution

@available(macOS 15.4, *)
@MainActor
func resolveStyle(_ requested: String?, available: [ImagePlaygroundStyle]) -> ImagePlaygroundStyle {
    let table: [String: ImagePlaygroundStyle] = [
        "animation": .animation,
        "illustration": .illustration,
        "sketch": .sketch,
    ]
    if let requested,
       let target = table[requested.lowercased()],
       available.contains(target) {
        return target
    }
    return available.first ?? .animation
}

// MARK: - Generation core

@available(macOS 15.4, *)
@MainActor
func generate(prompt: String, style requestedStyle: String?, outputURL: URL) async throws {
    // `ImagePlaygroundViewController.isAvailable` is the closest public
    // signal for "Apple Intelligence image models are ready on this
    // Mac". `ImageCreator` itself has no static `isSupported`, so we
    // probe via the view controller before paying the cost of init().
    guard ImagePlaygroundViewController.isAvailable else {
        throw NSError(domain: "imagegen", code: 20, userInfo: [
            NSLocalizedDescriptionKey: """
            ImagePlayground is not available on this system. \
            Enable Apple Intelligence and wait for the Image Playground \
            models to finish downloading \
            (System Settings → Apple Intelligence & Siri).
            """
        ])
    }

    let creator: ImageCreator
    do {
        creator = try await ImageCreator()
    } catch let e as ImageCreator.Error where e == .notSupported || e == .unavailable {
        throw NSError(domain: "imagegen", code: 21, userInfo: [
            NSLocalizedDescriptionKey: """
            ImageCreator unavailable (\(e)). The Apple Intelligence \
            image models may still be downloading in the background.
            """
        ])
    }

    let style = resolveStyle(requestedStyle, available: creator.availableStyles)

    let stream = creator.images(
        for: [.text(prompt)],
        style: style,
        limit: 1
    )

    for try await created in stream {
        try savePNG(created.cgImage, to: outputURL)
        return
    }

    throw NSError(domain: "imagegen", code: 22, userInfo: [
        NSLocalizedDescriptionKey: "ImageCreator produced no images"
    ])
}

// MARK: - Wrapper .app construction (parent mode)
//
// LaunchServices only awards foreground activation to processes that it
// itself launched — and it only launches `.app` bundles, not raw Mach-O
// CLI binaries. So in parent mode we synthesize a minimal `.app` in
// $TMPDIR whose `Contents/MacOS/imagegen` is a symlink back to the same
// binary the user invoked, then ask `NSWorkspace` to launch it.
//
// The wrapper Info.plist deliberately does NOT set LSUIElement.
// Empirically LSUIElement=true makes LS classify the process as a
// "uiElement" with `foreground=0` for life, and ImagePlayground throws
// `backgroundCreationForbidden` with the message
// "Image creation is not available when the application is hidden or
//  running in the background." Without LSUIElement the process is
// marked `foreground=1, uiElement=0` and generation is permitted.

func makeWrapperApp() throws -> URL {
    let myExecutable = URL(fileURLWithPath: CommandLine.arguments[0])
        .resolvingSymlinksInPath()

    let appURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("imagegen-wrapper.app")
    let contentsURL = appURL.appendingPathComponent("Contents")
    let macosURL = contentsURL.appendingPathComponent("MacOS")

    if FileManager.default.fileExists(atPath: appURL.path) {
        try FileManager.default.removeItem(at: appURL)
    }
    try FileManager.default.createDirectory(
        at: macosURL,
        withIntermediateDirectories: true
    )

    let linkURL = macosURL.appendingPathComponent("imagegen")
    try FileManager.default.createSymbolicLink(
        at: linkURL,
        withDestinationURL: myExecutable
    )

    let plistXML = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
        <key>CFBundleIdentifier</key>
        <string>com.local.imagegen.wrapper</string>
        <key>CFBundleName</key>
        <string>imagegen</string>
        <key>CFBundleExecutable</key>
        <string>imagegen</string>
        <key>CFBundlePackageType</key>
        <string>APPL</string>
        <key>CFBundleShortVersionString</key>
        <string>1.0.0</string>
        <key>CFBundleVersion</key>
        <string>1</string>
        <key>LSMinimumSystemVersion</key>
        <string>15.1</string>
    </dict>
    </plist>
    """
    try plistXML.data(using: .utf8)!.write(
        to: contentsURL.appendingPathComponent("Info.plist")
    )

    return appURL
}

// MARK: - Parent mode

// `NSWorkspace.openApplication` hands its result to a completion handler
// on an arbitrary queue, so the result cannot live in local `var`s — the
// compiler rightly rejects mutating captured vars from concurrent code.
// This box is `@unchecked Sendable` because the semaphore below
// establishes the happens-before edge: the handler writes, signals, and
// only then does the waiting caller read.
private final class LaunchOutcome: @unchecked Sendable {
    var app: NSRunningApplication?
    var error: Error?
}

func runGenerateParent(prompt: String, style: String?) -> Never {
    let cwd = FileManager.default.currentDirectoryPath
    let timestamp = Int(Date().timeIntervalSince1970)
    let outputPath = (cwd as NSString)
        .appendingPathComponent("generated_\(timestamp).png")
    let errorPath = outputPath + ".err"

    try? FileManager.default.removeItem(atPath: outputPath)
    try? FileManager.default.removeItem(atPath: errorPath)

    print("Generating image...")

    let appURL: URL
    do {
        appURL = try makeWrapperApp()
    } catch {
        fail("Failed to prepare wrapper .app: \(error.localizedDescription)")
    }

    let config = NSWorkspace.OpenConfiguration()
    var childArgs = ["generate", "--child", "--output", outputPath]
    if let style { childArgs += ["--style", style] }
    childArgs.append(prompt)
    config.arguments = childArgs
    config.activates = true
    config.createsNewApplicationInstance = true

    let launchSemaphore = DispatchSemaphore(value: 0)
    let outcome = LaunchOutcome()

    NSWorkspace.shared.openApplication(
        at: appURL,
        configuration: config
    ) { app, error in
        outcome.app = app
        outcome.error = error
        launchSemaphore.signal()
    }
    launchSemaphore.wait()

    if let launchError = outcome.error {
        fail("Failed to launch wrapper: \(launchError.localizedDescription)")
    }
    guard let runningApp = outcome.app else {
        fail("Wrapper did not start")
    }

    // Poll the filesystem rather than `NSRunningApplication.isTerminated`.
    // For NSWorkspace-launched children, isTerminated is observed to lag
    // (or never flip) for fast-exiting child processes — possibly because
    // LaunchServices retains the run record. The child's sole job is to
    // produce either `outputPath` or `errorPath`, so the appearance of
    // either is the authoritative "child finished" signal.
    let deadline = Date().addingTimeInterval(300)
    let fm = FileManager.default
    while true {
        if fm.fileExists(atPath: errorPath) {
            let message = (try? String(contentsOfFile: errorPath, encoding: .utf8))
                ?? "(empty error file)"
            try? fm.removeItem(atPath: errorPath)
            fail(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if fm.fileExists(atPath: outputPath) {
            break
        }
        if Date() > deadline {
            runningApp.terminate()
            fail("Timed out waiting for image generation (>5 min)")
        }
        Thread.sleep(forTimeInterval: 0.15)
    }

    print("Done: \(outputPath)")
    exit(0)
}

// MARK: - Child mode

enum ChildOutcome {
    case ok
    case failure(String)
}

@available(macOS 15.4, *)
@MainActor
func runChildGeneration(prompt: String, style: String?, outputURL: URL) async -> ChildOutcome {
    do {
        try await generate(prompt: prompt, style: style, outputURL: outputURL)
        return .ok
    } catch let e as ImageCreator.Error {
        return .failure("ImageCreator failed: \(e) — \(e.localizedDescription)")
    } catch {
        return .failure(error.localizedDescription)
    }
}

// Everything here touches `NSApplication`, which is main-actor isolated.
// The child process runs this on its main thread before the run loop
// starts, so the isolation is real — it just has to be spelled out.
@MainActor
func runGenerateChild(prompt: String, style: String?, outputPath: String) -> Never {
    let outputURL = URL(fileURLWithPath: outputPath)
    let errorURL = URL(fileURLWithPath: outputPath + ".err")

    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.activate(ignoringOtherApps: true)

    final class ChildDelegate: NSObject, NSApplicationDelegate {
        let prompt: String
        let style: String?
        let outputURL: URL
        let errorURL: URL

        init(prompt: String, style: String?, outputURL: URL, errorURL: URL) {
            self.prompt = prompt
            self.style = style
            self.outputURL = outputURL
            self.errorURL = errorURL
        }

        func applicationDidFinishLaunching(_ notification: Notification) {
            NSApp.activate(ignoringOtherApps: true)

            Task { @MainActor in
                guard #available(macOS 15.4, *) else {
                    self.writeError(
                        "This tool requires macOS 15.4 or later for the ImageCreator API."
                    )
                    exit(1)
                }
                switch await runChildGeneration(
                    prompt: self.prompt,
                    style: self.style,
                    outputURL: self.outputURL
                ) {
                case .ok:
                    exit(0)
                case .failure(let message):
                    self.writeError(message)
                    exit(1)
                }
            }
        }

        func writeError(_ message: String) {
            try? Data(message.utf8).write(to: errorURL)
        }
    }

    let delegate = ChildDelegate(
        prompt: prompt,
        style: style,
        outputURL: outputURL,
        errorURL: errorURL
    )
    app.delegate = delegate
    app.run()
    exit(0)
}
