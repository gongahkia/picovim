"""Deterministic modern terminal SVG: semantic rows plus existing avatar encoder."""

from gitfetch.design import HEX_COLOR, color_role
from gitfetch.export_design import export_colors
from gitfetch.export_paint import svg_fonts, xml
from gitfetch.layout import Viewport
from gitfetch.terminal_text import cell_width, clip_text


def render_modern_svg(config, document):
    from gitfetch.formats import _ansi_segments
    from gitfetch.render import _modern_frame

    display = config['display']
    columns, rows = display.get('svg_columns', 100), display.get('svg_rows', 40)
    if not isinstance(columns, int) or not isinstance(rows, int) or not 20 <= columns <= 240 or not 2 <= rows <= 160:
        raise ValueError('SVG viewport requires 20–240 columns and 2–160 rows')
    plan, avatar, scheme = _modern_frame(config, document, Viewport(columns, rows), "svg")
    colors = export_colors(display, card=True, scheme=scheme)
    background = display.get("svg_background", colors["background"])
    foreground = display.get("svg_foreground", colors["text"])
    if not HEX_COLOR.fullmatch(str(background)) or not HEX_COLOR.fullmatch(str(foreground)):
        raise ValueError("invalid SVG color")
    family = display.get("svg_font_family", "Gitfetch, JetBrains Mono, monospace")
    frame = int(plan.border != "none")
    height_rows = min(160, plan.height)
    content_rows = height_rows - int(plan.height > 160) - 2*frame
    left, baseline = 16+plan.margin*8+16*frame, 28+16*frame
    width, height = columns*8+32, height_rows*16+32
    parts = [(f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" '
             f'viewBox="0 0 {width} {height}" font-family="{xml(family)}" font-size="13.33" '
             'font-variant-ligatures="none" text-rendering="geometricPrecision">'),
             svg_fonts("Gitfetch") if "Gitfetch" in family else "",
             f'<rect width="{width}" height="{height}" fill="{xml(background)}"/>']
    colorful = config.get("_color_force") != "off" and display.get("color", True)
    if frame:
        stroke = colors["muted"] if colorful else foreground
        radius = 9 if plan.border == "rounded" else 0
        parts.append(f'<rect x="{left-12}" y="24" width="{width-2*(left-12)}" height="{height-48}" '
                     f'rx="{radius}" fill="none" stroke="{stroke}"/>')

    def text(value, x, y, fill, strong=False):
        if not value or y >= height-8:
            return
        parts.append(f'<text x="{x:g}" y="{y:g}" fill="{xml(fill)}" font-weight="{"600" if strong else "400"}" '
                     f'textLength="{cell_width(value)*8}" lengthAdjust="spacingAndGlyphs" xml:space="preserve">{xml(value)}</text>')

    for index, line in enumerate(avatar[:content_rows]):
        x, y = left, baseline+index*16
        for chunk, fg, bg in _ansi_segments(line):
            cells = cell_width(chunk)
            if bg:
                parts.append(f'<rect x="{x}" y="{y-12}" width="{cells*8}" height="16" fill="{bg}"/>')
            text(chunk, x, y, fg or foreground)
            x += cells*8
    text_x = left + (plan.avatar_width+3 if avatar and plan.composition == 'split' else 0)*8
    offset = plan.avatar_rows+1 if avatar and plan.composition == 'stack' else 0
    for index, row in enumerate(plan.rows[:max(0, content_rows-offset)]):
        x, y = text_x, baseline+(index+offset)*16
        for span in row.spans:
            role = color_role(span.role, row.module)
            fill = colors[role] if colorful else foreground
            if role == "text":
                fill = foreground
            text(span.text, x, y, fill, span.role in {'identity', 'heading'} and display.get('theme') != 'mono')
            x += cell_width(span.text)*8
    if plan.height > 160:
        notice = clip_text('More selected content omitted', max(1, columns-2*plan.margin-4*frame))
        text(notice, left, baseline+content_rows*16, colors['notice'] if colorful else foreground)
    parts.append('</svg>')
    return '\n'.join(parts)
