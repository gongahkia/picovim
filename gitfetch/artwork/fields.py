"""Contour maps and botanical drawings made from the same ordered file changes."""
from __future__ import annotations

from dataclasses import dataclass, field
from math import atan2, cos, exp, floor, hypot, log2, pi, sin, sqrt
from typing import NamedTuple

from gitfetch.artwork import DESIGNS, SIZES
from gitfetch.artwork.grid import Cell, Grid
from gitfetch.artwork.history import Field, Growth


class Terrain:
    """Sum signed hills on a fixed lattice so the land is independent of terminal size."""

    def __init__(self, source: Field):
        self.heights = [[0.0] * 65 for _ in range(65)]
        for square in source.board:
            if not square.visits:
                continue
            x, y = square.center
            visits = log2(1 + square.visits)
            changes = log2(1 + square.added + square.deleted)
            height = (square.direction or 0.48) * (0.15 + 0.38 * visits + 0.083 * changes)
            spread = 2 * (18 + 1.55 * visits) ** 2
            vertical = [exp(-((4 * j - y) ** 2) / spread) for j in range(65)]
            for i, column in enumerate(self.heights):
                weight = height * exp(-((4 * i - x) ** 2) / spread)
                for j, value in enumerate(vertical):
                    column[j] += weight * value
        self.low = min(map(min, self.heights))
        self.span = max(0.4, max(map(max, self.heights)) - self.low)

    def sample(self, x: float, y: float) -> float:
        u, v = min(63.999999, max(0.0, x / 4)), min(63.999999, max(0.0, y / 4))
        i, j = floor(u), floor(v)
        left, right = self.heights[i], self.heights[i + 1]
        s, t = u - i, v - j
        return ((1 - s) * left[j] + s * right[j]) * (1 - t) + ((1 - s) * left[j + 1] + s * right[j + 1]) * t


def _type_map(grid: Grid, terrain: Terrain) -> None:
    step = max(0.48, terrain.span / {32: 4.2, 48: 6.3, 64: 7.5}[grid.width])
    for j in range(grid.height):
        for i in range(grid.width):
            z = terrain.sample((i + 0.5) * 256 / grid.width, (j + 0.5) * 256 / grid.height)
            t = cos(pi * z / step) * 0.5 + 0.5
            char = next(c for threshold, c in ((.95, "+"), (.77, "."), (.57, "X"), (.47, "+"),
                                               (.31, ":"), (.20, "."), (-1, " ")) if t > threshold)
            grid.put(i, j, char, 0 if t > .73 else 2 if t > .40 else 4, 1 if t > .87 else 2 if t > .73 else 0)


class Stroke(NamedTuple):
    i: int
    j: int
    level: int
    x: float
    y: float
    horizontal: bool
    square: Growth

    def distance(self, other: Stroke) -> float:
        return hypot(self.i - other.i, 2 * (self.j - other.j))


def _terraces(grid: Grid, terrain: Terrain, source: Field, wild: bool) -> None:
    dx, dy = 256 / grid.width, 256 / grid.height
    step = max(.40, terrain.span / (grid.width * (.094 if wild else .124)))
    strokes = []
    for j in range(grid.height):
        for i in range(grid.width):
            x, y = (i + .5) * dx, (j + .5) * dy
            z = terrain.sample(x, y)
            a = terrain.sample(x + dx / 2, y) - terrain.sample(x - dx / 2, y)
            b = terrain.sample(x, y + dy / 2) - terrain.sample(x, y - dy / 2)
            level = floor(z / step + .5)
            delta = z - step * level
            slope = abs(a) + abs(b)
            across, up = abs(a) < abs(b) * .32, abs(a) > abs(b) * 1.1
            distance = abs(delta) / (slope or 1)
            major = level % 3 == 0
            if slope > 1e-4 and distance < .77:
                shade = 8 if major and distance < .42 else 7 if distance < .57 else 10
                grid.put(i, j, "." if distance < .58 else " ", 4, shade)
            if slope < 1e-5 or distance > (.5 if across or up else .376):
                continue
            if across:
                offset = -delta / (b or 1)
                char = "~" if offset < -.27 else "_" if offset > .25 else "=" if major else "-"
            elif up:
                char = "|" if abs(b) < abs(a) * .37 else ")" if a * b < 0 else "("
            else:
                char = "\\" if a * b < 0 else "/"
            ink = (5 if major else 2) if level < 0 else (1 if major else 5)
            grid.put(i, j, char, 1 if major and wild else ink, 8 if major else 7)
            if wild:
                square = source.board[floor(x / 32) + floor(y / 32) * 8]
                strokes.append(Stroke(i, j, level, x, y, abs(a) > abs(b) * .47, square))
    if wild:
        _decorate(grid, strokes, source.blooms)


