# imageplaygroundmcp

MCP server exposing Apple's on-device image stack — **ImagePlayground**
(text → image), **Vision** (background removal, person segmentation),
and **Core Image** (CIFilter effects) — as tools for Claude Code and
other MCP clients.

Everything runs locally on the user's Mac. No network calls, no API
keys, no images leave the machine.

## What the server provides

| Tool                  | Backed by                                    | macOS  |
| --------------------- | -------------------------------------------- | ------ |
| `generate_image`      | `ImagePlayground.ImageCreator`               | 15.4+  |
| `remove_background`   | `VNGenerateForegroundInstanceMaskRequest`    | 14+    |
| `extract_person`      | `VNGeneratePersonSegmentationRequest`        | 12+    |
| `apply_filter`        | `CIFilter` (curated list of 12 effects)      | 13+    |

Server-level `instructions` (sent to the MCP client at handshake) and
per-tool docstrings describe the full surface — a fresh Claude Code
session sees them automatically and knows what each tool does.

## Architecture

```
┌─────────────────┐      stdio (MCP)       ┌──────────────────┐
│  Claude Code    │ ─────────────────────► │  mcp_server.py   │
│  (any client)   │                        │   (FastMCP)      │
└─────────────────┘                        └────────┬─────────┘
                                                    │ subprocess
                                                    ▼
                                          ┌──────────────────┐
                                          │  imagegen (Swift)│
                                          └────────┬─────────┘
                                                   │
                  ┌────────────────────────────────┼──────────────────────┐
                  ▼                                ▼                      ▼
       ImagePlayground.framework          Vision.framework        CoreImage.framework
       (requires foreground               (synchronous,          (synchronous, no
        activation — see below)            no special setup)      special setup)
```

The Swift binary has one entry point with subcommands:

```
imagegen generate <prompt> [--style animation|illustration|sketch]
imagegen remove-bg <input> [--output <path>]
imagegen person-mask <input> [--output <path>] [--quality accurate|balanced|fast]
imagegen filter <input> --name <filter> [--strength <num>] [--output <path>]
imagegen list-filters
```

Source files:

- `Sources/imagegen/main.swift` — subcommand dispatch
- `Sources/imagegen/Common.swift` — stderr/PNG/ImageIO helpers
- `Sources/imagegen/Generate.swift` — ImagePlayground generation, including
  the parent-process / child-process dance described below
- `Sources/imagegen/VisionOps.swift` — `remove-bg` and `person-mask`
- `Sources/imagegen/Filters.swift` — CIFilter catalog and runner
- `Sources/imagegen/Info.plist` — linked into `__TEXT,__info_plist`

## The foreground-activation hack (generate only)

ImagePlayground's `ImageCreator` enforces a foreground check and
throws `ImageCreator.Error.backgroundCreationForbidden` with message
*"Image creation is not available when the application is hidden or
running in the background."* whenever it considers the calling
process to be backgrounded.

A naive CLI fails this check even with
`NSApplication.setActivationPolicy(.regular) + activate()`, because
LaunchServices only awards foreground status to processes it itself
launched — and only to `.app` bundles, not raw Mach-O binaries. The
binary's embedded Info.plist deliberately does **not** set
`LSUIElement=true`: doing so makes LaunchServices permanently tag the
process as `uiElement=1, foreground=0` in the system log, and the
framework throws the same error.

The workaround used here:

1. **Parent mode** (default invocation from a shell): synthesizes a
   minimal `.app` bundle in `$TMPDIR/imagegen-wrapper.app` whose
   `Contents/MacOS/imagegen` is a symlink back to the same binary,
   writes a clean Info.plist (no `LSUIElement`), and asks
   `NSWorkspace.openApplication()` to launch it.
2. **Child mode** (`imagegen generate --child --output <path> ...`):
   the LaunchServices-managed child gets `foreground=1`, performs the
   generation, writes the PNG to `<path>`, and exits. Errors are
   written to a sibling `<path>.err` so the parent can surface them
   on its own stderr.
3. The parent polls the filesystem for `<path>` or `<path>.err`
   instead of relying on `NSRunningApplication.isTerminated`, which
   is unreliable for short-lived NSWorkspace-launched children.

The Dock icon flashes for a few seconds during generation. This is
the unavoidable price of the framework's foreground check; the icon
disappears as soon as the child exits.

The Vision and CIFilter subcommands do **not** need this
treatment — both run synchronously in the same process with no
foreground requirement.

## Building

```sh
swift build -c release
```

The binary lands at `.build/release/imagegen` (or `.build/debug/imagegen`
for `swift build` without `-c release`). The Python MCP server prefers
release over debug automatically.

## Installing the MCP server in Claude Code

```sh
claude mcp add imageplayground \
  --scope user \
  --env "IMAGEGEN_OUTPUT_DIR=$HOME/Pictures/imagegen" \
  -- /opt/homebrew/bin/python3.13 $(pwd)/mcp_server.py
```

Verify:

```sh
claude mcp list
# imageplayground: /opt/homebrew/bin/python3.13 …/mcp_server.py - ✓ Connected
```

The Python interpreter must have the `mcp` package installed:

```sh
/opt/homebrew/bin/python3.13 -m pip install --user --break-system-packages mcp
```

`mcp_config.json` in this repo is a reference snippet of what gets
written to `~/.claude.json` after `claude mcp add`; you don't need to
edit it by hand.

## Output location

PNGs are written to `$IMAGEGEN_OUTPUT_DIR` (default
`~/Pictures/imagegen`). For tools that take an input image, the
output is `<input_stem>_<op>.png` in the same directory as the input.

## Direct CLI usage (without MCP)

```sh
# Generate
./imagegen generate "a stethoscope on a wooden table" --style illustration

# Lift the subject (transparent background)
./imagegen remove-bg generated_1234567890.png

# Cut out a person specifically
./imagegen person-mask portrait.jpg --quality accurate

# Apply a Core Image filter
./imagegen filter portrait.jpg --name sepia --strength 0.8
./imagegen list-filters
```

## Tips for the LLM driving this server

- For *"icon with transparent background"*: generate with
  `style="illustration"` or `"sketch"` (NOT `"animation"` — its 3D
  shading confuses the foreground mask), then call
  `remove_background`.
- ImagePlayground prompts work best in English with concrete subjects.
- `extract_person` is the right tool when `remove_background` lifts
  unintended foreground objects (e.g. a chair the person sat on).
- Filter `strength` semantics differ per filter — see the
  `apply_filter` docstring or run `imagegen list-filters`.

## Requirements

- macOS 15.4+ for `generate_image` (Apple Intelligence + Image
  Playground models downloaded in System Settings → Apple
  Intelligence & Siri).
- macOS 14+ for `remove_background`.
- macOS 12+ for `extract_person`.
- macOS 13+ for `apply_filter`.
- Swift 6 toolchain (Xcode 16+).
- Python 3.10+ with `mcp` package for the server.
