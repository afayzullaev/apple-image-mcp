import Foundation
import ImageIO
import UniformTypeIdentifiers
import CoreGraphics

func writeStderr(_ message: String) {
    FileHandle.standardError.write(Data(message.utf8))
}

func fail(_ message: String, code: Int32 = 1) -> Never {
    writeStderr("Error: \(message)\n")
    exit(code)
}

func savePNG(_ cgImage: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(
        url as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        throw NSError(domain: "imagegen", code: 10, userInfo: [
            NSLocalizedDescriptionKey: "Failed to create CGImageDestination for \(url.path)"
        ])
    }
    CGImageDestinationAddImage(dest, cgImage, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw NSError(domain: "imagegen", code: 11, userInfo: [
            NSLocalizedDescriptionKey: "Failed to finalize PNG at \(url.path)"
        ])
    }
}

func loadCGImage(at url: URL) throws -> CGImage {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
        throw NSError(domain: "imagegen", code: 30, userInfo: [
            NSLocalizedDescriptionKey: "Cannot open image at \(url.path)"
        ])
    }
    guard let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
        throw NSError(domain: "imagegen", code: 31, userInfo: [
            NSLocalizedDescriptionKey: "Cannot decode image at \(url.path)"
        ])
    }
    return img
}

/// Derive a sibling output path next to `inputPath`, with `suffix` inserted
/// before the extension. Used when the caller didn't pass --output.
func defaultOutputPath(for inputPath: String, suffix: String) -> String {
    let url = URL(fileURLWithPath: inputPath)
    let base = url.deletingPathExtension().lastPathComponent
    let dir = url.deletingLastPathComponent().path
    return (dir as NSString).appendingPathComponent("\(base)_\(suffix).png")
}