def _decorate(grid: Grid, strokes: list[Stroke], blooms: list[Growth]) -> None:
    flowers: list[Stroke] = []
    for square in blooms:
        x, y = square.center
        best, distance = None, 27.0
        for p in strokes:
            # Normalize before comparing distances to break ties in scan order.
            a, b = sorted((abs(p.x - x), abs(p.y - y)))
            d = b * sqrt(1 + (a / b) ** 2) if b else 0.0
            if d < distance and all(q.distance(p) > grid.width / 7 for q in flowers):
                best, distance = p, d
        if best is None:
            continue
        flowers.append(best)
        i, j = best.i, best.j
        if square.reversals > 1:
            grid.put(i, j, "*", 0, 3)
            if grid.width > 32:
                grid.put(i - 1, j, "(", 1, 8)
                grid.put(i + 1, j, ")", 1, 8)
        else:
            grid.put(i, j, "o", 3, 7)
    leaves: list[Stroke] = []
    for p in strokes:
        if p.square.visits < 2 or p.level % 2 or any(q.distance(p) <= 2.12 for q in flowers):
            continue
        if any(q.distance(p) < 3.35 for q in leaves):
            continue
        side = 1 if (p.square.visits + p.i + p.j) % 2 else -1
        u, v = (p.i + side, p.j) if p.horizontal else (p.i, p.j + side)
        if grid.inside(u, v) and grid.rows[v][u].char == " ":
            char = "<" if u < p.i else ">" if u > p.i else "^" if v < p.j else "v"
            grid.put(u, v, char, 2 if p.square.direction > 0 else 5, 7)
            leaves.append(p)


def _ridges(grid: Grid, terrain: Terrain, spots: list[Growth]) -> None:
    dx, dy = 256 / grid.width, 256 / grid.height
    layers = round(grid.width * .195)

    def project(x: float, p: float) -> float:
        z = (terrain.sample(x, 256 * p) - terrain.low) / terrain.span
        return (46 + 165 * p + 75 * (.5 - z) + 9 * sin(x * .019 + 1.7 * p) - 9 * sin(p * pi)) / dy

    for k in range(layers + 1):
        p = k / layers
        for i in range(grid.width):
            x = (i + .5) * dx
            y = project(x, p)
            j = floor(y)
            if j >= grid.height:
                continue
            # Foreground ridges occlude earlier strokes.
            for t in range(max(0, j + 1), grid.height):
                grid.rows[t][i] = Cell()
            if j >= 0:
                grid.put(i, j + 1, "." if k % 2 and i % 2 == 0 else " ", 4, 10 if k % 2 else 0)
            slope = project(x + dx / 2, p) - project(x - dx / 2, p)
            if abs(slope) > .32:
                char = "\\" if slope > 0 else "/"
            else:
                char = "~" if y - j < .18 else ("-" if k % 3 else "=") if y - j < .74 else "_"
            grid.put(i, j, char, (1, 2, 5)[k % 3], 7 if k % 3 else 8)
        for square in spots:
            u, v = square.center
            if floor(v / 256 * layers + .5) == k:
                grid.put(floor(u / dx), floor(project(u, p)) - 1, "o", 3)


