import copy
import os
import tempfile
import tomllib
import unittest
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path
from unittest import mock
from xml.etree import ElementTree

from modern_fixtures import DIMENSIONS, fixture

from gitfetch.appearance import FactStyle, apply_style, export_style
from gitfetch.cli import main
from gitfetch.config import DEFAULT_CONFIG, ConfigError, load_config, normalize_config, to_toml, write_config
from gitfetch.github_api import GitHubContext
from gitfetch.modules.builtin import module_contributions, module_personal
from gitfetch.render import render_output
from gitfetch.semantics import Measurement
from gitfetch.terminal_text import cell_width, sanitize_text


def calendar(counts):
    days = [{"date": f"2026-01-{i:02}", "contributionCount": n}
            for i, n in enumerate(counts, 1) if n is not None]
    graphql = {"contributionsCollection": {"contributionCalendar": {"weeks": [{"contributionDays": days}]}}}
    return GitHubContext("alex-dev", {"login": "alex-dev"}, [], [], False, None, graphql)


class PersonalTests(unittest.TestCase):
    def setUp(self):
        self.config = copy.deepcopy(DEFAULT_CONFIG)
        self.settings = self.config["modules"]["personal"]
        self.settings.update(days=7)

    def test_recent_window_is_dated_ranked_and_ordered(self):
        ctx = calendar([200, 1, 1, 0, 3, 8, 2, 0])
        self.settings.update(fields=["longest_streak", "busiest_weekday", "active_days"])
        result = module_personal(self.config, ctx, mock.Mock())
        self.assertEqual(result.data, {"active_days": 5, "busiest_weekday": "Tuesday", "longest_streak": 3,
                                       "observed_days": 7, "start": "2026-01-02", "end": "2026-01-08"})
        self.assertTrue(result.lines[0].startswith("Longest streak"))
        self.assertIn("5 of 7 observed", result.lines[2])
        self.assertEqual(result.measurements["contributions"].value, 15)

    def test_partial_unknown_and_missing_data_never_imply_an_unbroken_run(self):
        for counts in ([2, 3, None, 4, 3, 0, 0], [1, 0], [2, 0, 0, 0, 0, 0, 0]):
            with self.subTest(counts=counts):
                ctx = calendar(counts)
                if counts[1] == 0 and len(counts) == 7:
                    ctx.measurements["contributions"] = Measurement(2, "forgejo", "actions", coverage="unknown")
                result = module_personal(self.config, ctx, mock.Mock())
                self.assertNotIn("busiest_weekday", result.data)
                self.assertNotIn("longest_streak", result.data)
                self.assertIn("coverage", result.lines[-1])
                self.assertEqual(result.data["observed_days"], len(counts) - counts.count(None))
        self.assertTrue(module_personal(self.config, calendar([]), mock.Mock()).hidden)

    def test_tied_days_and_unavailable_selection(self):
        ctx = calendar([0] * 7)
        result = module_personal(self.config, ctx, mock.Mock())
        self.assertEqual(result.data["active_days"], 0)
        self.assertEqual(result.data["longest_streak"], 0)
        self.assertNotIn("busiest_weekday", result.data)
        self.settings.update(fields=["busiest_weekday"])
        self.assertTrue(module_personal(self.config, calendar([1] * 7), mock.Mock()).hidden)

    def test_invalid_fields_and_window(self):
        for key, value in (("fields", []), ("fields", ["active_days"] * 2), ("fields", ["name"]),
                           ("fields", [1]), ("days", 0), ("days", 367), ("days", True)):
            with self.subTest(key=key, value=value), self.assertRaises(ConfigError):
                config = copy.deepcopy(DEFAULT_CONFIG)
                config["modules"]["personal"][key] = value
                normalize_config(config)


