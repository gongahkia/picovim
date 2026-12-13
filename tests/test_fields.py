"""Portable regression examples for the six Fields studies and profile renderers."""
import hashlib
import json
import os
import shutil
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET
from io import BytesIO
from pathlib import Path
from unittest import mock

from modern_fixtures import REFERENCE, fixture
from PIL import Image, ImageChops

from gitfetch.artwork import DESIGNS, SIZES
from gitfetch.artwork.fields import draw
from gitfetch.artwork.history import HistoryError, parse_history, read_history
from gitfetch.artwork.palette import palette, photo_theme, portrait_hues
from gitfetch.artwork.portrait import Portrait
from gitfetch.config import ConfigError, normalize_config, preset_config
from gitfetch.export_design import Drawing, Picture, Rectangle, Text, plan_profile_card
from gitfetch.export_fonts import font, length
from gitfetch.export_paint import scene_png, scene_svg, validate_scene
from gitfetch.formats import _profile_plan, render_card_png
from gitfetch.presentation import build_profile_document
from gitfetch.render import ANSI_RE, render_output, visible_len
from gitfetch.terminal_capabilities import resolve_preferences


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
    def test_design_reference_and_ansi_geometry(self):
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
                for mode in ("truecolor", "256"):
                    lines = Portrait(grid, palette({}, None)).lines(mode)
                    self.assertEqual([ANSI_RE.sub("", line) for line in lines], plain)
                    self.assertIn("38;5;" if mode == "256" else "38;2;", lines[0])
                    self.assertTrue(all(line.endswith("\x1b[0m") for line in lines))
            self.assertEqual(digest.hexdigest()[:24], reference[design], design)

    def test_photo_colors_ignore_transparency_and_preserve_overrides(self):
        image = Image.new("RGBA", (16, 16), (255, 0, 0, 0))
        self.assertIsNone(portrait_hues(image))
        image.putpixel((1, 1), (0, 0, 255, 255))
        self.assertEqual(portrait_hues(image)[0], 16 / 24)
        display = {"theme": "photo"}
        scheme = photo_theme(display, image)
        self.assertNotEqual(scheme, photo_theme(display, Image.new("RGB", (8, 8), "red")))
        self.assertEqual(palette({**display, "colors": {"accent": "#123456"}}, scheme)[3], (18, 52, 86))
        self.assertIsNone(photo_theme(display, Image.new("RGB", (4, 4), "gray")))
        self.assertNotEqual(palette({"theme": "dracula"}, None), palette({"theme": "one-dark"}, None))


