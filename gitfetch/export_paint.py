"""Two small painters for the same fixed export scene; no semantic decisions."""
import base64
import math
from functools import lru_cache
from io import BytesIO
from itertools import groupby
from xml.sax.saxutils import escape

from PIL import Image, ImageDraw

from gitfetch.artwork.grid import glyph_shapes
from gitfetch.design import HEX_COLOR, MONO_BACKGROUND, MONO_TEXT
from gitfetch.export_design import Drawing, ExportPlan, Picture, Rectangle, Text, dimensions
from gitfetch.export_fonts import FALLBACK_PATH, FONT_PATH, drawable, font, needs_fallback
from gitfetch.terminal_text import sanitize_text


def xml(value: str) -> str:
    return escape(sanitize_text(value), {'"': '&quot;', "'": '&apos;'})


@lru_cache(maxsize=3)
def font_css(family: str = "Gitfetch") -> str:
    path = {"Gitfetch": FONT_PATH, "GitfetchFallback": FALLBACK_PATH}[family]
    try:
        encoded = base64.b64encode(path.read_bytes()).decode("ascii")
    except OSError:
        return ""
    weights = "font-weight:100 800;" if family == "Gitfetch" else ""
    return f"@font-face{{font-family:{family};{weights}src:url(data:font/ttf;base64,{encoded}) format('truetype')}}"


@lru_cache(maxsize=1)
def font_license() -> str:
    notices = []
    for name in ("LICENSE-JetBrainsMono.txt", "LICENSE-DejaVu.txt"):
        try:
            notices.append(FONT_PATH.with_name(name).read_text(encoding="utf-8"))
        except OSError:
            continue
    return "\n".join(notices)


def svg_fonts(*families: str) -> str:
    notice = xml(font_license()).replace("://", "&#58;//")
    css = "".join(font_css(family) for family in families)
    return f'<metadata id="font-license">{notice}</metadata><defs><style>{css}</style></defs>'


def image_uri(image: Image.Image) -> str:
    with BytesIO() as output:
        embedded = image.convert('RGBA')
        embedded.info.clear()
        embedded.save(output, 'PNG')
        return 'data:image/png;base64,' + base64.b64encode(output.getvalue()).decode('ascii')


def ascent(size: int) -> int:
    face = font(size)
    return face.getmetrics()[0] if hasattr(face, 'getmetrics') else size


def validate_scene(plan: ExportPlan) -> None:
    dimensions({'card_width': plan.width, 'card_height': plan.height})
    if ('background' not in plan.colors or len(plan.nodes) > 4096
            or any(not isinstance(value, str) or not HEX_COLOR.fullmatch(value) for value in plan.colors.values())):
        raise ValueError('invalid or excessive export scene')
    for node in plan.nodes:
        if not all(math.isfinite(value) and value >= 0 for value in (node.x, node.y, node.width)):
            raise ValueError('invalid export geometry')
        if node.x+node.width > plan.width+1 or node.y > plan.height:
            raise ValueError('export geometry exceeds canvas')
        if isinstance(node, Text):
            if not 8 <= node.size <= 40 or len(node.text) > 4096 or not HEX_COLOR.fullmatch(node.color):
                raise ValueError('invalid export text')
        elif node.height < 0 or not math.isfinite(node.height) or node.y+node.height > plan.height+1:
            raise ValueError('invalid export geometry')
        elif isinstance(node, Rectangle) and not HEX_COLOR.fullmatch(node.color):
            raise ValueError('invalid export color')
        elif isinstance(node, Picture) and (min(node.image.size) < 1 or node.image.width*node.image.height > 4_194_304):
            raise ValueError('invalid export image')


