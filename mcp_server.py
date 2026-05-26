#!/usr/bin/env python3
"""MCP server exposing Apple's on-device image stack as MCP tools.

Wraps the compiled Swift CLI in this repository (`imagegen`) and
provides four tools:

  * generate_image       — text → PNG via ImagePlayground (ImageCreator)
  * remove_background    — Vision foreground-instance mask
  * extract_person       — Vision person segmentation
  * apply_filter         — Core Image (CIFilter) effects

The Swift binary is expected at `.build/release/imagegen` (preferred)
or `.build/debug/imagegen`. Build it with:

    swift build -c release
"""

from __future__ import annotations

import os
import subprocess
from pathlib import Path
from typing import Optional

from mcp.server.fastmcp import FastMCP

REPO_ROOT = Path(__file__).resolve().parent


# ---------- binary + output dir resolution ----------

def _resolve_binary() -> Path:
    release = REPO_ROOT / ".build" / "release" / "imagegen"
    debug = REPO_ROOT / ".build" / "debug" / "imagegen"
    if release.exists():
        return release
    if debug.exists():
        return debug
    raise FileNotFoundError(
        "imagegen binary not found. Build it first:\n"
        f"  cd {REPO_ROOT} && swift build -c release"
    )


def _output_dir() -> Path:
    raw = os.environ.get("IMAGEGEN_OUTPUT_DIR")
    out = Path(raw).expanduser() if raw else Path.home() / "Pictures" / "imagegen"
    out.mkdir(parents=True, exist_ok=True)
    return out


