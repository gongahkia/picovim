from __future__ import annotations

import json
import math
import os
import re
import shutil
import sys
from collections.abc import Sequence
from dataclasses import replace
from datetime import datetime, timezone
from typing import Any

from PIL import Image
from wcwidth import iter_graphemes

from gitfetch.artwork.grid import BRAILLE_OFFSETS as _BRAILLE_OFFSETS
from gitfetch.artwork.palette import photo_theme
from gitfetch.design import THEMES, EditorPalette, ThemeValue, color_role, resolve_colors, terminal_palette
from gitfetch.images import avatar_render, fetch_avatar_image, fit_avatar_image
from gitfetch.modules.builtin import ModuleResult
from gitfetch.presentation import PresentationSection, ProfileDocument, build_profile_document
from gitfetch.terminal_text import cell_width, sanitize_text

COLOR_CODES = {
    "red": 91,
    "green": 92,
    "yellow": 93,
    "blue": 94,
    "purple": 95,
    "cyan": 96,
    "gray": 97,
}

THEME_NAMES = tuple(THEMES.keys())

ANSI_RE = re.compile(r"\x1b\[[0-9;]*m")
SPLIT_GAP = 3
MIN_AVATAR_WIDTH = 20
MAX_TEXT_AVATAR_DIMENSION = 256


def visible_len(text: str) -> int:
    return cell_width(text)


def color_enabled(config: dict[str, Any], output_format: str) -> bool:
    if output_format != "ansi":
        return False
    forced = config.get("_color_force")
    if forced == "off":
        return False
    if forced == "on":
        return True
    if not config["display"].get("color", True):
        return False
    if "NO_COLOR" in os.environ:
        return False
    stream = getattr(sys.stdout, "isatty", None)
    return not (callable(stream) and not stream())


def palette_for(config: dict[str, Any], scheme: EditorPalette | None = None) -> dict[str, ThemeValue]:
    if scheme:
        return terminal_palette(scheme)
    name = config["display"].get("theme", "default")
    return THEMES.get(name, THEMES["default"])


def _ansi_for(code: ThemeValue) -> str:
    if isinstance(code, int):
        return f"\033[{code}m" if code else ""
    if isinstance(code, str) and code.startswith("#") and len(code) == 7:
        try:
            r = int(code[1:3], 16)
            g = int(code[3:5], 16)
            b = int(code[5:7], 16)
        except ValueError:
            return ""
        return f"\033[38;2;{r};{g};{b}m"
    return ""


def colorize(text: str, code: ThemeValue, enabled: bool) -> str:
    text = sanitize_text(text)
    if not enabled or not code:
        return text
    seq = _ansi_for(code)
    if not seq:
        return text
    return f"{seq}{text}\033[00m"


@avatar_render
def render_output(
    config: dict[str, Any],
    user: dict[str, Any],
    modules: list[ModuleResult],
    output_format: str,
    *,
    document: ProfileDocument | None = None,
) -> str:
    visible_modules = [module for module in modules if not module.hidden]
    if output_format == "json":
        return json.dumps(
            {
                "user": user.get("login"),
                "modules": {module.name: module.data for module in visible_modules},
            },
            indent=2,
        )
    if output_format == "card":
        from gitfetch.formats import render_card_svg
        return render_card_svg(config, user, visible_modules, document=document)
    if document is None:
        provider = config.get("profile", {}).get("provider", "github")
        instance = config.get("providers", {}).get(provider, {}).get("base_url", "")
        document = build_profile_document(user, modules, provider=provider, instance=instance)
    if output_format == "svg":
        if (config["display"].get("presentation") in {"auto", "modern"}
                and config["display"].get("export_style") != "legacy"):
            from gitfetch.terminal_svg import render_modern_svg
            return render_modern_svg(config, document)
        from gitfetch.formats import render_terminal_svg
        forced = {**config, "_color_force": config.get("_color_force", "on" if config["display"].get("color", True) else "off"),
                  "_skip_terminal_clamp": True}
        text, scheme = _render_visual(forced, document.avatar_reference, document.sections, "ansi")
        return render_terminal_svg(text, config, scheme=scheme)
    if output_format in {"ansi", "plain"} and modern_enabled(config, output_format):
        return _render_modern(config, document, output_format)
    text, _ = _render_visual(config, document.avatar_reference, document.sections, output_format)
    return text


def modern_enabled(config: dict[str, Any], output_format: str) -> bool:
    """Presentation policy is separate from color, collection and export policy."""
    choice = config["display"].get("presentation", "auto")
    if choice != "auto":
        return choice == "modern"
    return output_format == "ansi" and not config.get("_captured_output", False) and sys.stdout.isatty()


