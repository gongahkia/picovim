import contextlib
import io
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock
from xml.etree import ElementTree

from modern_fixtures import avatar_image

from gitfetch.artwork.palette import photo_theme
from gitfetch.cli import main
from gitfetch.config import preset_config
from gitfetch.formats import render_summary_card_svg
from gitfetch.modes import _render_with_lines
from gitfetch.modules.builtin import ModuleResult


def _write_minimal_config(path: Path) -> None:
    with contextlib.redirect_stdout(io.StringIO()):
        main(["--config", str(path), "config", "init", "--preset", "minimal"])


def _configured_client(mock_client_factory: mock.Mock) -> mock.Mock:
    instance = mock.Mock()
    instance.token = ""
    instance.provider_name = "github"
    instance.provider_title = "GitHub"
    instance.supports_module.return_value = True
    instance.module_token_required.side_effect = lambda _name, default: default
    instance.unsupported_reason.return_value = "unsupported"
    mock_client_factory.return_value = instance
    return instance


class SummaryThemeTests(unittest.TestCase):
    def test_single_owner_photo_colors_summary_and_terminal(self):
        config = preset_config("minimal")
        config["display"].update(theme="photo", avatar=True, svg_columns=100)
        config["_color_force"] = "on"
        image = avatar_image()
        url = "https://example.invalid/org.png"
        modules = [ModuleResult("identity", "Organization", ["@example"], {})]
        scheme = photo_theme(config["display"], image)
        title = ";".join(map(str, bytes.fromhex(scheme.identity[1:])))
        with mock.patch("gitfetch.render._load_avatar", return_value=image) as load, \
                mock.patch("shutil.get_terminal_size", return_value=os.terminal_size((100, 30))):
            ansi = _render_with_lines(config, "ansi", url, modules)
            self.assertIn(f"\x1b[38;2;{title}mOrganization", ansi)
            load.assert_called_once_with(url)
            terminal = _render_with_lines(config, "svg", url, modules)
            self.assertEqual(load.call_count, 2)
            with mock.patch("shutil.get_terminal_size", return_value=os.terminal_size((20, 30))):
                self.assertIn("@example", _render_with_lines(config, "ansi", url, modules))
                self.assertEqual(load.call_count, 2)
        with mock.patch("gitfetch.formats.fetch_avatar_image", return_value=image) as load:
            card = render_summary_card_svg(config, "Example", "@example", modules, url)
            load.assert_called_once_with(url)
        for xml in (terminal, card):
            self.assertEqual(ElementTree.fromstring(xml).find("{*}rect").get("fill"), scheme.background)


