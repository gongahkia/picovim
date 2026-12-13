"""Screenshot and shell constraints at the CLI boundary, with no live provider."""
import copy
import io
import json
import os
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest import mock

from PIL import Image
from test_avatar_assets import response
from test_fields import sample

from gitfetch.cache import CacheStore
from gitfetch.cli import main
from gitfetch.config import DEFAULT_CONFIG, write_config
from gitfetch.github_api import GitHubAPIError, GitHubContext
from gitfetch.startup import _refresh, snapshot_key


class DailyTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.path = self.root / "config.toml"
        self.cache = CacheStore(self.root / "cache", True, 1800)
        self.config = copy.deepcopy(DEFAULT_CONFIG)
        self.config["display"].update(avatar=False, presentation="modern")
        self.config["profile"].update(username="alex-dev", token_command="secret-command")
        self.config["providers"]["github"]["base_url"] = "https://secret-host.invalid/api/v3"
        self.config["modules"]["contributions"]["enabled"] = False
        self.user = {
            "login": "alex-dev", "name": "secret-name", "company": "secret-company", "location": "secret-place",
            "bio": "secret-bio", "email": "secret-email", "blog": "secret-blog", "public_repos": 4, "followers": 15,
            "following": 2, "public_gists": 0, "total_private_repos": 9, "avatar_url": "https://example.invalid/pic?v=1",
        }
        self.repos = [{"name": "secret-project", "private": False, "languages_url": "public-url"}]
        self.context = GitHubContext("alex-dev", self.user, self.repos, [], False, None, {})
        self.client = mock.Mock(token="", provider_name="github", provider_title="GitHub", language_breakdown_unit="bytes")
        self.client.get_user.return_value = self.user
        self.client.get_repos.return_value = self.repos
        self.client.get_languages.return_value = {"Python": 75, "Rust": 25}
        self.client.get_context.return_value = self.context
        self.client.supports_module.return_value = True
        self.client.module_token_required.side_effect = lambda name, default: default
        self.factory = self.enterContext(mock.patch("gitfetch.cli.create_provider_client", return_value=self.client))
        self.tokens = self.enterContext(mock.patch("gitfetch.cli.get_token", return_value="secret-key"))
        self.plugins = self.enterContext(mock.patch("gitfetch.cli.load_plugin_modules"))
        self.enterContext(mock.patch("gitfetch.cli.cache_dir", return_value=self.cache.directory))
        self.enterContext(mock.patch("gitfetch.images.urlopen", side_effect=AssertionError("unexpected avatar download")))
        self.enterContext(mock.patch("requests.Session.request", side_effect=AssertionError("unexpected request")))
        self.history = self.enterContext(mock.patch("gitfetch.artwork.portrait.read_history", return_value=sample()))
        self.enterContext(mock.patch("shutil.get_terminal_size", return_value=os.terminal_size((100, 30))))

    def run_cli(self, *args, code=0):
        write_config(self.path, self.config)
        with redirect_stdout(io.StringIO()) as stdout, redirect_stderr(io.StringIO()) as stderr:
            status = main(["--config", str(self.path), *args])
        self.assertEqual(status, code, stderr.getvalue())
        if not code:
            self.assertFalse(stderr.getvalue())
        return stdout.getvalue()

    def test_share_is_anonymous_and_filters_before_language_requests(self):
        self.repos.extend([{"private": True, "languages_url": "secret-private"},
                           {"languages_url": "secret-unknown"},
                           {"private": False, "visibility": "internal", "languages_url": "secret-internal"},
                           {"private": False, "archived": True, "languages_url": "secret-archived"}])
        self.config["profile"]["mode"] = "viewer"
        self.config["plugins"].update(modules=["secret-plugin"], paths=["secret-file.py"], allow_unsafe=True)
        self.config["modules"]["personal"]["enabled"] = True
        self.config["modules"]["recent_activity"]["enabled"] = True
        text = self.run_cli("--token", "secret-token", "--share", "--format", "json")
        self.assertNotIn("secret-", text)
        self.assertNotIn("avatar_url", text)
        data = json.loads(text)
        self.assertEqual(data["user"], "alex-dev")
        self.assertEqual(data["modules"]["identity"], {"user": {"login": "alex-dev"}, "provider": "github"})
        self.assertEqual(data["modules"]["stats"], {"public_repos": 4, "followers": 15, "following": 2, "public_gists": 0})
        self.assertEqual(set(data["modules"]), {"identity", "stats", "languages"})
        self.assertEqual(data["modules"]["languages"][0], {"language": "Python", "bytes": 75})
        self.assertEqual(self.factory.call_args.kwargs["token"], "")
        self.assertFalse(self.client.session.trust_env)
        self.client.get_repos.assert_called_once_with("alex-dev", viewer_mode=False)
        self.client.get_languages.assert_called_once_with("public-url")
        self.client.get_context.assert_not_called()
        self.plugins.assert_not_called()
        self.tokens.assert_not_called()

    def test_share_suppresses_local_art_and_personal_details_in_all_exports(self):
        self.config["display"].update(avatar=True, avatar_source="fields")
        self.config["artwork"]["repository"] = "/secret-absolute-path"
        for presentation in ("modern", "classic"):
            for fmt in ("plain", "ansi", "svg", "card"):
                with self.subTest(presentation=presentation, fmt=fmt):
                    text = self.run_cli("--share", "--format", fmt, "--presentation", presentation)
                    self.assertIn("alex-dev", text)
                    self.assertNotIn("secret-", text)
                    self.assertNotIn(self.user["avatar_url"], text)
            path = self.root / f"{presentation}.png"
            self.run_cli("--share", "--presentation", presentation, "--format", "png", "--save", str(path))
            with Image.open(path) as image:
                image.load()
                self.assertEqual(image.size, (720, 360))
                self.assertNotIn("secret-", str(image.info))
        self.history.assert_not_called()

    def test_share_photo_optional_and_no_hidden_module_work(self):
        self.config["display"]["avatar"] = True
        self.config["modules"]["languages"]["enabled"] = False
        self.config["modules"]["stats"]["enabled"] = False
        with mock.patch("gitfetch.images.urlopen", return_value=response()) as download:
            svg = self.run_cli("--share", "--format", "card")
            self.assertIn("data:image/png", svg)
            self.assertNotIn("data:image/png", self.run_cli("--share", "--format", "card", "--no-avatar"))
            download.assert_called_once()
        self.client.get_repos.assert_not_called()
        self.assertNotIn("followers", self.run_cli("--share", "--format", "json"))

    def test_reject_incompatible_modes_and_credential_bearing_endpoints(self):
        for args in (("--share", "org", "name"), ("--startup", "modules", "list"), ("--startup", "--watch", "1"),
                     ("--startup", "--format", "json"), ("--startup", "--refresh"), ("--startup", "--save", "bad"),
                     ("--share", "--base-url", "https://secret-user:secret-key@host.invalid")):
            with self.subTest(args=args):
                self.assertEqual(self.run_cli(*args, code=2), "")
        self.client.get_user.assert_not_called()
        self.tokens.assert_not_called()

    def test_startup_cold_disabled_missing_and_corrupt_cache_are_silent(self):
        self.assertEqual(self.run_cli("--startup"), "")
        self.cache.set(snapshot_key(self.config), {"login": "injected\nmessage", "counts": {}})
        self.assertEqual(self.run_cli("--startup"), "")
        self.assertEqual(self.run_cli("--startup", "--set", "cache.enabled=false"), "")
        self.config["profile"]["username"] = ""
        self.assertEqual(self.run_cli("--startup"), "")
        self.path.write_text("invalid = [", encoding="utf-8")
        with redirect_stdout(io.StringIO()) as out, redirect_stderr(io.StringIO()) as err:
            self.assertEqual(main(["--config", str(self.path), "--startup"]), 0)
        self.assertFalse(out.getvalue() or err.getvalue())
        self.factory.assert_not_called()
        self.tokens.assert_not_called()
        self.plugins.assert_not_called()
        self.history.assert_not_called()

    def test_public_cache_reapplies_appearance_module_order_and_visibility(self):
        self.run_cli("--format", "json")
        data = self.cache.get(snapshot_key(self.config))
        self.assertNotIn("secret-", json.dumps(data))
        self.assertEqual(self.cache._path_for(snapshot_key(self.config)).stat().st_mode & 0o777, 0o600)
        self.config["display"].update(border="rounded", labels={"followers": "Fans"}, format="png")
        self.config["modules"]["order"] = ["stats", "languages", "identity"]
        self.config["modules"]["languages"]["limit"] = 1
        self.tokens.reset_mock()
        self.factory.reset_mock()
        self.plugins.reset_mock()
        text = self.run_cli("--startup")
        self.assertTrue(text.startswith("╭"))
        self.assertIn("Fans", text)
        self.assertIn("Python", text)
        self.assertNotIn("Rust", text)
        self.assertIn("75.0%", text)
        self.assertLess(text.index("Fans"), text.index("@alex-dev"))
        self.assertNotIn("secret-", text)
        self.assertNotIn("Fans", self.run_cli("--startup", "--set", "modules.stats.enabled=false"))
        for args in (("--user", "another"), ("--base-url", "https://other.invalid"), ("--provider", "codeberg"),
                     ("--mode", "viewer"), ("--set", "repo_filters.exclude_forks=false")):
            self.assertFalse(self.run_cli("--startup", *args))
        self.factory.assert_not_called()
        self.tokens.assert_not_called()
        self.plugins.assert_not_called()

    def test_viewer_data_and_unverified_language_aggregates_are_not_cached(self):
        self.config["profile"]["mode"] = "viewer"
        self.run_cli("--format", "json")
        self.assertFalse(self.run_cli("--startup", "--mode", "public"))
        self.config["profile"]["mode"] = "public"
        self.context.viewer_mode = True
        self.run_cli("--format", "json")
        self.assertFalse(self.run_cli("--startup"))
        self.context.viewer_mode = False
        self.repos.append({"private": None, "languages_url": "secret-other"})
        self.run_cli("--format", "json")
        text = self.run_cli("--startup")
        self.assertIn("followers", text)
        self.assertNotIn("Python", text)

    def test_cached_art_is_responsive_recolorable_and_never_read_by_share(self):
        self.config["display"].update(avatar=True, avatar_source="fields")
        ordinary = self.run_cli("--format", "plain")
        self.assertEqual(self.history.call_count, 1)
        self.history.side_effect = AssertionError("startup invoked Git")
        warm = self.run_cli("--startup", "--format", "plain")
        self.assertEqual([s[:48] for s in warm.splitlines()[:24]], [s[:48] for s in ordinary.splitlines()[:24]])
        self.assertNotEqual(warm, self.run_cli("--startup", "--fields", "ridgelines"))
        short = self.run_cli("--startup", "--no-avatar")
        self.assertEqual(self.run_cli("--startup", "--share"), short)
        self.assertEqual(self.run_cli("--startup", "--set", "artwork.repository=/another-checkout"), short)
        with mock.patch("shutil.get_terminal_size", return_value=os.terminal_size((80, 24))):
            small = self.run_cli("--startup", "--fields", "radial-canopy")
            self.assertEqual(len(small.splitlines()), 16)

    def test_cached_photo_recolors_both_portraits_without_another_download(self):
        self.config["display"].update(avatar=True, avatar_source="fields")
        args = ("--theme", "photo", "--color", "--format", "ansi")
        with mock.patch("gitfetch.images.urlopen", return_value=response()) as download:
            live = self.run_cli(*args)
            download.assert_called_once()
        cached = self.run_cli("--startup", "--offline", *args)
        title = live[:live.index("secret-name")].rsplit("\x1b[", 1)[-1]
        self.assertTrue(title.startswith("38;2;"))
        self.assertIn(title + "@alex-dev", cached)
        self.assertNotIn("secret-name", cached)
        self.assertNotIn(title + "@alex-dev", self.run_cli("--startup", "--color", "--theme", "one-dark"))
        self.config["display"]["avatar_source"] = "profile"
        self.assertIn(title + "@alex-dev", self.run_cli("--startup", "--offline", *args))

    def test_cached_avatar_keeps_public_scope_and_respects_current_opt_out(self):
        self.config["display"]["avatar"] = True
        with mock.patch("gitfetch.images.urlopen", return_value=response()) as download:
            self.run_cli("--format", "plain")
            download.assert_called_once()
        text = self.run_cli("--startup", "--offline")
        self.assertNotEqual(text, self.run_cli("--startup", "--no-avatar"))
        self.assertNotIn(self.user["avatar_url"], text)

    def test_startup_with_details_stays_quiet_about_missing_artwork(self):
        self.run_cli("--format", "json")
        self.config["display"].update(avatar=True, avatar_source="fields", details=True)
        for presentation in ("classic", "modern"):
            self.config["display"]["presentation"] = presentation
            text = self.run_cli("--startup")
            self.assertIn("alex-dev", text)
            self.assertNotIn("Fields:", text)
        self.history.assert_not_called()

    def test_background_is_opt_in_stale_only_bounded_and_keeps_last_success(self):
        jobs = []
        def capture(command, **kwargs):
            self.assertNotIn("secret-", str(command))
            self.assertTrue(kwargs["start_new_session"])
            jobs.append(json.load(kwargs["stdin"]))

        with mock.patch("gitfetch.startup.subprocess.Popen", side_effect=capture) as popen:
            self.run_cli("--format", "json")
            warm = self.run_cli("--startup", "--set", "startup.refresh=background")
            popen.assert_not_called()
            self.config["cache"]["ttl_seconds"] = 0
            self.run_cli("--format", "json")
            self.assertEqual(warm, self.run_cli("--startup"))
            self.config["startup"]["refresh"] = "background"
            self.assertEqual(warm, self.run_cli("--startup", "--offline"))
            popen.assert_not_called()
            for _ in range(3):
                self.assertEqual(warm, self.run_cli("--startup"))
            popen.assert_called_once()
            marker = next(self.cache.directory.glob("*.refresh"))
            os.utime(marker, (1, 1))
            for _ in range(2):
                self.assertEqual(warm, self.run_cli("--startup"))
            self.assertEqual(popen.call_count, 2)
        job = jobs[0]
        for key in ("token_command", "secret-key", "secret-project", "artwork", "plugins"):
            self.assertNotIn(key, json.dumps(job))
        with mock.patch("gitfetch.startup.create_provider_client", side_effect=OSError), self.assertRaises(OSError):
            _refresh(job)
        self.assertEqual(warm, self.run_cli("--startup", "--offline"))
        self.user["followers"] = 100
        with mock.patch("gitfetch.startup.create_provider_client", return_value=self.client):
            with (mock.patch.object(self.client, "get_languages", side_effect=GitHubAPIError("retry later")),
                  self.assertRaises(GitHubAPIError)):
                _refresh(job)
            self.assertEqual(warm, self.run_cli("--startup", "--offline"))
            with mock.patch("gitfetch.images.urlopen", side_effect=OSError):
                _refresh({**job, "avatar": True})
            self.assertEqual(warm, self.run_cli("--startup", "--offline"))
            _refresh(job)
        self.assertIn("100 followers", self.run_cli("--startup", "--offline"))