def _paint_modern_rows(config: dict[str, Any], rows, output_format: str, *,
                       scheme: EditorPalette | None = None) -> list[str]:
    display = config["display"]
    enabled = color_enabled(config, output_format)
    palette = resolve_colors(display.get("theme", "default"), display.get("colors", {}), scheme=scheme)
    # Descriptive text follows the user's foreground instead of a low-contrast
    # dark theme gray. Only decorative rail dots use the dim palette role.
    text_lines = []
    for row in rows:
        parts = []
        for span in row.spans:
            color = palette[color_role(span.role, row.module)]
            sequence = ""
            if enabled and color.rgb is not None:
                mode = "256" if display.get("avatar_color") == "256" or config.get("_terminal_color") == "256" else "truecolor"
                sequence = _fg(*color.rgb, mode)
            elif enabled and color.terminal_index is not None:
                index = color.terminal_index
                sequence = f"\x1b[{30 + index if index < 8 else 90 + index - 8}m"
            painted = f"{sequence}{span.text}\x1b[00m" if sequence else span.text
            if enabled and display.get("theme") != "mono" and (span.role in {"identity", "heading"}
                    or span.role == "stat" and display.get("visual_preset") == "showcase"):
                painted = f"\x1b[1m{painted}\x1b[0m"
            parts.append(painted)
        text_lines.append("".join(parts))
    return text_lines


def _modern_frame(config: dict[str, Any], document: ProfileDocument, viewport, output_format: str):
    """Allocate once before acquiring a picture or reading a checkout."""
    from gitfetch.artwork.history import HistoryError
    from gitfetch.artwork.portrait import make_portrait
    from gitfetch.layout import AvatarGeometry, Preferences, Row, Span, avatar_may_fit, plan_profile
    from gitfetch.terminal_text import clip_text

    display = config["display"]
    preferences = Preferences.from_config(config)
    reference = config.get("_reference_date") or datetime.now(timezone.utc).date()
    fields = preferences.avatar_source == "fields"
    image = None
    original = None
    if not fields and avatar_may_fit(viewport, preferences) and document.avatar_reference:
        original = _load_avatar(document.avatar_reference)
        if original is not None:
            fit = display.get("export_avatar_fit", "original") if output_format == "svg" else display.get("avatar_fit", "auto")
            image = fit_avatar_image(original, fit)
    geometry = AvatarGeometry(*image.size) if image is not None else None
    plan = plan_profile(document, viewport, preferences, geometry, reference_date=reference)
    if not plan.avatar_width:
        return plan, [], None
    mode = "none" if display.get("theme") == "mono" else _effective_avatar_color(config, output_format)
    if fields:
        try:
            art = make_portrait(config, document.avatar_reference, plan.avatar_width, mode)
            return plan, art.lines(mode), art.scheme
        except HistoryError as error:
            plan = plan_profile(document, viewport, replace(preferences, avatar=False), reference_date=reference)
            if preferences.details and not config.get("_startup"):
                notice = Row((Span(clip_text(f"Fields: {error}", plan.text_width), "notice"),))
                plan = replace(plan, rows=(*plan.rows, notice))
            return plan, [], None
    assert image is not None
    avatar = _render_avatar_image(image, plan.avatar_width, preferences.avatar_style, mode,
                                  display.get("ascii_ramp", "BS#&@$%*!:."))
    return plan, avatar, photo_theme(display, original) if mode != "none" else None


def _render_modern(config: dict[str, Any], document: ProfileDocument, output_format: str) -> str:
    from gitfetch.layout import Viewport

    terminal = shutil.get_terminal_size((80, 24))
    viewport = Viewport(terminal.columns, terminal.lines)
    plan, avatar_lines, scheme = _modern_frame(config, document, viewport, output_format)
    text_lines = _paint_modern_rows(config, plan.rows, output_format, scheme=scheme)
    if avatar_lines and plan.composition == "split":
        output = combine_split(avatar_lines, text_lines)
    elif avatar_lines and plan.composition == "stack":
        output = "\n".join(avatar_lines + ([""] if text_lines else []) + text_lines)
    else:
        output = "\n".join(text_lines)
    return apply_margin(apply_border(output, plan.border), plan.margin)


