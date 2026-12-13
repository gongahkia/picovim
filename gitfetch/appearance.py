"""Appearance settings shared by profile renderers and portable TOML styles."""
from __future__ import annotations

import copy
import tomllib
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from gitfetch.terminal_text import cell_width, sanitize_text

PERSONAL_FIELDS = ("active_days", "busiest_weekday", "longest_streak")
FACT_LABELS = {
    "public_repos": "Public repos", "followers": "Followers", "following": "Following", "public_gists": "Gists",
    "active_days": "Active days", "busiest_weekday": "Busiest weekday", "longest_streak": "Longest streak",
}
_ICONS = {
    "public_repos": "\uf401", "followers": "\uf0c0", "following": "\uf234", "public_gists": "\uf121",
    "active_days": "\uf073", "busiest_weekday": "\uf201", "longest_streak": "\uf06d",
}
GRAPH_STYLES = {"blocks": "▁▂▃▄▅▆▇█", "dots": "∙∙∘∘○○●●", "braille": "⡀⣀⣄⣤⣦⣶⣷⣿"}
_DISPLAY_KEYS = (
    "theme", "visual_preset", "layout", "colors", "labels", "separator", "label_align", "border", "icons",
    "card_palette", "svg_background", "svg_foreground",
)


@dataclass(frozen=True)
class FactStyle:
    labels: tuple[tuple[str, str], ...] = ()
    separator: str = ""
    align: str = "left"
    icons: bool = False

    @classmethod
    def from_display(cls, display: dict[str, Any]) -> FactStyle:
        return cls(tuple(display.get("labels", {}).items()), display.get("separator", ""),
                   display.get("label_align", "left"), display.get("icons") == "nerd")

    def active(self, keys) -> bool:
        return bool(self.separator or self.icons or self.align == "right" or any(k in keys for k, _ in self.labels))

    def lines(self, values: dict[str, str]) -> list[str]:
        labels = {**FACT_LABELS, **dict(self.labels)}
        width = max((cell_width(labels[key]) for key in values), default=0)
        result = []
        for key, value in values.items():
            label = labels[key]
            pad = " " * (width - cell_width(label))
            label = pad + label if self.align == "right" else label + pad
            prefix = _ICONS[key] + "  " if self.icons else ""
            result.append(f"{prefix}{label}{self.separator or '  '}{value}")
        return result


def validate_appearance(display: dict[str, Any]) -> None:
    for key, choices in (("border", ("none", "single", "rounded")), ("icons", ("none", "nerd")),
                         ("label_align", ("left", "right"))):
        if key in display and display[key] not in choices:
            raise ValueError(f"display.{key} must be one of: {', '.join(choices)}")
    separator = display.get("separator", "")
    if sanitize_text(separator) != separator or len(separator) > 16 or cell_width(separator) > 8:
        raise ValueError("display.separator must be printable and at most eight columns wide")
    for key, label in display.get("labels", {}).items():
        if key not in FACT_LABELS:
            raise ValueError(f"unknown display.labels key: {key!r}")
        if (not isinstance(label, str) or not label.strip() or len(label) > 80 or cell_width(label) > 32
                or sanitize_text(label) != label):
            raise ValueError(f"display.labels.{key} must be printable and at most 32 columns wide")


def export_style(config: dict[str, Any]) -> dict[str, Any]:
    """Never include profiles, provider URLs, plugins, paths or data selection."""
    display = config["display"]
    return {
        "display": {key: copy.deepcopy(display[key]) for key in _DISPLAY_KEYS if key in display},
        "modules": {"contributions": {"style": config["modules"]["contributions"].get("style", "blocks")}},
    }


def apply_style(config: dict[str, Any], path: Path) -> None:
    from gitfetch.config import ConfigError, normalize_config

    try:
        with path.open("rb") as source:
            data = source.read(65537)
        if len(data) > 65536:
            raise ConfigError("style files may not exceed 64 KiB")
        style = tomllib.loads(data.decode("utf-8"))
    except (OSError, UnicodeError, tomllib.TOMLDecodeError) as exc:
        raise ConfigError(f"cannot read style at {path}: {exc}") from exc
    display = style.get("display", {})
    modules = style.get("modules", {})
    if (not style or set(style) - {"display", "modules"} or not isinstance(display, dict)
            or set(display) - set(_DISPLAY_KEYS) - {"palette"} or not isinstance(modules, dict)
            or set(modules) - {"contributions"} or not isinstance(modules.get("contributions", {}), dict)
            or set(modules.get("contributions", {})) - {"style"}):
        raise ConfigError("style contains unsupported settings; use 'gitfetch config export-style' as a template")
    # Validate the complete candidate before committing even a partial change.
    candidate = copy.deepcopy(config)
    candidate["display"].update(display)
    candidate["modules"]["contributions"].update(modules.get("contributions", {}))
    normalize_config(candidate)
    config.update(candidate)
