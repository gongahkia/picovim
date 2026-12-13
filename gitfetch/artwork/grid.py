"""Fixed-width printable cells and palette indices shared by all renderers."""
from __future__ import annotations

from typing import NamedTuple

BRAILLE_OFFSETS = (
    (0, 0, 0x01), (0, 1, 0x02), (0, 2, 0x04), (0, 3, 0x40),
    (1, 0, 0x08), (1, 1, 0x10), (1, 2, 0x20), (1, 3, 0x80),
)


def glyph_shapes(char: str) -> list[tuple[int, int, int, int, int]] | None:
    """Block edges and Braille dots in the 18 × 36 cell, independent of font coverage."""
    if char in ("▀", "▄", "█"):
        return [(0, 18 if char == "▄" else 0, 18, 36 if char == "█" else 18, 0)]
    if len(char) == 1 and "\u2800" <= char <= "\u28ff":
        return [(1 + x * 9, 1 + y * 9, 7, 7, 4) for x, y, bit in BRAILLE_OFFSETS if ord(char) & bit]
    return None


class Cell(NamedTuple):
    char: str = " "
    ink: int = 1
    paper: int = 0


class Grid:
    def __init__(self, width: int):
        self.width = width
        self.height = width // 2
        self.rows = [[Cell()] * width for _ in range(self.height)]

    def inside(self, x: int, y: int) -> bool:
        return 0 <= x < self.width and 0 <= y < self.height

    def put(self, x: int, y: int, char: str, ink: int = 1, paper: int = 0) -> None:
        if self.inside(x, y):
            self.rows[y][x] = Cell(char, ink, paper)

    def plain(self) -> list[str]:
        return ["".join(cell.char for cell in row) for row in self.rows]
