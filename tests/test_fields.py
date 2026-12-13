"""Regression tests for local Git history parsing and Fields drawings."""
import hashlib
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

from gitfetch.artwork import DESIGNS, SIZES
from gitfetch.artwork.fields import draw
from gitfetch.artwork.history import HistoryError, parse_history, read_history


def sample():
    changes = []
    for i in reversed(range(9)):
        changes.append(b"commit\0")
        for j in range(15):
            if (j + i) % 4:
                changes.append(f"{(j + 2*i) % 7}\t{(j + 3*i) % 5}\tpath-{j}\0".encode())
    return parse_history(b"".join(changes))


class FieldHistoryTests(unittest.TestCase):
    def test_change_identity_binary_reversal_and_empty_commit(self):
        raw = (b"commit\0\n0\t5\ta\t\n\xff\0commit\0commit\0\n-\t-\ta\t\n\xff\0"
               b"commit\0\n2\t0\ta\t\n\xff\0-\t-\ta\t\n\xfe\0-\t-\tcommit\0")
        field = parse_history(raw)
        self.assertEqual((field.commits, len(field.files)), (4, 3))
        file = field.files[0]
        self.assertEqual((file.visits, file.reversals, file.direction), (3, 1, -1))
        self.assertEqual((file.added, file.deleted), (2, 5))
        self.assertEqual(field.files[1].visits, 1)
        self.assertEqual(field.files[1].direction, 0)
        self.assertNotIn("commit\\x00", repr(field))

    def test_square_visits_are_per_commit(self):
        paths = [str(i).encode() for i in range(65)]
        field = parse_history(b"commit\0" + b"".join(b"1\t0\t" + path + b"\0" for path in paths))
        self.assertEqual(len(field.files), 65)
        self.assertEqual(max(r.visits for r in field.board), 1)
        self.assertGreater(max(r.added for r in field.board), 1)

    def test_no_invented_history(self):
        for invalid in (b"", b"commit\0", b"commit\0truncated", b"commit\0garbage\0"):
            with self.subTest(raw=invalid), self.assertRaises(HistoryError):
                parse_history(invalid)
        with tempfile.TemporaryDirectory() as directory, self.assertRaises(HistoryError):
            read_history(str(Path(directory) / "missing"))

    @unittest.skipUnless(shutil.which("git"), "requires local Git")
    def test_real_checkout_rename_binary_and_dirty_tree(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)

            def git(*args):
                subprocess.run(["git", "-c", "user.name=Fixture", "-c", "user.email=git@example.invalid",
                                "-c", "commit.gpgsign=false", *args], cwd=root, check=True, capture_output=True)

            git("init", "-q")
            with self.assertRaises(HistoryError):
                read_history(directory)
            (root / "before").write_text("original\n")
            (root / "binary").write_bytes(b"\0\1")
            git("add", "before", "binary")
            git("commit", "-m", "first")
            git("mv", "before", "after")
            git("commit", "-m", "second")
            source = read_history(directory)
            self.assertEqual((source.commits, len(source.files)), (2, 3))
            self.assertEqual(sum(f.added for f in source.files), 2)
            self.assertEqual(sum(f.deleted for f in source.files), 1)
            (root / "after").write_text("uncommitted\n")
            git("add", "after")
            self.assertEqual(read_history(directory), source)


class DrawingTests(unittest.TestCase):
    def test_design_reference_and_geometry(self):
        # Digests of (character, ink, paper) from the original design study on sample().
        reference = {
            "type-map": "a065eb32b49dad4736c3f120", "terraces": "4b41d919b7848ea0da4d25f0",
            "wild-terraces": "be59652e4dc114917e9e2e11", "ridgelines": "fbdac12eafc4368f5b1577f6",
            "radial-canopy": "09673512d0024ca9621c907b", "trellis": "382516306b57ef8e231de71c",
        }
        source = sample()
        self.assertEqual(set(DESIGNS), set(reference))
        for design in DESIGNS:
            digest = hashlib.sha256()
            for width in SIZES:
                grid = draw(source, design, width)
                plain = grid.plain()
                self.assertEqual(len(plain), width // 2)
                self.assertTrue(all(len(row) == width and row.isascii() and row.isprintable() for row in plain))
                digest.update(bytes(n for row in grid.rows for cell in row for n in (ord(cell.char), cell.ink, cell.paper)))
            self.assertEqual(digest.hexdigest()[:24], reference[design], design)
