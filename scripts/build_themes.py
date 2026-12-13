"""Regenerate Gitfetch's small offline palette index from a local checkout.

python scripts/build_themes.py /path/to/tinted-theming/schemes
Source: https://github.com/tinted-theming/schemes/tree/6f92e2d42f1ecff784a7a7b2e1dc9da00a97b8b6
"""
from __future__ import annotations

import re
import shutil
import sys
from pathlib import Path

TARGET = Path(__file__).resolve().parents[1] / "gitfetch" / "assets" / "themes"

# Gitfetch's existing palettes and additional editor-inspired selections.
# Background, text, secondary text, surface, identity, headings, accent.
EDITOR = {
    "one-dark":          "282c34 abb2bf 929baa 3e4451 61afef c678dd 98c379",
    "dracula":           "282a36 f8f8f2 b1b7d3 44475a bd93f9 8be9fd ff79c6",
    "tokyonight":        "1a1b26 c0caf5 959cbd 292e42 7dcfff bb9af7 9ece6a",
    "catppuccin-mocha":  "1e1e2e cdd6f4 a6adc8 313244 cba6f7 89b4fa f5c2e7",
    "catppuccin-latte":  "eff1f5 4c4f69 5c5f77 dce0e8 8839ef 1e66f5 ea76cb",
    "catppuccin-macchiato": "24273a cad3f5 a5adcb 363a4f c6a0f6 8aadf4 f5bde6",
    "catppuccin-frappe": "303446 c6d0f5 a5adce 414559 ca9ee6 8caaee f4b8e4",
    "everforest":        "2d353b d3c6aa 9da9a0 475258 a7c080 d699b6 e67e80",
    "material":          "263238 eeffff b0bec5 37474f 82aaff c792ea ffcb6b",
    "rose-pine":         "191724 e0def4 908caa 403d52 ebbcba c4a7e7 f6c177",
    "monokai":           "272822 f8f8f2 a7a79e 49483e a6e22e 66d9ef f92672",
    "ayu":               "0b0e14 bfbdb6 8a9199 253340 ffcc66 5ccfe6 ffa759",
    "gruvbox":           "282828 ebdbb2 a89984 504945 fabd2f b8bb26 fb4934",
    "nord":              "2e3440 e5e9f0 a5b3c6 434c5e 88c0d0 81a1c1 a3be8c",
    "solarized":         "002b36 93a1a1 839496 073642 b58900 2aa198 268bd2",
    "night-owl":         "011627 d6deeb 8da9c4 1d3b53 82aaff c792ea 22da6e",
    "synthwave-84":      "262335 f9f9f9 b6b1c9 443d5a 03edf9 ff7edb 72f1b8",
    "vscode-dark":       "1f1f1f cccccc 9d9d9d 37373d 4daafc c586c0 4ec9b0",
    "vscode-light":      "ffffff 3b3b3b 616161 e5ebf1 005fb8 af00db 098658",
    "vscode-dark-plus":  "1e1e1e d4d4d4 a4a4a4 343434 569cd6 dcdcaa 4ec9b0",
    "vscode-light-plus": "ffffff 000000 616161 e5ebf1 0000ff 795e26 008000",
}


def luminance(color: str) -> float:
    def linear(channel: float) -> float:
        return channel / 12.92 if channel <= .04045 else ((channel + .055) / 1.055) ** 2.4

    r, g, b = (linear(v / 255) for v in bytes.fromhex(color))
    return .2126*r + .7152*g + .0722*b


def readable(color: str, background: str) -> str:
    """Move only low-contrast text toward the nearer readable end of its ramp."""
    surface = luminance(background) + .05
    end = 255 if 1.05 / surface >= surface / .05 else 0
    for step in range(101):
        sample = bytes(round(v + (end - v) * step / 100) for v in bytes.fromhex(color)).hex()
        ratio = (luminance(sample) + .05) / surface
        if max(ratio, 1 / ratio) >= 4.5:
            return sample
    raise ValueError(color)


def track(color: str, background: str, foreground: str) -> str:
    # Some schemes use a high-contrast selection color. A rail shares its
    # background with both small ASCII strokes and the filled part of a bar.
    base = luminance(background) + .05
    ratio = (luminance(color) + .05) / base
    if 1.18 <= max(ratio, 1 / ratio) <= 1.48:
        return color
    start, end = bytes.fromhex(background), bytes.fromhex(foreground)
    for step in range(1, 101):
        sample = bytes(round(a + (b - a)*step/100) for a, b in zip(start, end)).hex()
        ratio = (luminance(sample) + .05) / base
        if max(ratio, 1 / ratio) >= 1.3:
            return sample
    raise ValueError(color)


def palette(raw: str) -> str:
    bg, fg, muted, surface, title, heading, accent = raw.lower().split()
    fg = readable(fg, bg)
    colors = [bg, fg, readable(muted, bg), track(surface, bg, fg),
              readable(title, bg), readable(heading, bg), readable(accent, bg)]
    return " ".join("#" + value for value in colors)


def build(source: Path) -> None:
    schemes = {name: palette(raw) for name, raw in EDITOR.items()}
    variants = {}
    for system in ("base16", "base24"):
        # Preserve existing editor names, then prefer Base16 for short names.
        for path in sorted((source / system).glob("*.y*ml")):
            values = dict(re.findall(r'''(?m)^\s*base(0[0-9A-F]):\s*["']?#([a-fA-F0-9]{6})''',
                                     path.read_text(encoding="utf-8")))
            if len(values) != 16 or not re.fullmatch("[a-z0-9-]+", path.stem):
                raise ValueError(path)
            colors = palette(" ".join(values["0" + key] for key in "0542DEB"))
            if path.stem in schemes:
                variants[f"{system}-{path.stem}"] = colors
            else:
                schemes[path.stem] = colors
    # Keep variants only when they give the user a different rendered palette.
    seen = set(schemes.values())
    for name, colors in variants.items():
        if colors not in seen:
            schemes[name] = colors
            seen.add(colors)
    schemes["github-light"] = schemes["github"]
    schemes["tokyo-night"] = schemes["tokyonight"]
    schemes["one-dark-pro"] = schemes["one-dark"]
    lines = [f"{name} {colors}" for name, colors in sorted(schemes.items())]
    shutil.copyfile(source / "LICENSE", TARGET / "LICENSE-Tinted.txt")
    (TARGET / "palettes.txt").write_text("\n".join(lines) + "\n", encoding="ascii")


if __name__ == "__main__":
    build(Path(sys.argv[1]))
