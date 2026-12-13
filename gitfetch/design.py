"""Terminal design tokens, independent of ANSI, assets and data collection."""
from __future__ import annotations

import re
from dataclasses import dataclass
from pathlib import Path
from typing import Any, NamedTuple

ThemeValue = int | str

MONO_BACKGROUND = "#111111"
MONO_TEXT = "#eeeeee"

THEMES: dict[str, dict[str, ThemeValue]] = {
    "default":   {"title": 92, "dim": 97, "key": 96, "value": 0, "accent": 93},
    "mono":      {"title": 0,  "dim": 0,  "key": 0,  "value": 0, "accent": 0},
    "solarized": {"title": 33, "dim": 90, "key": 36, "value": 0, "accent": 34},
    "dracula":   {"title": 95, "dim": 90, "key": 96, "value": 0, "accent": 91},
    "gruvbox":   {"title": 33, "dim": 90, "key": 32, "value": 0, "accent": 91},
    "nord":      {"title": 96, "dim": 90, "key": 94, "value": 0, "accent": 36},
}

# Dynamic choices inherit the regular terminal colors when no photo is available.
THEMES["auto"] = THEMES["photo"] = THEMES["default"]


def uses_photo_theme(display: dict[str, Any]) -> bool:
    theme = display.get("theme", "auto")
    return theme == "photo" or (theme == "auto" and display.get("avatar_source") == "fields")


class EditorPalette(NamedTuple):
    background: str
    text: str
    muted: str
    surface: str
    identity: str
    heading: str
    accent: str


DEFAULT_CARD = EditorPalette(
    background="#121719", text="#e6edf3", muted="#a3afac", surface="#30383b",
    identity="#f6f5ef", heading="#e0e4e1", accent="#8bd9b7",
)


def terminal_palette(scheme: EditorPalette) -> dict[str, ThemeValue]:
    return {"title": scheme.identity, "dim": scheme.surface, "key": scheme.heading,
            "value": 0, "accent": scheme.accent}


# Generated once by scripts/build_themes.py. Keep native ANSI choices for
# existing terminal themes and use the concrete palette on known surfaces.
PALETTES: dict[str, EditorPalette] = {}
for _line in (Path(__file__).parent / "assets/themes/palettes.txt").read_text(encoding="ascii").splitlines():
    _name, *_values = _line.split()
    _scheme = PALETTES[_name] = EditorPalette(*_values)
    THEMES.setdefault(_name, terminal_palette(_scheme))


# Modern roles are presentation data, not escape sequences. Zero means the
# terminal foreground; only decorative tracks inherit the theme's dim color.
ROLE_PALETTE = {
    "identity": "title", "heading": "key", "text": "value", "muted": "value",
    "track": "dim", "accent": "accent", "stat": "title", "notice": "accent",
    "handle": "value", "language": "accent", "contribution": "accent", "warning": "accent",
}


def color_role(role: str, module: str) -> str:
    """Resolve chart accents without interpreting text or provider measurements."""
    if role == "accent":
        return {"languages": "language", "contributions": "contribution"}.get(module, role)
    return role


HEX_COLOR = re.compile(r"#[0-9a-fA-F]{6}\Z")


def validate_colors(colors: Any) -> None:
    if not isinstance(colors, dict):
        raise TypeError("display.colors must be a table")
    for role, value in colors.items():
        if role not in ROLE_PALETTE:
            raise ValueError(f"unknown display.colors role: {role!r}")
        if not isinstance(value, str) or not HEX_COLOR.fullmatch(value):
            raise ValueError(f"display.colors.{role} must be a six-digit hexadecimal color")


@dataclass(frozen=True)
class Color:
    """Device-independent RGB or terminal palette index; empty means foreground."""
    rgb: tuple[int, int, int] | None = None
    terminal_index: int | None = None


def resolve_colors(theme: str, overrides: dict[str, str] | None = None, *,
                   scheme: EditorPalette | None = None) -> dict[str, Color]:
    """Resolve semantic roles without changing the global theme catalog."""
    palette = terminal_palette(scheme) if scheme else THEMES.get(theme, THEMES["default"])
    values = {role: palette[key] for role, key in ROLE_PALETTE.items()}
    if theme != "mono":
        custom = overrides or {}
        if "accent" in custom:
            for role in ("language", "contribution", "notice", "warning"):
                values[role] = custom["accent"]
        values.update(custom)
    colors = {}
    for role, value in values.items():
        if isinstance(value, str):
            colors[role] = Color(rgb=(int(value[1:3], 16), int(value[3:5], 16), int(value[5:7], 16)))
        else:
            index = value - 90 + 8 if 90 <= value <= 97 else value - 30 if 30 <= value <= 37 else None
            colors[role] = Color(terminal_index=index)
    return colors


@dataclass(frozen=True)
class VisualPreset:
    avatar_columns: int
    avatar_rows: int
    compact: bool = False
    expressive: bool = False


VISUAL_PRESETS = {
    "balanced": VisualPreset(34, 16),
    "compact": VisualPreset(24, 8, compact=True),
    "showcase": VisualPreset(40, 16, expressive=True),
}
