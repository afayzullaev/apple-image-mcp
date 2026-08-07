import Foundation

// MARK: - Usage

let usage = """
Usage: imagegen <subcommand> [args]

Subcommands:
  generate <prompt>            Generate an image via Apple ImagePlayground
                               Options:
                                 --style animation|illustration|sketch
                                 --output <path>     (default: ./generated_<ts>.png)

  remove-bg <input>            Lift the subject and write a PNG with the
                               background replaced by transparency.
                               Uses Vision foreground-instance mask
                               (the same engine as Photos' "lift subject").
                               Options:
                                 --output <path>     (default: <input>_nobg.png)

  person-mask <input>          Cut out the person and write a PNG with the
                               background replaced by transparency.
                               Uses Vision person segmentation.
                               Options:
                                 --output <path>     (default: <input>_person.png)
                                 --quality accurate|balanced|fast (default: accurate)

  filter <input> --name <fn>   Apply a Core Image filter.
                               Options:
                                 --name <filter>     (required)
                                 --strength <num>    (filter-specific)
                                 --output <path>     (default: <input>_<filter>.png)

  list-filters                 Print the curated filter catalog.

Notes:
  • generate requires macOS 15.4+ with Apple Intelligence enabled and
    Image Playground models downloaded.
  • remove-bg requires macOS 14+. person-mask requires macOS 12+.
  • filter works on macOS 13+.
"""

func printUsage() {
    FileHandle.standardOutput.write(Data(usage.utf8))
}

// MARK: - Argument iteration helpers

struct ArgReader {
    let args: [String]
    var i: Int

    mutating func next() -> String? {
        guard i < args.count else { return nil }
        defer { i += 1 }
        return args[i]
    }

    mutating func requireValue(for flag: String) -> String {
        guard let v = next() else { fail("\(flag) requires a value", code: 2) }
        return v
    }
}

// MARK: - Subcommand dispatchers

// `--child` ends up in `NSApplication`, which is main-actor isolated;
// top-level code is already on the main actor, so this only makes the
// existing reality explicit.
@MainActor
func cmdGenerate(_ rest: [String]) -> Never {
    var reader = ArgReader(args: rest, i: 0)
    var output: String? = nil
    var style: String? = nil
    var isChild = false
    var promptParts: [String] = []

    while let arg = reader.next() {
        switch arg {
        case "--output":
            output = reader.requireValue(for: "--output")
        case "--style":
            style = reader.requireValue(for: "--style")
        case "--child":
            isChild = true
        default:
            promptParts.append(arg)
        }
    }

    let prompt = promptParts.joined(separator: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !prompt.isEmpty else { fail("generate requires a prompt", code: 2) }

    if isChild {
        guard let output else { fail("--child requires --output <path>", code: 2) }
        runGenerateChild(prompt: prompt, style: style, outputPath: output)
    } else {
        // Parent mode ignores --output for now (uses generated_<ts>.png
        // in cwd) because the wrapper .app's CWD differs from the
        // user's shell CWD. Honoring --output here would require
        // forwarding an absolute path through to the child.
        runGenerateParent(prompt: prompt, style: style)
    }
}

func cmdRemoveBg(_ rest: [String]) -> Never {
    guard #available(macOS 14.0, *) else {
        fail("remove-bg requires macOS 14 or later")
    }

    var reader = ArgReader(args: rest, i: 0)
    var input: String? = nil
    var output: String? = nil
    while let arg = reader.next() {
        switch arg {
        case "--output": output = reader.requireValue(for: "--output")
        default:
            if input == nil { input = arg }
            else { fail("unexpected argument: \(arg)", code: 2) }
        }
    }
    guard let input else { fail("remove-bg requires <input> path", code: 2) }
    let outputPath = output ?? defaultOutputPath(for: input, suffix: "nobg")

    do {
        try removeBackground(inputPath: input, outputPath: outputPath)
        print("Done: \(outputPath)")
        exit(0)
    } catch {
        fail(error.localizedDescription)
    }
}

func cmdPersonMask(_ rest: [String]) -> Never {
    guard #available(macOS 12.0, *) else {
        fail("person-mask requires macOS 12 or later")
    }

    var reader = ArgReader(args: rest, i: 0)
    var input: String? = nil
    var output: String? = nil
    var quality = "accurate"
    while let arg = reader.next() {
        switch arg {
        case "--output":  output = reader.requireValue(for: "--output")
        case "--quality": quality = reader.requireValue(for: "--quality")
        default:
            if input == nil { input = arg }
            else { fail("unexpected argument: \(arg)", code: 2) }
        }
    }
    guard let input else { fail("person-mask requires <input> path", code: 2) }
    let outputPath = output ?? defaultOutputPath(for: input, suffix: "person")

    do {
        try extractPerson(inputPath: input, outputPath: outputPath, quality: quality)
        print("Done: \(outputPath)")
        exit(0)
    } catch {
        fail(error.localizedDescription)
    }
}

func cmdFilter(_ rest: [String]) -> Never {
    var reader = ArgReader(args: rest, i: 0)
    var input: String? = nil
    var output: String? = nil
    var name: String? = nil
    var strength: Double? = nil
    while let arg = reader.next() {
        switch arg {
        case "--output":   output = reader.requireValue(for: "--output")
        case "--name":     name = reader.requireValue(for: "--name")
        case "--strength":
            let raw = reader.requireValue(for: "--strength")
            guard let v = Double(raw) else { fail("--strength must be a number", code: 2) }
            strength = v
        default:
            if input == nil { input = arg }
            else { fail("unexpected argument: \(arg)", code: 2) }
        }
    }
    guard let input else { fail("filter requires <input> path", code: 2) }
    guard let name else { fail("filter requires --name <filter>", code: 2) }
    let outputPath = output ?? defaultOutputPath(for: input, suffix: name)

    do {
        try applyFilter(
            inputPath: input,
            outputPath: outputPath,
            filterName: name,
            strength: strength
        )
        print("Done: \(outputPath)")
        exit(0)
    } catch {
        fail(error.localizedDescription)
    }
}

// MARK: - Entry point

let argv = CommandLine.arguments
guard argv.count >= 2 else {
    printUsage()
    exit(2)
}

let subcommand = argv[1]
let rest = Array(argv.dropFirst(2))

switch subcommand {
case "generate":     cmdGenerate(rest)
case "remove-bg":    cmdRemoveBg(rest)
case "person-mask":  cmdPersonMask(rest)
case "filter":       cmdFilter(rest)
case "list-filters":
    printFilterCatalog()
    exit(0)
case "-h", "--help", "help":
    printUsage()
    exit(0)
default:
    writeStderr("Unknown subcommand: \(subcommand)\n\n")
    printUsage()
    exit(2)
}