def _run(args: list[str], cwd: Optional[Path] = None) -> str:
    """Run the Swift CLI and return the absolute file path it produced.

    The CLI always prints `Done: <path>` on success and writes any
    error message to stderr with a non-zero exit code.
    """
    binary = _resolve_binary()
    result = subprocess.run(
        [str(binary), *args],
        cwd=str(cwd) if cwd else None,
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        message = result.stderr.strip() or result.stdout.strip() or "imagegen failed"
        raise RuntimeError(message)
    for line in result.stdout.splitlines():
        if line.startswith("Done: "):
            return line[len("Done: "):].strip()
    raise RuntimeError(
        f"Could not parse imagegen output. stdout={result.stdout!r} stderr={result.stderr!r}"
    )


def _resolve_input(image_path: str) -> str:
    """Expand ~ and resolve to an absolute path, validating existence."""
    p = Path(image_path).expanduser().resolve()
    if not p.is_file():
        raise FileNotFoundError(f"Input image not found: {p}")
    return str(p)


# ---------- MCP server ----------

INSTRUCTIONS = """
Apple on-device image stack, wrapped as MCP tools. Everything runs
locally on the user's Mac — no network calls, no external API keys,
no images leave the machine.

This server provides four tools:

  generate_image(prompt, style)
      Text → image via Apple ImagePlayground (ImageCreator).
      Styles: animation (3D rounded, default), illustration (flat
      cartoon), sketch (line art). Requires macOS 15.4+ with Apple
      Intelligence enabled and the Image Playground models
      downloaded in System Settings. First call after a reboot may
      briefly flash a Dock icon while LaunchServices activates the
      generation process — this is expected, see README.md.

  remove_background(image_path)
      Lifts the subject and writes a PNG with the background
      replaced by transparency. Uses Vision's foreground-instance
      mask — the same engine as Photos' long-press "lift subject".
      Works on any subject (people, objects, animals). Requires
      macOS 14+.

  extract_person(image_path, quality)
      Cuts out a person specifically (not arbitrary subjects).
      Quality: accurate (default), balanced, fast. Useful when
      remove_background picks up unintended foreground objects.
      Requires macOS 12+.

  apply_filter(image_path, filter, strength)
      Applies a Core Image filter. Available filters: sepia, noir,
      mono, comic, crystallize, gaussian-blur, motion-blur,
      posterize, edges, pixellate, vibrance, instant. `strength`
      meaning depends on the filter — see the per-tool docstrings.

Output location: all PNGs are written to $IMAGEGEN_OUTPUT_DIR
(default ~/Pictures/imagegen). Each tool returns the absolute file
path of the result. For tools that take an input image, the output
is named `<input_stem>_<op>.png` next to or in the output dir.

Tips for using the tools well:
  • For "clean icon with transparent background" workflow:
    call generate_image with style="sketch" or "illustration"
    (NOT "animation" — animation has heavy 3D shading that
    confuses background removal), then pass the result through
    remove_background.
  • ImagePlayground prompts work best in English and with concrete
    objects ("a stethoscope and clipboard"), not abstract concepts.
  • Filter strength is per-filter — see list_filters or the
    docstrings.
""".strip()


mcp = FastMCP("imageplayground", instructions=INSTRUCTIONS)


# ---------- tools ----------

@mcp.tool()
def generate_image(prompt: str, style: str = "animation") -> str:
    """Generate an image from a text prompt using Apple ImagePlayground.

    Args:
        prompt: Free-form description of the image to generate. English
            works best. Be concrete about subjects rather than abstract
            concepts.
        style: One of "animation" (3D rounded, default), "illustration"
            (flat cartoon, good for icons), "sketch" (line art).

    Returns:
        Absolute path of the generated 1536×1536 PNG.

    Notes:
        Requires macOS 15.4+ with Apple Intelligence and the Image
        Playground models downloaded. The first call after reboot
        may briefly flash a Dock icon — this is the LaunchServices
        foreground-activation workaround required by the framework.
    """
    if not prompt or not prompt.strip():
        raise ValueError("prompt must be a non-empty string")
    if style not in {"animation", "illustration", "sketch"}:
        raise ValueError(f"style must be animation|illustration|sketch, got {style!r}")

    out_dir = _output_dir()
    return _run(["generate", "--style", style, prompt], cwd=out_dir)


@mcp.tool()
def remove_background(image_path: str) -> str:
    """Remove the background from an image, producing a PNG with alpha.

    Uses Vision's VNGenerateForegroundInstanceMaskRequest — Apple's
    built-in "subject lift" pipeline (same as Photos' long-press).
    Works on any foreground subject: people, objects, products, icons.

    Args:
        image_path: Absolute path to a PNG/JPEG/HEIC input.

    Returns:
        Absolute path of a new PNG with transparent background, written
        as `<input_stem>_nobg.png` next to the input.

    Notes:
        Requires macOS 14+. Detects subjects automatically — pass
        `extract_person` instead if you need person-only segmentation.
    """
    input_path = _resolve_input(image_path)
    return _run(["remove-bg", input_path])


@mcp.tool()
def extract_person(image_path: str, quality: str = "accurate") -> str:
    """Extract a person from an image, producing a PNG with alpha.

    Uses Vision's VNGeneratePersonSegmentationRequest. Use this when
    you specifically want the *person* and not other foreground
    objects (which remove_background would also pick up).

    Args:
        image_path: Absolute path to a PNG/JPEG/HEIC input.
        quality: "accurate" (default), "balanced", or "fast". Trade-off
            between mask precision and execution time.

    Returns:
        Absolute path of a new PNG with the person isolated against
        a transparent background, written as `<input_stem>_person.png`
        next to the input.

    Notes:
        Requires macOS 12+. Returns an error if no person is detected.
    """
    if quality not in {"accurate", "balanced", "fast"}:
        raise ValueError(f"quality must be accurate|balanced|fast, got {quality!r}")
    input_path = _resolve_input(image_path)
    return _run(["person-mask", input_path, "--quality", quality])


@mcp.tool()
def apply_filter(
    image_path: str,
    filter: str,
    strength: Optional[float] = None,
) -> str:
    """Apply a Core Image filter to an image.

    Available filters (defaults in parentheses):
        sepia          — warm vintage tone. strength = intensity 0..1 (1.0)
        noir           — high-contrast B&W film. no strength.
        mono           — neutral grayscale. no strength.
        comic          — comic-book halftone. no strength.
        crystallize    — polygon mosaic. strength = radius px (20)
        gaussian-blur  — standard blur. strength = radius px (10)
        motion-blur    — linear motion blur. strength = radius px (20)
        posterize      — reduce color levels for flat look.
                         strength = levels 2..30 (6)
        edges          — edge-detection outline.
                         strength = intensity 0..10 (1.0)
        pixellate      — pixelate. strength = scale px (8)
        vibrance       — boost saturation. strength = amount -1..1 (0.7)
        instant        — Polaroid look. no strength.

    Args:
        image_path: Absolute path to a PNG/JPEG/HEIC input.
        filter: One of the filter names listed above.
        strength: Filter-specific value (see list). Omit for default.

    Returns:
        Absolute path of the filtered PNG, written as
        `<input_stem>_<filter>.png` next to the input.
    """
    input_path = _resolve_input(image_path)
    args = ["filter", input_path, "--name", filter]
    if strength is not None:
        args += ["--strength", str(strength)]
    return _run(args)


if __name__ == "__main__":
    mcp.run()