def _render_visual(
    config: dict[str, Any],
    avatar_reference: str | None,
    visible_modules: Sequence[ModuleResult | PresentationSection],
    output_format: str,
) -> tuple[str, EditorPalette | None]:
    enabled_color = color_enabled(config, output_format)
    scheme = None
    palette = palette_for(config)
    lines = module_lines(visible_modules, enabled_color, palette)
    margin = max(0, int(config["display"].get("margin", 0)))
    border = config["display"].get("border", "none")
    inset = 2 if border != "none" else 0
    result: str | None = None
    if config["display"].get("avatar") and output_format in {"ansi", "plain"}:
        layout = config["display"].get("layout", "split")
        configured_width = int(config["display"]["avatar_width"])
        if config.get("_skip_terminal_clamp"):
            available = configured_width
        else:
            term_cols = shutil.get_terminal_size((configured_width, 24)).columns
            usable_cols = max(0, term_cols - 2 * (margin + inset))
            if layout == "split":
                text_width = max((visible_len(line) for line in lines), default=0)
                available = usable_cols - text_width - SPLIT_GAP
            else:
                available = usable_cols
        avatar = []
        if config["display"].get("avatar_source") == "fields":
            from gitfetch.artwork.history import HistoryError
            from gitfetch.artwork.portrait import make_portrait
            from gitfetch.layout import field_width

            display = config["display"]
            if config.get("_skip_terminal_clamp"):
                available = display.get("svg_columns", 100) - 2 * (margin + inset)
                if layout == "split":
                    available -= max((visible_len(line) for line in lines), default=0) + SPLIT_GAP
                height = display.get("svg_rows", 40)
            else:
                height = shutil.get_terminal_size((80, 24)).lines - 2
            width = field_width(available, height - inset - (len(lines) + 1 if layout == "stack" else 0), configured_width)
            if width:
                mode = _effective_avatar_color(config, output_format)
                try:
                    art = make_portrait(config, avatar_reference, width, mode)
                    avatar, scheme = art.lines(mode), art.scheme
                except HistoryError as error:
                    if display.get("details") and not config.get("_startup"):
                        lines.append(f"Fields: {error}")
        elif available >= MIN_AVATAR_WIDTH:
            avatar, scheme = render_profile_avatar(config["display"], avatar_reference, min(configured_width, available),
                                                   _effective_avatar_color(config, output_format))
        if avatar:
            if scheme:
                lines = module_lines(visible_modules, enabled_color, palette_for(config, scheme))
            if layout == "split":
                result = combine_split(avatar, lines)
            else:
                result = "\n".join(avatar + [""] + lines)
    if result is None:
        result = "\n".join(lines)
    return apply_margin(apply_border(result, border), margin), scheme


def apply_border(text: str, border: str) -> str:
    if border == "none" or not text:
        return text
    lines = text.split("\n")
    widths = [cell_width(line) for line in lines]
    width = max(widths)
    tl, tr, bl, br = "╭╮╰╯" if border == "rounded" else "┌┐└┘"
    rule = "─" * (width + 2)
    body = [f"│ {line}{' ' * (width - cells)} │" for line, cells in zip(lines, widths)]
    return "\n".join([tl + rule + tr, *body, bl + rule + br])


def apply_margin(text: str, margin: int) -> str:
    if margin <= 0:
        return text
    pad = " " * margin
    return "\n".join(pad + line for line in text.split("\n"))


def module_lines(modules: Sequence[ModuleResult | PresentationSection], color_enabled: bool, palette: dict[str, ThemeValue]) -> list[str]:
    lines: list[str] = []
    for module in modules:
        title = sanitize_text(module.title)
        lines.append(colorize(title, palette["title"], color_enabled))
        lines.append(colorize("-" * visible_len(title), palette["dim"], color_enabled))
        for raw in module.lines:
            lines.append(_paint_value_line(raw, color_enabled, palette))
        lines.append("")
    if lines and lines[-1] == "":
        lines.pop()
    return lines


_KEY_VALUE_RE = re.compile(r"^([A-Za-z][\w \-]*?):\s+(.+)$")


def _paint_value_line(line: str, color_enabled: bool, palette: dict[str, ThemeValue]) -> str:
    line = sanitize_text(line)
    if not color_enabled or not line:
        return line
    match = _KEY_VALUE_RE.match(line)
    if match:
        key, value = match.group(1), match.group(2)
        return f"{colorize(key + ':', palette['key'], True)} {colorize(value, palette['value'], True)}"
    return line