@mock.patch("gitfetch.modes.create_provider_client")
class ModesTests(unittest.TestCase):
    def test_repo_subcommand_renders(self, mock_client_factory: mock.Mock) -> None:
        instance = _configured_client(mock_client_factory)
        instance.get_repo.return_value = {
            "full_name": "octocat/Hello-World",
            "description": "First repo",
            "default_branch": "master",
            "stargazers_count": 100,
            "forks_count": 50,
            "watchers_count": 25,
            "open_issues_count": 3,
            "size": 12,
            "owner": {"avatar_url": None},
            "license": {"spdx_id": "MIT"},
        }
        instance.get_repo_languages.return_value = {"Python": 1000, "Markdown": 100}
        instance.get_repo_contributors.return_value = [{"login": "alice", "contributions": 42}]
        instance.get_repo_commits.return_value = [
            {"sha": "abc1234567", "commit": {"message": "first commit", "author": {"name": "alice"}}},
        ]

        with tempfile.TemporaryDirectory() as tmpdir:
            cfg = Path(tmpdir) / "config.toml"
            _write_minimal_config(cfg)
            stdout = io.StringIO()
            with contextlib.redirect_stdout(stdout):
                rc = main([
                    "--config", str(cfg), "--no-avatar", "--no-color",
                    "repo", "octocat/Hello-World",
                ])
            self.assertEqual(rc, 0)
            out = stdout.getvalue()
            self.assertIn("octocat/Hello-World", out)
            self.assertIn("MIT", out)
            self.assertIn("Python", out)
            self.assertIn("alice", out)
            self.assertIn("first commit", out)

    def test_repo_subcommand_json_format(self, mock_client_factory: mock.Mock) -> None:
        instance = _configured_client(mock_client_factory)
        instance.get_repo.return_value = {
            "full_name": "octocat/Hello-World",
            "description": "First repo",
            "default_branch": "master",
            "stargazers_count": 100,
            "forks_count": 50,
            "watchers_count": 25,
            "open_issues_count": 3,
            "size": 12,
            "owner": {"avatar_url": None},
        }
        instance.get_repo_languages.return_value = {"Python": 1000}
        instance.get_repo_contributors.return_value = []
        instance.get_repo_commits.return_value = []

        with tempfile.TemporaryDirectory() as tmpdir:
            cfg = Path(tmpdir) / "config.toml"
            _write_minimal_config(cfg)
            stdout = io.StringIO()
            with contextlib.redirect_stdout(stdout):
                rc = main([
                    "--config", str(cfg), "--no-avatar", "--format", "json",
                    "repo", "octocat/Hello-World",
                ])
            self.assertEqual(rc, 0)
            out = stdout.getvalue()
            self.assertIn('"type": "repository"', out)
            self.assertIn('"languages"', out)

    def test_org_subcommand_renders(self, mock_client_factory: mock.Mock) -> None:
        instance = _configured_client(mock_client_factory)
        instance.get_org.return_value = {
            "login": "github",
            "name": "GitHub",
            "description": "How people build software",
            "public_repos": 100,
            "followers": 1000,
            "avatar_url": None,
        }
        instance.get_org_members.return_value = [{"login": "alice"}, {"login": "bob"}]
        instance.get_org_repos.return_value = [
            {"name": "spec", "language": "Python", "stargazers_count": 500},
            {"name": "docs", "language": "TypeScript", "stargazers_count": 200},
        ]

        with tempfile.TemporaryDirectory() as tmpdir:
            cfg = Path(tmpdir) / "config.toml"
            _write_minimal_config(cfg)
            stdout = io.StringIO()
            with contextlib.redirect_stdout(stdout):
                rc = main([
                    "--config", str(cfg), "--no-avatar", "--no-color",
                    "org", "github",
                ])
            self.assertEqual(rc, 0)
            out = stdout.getvalue()
            self.assertIn("@github", out)
            self.assertIn("spec", out)
            self.assertIn("alice", out)
            self.assertIn("stars in fetched repos: 700", out)

    def test_compare_subcommand_renders_two_users(self, mock_client_factory: mock.Mock) -> None:
        instance = _configured_client(mock_client_factory)

        def fake_context(username, mode, repo_filters, include_graphql):
            ctx = mock.Mock()
            ctx.user = {
                "login": username,
                "name": username.title(),
                "created_at": "2010-01-01T00:00:00Z",
                "public_repos": 5,
                "public_gists": 0,
                "followers": 10,
                "following": 0,
                "updated_at": "2024-01-01T00:00:00Z",
                "avatar_url": None,
            }
            ctx.repos = []
            ctx.events = []
            ctx.viewer_mode = False
            ctx.authenticated_login = None
            ctx.graphql = {}
            return ctx

        instance.get_context.side_effect = fake_context

        with tempfile.TemporaryDirectory() as tmpdir:
            cfg = Path(tmpdir) / "config.toml"
            _write_minimal_config(cfg)
            stdout = io.StringIO()
            with contextlib.redirect_stdout(stdout):
                rc = main([
                    "--config", str(cfg), "--no-avatar", "--no-color",
                    "compare", "alice", "bob", "--column-width", "40",
                ])
            self.assertEqual(rc, 0)
            out = stdout.getvalue()
            self.assertIn("@alice", out)
            self.assertIn("@bob", out)