class FieldProfileTests(unittest.TestCase):
    def setUp(self):
        self.config = preset_config("minimal")
        self.config["display"].update(avatar=True, avatar_source="fields", presentation="modern")
        self.config["_reference_date"] = REFERENCE
        self.config["_color_force"] = "on"
        self.user, self.modules, self.document = fixture(secondary=False)
        self.read = self.enterContext(mock.patch("gitfetch.artwork.portrait.read_history", return_value=sample()))
        self.photo = self.enterContext(mock.patch("gitfetch.artwork.portrait.fetch_avatar_image",
                                                  return_value=Image.new("RGB", (20, 20), "orange")))
        self.enterContext(mock.patch("gitfetch.images._download", side_effect=AssertionError("unexpected download")))

    def output(self, fmt="plain", size=(80, 24)):
        with mock.patch("shutil.get_terminal_size", return_value=os.terminal_size(size)):
            return render_output(self.config, self.user, self.modules, fmt, document=self.document)

    def test_fit_and_determinism(self):
        for size, width in [((80, 24), 32), ((100, 30), 48), ((140, 40), 64), ((50, 40), 48)]:
            with self.subTest(size=size):
                text = self.output(size=size)
                rows = text.splitlines()
                self.assertEqual([line[:width] for line in rows[:width//2]], draw(sample(), "type-map", width).plain())
                self.assertTrue(all(visible_len(line) <= size[0] for line in rows))
                self.assertLessEqual(len(rows), size[1] - 2)
                self.assertIn("@alex-dev", text)
        self.photo.assert_not_called()
        self.assertEqual(self.output(), ANSI_RE.sub("", self.output("ansi")))
        self.photo.assert_called_once_with(self.user["avatar_url"])

    def test_disabled_machine_and_tiny_paths_skip_git_and_photo(self):
        self.assertIn("alex-dev", self.output(size=(40, 12)))
        self.assertEqual(json.loads(self.output("json"))["user"], "alex-dev")
        self.config["display"]["avatar"] = False
        for fmt in ("plain", "ansi", "svg", "card"):
            self.output(fmt)
        self.config["display"].update(avatar_source="profile", avatar=False)
        self.output()
        self.read.assert_not_called()
        self.photo.assert_not_called()

    def test_unavailable_field_never_reveals_photo(self):
        self.read.side_effect = HistoryError("Checkout unavailable.")
        for presentation in ("classic", "modern"):
            self.config["display"].update(presentation=presentation, details=True, card_language_icons=False)
            self.assertIn("Fields: Checkout unavailable.", self.output(size=(140, 40)))
            for fmt in ("svg", "card"):
                data = self.output(fmt, (140, 40))
                self.assertIn("alex-dev", data)
                self.assertNotIn("data:image/png", data)
        self.photo.assert_not_called()

    def test_theme_and_no_color_skip_photo(self):
        for theme in ("default", "github-light", "dracula"):
            self.config["display"].update(theme=theme)
            self.assertIn("38;2;", self.output("ansi"))
            self.output("card")
            self.output("svg")
        self.config["display"].update(theme="mono")
        self.assertNotIn("\x1b", self.output("ansi"))
        self.config["display"].update(theme="photo", avatar_color="none")
        self.output("ansi")
        self.output("svg")
        self.output("card")
        self.photo.assert_not_called()

    def test_one_theme_for_drawing_text_and_charts(self):
        display = self.config["display"]
        plans = {}
        for theme in ("auto", "photo", "default", "github-light", "one-dark"):
            display["theme"] = theme
            plan = _profile_plan(self.config, self.user, self.modules, self.document)
            art = next(n.portrait for n in plan.nodes if isinstance(n, Drawing))
            for key, index in (("background", 0), ("identity", 1), ("heading", 2), ("accent", 3),
                               ("muted", 4), ("text", 5), ("surface", 8)):
                self.assertEqual(plan.colors[key], "#" + bytes(art.colors[index]).hex(), (theme, key))
            for key in ("language", "contribution"):
                self.assertEqual(plan.colors[key], plan.colors["accent"])
            plans[theme] = plan.colors
        self.assertEqual(self.photo.call_count, 2)
        self.assertEqual(plans["auto"], plans["photo"])
        self.assertEqual(plans["github-light"]["background"], "#ffffff")
        display["theme"] = "photo"
        self.photo.return_value = Image.new("RGB", (20, 20), "blue")
        blue = _profile_plan(self.config, self.user, self.modules, self.document)
        for key in ("background", "identity", "heading", "accent", "muted", "text", "surface"):
            self.assertNotEqual(blue.colors[key], plans["photo"][key], key)
        for fallback in (None, Image.new("RGB", (20, 20), "gray")):
            self.photo.return_value = fallback
            plan = _profile_plan(self.config, self.user, self.modules, self.document)
            self.assertEqual(plan.colors, plans["default"])
            title = ";".join(map(str, bytes.fromhex(plan.colors["identity"][1:])))
            self.assertIn(f"\x1b[38;2;{title}mAlex Rivera", self.output("ansi", (160, 40)))
        self.assertEqual(display["theme"], "photo")

    def test_photo_theme_preserves_original_and_uses_same_colors_with_fields(self):
        display = self.config["display"]
        display.update(theme="photo", svg_columns=160, svg_rows=40)
        colors = _profile_plan(self.config, self.user, self.modules, self.document).colors
        display["avatar_source"] = "profile"
        image = self.photo.return_value
        with mock.patch("gitfetch.formats.fetch_avatar_image", return_value=image) as load:
            plan = _profile_plan(self.config, self.user, self.modules, self.document)
            load.assert_called_once_with(self.user["avatar_url"])
            self.assertEqual(plan.colors, colors)
            self.assertIs(next(n.image for n in plan.nodes if isinstance(n, Picture)), image)
            self.assertIn("data:image/png", self.output("card"))
        self.read.assert_called_once()
        title = ";".join(map(str, bytes.fromhex(colors["identity"][1:])))
        for source in ("profile", "fields"):
            display["avatar_source"] = source
            with mock.patch("gitfetch.render._load_avatar", return_value=image) as load:
                ansi = self.output("ansi", (160, 40))
                self.assertIn(f"\x1b[38;2;{title}mAlex Rivera", ansi)
                self.assertEqual(load.call_count, int(source == "profile"))
                self.assertEqual(ANSI_RE.sub("", ansi), self.output("plain", (160, 40)))

    def test_photo_background_reaches_classic_and_modern_exports(self):
        display = self.config["display"]
        display.update(theme="photo", svg_columns=160, svg_rows=40)
        scheme = photo_theme(display, self.photo.return_value)
        with mock.patch("gitfetch.formats.fetch_avatar_image", return_value=self.photo.return_value), \
                mock.patch("gitfetch.render._load_avatar", return_value=self.photo.return_value):
            for source in ("profile", "fields"):
                for presentation in ("classic", "modern"):
                    display.update(avatar_source=source, presentation=presentation)
                    for fmt in ("svg", "card"):
                        root = ET.fromstring(self.output(fmt))
                        self.assertEqual(root.find("{*}rect").get("fill"), scheme.background,
                                         (source, presentation, fmt))
                    with BytesIO() as output:
                        render_card_png(self.config, self.user, self.modules, output, document=self.document)
                        with Image.open(output) as image:
                            self.assertEqual(image.getpixel((15, 15))[:3], tuple(bytes.fromhex(scheme.background[1:])))

    def test_mono_keeps_the_entire_fields_card_in_grayscale(self):
        self.config["display"].update(theme="mono", colors={"accent": "#ff0000"})
        root = ET.fromstring(self.output("card"))
        colors = {n.get("fill") for n in root.iter() if n.get("fill")}
        self.assertEqual(colors, {"#111111", "#333333", "#eeeeee"})
        with BytesIO() as output:
            render_card_png(self.config, self.user, self.modules, output, document=self.document)
            with Image.open(output) as image:
                self.assertEqual(len({band.tobytes() for band in image.split()}), 1)
        self.photo.assert_not_called()

    def test_terminal_and_card_exports(self):
        for presentation in ("classic", "modern"):
            self.config["display"].update(presentation=presentation, svg_columns=160, svg_rows=40)
            self.assertIn("alex-dev", self.output("ansi", (160, 40)))
            for fmt in ("svg", "card"):
                xml = self.output(fmt)
                root = ET.fromstring(xml)
                self.assertTrue(root.tag.endswith("svg"))
                self.assertEqual(root.get("text-rendering"), "geometricPrecision")
                self.assertNotIn(self.user["avatar_url"], xml)
                self.assertNotIn("gitfetch", [node.text for node in root.findall(".//{*}text")])
                self.assertIn("JetBrains Mono", xml)
                self.assertIn("data:font/ttf;base64,", xml)
                if presentation == "modern":
                    self.assertNotIn("data:image/png", xml)
            with BytesIO() as output:
                render_card_png(self.config, self.user, self.modules, output, document=self.document)
                with Image.open(output) as image:
                    self.assertEqual(image.size, (720, 360))
        self.assertEqual(self.read.call_count, 8)
        self.assertEqual(self.photo.call_count, 8)
        self.assertEqual(font(14).getname()[0], "JetBrains Mono")
        self.assertEqual(font(14).getlength("WWW"), font(14).getlength("iii"))

    def test_card_keeps_swatches_centered_below_art_and_text_in_its_column(self):
        sparse = build_profile_document(self.user, self.modules[:1], provider="github")
        for width, height, columns in ((560, 280, 32), (720, 360, 32), (1100, 600, 48), (1200, 640, 64)):
            art = Portrait(draw(sample(), "type-map", columns), palette({}, None))
            display = dict(self.config["display"], card_width=width, card_height=height)
            for document in (sparse, self.document):
                with self.subTest(size=(width, height), sparse=document is sparse):
                    plan = plan_profile_card(document, display, reference_date=REFERENCE, artwork=art)
                    validate_scene(plan)
                    drawing = next(n for n in plan.nodes if isinstance(n, Drawing))
                    right = drawing.x + drawing.width
                    chips = [n for n in plan.nodes if isinstance(n, Rectangle) and n.x < right]
                    self.assertEqual(len(chips), 5)
                    self.assertEqual(chips[0].x + chips[-1].x + chips[-1].width, drawing.x + right)
                    self.assertTrue(all(n.y >= drawing.y + drawing.height for n in chips))
                    text = [n for n in plan.nodes if isinstance(n, Text)]
                    self.assertNotIn("gitfetch", [n.text for n in text])
                    for node in text:
                        self.assertGreater(node.x, right)
                        self.assertLessEqual(length(node.text, node.size, node.strong), node.width)
                        self.assertLessEqual(node.y + node.size + 5, height)
                    if document is sparse:
                        bottom = max(n.y + n.size + 5 for n in text)
                        self.assertAlmostEqual(text[0].y, height - bottom, delta=1)

    def test_switching_portraits_only_changes_the_picture(self):
        def pixels(plan):
            with BytesIO() as output:
                scene_png(plan, output)
                with Image.open(output) as image:
                    return image.copy()

        display = self.config["display"]
        with mock.patch("gitfetch.formats.fetch_avatar_image", return_value=self.photo.return_value):
            for theme in ("nord", "photo"):
                display.update(theme=theme, avatar_source="fields")
                field = _profile_plan(self.config, self.user, self.modules, self.document)
                baseline = pixels(field)
                for style in ("original", "ascii", "halfblock", "braille"):
                    with self.subTest(style=style, theme=theme):
                        display.update(avatar_source="profile", export_avatar_style=style)
                        plan = _profile_plan(self.config, self.user, self.modules, self.document)
                        self.assertEqual(plan.colors, field.colors)
                        self.assertEqual(plan.nodes[1:], field.nodes[1:])
                        first = plan.nodes[0]
                        self.assertEqual((first.x, first.y, first.width, first.height), (24, 30, 272, 272))
                        diff = ImageChops.difference(pixels(plan), baseline).getbbox()
                        self.assertIsNotNone(diff)
                        self.assertTrue(diff[0] >= 24 and diff[1] >= 30 and diff[2] <= 296 and diff[3] <= 302)
                        svg = scene_svg(plan)
                        self.assertNotIn("\x1b", svg)
                        self.assertEqual("data:image/png" in svg, style == "original")
                        if style == "original":
                            self.assertIsInstance(first, Picture)
                            continue
                        self.assertIsInstance(first, Drawing)
                        drawing = ET.fromstring(svg).find(".//{*}g[@transform]")
                        if style == "ascii":
                            self.assertTrue(drawing.findall("{*}text"))
                        else:
                            self.assertFalse(drawing.findall("{*}text"))
                            self.assertGreater(len(drawing.findall("{*}rect")), 1)
                            self.assertEqual(bool(drawing.findall("{*}rect[@rx='4']")), style == "braille")

    def test_fields_suppress_native_without_overwriting_preference(self):
        self.config["display"]["avatar_renderer"] = "kitty"
        decision = resolve_preferences(self.config, saved=set(), overrides=[], renderer="kitty", style=None)
        self.assertEqual((decision.renderer, decision.style), ("text", "ascii"))
        self.assertEqual(self.config["display"]["avatar_renderer"], "kitty")
        for table, key in (("display", "avatar_source"), ("display", "theme"), ("artwork", "fields")):
            old = self.config[table][key]
            self.config[table][key] = "invalid"
            with self.assertRaises(ConfigError):
                normalize_config(self.config)
            self.config[table][key] = old
