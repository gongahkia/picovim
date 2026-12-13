"""Focused card scene and shared semantic layout; no output, requests or probes."""
from __future__ import annotations

from dataclasses import dataclass, replace
from datetime import date
from typing import Any

from PIL import Image

from gitfetch.artwork.palette import photo_theme
from gitfetch.artwork.portrait import Portrait, photo_cells
from gitfetch.design import (
    DEFAULT_CARD,
    HEX_COLOR,
    MONO_BACKGROUND,
    MONO_TEXT,
    PALETTES,
    EditorPalette,
    resolve_colors,
    validate_colors,
)
from gitfetch.export_fonts import clip, length, wrap
from gitfetch.images import fit_avatar_image
from gitfetch.layout import card_columns
from gitfetch.presentation import (
    ContributionActivity,
    LanguageDistribution,
    MetricGroup,
    ProfileDocument,
    ProfileIdentity,
    RecentActivity,
    RepositoryList,
)
from gitfetch.terminal_text import sanitize_text

# Concrete fallbacks for terminal palette entries; role resolution stays in T06A.
SYSTEM_COLORS = ('#000000', '#cc0000', '#4e9a06', '#c4a000', '#3465a4', '#75507b', '#06989a', '#d3d7cf',
                 '#555753', '#ef2929', '#8ae234', '#fce94f', '#729fcf', '#ad7fa8', '#34e2e2', '#eeeeec')


@dataclass(frozen=True)
class Text:
    x: float
    y: float  # top of a line box; both backends use the same font ascent
    text: str
    size: int
    color: str
    width: float
    strong: bool = False


@dataclass(frozen=True)
class Rectangle:
    x: float
    y: float
    width: float
    height: float
    color: str
    radius: float = 0


@dataclass(frozen=True)
class Picture:
    x: float
    y: float
    width: float
    height: float
    image: Image.Image


@dataclass(frozen=True)
class Drawing:
    x: float
    y: float
    width: float
    height: float
    portrait: Portrait


@dataclass(frozen=True)
class ExportPlan:
    width: int
    height: int
    colors: dict[str, str]
    nodes: tuple[Text | Rectangle | Picture | Drawing, ...]
    condensed: bool


def dimensions(display: dict[str, Any]) -> tuple[int, int]:
    width, height = display.get('card_width', 720), display.get('card_height', 360)
    if (isinstance(width, bool) or isinstance(height, bool) or not isinstance(width, int) or not isinstance(height, int)
            or not 128 <= width <= 4096 or not 96 <= height <= 4096 or width * height > 8_000_000):
        raise ValueError('card dimensions require 128–4096 × 96–4096 pixels, at most 8 million pixels')
    return width, height


def export_colors(display: dict[str, Any], *, card: bool = False, scheme: EditorPalette | None = None) -> dict[str, str]:
    overrides = display.get('colors', {})
    validate_colors(overrides)
    theme = display.get('theme', 'auto')
    foreground = DEFAULT_CARD.text
    if theme in ('auto', 'photo'):
        theme = 'default'
    else:
        scheme = PALETTES.get(theme)
    if card and theme == 'default' and scheme is None:
        scheme = DEFAULT_CARD
    defaults: dict[str, str] = {}
    if scheme:
        foreground = scheme.text
        defaults.update(text=scheme.text, muted=scheme.muted, handle=scheme.muted, stat=scheme.text,
                        identity=scheme.identity, heading=scheme.heading, track=scheme.surface, accent=scheme.accent)
        if scheme is DEFAULT_CARD:
            defaults.update(stat=scheme.identity, handle='#9edac2', notice=scheme.muted, warning='#e0ba81')
    if 'accent' in overrides:
        defaults = {key: value for key, value in defaults.items() if key not in {'notice', 'warning'}}
    colors = {}
    for role, color in resolve_colors(theme, {**defaults, **overrides}).items():
        colors[role] = ('#{:02x}{:02x}{:02x}'.format(*color.rgb) if color.rgb is not None else
                        SYSTEM_COLORS[color.terminal_index] if color.terminal_index is not None else foreground)
    colors['background'] = scheme.background if scheme else '#0d1117'
    colors['surface'] = scheme.surface if scheme else DEFAULT_CARD.surface
    # Existing custom card surfaces/foreground remain usable. Semantic overrides
    # have priority over the corresponding old palette keys.
    legacy = display.get('card_palette', {})
    if not isinstance(legacy, dict) or any(k not in {'background', 'surface', 'border', 'text', 'muted', 'accent', 'good', 'warning'}
                                          or not isinstance(v, str) or not HEX_COLOR.fullmatch(v) for k, v in legacy.items()):
        raise ValueError('card_palette requires known keys and six-digit hexadecimal colors')
    protected = set(overrides)
    if 'accent' in protected:
        protected.update({'language', 'contribution', 'notice', 'warning'})
    inherited = {'text': ('text', 'identity', 'stat'), 'muted': ('muted',),
                 'accent': ('accent', 'handle', 'language', 'contribution'),
                 'warning': ('warning', 'notice'), 'good': ('contribution',)}
    for key, value in legacy.items():
        for role in inherited.get(key, (key,)):
            if role not in protected:
                colors[role] = value
    if theme == 'mono':
        colors = {key: (MONO_BACKGROUND if key == 'background' else '#333333' if key == 'surface' else MONO_TEXT)
                  for key in colors}
    return colors