def effective_avatar_color(config: dict[str, Any], output_format: str) -> str:
    requested = config["display"].get("avatar_color", "auto")
    if requested == "none" or config["display"].get("theme") == "mono":
        return "none"
    if output_format in {"svg", "card", "png"}:
        if config.get("_color_force") == "off" or not config["display"].get("color", True):
            return "none"
    elif not color_enabled(config, output_format):
        return "none"
    if requested == "auto":
        return config.get("_terminal_color", "truecolor")
    return requested


_effective_avatar_color = effective_avatar_color


def _load_avatar(url: str) -> Image.Image | None:
    return fetch_avatar_image(url)


def render_profile_avatar(display: dict[str, Any], reference: str | None, width: int,
                          mode: str) -> tuple[list[str], EditorPalette | None]:
    """Share the original pixels between the classic portrait and its theme."""
    style, ramp = display.get("avatar_style", "ascii"), display["ascii_ramp"]
    if display.get("theme") != "photo" or mode == "none" or not reference:
        return render_avatar(reference, width=width, style=style, color_mode=mode, ramp=ramp), None
    image = _load_avatar(reference)
    if image is None:
        return [], None
    return _render_avatar_image(image, width, style, mode, ramp), photo_theme(display, image)


def render_avatar(avatar_url: str | None, width: int, style: str, color_mode: str, ramp: str) -> list[str]:
    if not avatar_url or width < 1:
        return []
    img = _load_avatar(avatar_url)
    if img is None:
        return []
    return _render_avatar_image(img, width, style, color_mode, ramp)


def _render_avatar_image(img: Image.Image, width: int, style: str, color_mode: str, ramp: str) -> list[str]:
    source_width, source_height = img.size
    if source_width < 1 or source_height < 1 or width < 1:
        return []
    aspect = source_height / source_width
    # Even a tiny compressed image can have an extreme aspect ratio. Bound
    # legacy/export upscaling as well as decoding, preserving proportions or
    # falling back to text when one column would already exceed the row limit.
    factor = 0.55 if style not in {"halfblock", "braille"} else 0.5
    width = min(width, MAX_TEXT_AVATAR_DIMENSION, math.floor(MAX_TEXT_AVATAR_DIMENSION / (aspect * factor)))
    if width < 1:
        return []
    return render_avatar_cells(img, width, max(1, int(aspect * width * factor)), style, color_mode, ramp)


def render_avatar_cells(img: Image.Image, width: int, rows: int, style: str, color_mode: str, ramp: str,
                        *, dither: bool = False) -> list[str]:
    """Encode a bounded rectangle of cells shared by terminal and card renderers."""
    if not (1 <= width <= MAX_TEXT_AVATAR_DIMENSION and 1 <= rows <= MAX_TEXT_AVATAR_DIMENSION):
        raise ValueError("avatar cell dimensions out of range")
    if style == "halfblock":
        return _render_halfblock(img, width, rows, color_mode)
    if style == "braille":
        return _render_braille(img, width, rows, color_mode, dither=dither)
    return _render_ascii(img, width, rows, color_mode, ramp)


def avatar_to_ascii(avatar_url: str | None, width: int, chars: str) -> list[str]:
    return render_avatar(avatar_url, width, "ascii", "none", chars)


# Ordered alpha coverage approximates transparency without inventing a terminal
# background. Opaque colors (including black) are never keyed out.
_ALPHA_MATRIX = ((0, 8, 2, 10), (12, 4, 14, 6), (3, 11, 1, 9), (15, 7, 13, 5))


def _alpha_visible(alpha: int, x: int, y: int) -> bool:
    return alpha > _ALPHA_MATRIX[y % 4][x % 4] * 16 + 8


def _avatar_samples(img: Image.Image, size: tuple[int, int]) -> Image.Image:
    # Pillow's RGBA resampling uses premultiplied alpha, avoiding dark fringes.
    rgba = img if img.mode == "RGBA" else img.convert("RGBA")
    return rgba.resize(size, Image.Resampling.LANCZOS)