def _trellis(grid: Grid, terrain: Terrain, source: Field) -> None:
    width, height = grid.width // 8, grid.height // 8
    blooms = {r.square for r in source.blooms[:32]}
    for r in source.board:
        x, y = r.square % 8 * width, r.square // 8 * height
        direction = r.direction or (-1 if terrain.sample(*r.center) < 0 else 1)
        ink = 4 if not r.visits else 1 if r.visits > 5 else 5 if r.direction > 0 else 2
        paper = 8 if r.visits > 4 else 7 if r.visits else 0
        for side in (-1, 1):
            sign = side * direction
            cx, cy = x + (width if side > 0 else 0), y + (height if sign > 0 else 0)
            for t in range(width // 2):
                length = (t + .5) / (width / 2)
                i = floor(cx - side * (t + .5))
                j = floor(cy - sign * (height / 2) * sqrt(1 - length ** 2))
                end = t == width // 2 - 1
                if end:
                    char = "/" if direction > 0 else "\\"
                elif height == 2 or (length < .42 and height == 4):
                    char = "_" if sign < 0 else "'"
                else:
                    char = "-" if length < .42 else "." if sign > 0 else "'"
                grid.put(i, j, char, ink, paper)
                if end and height >= 4:
                    for k in range(height // 2):
                        row = floor(cy - sign * (k + .5))
                        if abs(row - j) == 1:
                            grid.put(i, row, "|", ink, paper)
            if r.visits > 2 and width >= 6:
                grid.put(cx - int(side > 0), cy - int(sign > 0), "<" if side > 0 else ">", 2, 7)
        if r.square in blooms:
            i, j = x + width // 2 - int(direction > 0), y + height // 2
            if r.reversals > 1:
                grid.put(i, j, "*", 0, 3)
            else:
                grid.put(i, j, "o", 3)


@dataclass
class Branch:
    x: float
    y: float
    growth: Growth
    mass: float = 0
    angle: float = 0
    parent: Branch | None = None
    children: list[Branch] = field(default_factory=list)

    @property
    def radius(self) -> float:
        return hypot(self.x - 128, self.y - 128)


def _connect(files: list[Growth]) -> list[Branch]:
    """Map file positions into a disk and grow a tree from the center outward."""
    tips = []
    for f in files:
        u, v = f.center
        a, b = (u - 128) / 126, (v - 128) / 126
        x = 128 + 119 * a * sqrt(1 - b * b * .5) + sin(f.first + f.rank * 2.4 + f.added * .26) * 8
        y = 128 + 119 * b * sqrt(1 - a * a * .5) + cos(f.deleted * .23 + f.rank * 2.1) * 8
        tips.append(Branch(x, y, f, 1 + log2(1 + f.visits)))
    tips.sort(key=lambda tip: (tip.radius, tip.growth.rank))
    root = Branch(128, 128, files[0])
    tree = [root]
    for tip in tips:
        def cost(q: Branch, tip: Branch = tip) -> float:
            distance = hypot(q.x - tip.x, q.y - tip.y)
            inward = max(0.0, 11 + q.radius - tip.radius)
            return distance + inward * 1.7 + (0 if q is root else len(q.children) * 1.55)

        tip.parent = min(tree, key=cost)
        tip.parent.children.append(tip)
        tree.append(tip)
    for tip in reversed(tips):
        assert tip.parent is not None
        tip.parent.mass += tip.mass
    return tips


def _curve(grid: Grid, tip: Branch) -> None:
    """Sample a cubic branch, bending toward the center of mass of its children."""
    parent = tip.parent
    assert parent is not None
    x, y = tip.x, tip.y
    angle = atan2(y - parent.y, x - parent.x)
    length = hypot(x - parent.x, y - parent.y)
    bend = (angle if parent.parent is None else parent.angle) + (tip.growth.direction or 1) * .24
    if tip.children:
        forward = atan2(sum((t.y - y) * t.mass for t in tip.children), sum((t.x - x) * t.mass for t in tip.children))
    else:
        forward = atan2(y - 128, x - 128)
    tip.angle = atan2(sin(angle) + sin(forward), cos(angle) + cos(forward))
    u, v = parent.x + length * .41 * cos(bend), parent.y + length * .41 * sin(bend)
    g, h = x + length * .36 * cos(tip.angle + pi), y + length * .36 * sin(tip.angle + pi)
    own: set[tuple[int, int]] = set()
    for step in range(25):
        a = step / 24
        b = 1 - a
        px = b**3 * parent.x + 3 * b * b * a * u + 3 * b * a * a * g + a**3 * x
        py = b**3 * parent.y + 3 * b * b * a * v + 3 * b * a * a * h + a**3 * y
        i, j = floor(px * grid.width / 256), floor(py * grid.height / 256)
        if not grid.inside(i, j) or (grid.rows[j][i].paper == 8 and (i, j) not in own):
            continue
        tx = b * b * (u - parent.x) + 2 * b * a * (g - u) + a * a * (x - g)
        ty = b * b * (v - parent.y) + 2 * b * a * (h - v) + a * a * (y - h)
        if abs(ty) < abs(tx) * .41:
            char = "=" if tip.mass > 50 else "-"
        else:
            char = "|" if abs(ty) > abs(tx) * 2.05 else "/" if tx * ty < 0 else "\\"
        grid.put(i, j, char, 1 if tip.mass > 9 else 2, 8 if tip.mass > 16 else 7)
        own.add((i, j))


def _canopy(grid: Grid, source: Field) -> None:
    limit = grid.width * grid.height // 8
    tips = _connect(sorted(source.files, key=lambda f: -f.visits)[:limit])
    for tip in tips:
        _curve(grid, tip)
    for tip in tips:
        f = tip.growth
        if tip.children and (not f.reversals or tip.mass > 26):
            continue
        i, j = floor(tip.x * grid.width / 256), floor(tip.y * grid.height / 256)
        if f.visits >= 3 and f.reversals >= max(1, floor(sqrt(source.commits) / 6)):
            grid.put(i, j, "*", 0, 3)
            continue
        side = -1 if tip.x < 128 else 1
        if (grid.width >= 48 and not tip.children and grid.inside(i + side, j)
                and grid.rows[j][i + side].char == " "):
            char = ">" if side < 0 else "<"
            grid.put(i + side, j, "<" if side < 0 else ">", 3 if f.direction < 0 else 2, 7)
        else:
            char = "O" if f.direction >= 0 and f.visits > 1 else "o"
        grid.put(i, j, char, 3 if f.direction < 0 else 1 if f.visits > 1 else 2, 8)
    grid.put(grid.width // 2, grid.height // 2, "@", 0, 1)


def draw(source: Field, design: str, width: int) -> Grid:
    if design not in DESIGNS or width not in SIZES:
        raise ValueError("Unknown Fields design or width")
    grid = Grid(width)
    if design == "radial-canopy":
        _canopy(grid, source)
        return grid

    terrain = Terrain(source)
    spots = [r for r in source.blooms if r.reversals > 1][:16]
    if design == "type-map":
        _type_map(grid, terrain)
    elif design == "trellis":
        _trellis(grid, terrain, source)
    elif design == "ridgelines":
        _ridges(grid, terrain, spots)
    else:
        _terraces(grid, terrain, source, design == "wild-terraces")
    if design in {"type-map", "terraces"}:
        for r in spots:
            x, y = r.center
            grid.put(x * grid.width // 256, y * grid.height // 256, "@" if design == "type-map" else "o", 3)
    return grid