def measurement_text(measurement) -> str:
    if measurement.availability != 'available' or measurement.value is None:
        return 'authentication required' if measurement.availability == 'auth_required' else (
            measurement.availability if measurement.availability != 'available' else 'unavailable')
    return f'{measurement.value:,g}' if isinstance(measurement.value, float) else f'{measurement.value:,}'


def coverage_text(measurement) -> str:
    parts = [measurement.coverage + ' coverage']
    if measurement.sample_size is not None:
        count = str(measurement.sample_size)
        if measurement.eligible_repositories is not None:
            count += '/' + str(measurement.eligible_repositories)
        parts.append(count + ' selected repos')
    if measurement.failed:
        parts.append(str(measurement.failed) + ' failed')
    if measurement.missing:
        parts.append(str(measurement.missing) + ' missing')
    return ' · '.join(parts)


def _portrait_node(source: Image.Image | Portrait, x: float, y: float, edge: int) -> Picture | Drawing:
    if isinstance(source, Portrait):
        return Drawing(x, y, edge, edge, source)
    # Contain the entire source, including intentional transparent padding.
    scale = edge / max(source.size)
    w, h = source.width * scale, source.height * scale
    return Picture(x + (edge - w) / 2, y + (edge - h) / 2, w, h, source)


class _Builder:
    def __init__(self, display: dict[str, Any], image: Image.Image | Portrait | None, *,
                 colors: dict[str, str] | None = None) -> None:
        self.width, self.height = dimensions(display)
        self.colors = export_colors(display, card=True) if colors is None else colors
        self.preset = display.get('visual_preset', 'balanced')
        if self.preset not in {'balanced', 'compact', 'showcase'}:
            raise ValueError('invalid visual preset')
        self.small = self.width < 500 or self.height < 240
        self.pad = 16 if self.small or self.preset == 'compact' else 24 if self.height <= 360 else 28
        self.body = 11 if self.small else 12 if self.preset == 'compact' else 13 if self.height <= 360 else 14
        self.gap = 7 if self.preset == 'compact' else 10 if self.height <= 360 else 12
        self.bottom = self.height - self.pad - 24
        self.y = float(self.pad)
        self.nodes: list[Text | Rectangle | Picture | Drawing] = []
        self.condensed = False
        self.image = image

    def text(self, text, *, role='text', size=None, x=None, width=None, strong=False):
        size = size or self.body
        x = self.pad if x is None else x
        width = self.width - self.pad - x if width is None else width
        safe = sanitize_text(text[:4096])
        fitted = clip(safe, width, size, strong)
        self.condensed |= fitted != safe
        self.nodes.append(Text(x, self.y, fitted, size, self.colors[role], width, strong))

    def line(self, text, role='text', size=None):
        size = size or self.body
        if self.y + size + 6 > self.bottom:
            self.condensed = True
            return False
        self.text(text, role=role, size=size, strong=role == "heading")
        self.y += size + 6
        return True

    def paragraph(self, text, *, role='text', limit=2, x=None, width=None, size=None):
        size = size or self.body
        width = self.width - 2*self.pad if width is None else width
        lines, shortened = wrap(text, width, size, limit)
        self.condensed |= shortened
        for line in lines:
            if self.y + size + 6 > self.bottom:
                self.condensed = True
                break
            self.text(line, role=role, size=size, x=x, width=width)
            self.y += size + 6

    def header(self, name, handle, biography='', metadata=''):
        start = self.y
        preferred, maximum, fraction = {'balanced': (104, 136, .30), 'compact': (80, 112, .28),
                                        'showcase': (120, 168, .32)}[self.preset]
        width_fraction = .19 if self.preset == 'showcase' else .14 if self.preset == 'compact' else .15
        avatar = min(maximum, max(preferred, int(self.width*width_fraction)), int(self.height*fraction))
        avatar = min(avatar, max(0, int(self.bottom - self.y - 30)))
        x = self.pad
        if self.image is not None and avatar >= 32 and self.width >= 300:
            self.nodes.append(_portrait_node(self.image, x, self.y, avatar))
            x += avatar + self.gap
        else:
            avatar = 0
        width = self.width - self.pad - x
        title_size = 16 if self.small else 21 if self.preset == 'compact' else 34 if self.preset == 'showcase' else 29
        if avatar and not biography and not metadata:
            self.y += max(0, (avatar - title_size - self.body - 11) // 2)
        self.text(name, role='identity', size=title_size, x=x, width=width, strong=True)
        self.y += title_size + 5
        if self.y+self.body+6 <= self.bottom:
            self.text(handle, role='handle', x=x, width=width)
            self.y += self.body + 6
        if biography and not self.small:
            self.paragraph(biography, role='text', limit=1 if self.height <= 360 or self.preset == 'compact' else 2,
                           x=x, width=width)
        elif biography:
            self.condensed = True
        if metadata and not self.small:
            self.paragraph(metadata, role='muted', limit=1, x=x, width=width, size=max(10, self.body-1))
        elif metadata:
            self.condensed = True
        self.y = max(self.y, start+avatar) + self.gap

    def finish(self):
        return ExportPlan(self.width, self.height, self.colors, tuple(self.nodes), self.condensed)


def plan_profile_card(document: ProfileDocument, display: dict[str, Any], image: Image.Image | None = None,
                      *, reference_date: date, artwork: Portrait | None = None) -> ExportPlan:
    """One semantic/layout decision stream for SVG and PNG; font metrics are local."""
    width, height = dimensions(display)
    scheme = artwork.scheme if artwork else photo_theme(display, image)
    colors = export_colors(display, card=True, scheme=scheme)
    split = width >= 560 and height >= 280 and display.get("layout", "split") == "split"
    limit = display.get("avatar_width", 100)
    columns = artwork.grid.width if artwork else card_columns(width, height, limit) or 32
    portrait: Image.Image | Portrait | None = artwork
    if artwork is None and image is not None and display.get("avatar", True):
        fit = display.get("export_avatar_fit", "auto")
        portrait = fit_avatar_image(image, "original" if fit == "auto" and not split else fit)
        style = display.get("export_avatar_style", "original")
        if style != "original":
            # Extra samples give small features definition without shifting the profile column.
            samples = max(columns, 64 if style == "halfblock" else 48) if split else columns
            portrait = photo_cells(portrait, max(2, min(samples, limit) // 2 * 2), display, colors)
    if split and portrait is not None:
        return _split_card(document, display, portrait, colors, columns)
    builder = _Builder(display, portrait, colors=colors)
    builder.bottom = height - builder.pad
    identity = document.identity
    name, handle = _identity_lines(document)
    metadata = ' · '.join(v for v in (identity.location, identity.company, identity.website) if v) if identity else ''
    builder.header(name or 'Profile', handle, identity.biography or '' if identity else '', metadata)
    sections = [s for s in document.sections if not isinstance(s.content, ProfileIdentity)]
    if (identity and width >= 560 and height >= 300 and sections and sections[0].name == "stats"
            and isinstance(sections[0].content, MetricGroup)
            and all(m.measurement.availability == "available" for m in sections[0].content.metrics)
            and _profile_totals(builder, sections[0].content, display)):
        sections = sections[1:]
    if (len(sections) == 1 and isinstance(sections[0].content, LanguageDistribution)
            and sections[0].content.selected and sections[0].content.measurement.availability == "available"
            and not display.get("details") and width >= 500 and builder.bottom - builder.y >= 60):
        _language_list(builder, sections[0].content, roomy=True)
    else:
        _flow_sections(builder, display, sections, _draw_section,
                       first_wide=bool(sections and isinstance(sections[0].content, MetricGroup)))
    builder.condensed |= len(sections) > 128
    return builder.finish()


def _split_card(document: ProfileDocument, display: dict[str, Any], portrait: Portrait | Image.Image,
                colors: dict[str, str], columns: int) -> ExportPlan:
    """Keep a square print and the profile on the same baseline at normal card sizes."""
    builder = _Builder(display, None, colors=colors)
    width, height = builder.width, builder.height
    pad = builder.pad
    dim = display.get("colors", {}).get("track", colors["muted"])
    swatches = [colors["surface"], dim, colors["heading"], colors["identity"], colors["accent"]]
    if display.get("theme") == "mono" or isinstance(portrait, Portrait) and not portrait.colors:
        swatches = []
    footer = 28 if swatches else 0
    edge = min(height - 2 * pad - footer, int(width * .41), width - 3 * pad - 256)
    edge -= edge % (columns // 2)
    top = (height - edge - footer) // 2
    offset = edge + pad + 6
    builder.width -= offset
    builder.bottom = height - pad
    sections = [s for s in document.sections if not isinstance(s.content, ProfileIdentity)]
    roomy = len(sections) <= 2 and height >= 340 and width >= 680
    builder.body = 15 if roomy or height > 400 else 12 if height < 340 else 13
    builder.y = float(pad)
    identity = document.identity
    name, handle = _identity_lines(document)
    title_size = builder.body + 6
    builder.text(name or "Profile", size=title_size, role="identity", strong=True)
    builder.y += title_size + 5
    builder.line(handle, "handle", builder.body)
    if identity and identity.biography and (height >= 350 or len(sections) < 3 or display.get("details")):
        builder.y += 2
        builder.paragraph(identity.biography, limit=2, role="text")
    elif identity and identity.biography:
        builder.condensed = True
    if identity and any((identity.location, identity.company, identity.website)):
        if roomy or height >= 520 or display.get("details"):
            builder.paragraph(" · ".join(v for v in (identity.location, identity.company, identity.website) if v),
                              limit=1, role="muted", size=builder.body-2)
        else:
            builder.condensed = True
    builder.gap = 21 if roomy or height > 400 else 11 if height < 340 else 14
    builder.y += builder.gap
    for section in sections[:128]:
        if builder.y + 40 > builder.bottom:
            builder.condensed = True
            break
        content = section.content
        if (section.name == "stats" and isinstance(content, MetricGroup)
                and _profile_totals(builder, content, display, inline=True)):
            continue
        if (isinstance(content, ContributionActivity) and content.measurement.availability == "available"
                and content.days and not display.get("details")):
            _activity_strip(builder, content)
        elif isinstance(content, LanguageDistribution) and content.selected and not display.get("details"):
            _language_list(builder, content, roomy=roomy)
        else:
            _draw_section(builder, section, display)
    builder.condensed |= len(sections) > 128
    nodes: list[Text | Rectangle | Picture | Drawing] = [_portrait_node(portrait, pad, top, edge)]
    for i, color in enumerate(swatches):
        nodes.append(Rectangle(pad + (edge - 72) / 2 + 15 * i, top + edge + 14, 12, 10, color, 2))
    # Center short columns against the artwork. Dense profiles retain their top padding.
    bottom = max(n.y + (n.size + 5 if isinstance(n, Text) else n.height) for n in builder.nodes)
    shift = max(0, (height - pad - bottom) // 2)
    nodes.extend(replace(node, x=node.x + offset, y=node.y + shift) for node in builder.nodes)
    return ExportPlan(width, height, builder.colors, tuple(nodes), builder.condensed)


def _profile_totals(builder, content, display, *, inline=False):
    labels = {"public_repos": "Public repos", "followers": "Followers", "following": "Following",
              "public_gists": "Gists"}
    values = []
    for item in content.metrics:
        m = item.measurement
        if item.identifier not in labels or (item.identifier == "public_repos" and m.scope not in
                                            {"public owned repositories", "public_repos", ""}):
            return False
        if m.availability == "available" and m.value is not None:
            label = labels[item.identifier]
            if inline:
                label = label.lower()
            values.append((measurement_text(m), display.get("labels", {}).get(item.identifier, label)))
    if not values:
        return False
    width = builder.width - 2 * builder.pad
    if inline:
        # Two short rows retain the density of a terminal profile.
        column = width / 2
        size = builder.body
        if any(length(value + " " + label, size, True) > column - 6 for value, label in values):
            return False
        for i, (value, label) in enumerate(values):
            x = builder.pad + i % 2 * column
            amount = length(value, size, True) + 1
            builder.text(value, x=x, width=amount, role="stat", strong=True)
            builder.text(label, x=x + amount + size * .6, width=column - amount - size * .6, role="muted")
            if i % 2 or i == len(values) - 1:
                builder.y += size + 5
        builder.y += builder.gap
        return True
    size = builder.body + 4
    label_size = builder.body - 2
    space = [max(length(v, size, True), length(label, label_size)) + 1 for v, label in values]
    gap = (width - sum(space)) / max(1, len(values) - 1)
    if gap < 6 or builder.y + size + label_size + 9 > builder.bottom:
        return False
    x = builder.pad
    for (value, label), w in zip(values, space):
        builder.text(value, x=x, width=w, role="stat", size=size, strong=True)
        builder.y += size + 3
        builder.text(label, x=x, width=w, role="muted", size=label_size)
        builder.y -= size + 3
        x += w + gap
    builder.y += size + label_size + 9 + builder.gap
    return True


def _paired_heading(builder, label, note):
    width = builder.width - 2 * builder.pad
    size = builder.body
    title_width = length(label, size, True) + 2
    note_size = size - 2
    note_width = length(note, note_size) + 1
    builder.text(label, size=size, role="heading", strong=True)
    if title_width + note_width + 10 <= width:
        builder.y += 2
        builder.text(note, size=note_size, role="muted", x=builder.pad + width - note_width, width=note_width)
        builder.y -= 2
    else:
        builder.y += size + 3
        builder.text(note, size=note_size, role="muted")
    builder.y += size + 8


def _language_list(builder, content, *, roomy=False):
    m = content.measurement
    title = "Languages · bytes" if m.unit == "bytes" else (
        "Language prevalence" if "prevalence" in m.scope else "Primary languages")
    if roomy:
        # Give a single chart space to breathe on public profiles with no bio.
        spare = builder.bottom - builder.y - builder.body - 8 - min(5, len(content.selected)) * (builder.body + 8)
        builder.y += min(24, max(0, spare / 3))
    scope = m.coverage
    if m.sample_size is not None:
        selected = f"{m.sample_size}/{m.eligible_repositories}" if m.eligible_repositories is not None else str(m.sample_size)
        scope = f"{selected} repos · {scope}"
    _paired_heading(builder, title, scope)
    width = builder.width - 2 * builder.pad
    entries = content.selected[:5]
    size = builder.body
    spacing = min(12, max(4, (builder.bottom - builder.y) // len(entries) - size)) if roomy else 4
    name_width = min(width * .42, max(length(e.language, size) for e in entries) + 1)
    suffixes = [_language_value(e.value, m) for e in entries]
    number_width = max(length(s, size) for s in suffixes) + 1
    rail = width - name_width - number_width - 28
    for entry, suffix in zip(entries, suffixes):
        if builder.y + size + 5 > builder.bottom:
            builder.condensed = True
            break
        builder.text(entry.language, size=size, width=name_width)
        suffix_width = length(suffix, size) + 1
        builder.text(suffix, size=size, x=builder.pad + width - suffix_width, width=suffix_width)
        if m.denominator and rail > 0:
            _rail(builder, builder.pad + name_width + 14, builder.y + size / 2, rail, entry.value / m.denominator)
        builder.y += size + spacing
    builder.condensed |= len(entries) < len(content.selected)
    builder.y += builder.gap


def _activity_strip(builder, content):
    m = content.measurement
    width = builder.width - 2 * builder.pad
    days = content.days
    first, last = days[0].date, days[-1].date
    count = (last - first).days + 1
    note = f"{first:%d %b} – {last:%d %b %Y}" if first.year == last.year else f"{first} – {last}"
    if m.coverage != "complete":
        note += " · " + m.coverage
    _paired_heading(builder, measurement_text(m) + " " + m.unit, note)
    h = min(46, builder.bottom - builder.y)
    if h < 12 or count > width // 3 or count <= 0:
        builder.condensed = True
        return
    by_day = {(d.date - first).days: d.count for d in days}
    peak = max((v or 0 for v in by_day.values()), default=0) or 1
    step = width / count
    for i in range(count):
        value = by_day.get(i)
        x = builder.pad + i * step
        if value is None and step >= 7:
            builder.nodes.append(Text(x, builder.y, "?", 9, builder.colors["warning"], step))
        elif value is not None:
            bar = 2 if value == 0 else 4 + (h - 5) * value / peak
            color = builder.colors["contribution" if value else "surface"]
            builder.nodes.append(Rectangle(x, builder.y + h - bar, max(1, step - 2), bar, color))
    builder.y += h + builder.gap


def _rail(builder, x, y, width, ratio):
    builder.nodes.append(Rectangle(x, y, width, 5, builder.colors['surface'], 2))
    if ratio > 0:
        fill = min(1, ratio) * width
        builder.nodes.append(Rectangle(x, y, fill, 5, builder.colors['language'], 2 if fill >= 6 else 0))


def _language_value(value, measurement):
    denominator = measurement.denominator
    if denominator and denominator > 0:
        if measurement.unit == "bytes":
            return f"{value / denominator * 100:.1f}%"
        if measurement.unit == "repositories":
            return f"{value:g}/{denominator:g} repos"
    return f"{value:g} {measurement.unit}"


def _identity_lines(document):
    identity = document.identity
    provider = {"github": "GitHub", "gitlab": "GitLab", "bitbucket": "Bitbucket",
                "gitea": "Gitea", "forgejo": "Forgejo", "codeberg": "Codeberg"}.get(document.provider, document.provider)
    login = document.username or "unknown"
    name = identity.display_name if identity else None
    show_name = name and name.casefold() != login.casefold()
    handle = f"@{login}  ·  {provider}" if show_name else provider
    if identity and identity.instance and document.provider in {"gitlab", "gitea", "forgejo"}:
        from urllib.parse import urlsplit
        try:
            host = urlsplit(identity.instance).hostname
        except ValueError:
            host = None
        if host:
            handle += "  ·  " + host
    return (name if show_name else f"@{login}"), handle


def _flow_sections(builder, display, sections, draw, *, first_wide=False):
    columns = None
    use_columns = builder.width >= 600 and builder.height >= 300
    for index, section in enumerate(sections[:128]):
        if not use_columns or index == 0 and first_wide:
            draw(builder, section, display)
            continue
        if columns is None:
            columns = [builder.y, builder.y]
        column = min(range(2), key=lambda c: columns[c])
        column_width = (builder.width-2*builder.pad-builder.gap)/2
        local = _Builder({**display, 'card_width': int(column_width+2*builder.pad)}, None, colors=builder.colors)
        local.pad, local.body, local.small = builder.pad, builder.body, builder.small
        local.gap = builder.gap
        local.y, local.bottom = columns[column], builder.bottom
        draw(local, section, display)
        offset = column*(column_width+builder.gap)
        builder.nodes.extend(replace(node, x=node.x+offset) for node in local.nodes)
        builder.condensed |= local.condensed
        columns[column] = local.y


def _draw_section(builder, section, display):
    content = section.content
    minimum = builder.body*2+14
    if isinstance(content, LanguageDistribution) and content.selected and content.measurement.availability == 'available':
        minimum = builder.body*2+28  # heading, coverage, at least one entry
    if builder.y + minimum > builder.bottom:
        builder.condensed = True
        return
    if isinstance(content, MetricGroup):
        values = []
        for metric in content.metrics:
            m = metric.measurement
            label = display.get("labels", {}).get(metric.identifier, metric.label.lower())
            if section.name == 'stats':
                if metric.identifier == 'public_repos' and m.scope not in {'', 'public owned repositories', 'public_repos'}:
                    label = m.scope
                elif metric.identifier not in {'public_repos', 'followers', 'following', 'public_gists'} and m.scope:
                    label += ' (' + m.scope + ')'
            unit = ' ' + m.unit if m.unit not in {'count', 'repositories'} else ''
            values.append(measurement_text(m) + unit + ' ' + label)
        builder.line(section.title, 'heading')
        if builder.preset == "compact" or section.name == "streaks":
            builder.paragraph(" · ".join(values), role="stat", limit=3)
        else:
            # Use measured widths for a short group; equal cells otherwise
            # waste a whole row when just one label is longer than the others.
            available = builder.width-2*builder.pad
            widths = [length(value, builder.body)+12 for value in values]
            one_row = bool(values) and sum(widths) <= available
            n = len(values) if one_row else (2 if builder.small else 3)
            column = (builder.width-2*builder.pad)/n
            for i in range(0, len(values), n):
                if builder.y+builder.body+6 > builder.bottom:
                    builder.condensed = True
                    break
                for j, value in enumerate(values[i:i+n]):
                    x = builder.pad+sum(widths[:j]) if one_row else builder.pad+j*column
                    width = widths[j]-10 if one_row else column-10
                    builder.text(value, role='stat', x=x, width=width)
                builder.y += builder.body+6
        notices = []
        for measurement in section.measurements.values():
            if measurement.start and measurement.end:
                notices.append(f'Observed: {measurement.start} – {measurement.end} · {measurement.coverage}')
            elif measurement.sample_size is not None:
                notices.append(measurement.scope + ' · ' + coverage_text(measurement))
        for notice in dict.fromkeys(notices):
            builder.line(notice, 'muted', 10)
    elif isinstance(content, LanguageDistribution):
        m = content.measurement
        builder.line(('Language prevalence · repos' if 'prevalence' in m.scope else 'Primary languages · repos')
                     if m.unit == 'repositories' else 'Languages · ' + m.unit, 'heading')
        builder.line(coverage_text(m), 'muted', 10)
        if m.availability != 'available':
            builder.line(measurement_text(m), 'warning')
        else:
            limit = min(256, len(content.selected)) if display.get('details') else 5
            width = builder.width - 2 * builder.pad
            labels = [e.language + '  ' + _language_value(e.value, m) for e in content.selected[:limit]]
            max_label = max((length(label, builder.body) for label in labels), default=0)
            label_width = min(width * .63, max_label + 1)
            for entry, label in zip(content.selected, labels):
                if builder.y + builder.body+6 > builder.bottom:
                    builder.condensed = True
                    break
                builder.text(label, role='text', width=label_width if width >= 220 and m.denominator else width)
                if m.denominator and width >= 220:
                    _rail(builder, builder.pad + label_width + 14, builder.y + 5,
                          width - label_width - 14, entry.value / m.denominator)
                builder.y += builder.body+4
            builder.condensed |= len(content.selected) > limit
    elif isinstance(content, ContributionActivity):
        m = content.calendar_measurement if display.get('details') else content.measurement
        days = content.calendar_days if display.get('details') else content.days
        builder.line('Activity · ' + m.unit, 'heading')
        builder.line(f'{measurement_text(m)} · {m.coverage} coverage', 'muted', 10)
        if m.start and m.end:
            builder.line(f'{m.start} – {m.end}', 'muted', 10)
        if m.availability == 'available' and days and builder.y+57 <= builder.bottom:
            capacity = min(42, max(7, int((builder.width-2*builder.pad)//9)))
            first, last = days[0].date, days[-1].date
            # Dated positions include unknown gaps; never infer zero activity.
            from datetime import timedelta
            try:
                first = date.fromisoformat(m.start) if m.start else first
                last = date.fromisoformat(m.end) if m.end else last
            except ValueError:
                first, last = days[0].date, days[-1].date
            first = max(min(first, last), last-timedelta(days=capacity-1))
            builder.line(f'Shown: {first} – {last}', 'muted', 10)
            day_values = {day.date: day.count for day in days if first <= day.date <= last}
            peak = max((value or 0 for value in day_values.values()), default=0)
            count = (last-first).days+1
            step = (builder.width-2*builder.pad)/count
            if builder.y+26 <= builder.bottom:
                for index in range(count):
                    activity_count = day_values.get(first+timedelta(days=index))
                    color = builder.colors['surface'] if activity_count is None or activity_count == 0 else builder.colors['contribution']
                    h = 3 if activity_count is None or activity_count == 0 else 5+15*activity_count/max(1, peak)
                    builder.nodes.append(Rectangle(builder.pad+index*step, builder.y+20-h, max(1, step-3), h, color, 1))
                    if activity_count is None:
                        builder.nodes.append(Text(builder.pad+index*step, builder.y, '?', 9, builder.colors['warning'], step))
                builder.y += 25
                if any(day_values.get(first+timedelta(days=i)) is None for i in range(count)):
                    builder.line("? unknown · baseline zero · relative peak", "muted", 10)
            else:
                builder.condensed = True
        elif days:
            builder.condensed = True
    else:
        builder.line(section.title, 'heading')
        lines = []
        if isinstance(content, RepositoryList):
            for repo in content.repositories[:16]:
                values = [measurement_text(m.measurement)+' '+m.label.lower() for m in repo.metrics]
                lines.append(repo.name + (' · ' + ' · '.join(values) if values else ''))
                if repo.description and (builder.preset == 'showcase' or display.get("details")):
                    lines.append(repo.description)
                elif repo.description:
                    builder.condensed = True
        elif isinstance(content, RecentActivity):
            lines = [' · '.join(v for v in (e.occurred_at, e.event_type, e.repository) if v) for e in content.events[:16]]
        else:
            lines = list(section.lines[:16])
        limit = 16 if display.get('details') else 2 if builder.preset == 'compact' else 4
        for line in lines[:limit]:
            builder.paragraph(line, limit=1)
        builder.condensed |= len(lines) > limit
        if isinstance(content, RepositoryList):
            builder.condensed |= len(content.repositories) > 16
        if isinstance(content, RecentActivity):
            builder.condensed |= len(content.events) > 16
        if content is None:
            builder.condensed |= len(section.lines) > 16
        for m in section.measurements.values():
            if m.availability != 'available':
                builder.line(measurement_text(m), 'notice', 10)
    builder.y += builder.gap


def plan_summary_card(title: str, subtitle: str, modules, display: dict[str, Any], image=None) -> ExportPlan:
    """Mode-specific lines are opaque; never infer measurements from their text."""
    scheme = photo_theme(display, image) if display.get("theme") == "photo" else None
    if image is not None and display.get("export_avatar_fit") == "visible":
        image = fit_avatar_image(image, "visible")
    builder = _Builder(display, image, colors=export_colors(display, card=True, scheme=scheme))
    builder.header(title, subtitle)
    selected = [module for module in modules if not module.hidden]
    _flow_sections(builder, display, selected, _draw_summary_section)
    builder.condensed |= len(selected) > 128
    builder.y = builder.height - builder.pad - 15
    if builder.condensed:
        builder.text('…', role='notice', size=12, width=builder.width - 2*builder.pad - 64)
    brand = 'gitfetch'
    brand_width = length(brand, 11, True) + 1
    builder.text(brand, role="muted", strong=True, size=11, x=builder.width-builder.pad-brand_width, width=brand_width)
    return builder.finish()


def _draw_summary_section(builder, module, display):
    if builder.y+builder.body*2+12 > builder.bottom:
        builder.condensed = True
        return
    builder.line(module.title, 'heading')
    limit = 16 if display.get('details') else 2 if builder.preset == 'compact' else 5 if builder.preset == 'showcase' else 3
    for line in module.lines[:limit]:
        builder.paragraph(line, limit=1)
    builder.condensed |= len(module.lines) > limit
    builder.y += builder.gap
