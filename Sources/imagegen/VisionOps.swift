import Foundation
import Vision
import CoreImage
import CoreGraphics
import CoreVideo

// MARK: - Background removal (Vision foreground instance mask)
//
// Uses VNGenerateForegroundInstanceMaskRequest (macOS 14+) which is
// Apple's built-in "subject lifting" pipeline — the same one Photos
// uses for the long-press-to-lift-subject gesture. No models to
// download, no foreground-activation gymnastics required (unlike
// ImageCreator), just a synchronous Vision request.

@available(macOS 14.0, *)
func removeBackground(inputPath: String, outputPath: String) throws {
    let inputURL = URL(fileURLWithPath: inputPath)
    let outputURL = URL(fileURLWithPath: outputPath)

    let cgImage = try loadCGImage(at: inputURL)
    let handler = VNImageRequestHandler(cgImage: cgImage)
    let request = VNGenerateForegroundInstanceMaskRequest()

    try handler.perform([request])

    guard let observation = request.results?.first else {
        throw NSError(domain: "imagegen", code: 40, userInfo: [
            NSLocalizedDescriptionKey: "No foreground instances detected in image"
        ])
    }

    // Pass all detected instances. The pixel buffer comes back as a
    // pre-multiplied RGBA where the alpha channel is the subject mask,
    // i.e. the background is already transparent — exactly what the
    // user wants for a "lift the subject" output.
    let masked = try observation.generateMaskedImage(
        ofInstances: observation.allInstances,
        from: handler,
        croppedToInstancesExtent: false
    )

    let ciImage = CIImage(cvPixelBuffer: masked)
    let context = CIContext()
    guard let outCG = context.createCGImage(ciImage, from: ciImage.extent) else {
        throw NSError(domain: "imagegen", code: 41, userInfo: [
            NSLocalizedDescriptionKey: "Failed to rasterize masked image"
        ])
    }

    try savePNG(outCG, to: outputURL)
}

// MARK: - Person segmentation (Vision)

@available(macOS 12.0, *)
func extractPerson(inputPath: String, outputPath: String, quality: String) throws {
    let inputURL = URL(fileURLWithPath: inputPath)
    let outputURL = URL(fileURLWithPath: outputPath)

    let cgImage = try loadCGImage(at: inputURL)

    let request = VNGeneratePersonSegmentationRequest()
    switch quality.lowercased() {
    case "fast":     request.qualityLevel = .fast
    case "balanced": request.qualityLevel = .balanced
    default:         request.qualityLevel = .accurate
    }
    // 8-bit single-channel mask matches our CIBlendWithMask expectation
    // (it interprets the mask as grayscale alpha).
    request.outputPixelFormat = kCVPixelFormatType_OneComponent8

    let handler = VNImageRequestHandler(cgImage: cgImage)
    try handler.perform([request])

    guard let observation = request.results?.first else {
        throw NSError(domain: "imagegen", code: 50, userInfo: [
            NSLocalizedDescriptionKey: "No person detected in image"
        ])
    }

    let original = CIImage(cgImage: cgImage)
    var mask = CIImage(cvPixelBuffer: observation.pixelBuffer)

    // Vision returns the mask at the model's analysis resolution, which
    // is typically smaller than the source. Scale it back up so the
    // composite aligns with the original pixels.
    if mask.extent.size != original.extent.size {
        let scaleX = original.extent.width / mask.extent.width
        let scaleY = original.extent.height / mask.extent.height
        mask = mask.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
    }

    let blend = CIFilter(name: "CIBlendWithMask")!
    blend.setValue(original, forKey: kCIInputImageKey)
    blend.setValue(
        CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0))
            .cropped(to: original.extent),
        forKey: kCIInputBackgroundImageKey
    )
    blend.setValue(mask, forKey: kCIInputMaskImageKey)

    guard let composed = blend.outputImage else {
        throw NSError(domain: "imagegen", code: 51, userInfo: [
            NSLocalizedDescriptionKey: "CIBlendWithMask returned no output"
        ])
    }

    let context = CIContext()
    guard let outCG = context.createCGImage(composed, from: original.extent) else {
        throw NSError(domain: "imagegen", code: 52, userInfo: [
            NSLocalizedDescriptionKey: "Failed to rasterize person-segmented image"
        ])
    }

    try savePNG(outCG, to: outputURL)
}