def _drawing_svg(node: Drawing) -> list[str]:
    """Use cell coordinates, independent of the SVG viewer's font metrics."""
    grid, colors = node.portrait.grid, node.portrait.colors
    palette = ['#{:02x}{:02x}{:02x}'.format(*color) for color in colors]
    scale = node.width / (18 * grid.width)
    ground = palette[0] if colors else MONO_BACKGROUND
    parts = [(f'<g transform="translate({node.x:g} {node.y:g}) scale({scale:g})" '
             'font-family="Gitfetch, JetBrains Mono, monospace" font-size="28" text-anchor="middle">'),
             f'<rect width="{grid.width*18}" height="{grid.height*36}" fill="{ground}"/>']
    for j, row in enumerate(grid.rows):
        x = 0
        if colors:
            for paper, cells in groupby(row, key=lambda c: c.paper):
                width = sum(18 for _ in cells)
                if paper:
                    parts.append(f'<rect x="{x}" y="{36*j}" width="{width}" height="36" fill="{palette[paper]}"/>')
                x += width
        for i, cell in enumerate(row):
            if cell.char != " ":
                ink = palette[cell.ink] if colors else MONO_TEXT
                shapes = glyph_shapes(cell.char)
                if shapes is None:
                    parts.append(f'<text x="{18*i+9}" y="{36*j+28}" fill="{ink}">{xml(cell.char)}</text>')
                else:
                    for dx, dy, w, h, radius in shapes:
                        parts.append(f'<rect x="{18*i+dx}" y="{36*j+dy}" width="{w}" height="{h}" '
                                     f'rx="{radius}" fill="{ink}"/>')
    return [*parts, "</g>"]


def scene_svg(plan: ExportPlan) -> str:
    validate_scene(plan)
    families = ["Gitfetch"]
    if any(isinstance(n, Text) and needs_fallback(n.text) for n in plan.nodes):
        families.append("GitfetchFallback")
    # Fractional advances must survive scaling or the last glyph can hit its clip path.
    parts = [(f'<svg xmlns="http://www.w3.org/2000/svg" width="{plan.width}" height="{plan.height}" '
             f'viewBox="0 0 {plan.width} {plan.height}" text-rendering="geometricPrecision">'),
             svg_fonts(*families),
             ('<defs>'
             f'<clipPath id="canvas"><rect width="{plan.width}" height="{plan.height}"/></clipPath></defs>'),
             f'<rect width="{plan.width}" height="{plan.height}" fill="{plan.colors["background"]}"/>',
             '<g clip-path="url(#canvas)" font-variant-ligatures="none" font-family="Gitfetch, JetBrains Mono, monospace">']
    for index, node in enumerate(plan.nodes):
        if isinstance(node, Text):
            parts.append(f'<defs><clipPath id="text{index}"><rect x="{node.x:g}" y="{node.y:g}" '
                         f'width="{node.width:g}" height="{node.size+7}"/></clipPath></defs>')
            family = 'font-family="GitfetchFallback, DejaVu Sans, sans-serif" ' if needs_fallback(node.text) else ''
            parts.append(f'<text {family}x="{node.x:g}" y="{node.y+ascent(node.size):g}" fill="{node.color}" xml:space="preserve" '
                         f'font-size="{node.size}" clip-path="url(#text{index})" font-weight="{"700" if node.strong else "400"}">{xml(node.text)}</text>')
        elif isinstance(node, Rectangle):
            parts.append(f'<rect x="{node.x:g}" y="{node.y:g}" width="{node.width:g}" height="{node.height:g}" '
                         f'rx="{node.radius:g}" fill="{node.color}"/>')
        elif isinstance(node, Drawing):
            parts.extend(_drawing_svg(node))
        elif isinstance(node, Picture):
            parts.append(f'<image href="{image_uri(node.image)}" x="{node.x}" y="{node.y}" '
                         f'width="{node.width}" height="{node.height}" preserveAspectRatio="xMidYMid meet"/>')
    parts.append('</g></svg>')
    return '\n'.join(parts)


def scene_png(plan: ExportPlan, path) -> None:
    validate_scene(plan)
    canvas = Image.new('RGBA', (plan.width, plan.height), plan.colors['background'])
    draw = ImageDraw.Draw(canvas)
    for node in plan.nodes:
        if isinstance(node, Text):
            face = font(node.size, node.strong, fallback=needs_fallback(node.text))
            text = drawable(node.text, face)
            if hasattr(face, 'getmetrics'):
                draw.text((node.x, node.y+ascent(node.size)), text, font=face, fill=node.color, anchor='ls')
            else:
                draw.text((node.x, node.y), text, font=face, fill=node.color)
        elif isinstance(node, Rectangle):
            draw.rounded_rectangle((node.x, node.y, node.x+node.width, node.y+node.height),
                                   radius=node.radius, fill=node.color)
        elif isinstance(node, (Picture, Drawing)):
            asset = node.image if isinstance(node, Picture) else node.portrait.card_image()
            image = asset.convert('RGBA').resize((max(1, round(node.width)), max(1, round(node.height))),
                                                     Image.Resampling.LANCZOS)
            canvas.alpha_composite(image, (round(node.x), round(node.y)))
    canvas.convert('RGB').save(path, 'PNG')