def _render_ascii(img: Image.Image, width: int, target_h: int, color_mode: str, ramp: str) -> list[str]:
    chars = [char for char in iter_graphemes(sanitize_text(ramp)) if cell_width(char) == 1]
    chars = chars or list("BS#&@$%*!:.")
    sampled = _avatar_samples(img, (width, target_h))
    pixels = sampled.get_flattened_data()
    gray = sampled.convert("L").get_flattened_data()
    lines = []
    for row in range(target_h):
        parts = []
        for col in range(width):
            idx = row * width + col
            r, g, b, alpha = pixels[idx]
            if not _alpha_visible(alpha, col, row):
                parts.append(" ")
                continue
            # Preserve the historic luminance direction and every custom ramp.
            ch = chars[min(len(chars) - 1, gray[idx] * len(chars) // 256)]
            parts.append(ch if color_mode == "none" else f"{_fg(r, g, b, color_mode)}{ch}")
        if color_mode != "none":
            parts.append("\x1b[0m")
        lines.append("".join(parts))
    return lines


def _render_halfblock(img: Image.Image, width: int, target_h: int, color_mode: str) -> list[str]:
    pixels = _avatar_samples(img, (width, target_h * 2)).get_flattened_data()
    lines = []
    for row in range(target_h):
        parts = []
        for col in range(width):
            top = pixels[row * 2 * width + col]
            bot = pixels[(row * 2 + 1) * width + col]
            t = _alpha_visible(top[3], col, row * 2)
            b = _alpha_visible(bot[3], col, row * 2 + 1)
            if color_mode == "none":
                t = t and sum(top[:3]) // 3 > 128
                b = b and sum(bot[:3]) // 3 > 128
                parts.append("█" if t and b else "▀" if t else "▄" if b else " ")
            elif t and b:
                parts.append(f"{_fg(top[0], top[1], top[2], color_mode)}{_bg(bot[0], bot[1], bot[2], color_mode)}▀")
            elif t or b:
                color = top if t else bot
                # Restore default background after any preceding opaque cell.
                parts.append(f"\x1b[49m{_fg(color[0], color[1], color[2], color_mode)}" + ("▀" if t else "▄"))
            else:
                parts.append("\x1b[0m ")
        if color_mode != "none":
            parts.append("\x1b[0m")
        lines.append("".join(parts))
    return lines


def _render_braille(img: Image.Image, width: int, target_h: int, color_mode: str, *, dither: bool = False) -> list[str]:
    pixel_w = width * 2
    sampled = _avatar_samples(img, (pixel_w, target_h * 4))
    pixels = sampled.get_flattened_data()
    luminance = sampled.convert("L")
    if dither:
        # Diffuse the error across neighboring dots to preserve shadows in photo prints.
        luminance = luminance.convert("1", dither=Image.Dither.FLOYDSTEINBERG)
    gray = luminance.get_flattened_data()
    lines = []
    for row in range(target_h):
        parts = []
        for col in range(width):
            mask = 0
            colors = []
            opaque = False
            for dx, dy, bit in _BRAILLE_OFFSETS:
                px, py = col * 2 + dx, row * 4 + dy
                idx = py * pixel_w + px
                r, g, b, alpha = pixels[idx]
                opaque = opaque or alpha > 0
                if gray[idx] > 128 and _alpha_visible(alpha, px, py):
                    mask |= bit
                    colors.append((r, g, b))
            ch = chr(0x2800 + mask) if opaque else " "
            if color_mode == "none" or not colors:
                parts.append(ch)
            else:
                # Only lit dots contribute color; transparent RGB is irrelevant.
                r, g, b = (sum(c[i] for c in colors) // len(colors) for i in range(3))
                parts.append(f"{_fg(r, g, b, color_mode)}{ch}")
        if color_mode != "none":
            parts.append("\x1b[0m")
        lines.append("".join(parts))
    return lines


def _fg(r: int, g: int, b: int, mode: str = "truecolor") -> str:
    if mode == "256":
        return f"\x1b[38;5;{_rgb_to_256(r, g, b)}m"
    return f"\x1b[38;2;{r};{g};{b}m"


def _bg(r: int, g: int, b: int, mode: str = "truecolor") -> str:
    if mode == "256":
        return f"\x1b[48;5;{_rgb_to_256(r, g, b)}m"
    return f"\x1b[48;2;{r};{g};{b}m"


def _rgb_to_256(r: int, g: int, b: int) -> int:
    if r == g == b:
        if r < 8:
            return 16
        if r > 248:
            return 231
        return 232 + (r - 8) // 10
    return 16 + 36 * (r // 51) + 6 * (g // 51) + (b // 51)


def combine_split(avatar_lines: list[str], text_lines: list[str]) -> str:
    width = max((visible_len(line) for line in avatar_lines), default=0)
    total_lines = max(len(avatar_lines), len(text_lines))
    output: list[str] = []
    for index in range(total_lines):
        if index < len(avatar_lines):
            line = avatar_lines[index]
            pad = " " * (width - visible_len(line))
        else:
            line = " " * width
            pad = ""
        text = text_lines[index] if index < len(text_lines) else ""
        if text:
            output.append(f"{line}{pad}   {text}")
        else:
            output.append(line + pad)
    return "\n".join(output)
