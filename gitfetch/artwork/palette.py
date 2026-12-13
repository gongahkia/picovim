"""Derive a profile theme from the avatar and map its roles to Fields cells."""
from __future__ import annotations

from colorsys import hls_to_rgb, rgb_to_hls
from typing import Any

from PIL import Image

from gitfetch.design import EditorPalette, uses_photo_theme

RGB = tuple[int, int, int]
Palette = tuple[RGB, ...]


def rgb(value: str) -> RGB:
    return int(value[1:3], 16), int(value[3:5], 16), int(value[5:7], 16)


def _mix(a: RGB, b: RGB) -> RGB:
    return (a[0] + b[0]) // 2, (a[1] + b[1]) // 2, (a[2] + b[2]) // 2


def _hue_distance(left: float, right: float) -> float:
    d = abs(left - right)
    return min(d, 1 - d)


def portrait_hues(image: Image.Image) -> tuple[float, float] | None:
    """Vote by visible chroma so transparent padding and white backdrops don't dominate."""
    sample = image.convert("RGBA")
    sample.thumbnail((48, 48), Image.Resampling.BOX)
    bins = [0.0] * 24
    visible = 0
    for r, g, b, a in sample.get_flattened_data():
        visible += a
        chroma = max(r, g, b) - min(r, g, b)
        if a and chroma >= 12:
            hue = rgb_to_hls(r / 255, g / 255, b / 255)[0]
            bins[round(hue * len(bins)) % len(bins)] += a * chroma
    if sum(bins) < max(1, visible * 2):
        return None
    primary = bins.index(max(bins)) / len(bins)
    # Prefer a distinct second hue. A single-color portrait gets a contrasting bloom.
    weights = [weight * _hue_distance(i / len(bins), primary) ** 2 for i, weight in enumerate(bins)]
    secondary = weights.index(max(weights)) / len(bins)
    if _hue_distance(primary, secondary) < .14 or max(weights) < .002 * max(bins):
        secondary = (primary + .43) % 1
    return primary, secondary


def _tone(hue: float, saturation: float, brightness: int) -> RGB:
    """Tint toward black or white to keep the same tonal hierarchy for every hue."""
    r, g, b = hls_to_rgb(hue, .5, saturation)
    light = .2126 * r + .7152 * g + .0722 * b
    target = brightness / 255
    scale = min(target / light, (1 - target) / (1 - light))

    def channel(value: float) -> int:
        return round(255 * (target + (value - light) * scale))

    return channel(r), channel(g), channel(b)


def photo_theme(display: dict[str, Any], image: Image.Image | None) -> EditorPalette | None:
    """Use the same contrast hierarchy as the bundled editor palettes."""
    if image is None or not uses_photo_theme(display):
        return None
    hues = portrait_hues(image)
    if not hues:
        return None
    primary, secondary = hues

    def tone(hue: float, saturation: float, brightness: int) -> str:
        return "#" + bytes(_tone(hue, saturation, brightness)).hex()

    return EditorPalette(
        background=tone(primary, .16, 22), text=tone(primary, .25, 225),
        muted=tone(primary, .18, 156), surface=tone(primary, .20, 45),
        identity=tone(primary, .68, 224), heading=tone(primary, .66, 178),
        accent=tone(secondary, .82, 178),
    )


def palette(display: dict[str, Any], scheme: EditorPalette | None = None) -> Palette:
    """Project the finished profile colors onto the drawing's ink and paper slots."""
    from gitfetch.export_design import export_colors

    colors = export_colors(display, card=True, scheme=scheme)
    bg, title, heading, accent, muted, text, surface = (
        rgb(colors[key]) for key in ("background", "identity", "heading", "accent", "muted", "text", "surface")
    )
    dim = rgb(display["colors"]["track"]) if "track" in display.get("colors", {}) else muted
    shade = _mix(bg, surface)
    return (bg, title, heading, accent, dim, text, _mix(dim, heading),
            shade, surface, _mix(dim, surface), _mix(bg, shade))
