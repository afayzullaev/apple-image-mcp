import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreGraphics

// MARK: - CIFilter operations
//
// Curated list of CIFilters that map well to "ask the model for an
// effect". Each entry pairs a user-facing name with a closure that
// configures the filter using the input CIImage and an optional
// strength value (interpretation depends on the filter — intensity,
// radius, scale, etc.). Keeping the menu short and well-documented is
// more useful to an LLM than exposing the full 200+ filter inventory.

struct FilterDef: @unchecked Sendable {
    let name: String
    let summary: String
    let strengthParam: String?    // human-readable: "intensity 0..1", "radius px", etc.
    let apply: @Sendable (CIImage, Double?) -> CIImage?
}

let filterCatalog: [FilterDef] = [
    FilterDef(
        name: "sepia",
        summary: "Warm brown vintage tone (intensity 0..1, default 1.0).",
        strengthParam: "intensity 0..1"
    ) { input, strength in
        let f = CIFilter.sepiaTone()
        f.inputImage = input
        f.intensity = Float(strength ?? 1.0)
        return f.outputImage
    },
    FilterDef(
        name: "noir",
        summary: "High-contrast black-and-white film look.",
        strengthParam: nil
    ) { input, _ in
        let f = CIFilter.photoEffectNoir()
        f.inputImage = input
        return f.outputImage
    },
    FilterDef(
        name: "mono",
        summary: "Neutral grayscale.",
        strengthParam: nil
    ) { input, _ in
        let f = CIFilter.photoEffectMono()
        f.inputImage = input
        return f.outputImage
    },
    FilterDef(
        name: "comic",
        summary: "Comic-book halftone-style stylization.",
        strengthParam: nil
    ) { input, _ in
        let f = CIFilter.comicEffect()
        f.inputImage = input
        return f.outputImage
    },
    FilterDef(
        name: "crystallize",
        summary: "Mosaic of polygons (radius px, default 20).",
        strengthParam: "radius px"
    ) { input, strength in
        let f = CIFilter.crystallize()
        f.inputImage = input
        f.radius = Float(strength ?? 20.0)
        return f.outputImage
    },
    FilterDef(
        name: "gaussian-blur",
        summary: "Standard blur (radius px, default 10).",
        strengthParam: "radius px"
    ) { input, strength in
        let f = CIFilter.gaussianBlur()
        f.inputImage = input
        f.radius = Float(strength ?? 10.0)
        return f.outputImage?.cropped(to: input.extent)
    },
    FilterDef(
        name: "motion-blur",
        summary: "Linear motion blur (radius px, default 20).",
        strengthParam: "radius px"
    ) { input, strength in
        let f = CIFilter.motionBlur()
        f.inputImage = input
        f.radius = Float(strength ?? 20.0)
        return f.outputImage?.cropped(to: input.extent)
    },
    FilterDef(
        name: "posterize",
        summary: "Reduce color levels to a flat illustration look (levels 2..30, default 6).",
        strengthParam: "levels 2..30"
    ) { input, strength in
        let f = CIFilter.colorPosterize()
        f.inputImage = input
        f.levels = Float(strength ?? 6.0)
        return f.outputImage
    },
    FilterDef(
        name: "edges",
        summary: "Edge-detection outline.",
        strengthParam: "intensity 0..10"
    ) { input, strength in
        let f = CIFilter.edges()
        f.inputImage = input
        f.intensity = Float(strength ?? 1.0)
        return f.outputImage
    },
    FilterDef(
        name: "pixellate",
        summary: "Pixelate (scale px, default 8).",
        strengthParam: "scale px"
    ) { input, strength in
        let f = CIFilter.pixellate()
        f.inputImage = input
        f.scale = Float(strength ?? 8.0)
        return f.outputImage
    },
    FilterDef(
        name: "vibrance",
        summary: "Boost color saturation gently (amount -1..1, default 0.7).",
        strengthParam: "amount -1..1"
    ) { input, strength in
        let f = CIFilter.vibrance()
        f.inputImage = input
        f.amount = Float(strength ?? 0.7)
        return f.outputImage
    },
    FilterDef(
        name: "instant",
        summary: "Polaroid-instant-photo look.",
        strengthParam: nil
    ) { input, _ in
        let f = CIFilter.photoEffectInstant()
        f.inputImage = input
        return f.outputImage
    },
]

let filtersByName: [String: FilterDef] = Dictionary(
    uniqueKeysWithValues: filterCatalog.map { ($0.name, $0) }
)

func applyFilter(
    inputPath: String,
    outputPath: String,
    filterName: String,
    strength: Double?
) throws {
    guard let def = filtersByName[filterName.lowercased()] else {
        let known = filterCatalog.map(\.name).joined(separator: ", ")
        throw NSError(domain: "imagegen", code: 60, userInfo: [
            NSLocalizedDescriptionKey: "Unknown filter '\(filterName)'. Known: \(known)"
        ])
    }

    let inputURL = URL(fileURLWithPath: inputPath)
    let outputURL = URL(fileURLWithPath: outputPath)

    let cg = try loadCGImage(at: inputURL)
    let input = CIImage(cgImage: cg)

    guard let output = def.apply(input, strength) else {
        throw NSError(domain: "imagegen", code: 61, userInfo: [
            NSLocalizedDescriptionKey: "Filter '\(filterName)' produced no output"
        ])
    }

    let context = CIContext()
    // Use the original extent so blur/posterize-style filters that
    // would otherwise expand the canvas don't introduce stray pixels.
    guard let outCG = context.createCGImage(output, from: input.extent) else {
        throw NSError(domain: "imagegen", code: 62, userInfo: [
            NSLocalizedDescriptionKey: "Failed to rasterize filtered image"
        ])
    }

    try savePNG(outCG, to: outputURL)
}

func printFilterCatalog() {
    for def in filterCatalog {
        if let p = def.strengthParam {
            print("  \(def.name.padding(toLength: 16, withPad: " ", startingAt: 0)) \(def.summary)  [--strength: \(p)]")
        } else {
            print("  \(def.name.padding(toLength: 16, withPad: " ", startingAt: 0)) \(def.summary)")
        }
    }
}