class AppearanceTests(unittest.TestCase):
    def setUp(self):
        self.config = copy.deepcopy(DEFAULT_CONFIG)
        self.display = self.config["display"]
        self.display.update(avatar=False, presentation="modern", border="rounded", label_align="right",
                            separator=" › ", labels={"public_repos": "Projects", "following": "关注"})
        self.user, self.mods, self.doc = fixture(secondary=False)

    def test_unicode_labels_align_and_optional_glyphs_are_explicit(self):
        values = {"public_repos": "42", "following": "87"}
        lines = FactStyle.from_display(self.display).lines(values)
        self.assertEqual(lines, ["Projects › 42", "    关注 › 87"])
        self.display["icons"] = "nerd"
        icons = FactStyle.from_display(self.display).lines(values)
        self.assertTrue(icons[0].endswith(lines[0]))
        self.assertGreater(cell_width(icons[0]), cell_width(lines[0]))

    def test_borders_preserve_bounds_and_plain_text(self):
        for width, height in DIMENSIONS + ((9, 6), (24, 8)):
            with self.subTest(width=width, height=height), mock.patch(
                "gitfetch.render.shutil.get_terminal_size", return_value=os.terminal_size((width, height))
            ):
                self.config["_color_force"] = "on"
                text = render_output(self.config, self.user, self.mods, "ansi", document=self.doc)
                plain = render_output(self.config, self.user, self.mods, "plain", document=self.doc)
                lines = text.splitlines()
                self.assertEqual([sanitize_text(line) for line in lines], plain.splitlines())
                self.assertLessEqual(len(lines), height-2)
                self.assertTrue(all(cell_width(line) <= width for line in lines))
                if width >= 24 and height >= 8:
                    self.assertTrue(text.startswith("╭") and text.endswith("╯"))
                    self.assertEqual(len({cell_width(line) for line in lines}), 1)
                if width >= 80:
                    self.assertIn("Projects › 42", plain)

    def test_classic_and_modern_terminal_and_card_exports(self):
        self.display.update(border="single")
        result = render_output(self.config, self.user, self.mods, "svg", document=self.doc)
        self.assertIn("Projects › 42", result)
        self.assertIn('stroke="', result)
        self.assertIn("Projects", render_output(self.config, self.user, self.mods, "card", document=self.doc))
        self.display.update(presentation="classic")
        text = render_output(self.config, self.user, self.mods, "plain", document=self.doc)
        self.assertTrue(text.startswith("┌") and text.endswith("┘"))
        from gitfetch.formats import render_terminal_svg
        legacy = render_terminal_svg("\x1b[41mtest\x1b[0m  row\n\x1b[42mBG", self.config)
        root = ElementTree.fromstring(legacy)
        self.assertFalse(root.findall(".//{*}text/{*}rect"))
        self.assertEqual(len(root.findall(".//{*}rect")), 3)

    def test_calendar_styles_across_presentations(self):
        for style, peak in (("dots", "●"), ("braille", "⣿"), ("blocks", "█")):
            self.config["modules"]["contributions"]["style"] = style
            result = module_contributions(self.config, calendar([0, None, 2, 1, 5, 3]), mock.Mock())
            self.assertIn(peak, "".join(result.lines))
            if style != "blocks":
                self.assertIn("?", "".join(result.lines))
            self.assertIn(peak, render_output(self.config, self.user, self.mods, "svg", document=self.doc))


