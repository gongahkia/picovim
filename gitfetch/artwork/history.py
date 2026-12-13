"""Reduce file changes in a local checkout to an 8 by 8 field."""
from __future__ import annotations

import hashlib
import os
import re
import subprocess
import threading
from dataclasses import dataclass
from itertools import pairwise
from pathlib import Path


class HistoryError(ValueError):
    pass


@dataclass
class Growth:
    square: int
    first: int = 0
    rank: int = 0
    visits: int = 0
    direction: int = 0
    reversals: int = 0
    added: int = 0
    deleted: int = 0

    @property
    def center(self) -> tuple[int, int]:
        return 16 + 32 * (self.square % 8), 16 + 32 * (self.square // 8)

    def visit(self, added: int, deleted: int) -> None:
        direction = (added > deleted) - (added < deleted)
        if direction:
            if self.direction and self.direction != direction:
                self.reversals += 1
            self.direction = direction
        self.added += added
        self.deleted += deleted
        self.visits += 1


@dataclass
class Field:
    board: list[Growth]
    files: list[Growth]
    commits: int

    @property
    def blooms(self) -> list[Growth]:
        return sorted((r for r in self.board if r.reversals), key=lambda r: (-r.reversals, -r.visits))


def parse_history(raw: bytes) -> Field:
    """Reduce oldest first. Each commit visits each affected square once."""
    if raw.count(b"\0") > 100_064:
        raise HistoryError("Too many file changes for a portrait.")
    rows = raw.split(b"\0")
    if rows[0] != b"commit" or rows[-1]:
        raise HistoryError("No complete Git history at HEAD.")
    # Split on entire records so even tabs, newlines and 'commit' are valid filenames.
    boundaries = [i for i, row in enumerate(rows) if row == b"commit"] + [len(rows) - 1]
    files: dict[bytes, Growth] = {}
    board = [Growth(i) for i in range(64)]
    for index, (end, start) in enumerate(pairwise(reversed(boundaries))):
        touched: dict[int, tuple[int, int]] = {}
        for row in rows[start + 1:end]:
            change = re.fullmatch(rb"\n?(\d+|-)\t(\d+|-)\t(.+)", row, re.DOTALL)
            if change is None:
                raise HistoryError("Unexpected Git change record.")
            added, deleted, path = change.groups()
            if path not in files:
                square = hashlib.sha256(path).digest()[0] % 64
                files[path] = Growth(square, index, len(files))
            file = files[path]
            a, d = (0 if added == b"-" else int(added)), (0 if deleted == b"-" else int(deleted))
            file.visit(a, d)
            old_a, old_d = touched.get(file.square, (0, 0))
            touched[file.square] = old_a + a, old_d + d
        for square, totals in touched.items():
            board[square].visit(*totals)
    if not files:
        raise HistoryError("No file changes in recent commits.")
    return Field(board, list(files.values()), len(boundaries) - 1)


def read_history(repository: str = "") -> Field:
    command = [
        "git", "--no-pager", "-c", "log.showSignature=false", "log", "--no-ext-diff", "--no-textconv",
        "--no-color", "--no-notes", "--no-merges", "--no-renames", "--diff-algorithm=histogram",
        "--numstat", "-z", "--format=tformat:commit", "-n", "64", "HEAD", "--",
    ]
    # A partial clone must not turn opening the shell into a network fetch.
    env = dict(os.environ, GIT_NO_LAZY_FETCH="1", GIT_ALLOW_PROTOCOL="", GIT_TERMINAL_PROMPT="0",
               GIT_OPTIONAL_LOCKS="0")
    if repository:
        for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY"):
            env.pop(key, None)
    limit = 16 * 1024 * 1024
    try:
        with subprocess.Popen(command, cwd=Path(repository).expanduser(), env=env, stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as process:
            assert process.stdout is not None
            timer = threading.Timer(4, process.kill)
            timer.start()
            try:
                raw = process.stdout.read(limit + 1)
                if len(raw) > limit:
                    process.kill()
                    raise HistoryError("Git history exceeds the drawing size limit.")
                if process.wait():
                    raise HistoryError("Local Git history unavailable. Check the checkout and HEAD.")
            finally:
                timer.cancel()
    except (OSError, RuntimeError) as exc:
        raise HistoryError("Cannot open the checkout or run Git.") from exc
    return parse_history(raw)
