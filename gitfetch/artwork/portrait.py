"""Cell-based portraits from provider photos and local Git history."""
from __future__ import annotations

from dataclasses import astuple, dataclass
from pathlib import Path
from typing import Any

from PIL import Image, ImageDraw
from wcwidth import iter_graphemes

from gitfetch.artwork.fields import draw
from gitfetch.artwork.grid import Grid, glyph_shapes
from gitfetch.artwork.history import Field, Growth, HistoryError, read_history
from gitfetch.artwork.palette import RGB, Palette, palette, photo_theme, rgb
from gitfetch.design import DEFAULT_CARD, MONO_BACKGROUND, MONO_TEXT, PALETTES, EditorPalette, uses_photo_theme
from gitfetch.export_fonts import font
from gitfetch.images import fetch_avatar_image


@dataclass(frozen=True)
class Portrait:
    grid: Grid
    colors: Palette
    scheme: EditorPalette | None = None

    def lines(self, mode: str) -> list[str]:
        if not self.colors:
            return self.grid.plain()
        from gitfetch.render import _bg, _fg
        foreground = [_fg(*rgb, mode) for rgb in self.colors]
        background = [_bg(*rgb, mode) for rgb in self.colors]
        result = []
        for row in self.grid.rows:
            parts = []
            ink = paper = -1
            for cell in row:
                if ink != cell.ink:
                    ink = cell.ink
                    parts.append(foreground[ink])
                if paper != cell.paper:
                    paper = cell.paper
                    parts.append(background[paper])
                parts.append(cell.char)
            result.append("".join(parts) + "\x1b[0m")
        return result

    def card_image(self) -> Image.Image:
        """Draw the same cells on a square canvas for both card painters."""
        edge = self.grid.width * 18
        image = Image.new("RGB", (edge, edge), self.colors[0] if self.colors else MONO_BACKGROUND)
        painter = ImageDraw.Draw(image)
        face = font(28)
        for j, row in enumerate(self.grid.rows):
            for i, cell in enumerate(row):
                x, y = i * 18, j * 36
                if self.colors and cell.paper:
                    painter.rectangle((x, y, x + 17, y + 35), fill=self.colors[cell.paper])
                if cell.char != " ":
                    ink = self.colors[cell.ink] if self.colors else MONO_TEXT
                    shapes = glyph_shapes(cell.char)
                    if shapes is None:
                        painter.text((x + 9, y + 18), cell.char, fill=ink, font=face, anchor="mm")
                    else:
                        for dx, dy, w, h, radius in shapes:
                            box = (x + dx, y + dy, x + dx + w - 1, y + dy + h - 1)
                            painter.rounded_rectangle(box, radius=radius, fill=ink)
        return image


def _glyph_ink(color: RGB, light_background: bool) -> RGB:
    # Sparse glyphs need more contrast than solid blocks. Keep the hue and
    # move dark tones off dark paper, or bright tones off light paper.
    r, g, b = color
    light = .2126 * r + .7152 * g + .0722 * b
    shift = round(((0 if light_background else 255) - light) / 3)

    def channel(value: int) -> int:
        return max(0, min(255, value + shift))

    return channel(r), channel(g), channel(b)


def photo_cells(image: Image.Image, columns: int, display: dict[str, Any], colors: dict[str, str]) -> Portrait:
    """Fit the image inside a square print using the terminal cell encoders."""
    from gitfetch.formats import _ansi_segments
    from gitfetch.render import render_avatar_cells

    grid = Grid(columns)
    edge = max(image.size)
    width = max(1, round(image.width * grid.width / edge))
    height = max(1, round(image.height * grid.height / edge))
    mode = "none" if display.get("theme") == "mono" else display.get("avatar_color", "auto")
    style = display["export_avatar_style"]
    lines = render_avatar_cells(image, width, height, style, mode, display.get("ascii_ramp", "BS#&@$%*!:."),
                                dither=True)
    indices: dict[str, int] = {}
    for row, line in enumerate(lines):
        x, y = (grid.width - width) // 2, (grid.height - height) // 2 + row
        for chunk, fg, bg in _ansi_segments(line):
            ink = indices.setdefault(fg or colors["text"], len(indices) + 1)
            paper = indices.setdefault(bg, len(indices) + 1) if bg else 0
            for char in iter_graphemes(chunk):
                grid.put(x, y, char, ink, paper)
                x += 1
    background = rgb(colors["background"])
    inks = tuple(rgb(c) for c in indices)
    if style != "halfblock" and mode in {"auto", "truecolor"}:
        light_background = sum(background) > 3 * 127
        inks = tuple(_glyph_ink(c, light_background) for c in inks)
    return Portrait(grid, (background, *inks))


def _source(config: dict[str, Any], repository: str) -> Field:
    binding = config.get("_field_cache")
    if not binding:
        return read_history(repository)
    cache, profile, startup = binding
    try:
        checkout = Path(repository).expanduser().absolute()
    except (OSError, RuntimeError) as exc:
        raise HistoryError("Cannot open the checkout.") from exc
    key = f"fields-v1:{profile}:{checkout}"
    if startup:
        rows = cache.get(key, allow_expired=True)
        if not isinstance(rows, list) or not 65 <= len(rows) <= 320:
            raise HistoryError("No cached Fields portrait.")
        records = []
        for row in rows:
            if (not isinstance(row, list) or len(row) != 8 or not all(type(v) is int and -1 <= v < 2**63 for v in row)
                    or not 0 <= row[0] < 64 or not 0 <= row[3] <= 64 or row[4] not in (-1, 0, 1)
                    or min(row[1], row[2], *row[5:]) < 0):
                raise HistoryError("Invalid cached Fields portrait.")
            records.append(Growth(*row))
        return Field(records[:64], records[64:], 0)
    source = read_history(repository)
    # The largest canopy uses 64 × 32 / 8 tips. Cache only numeric growth
    # records, so another terminal size or design can reuse the same checkout.
    tips = sorted(source.files, key=lambda f: -f.visits)[:256]
    try:
        cache.set(key, [astuple(item) for item in source.board + tips])
    except OSError:
        pass
    return source


def make_portrait(config: dict[str, Any], reference: str | None, width: int, mode: str) -> Portrait:
    settings = config.get("artwork", {})
    display = config["display"]
    source = _source(config, settings.get("repository", ""))
    grid = draw(source, settings.get("fields", "type-map"), width)
    if mode == "none" or display.get("theme") == "mono":
        return Portrait(grid, ())
    scheme = PALETTES.get(display.get("theme", "auto"))
    if reference and uses_photo_theme(display):
        scheme = photo_theme(display, fetch_avatar_image(reference))
    scheme = scheme or DEFAULT_CARD
    return Portrait(grid, palette(display, scheme), scheme)