class StyleTests(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.path, self.style = root / "config.toml", root / "look.toml"
        self.config = copy.deepcopy(DEFAULT_CONFIG)
        self.config["profile"].update(username="secret-user", token_command="secret-command")
        self.config["artwork"].update(repository="secret-repo")
        self.config["plugins"].update(paths=["secret-path"])
        self.config["display"].update(avatar_source="fields", theme="one-dark", labels={"public_repos": "Repos"})
        self.config["modules"]["contributions"]["style"] = "dots"
        write_config(self.path, self.config)

    def test_export_import_and_temporary_style_preserve_local_preferences(self):
        with redirect_stdout(StringIO()):
            self.assertEqual(main(["--config", str(self.path), "config", "export-style", "--save", str(self.style)]), 0)
        text = self.style.read_text()
        self.assertNotIn("secret", text)
        self.assertNotIn("github.com", text)
        self.assertNotIn("avatar", text)
        self.assertEqual(tomllib.loads(text), export_style(self.config))
        target = copy.deepcopy(DEFAULT_CONFIG)
        target["profile"].update(username="recipient")
        write_config(self.path, target)
        with redirect_stdout(StringIO()):
            self.assertEqual(main(["--config", str(self.path), "--style", str(self.style), "--graphics-info"]), 0)
            self.assertEqual(load_config(self.path), target)
            self.assertEqual(main(["--config", str(self.path), "config", "import-style", str(self.style)]), 0)
        loaded = load_config(self.path)
        self.assertEqual(export_style(loaded), export_style(self.config))
        self.assertEqual(loaded["profile"], target["profile"])
        self.assertEqual(loaded["display"]["avatar_source"], "profile")

    def test_style_and_config_migrate_art_palette_into_one_theme(self):
        for theme, palette, expected in (("one-dark", "profile", "one-dark"), ("default", "profile", "auto"),
                                         ("default", "theme", "default"), ("photo", "theme", "photo")):
            display = {"theme": theme, "palette": palette}
            self.style.write_text(to_toml({"display": display}))
            config = copy.deepcopy(self.config)
            apply_style(config, self.style)
            self.assertEqual(config["display"]["theme"], expected)
            self.assertNotIn("palette", config["display"])
            self.assertNotIn("palette", export_style(config)["display"])
            config["display"].update(display)
            write_config(self.path, config)
            self.assertEqual(load_config(self.path)["display"]["theme"], expected)
        self.style.write_text('[display]\npalette = "unknown"\n')
        with self.assertRaisesRegex(ConfigError, "display.theme"):
            apply_style(self.config, self.style)

    def test_export_cannot_overwrite_config_including_an_alias(self):
        self.style.hardlink_to(self.path)
        before = self.path.read_bytes()
        with redirect_stderr(StringIO()):
            for path in (self.path, self.style):
                self.assertEqual(main(["--config", str(self.path), "--save", str(path), "config", "export-style"]), 2)
        self.assertEqual(before, self.path.read_bytes())

    def test_import_preserves_named_profiles_and_plugin_values_in_a_shared_directory(self):
        self.path.parent.chmod(0o750)
        mode = self.path.parent.stat().st_mode
        self.path.write_text(
            '[profiles."work.name"]\nusername = "alex"\n'
            '[plugins.extra]\nitems = [{"a.b" = 1.5, date = 2026-02-01}]\nmessage = "a\\nb"\n'
        )
        self.style.write_text('display.theme = "base24-material"\n')
        expected = load_config(self.path)
        expected["display"]["theme"] = "base24-material"
        with redirect_stdout(StringIO()):
            self.assertEqual(main(["--config", str(self.path), "config", "import-style", str(self.style)]), 0)
        self.assertEqual(load_config(self.path), expected)
        self.assertEqual(self.path.parent.stat().st_mode, mode)

    def test_untrusted_styles_are_rejected_atomically(self):
        for payload in ({"plugins": {"allow_unsafe": True}}, {"display": {"avatar": True}},
                        {"display": {"labels": {"company": "oops"}}}, {"modules": {"personal": {"enabled": True}}},
                        {"modules": {"contributions": {"style": "unknown"}}}, {"display": {"colors": {"text": "url()"}}},
                        {"display": {"border": "bogus"}}, {"display": {"separator": "very wide"}},
                        {"display": {"icons": "yes"}}, {"display": {"labels": {"following": 42}}},
                        {"display": {"label_align": "outside"}}, {"display": {"labels": {"followers": "x" * 33}}}):
            self.style.write_text(to_toml(payload))
            before = copy.deepcopy(self.config)
            with self.subTest(payload=payload), self.assertRaises(ConfigError):
                apply_style(self.config, self.style)
            self.assertEqual(self.config, before)
        for text in ('display.separator = "\\u001B[31m"', "#" * 65537):
            self.style.write_text(text)
            with self.assertRaises(ConfigError):
                apply_style(self.config, self.style)


class ThemeTests(unittest.TestCase):
    def test_all_theme_names_work_as_flags_and_dotted_overrides(self):
        from gitfetch.cli import build_parser
        from gitfetch.config import set_override
        from gitfetch.design import THEMES

        parser = build_parser()
        config = copy.deepcopy(DEFAULT_CONFIG)
        for name in THEMES:
            self.assertEqual(parser.parse_args(["--theme", name]).theme, name)
            set_override(config, "display.theme", name)
            self.assertEqual(config["display"]["theme"], name)
            normalize_config(config)

    def test_theme_browser_is_searchable_works_offline_and_pipes_plain_names(self):
        from gitfetch.completions import script_for
        from gitfetch.design import THEMES
        with mock.patch("gitfetch.cli.load_config", side_effect=AssertionError("read profile")), \
                mock.patch("gitfetch.cli.create_provider_client", side_effect=AssertionError("requested provider")):
            with redirect_stdout(StringIO()) as out:
                self.assertEqual(main(["themes"]), 0)
            self.assertEqual(out.getvalue().splitlines(), sorted(THEMES))
            with redirect_stdout(StringIO()) as out:
                self.assertEqual(main(["--color", "themes", "NIGHT-OWL"]), 0)
            self.assertIn("\x1b[38;2;", out.getvalue())
            self.assertIn("night-owl", out.getvalue())
            self.assertNotIn("dracula", out.getvalue())
            with redirect_stdout(StringIO()) as out:
                self.assertEqual(main(["--color", "themes", "photo"]), 0)
            self.assertIn("photo  (from the profile picture)", out.getvalue())
            self.assertNotIn("██", out.getvalue())
        for shell in ("fish", "bash", "zsh"):
            script = script_for(shell)
            for name in ("night-owl", "vscode-dark", "github-light", "tokyo-night", "trellis", "export-style"):
                self.assertIn(name, script)

    def test_bundled_color_roles_contrast_with_their_surfaces(self):
        from colorsys import hls_to_rgb

        from PIL import Image

        from gitfetch.artwork.palette import palette, photo_theme
        from gitfetch.design import PALETTES
        from gitfetch.export_design import export_colors

        def luminance(color):
            def linear(value):
                v = value / 255
                return v / 12.92 if v <= .04045 else ((v + .055) / 1.055) ** 2.4

            r, g, b = map(linear, bytes.fromhex(color[1:]))
            return .2126*r + .7152*g + .0722*b + .05

        self.assertGreater(len(set(PALETTES.values())), 500)
        self.assertEqual(len({PALETTES[name] for name in ("material", "base16-material", "base24-material")}), 3)
        schemes = [(name, None) for name in PALETTES]
        for hue in range(24):
            rgb = tuple(round(c * 255) for c in hls_to_rgb(hue / 24, .5, 1))
            scheme = photo_theme({"theme": "photo"}, Image.new("RGB", (1, 1), rgb))
            self.assertIsNotNone(scheme)
            schemes.append(("photo", scheme))
        for name, scheme in schemes:
            self.assertRegex(name, "^[a-z0-9-]+$")
            colors = export_colors({"theme": name}, card=True, scheme=scheme)
            bg = luminance(colors["background"])
            for key in ("identity", "heading", "text", "muted", "handle", "accent", "language", "contribution"):
                fg = luminance(colors[key])
                self.assertGreaterEqual(max(fg/bg, bg/fg), 4.5, (name, key))
                track = luminance(colors["surface"])
                self.assertGreaterEqual(max(fg/track, track/fg), 3.0, (name, key))
            tones = [luminance("#" + bytes(c).hex()) for c in palette({"theme": name}, scheme)]
            for ink in (1, 2, 3, 4, 5):
                for paper in (0, 7, 8, 10):
                    ratio = tones[ink] / tones[paper]
                    self.assertGreaterEqual(max(ratio, 1/ratio), 3.0, (name, ink, paper))
