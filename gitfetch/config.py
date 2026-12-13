import copy
import json
import os
import re
import tempfile
import tomllib
from datetime import date, time
from pathlib import Path
from typing import Any

from gitfetch.appearance import GRAPH_STYLES, PERSONAL_FIELDS, validate_appearance

DEFAULT_MODULE_ORDER = [
    "identity",
    "stats",
    "languages",
    "contributions",
]

SUPPORTED_PROVIDERS = ["github", "gitlab", "bitbucket", "gitea", "forgejo", "codeberg"]

PROVIDER_TOKEN_ENVS = {
    "github": "GITHUB_TOKEN",
    "gitlab": "GITLAB_TOKEN",
    "bitbucket": "BITBUCKET_TOKEN",
    "gitea": "GITEA_TOKEN",
    "forgejo": "FORGEJO_TOKEN",
    "codeberg": "CODEBERG_TOKEN",
}

OPTIONAL_MODULES = [
    "personal",
    "sparkline",
    "streaks",
    "pull_requests",
    "issues",
    "pinned",
    "rate_limit",
    "social_accounts",
    "organizations",
    "starred",
    "watched",
    "gists",
    "recent_activity",
    "showcase",
    "sponsors",
    "profile_readme",
    "top_repos",
    "releases",
    "discussions",
    "actions_status",
    "repo_health",
    "topics",
    "dependencies",
    "security_advisories",
    "packages",
    "contribution_breakdown",
    "commit_cadence",
    "maintainer_activity",
]

DEFAULT_CONFIG: dict[str, Any] = {
    "profile": {
        "provider": "github",
        "username": "",
        "mode": "public",
        "token_env": "GITHUB_TOKEN",
        "token_command": "",
    },
    "providers": {
        "github": {
            "base_url": "https://api.github.com",
            "token_env": "GITHUB_TOKEN",
        },
        "gitlab": {
            "base_url": "https://gitlab.com/api/v4",
            "token_env": "GITLAB_TOKEN",
        },
        "bitbucket": {
            "base_url": "https://api.bitbucket.org/2.0",
            "token_env": "BITBUCKET_TOKEN",
            "auth_mode": "bearer",
            "auth_username": "",
        },
        "gitea": {
            "base_url": "https://gitea.com/api/v1",
            "token_env": "GITEA_TOKEN",
        },
        "forgejo": {
            "base_url": "",
            "token_env": "FORGEJO_TOKEN",
        },
        "codeberg": {
            "base_url": "https://codeberg.org/api/v1",
            "token_env": "CODEBERG_TOKEN",
        },
    },
    "profiles": {},
    "plugins": {
        "paths": [],
        "modules": [],
        "allow_unsafe": False,
    },
    "cache": {
        "enabled": True,
        "ttl_seconds": 1800,
    },
    "startup": {"refresh": "manual"},
    "artwork": {"fields": "type-map", "repository": ""},
    "display": {
        "avatar": True,
        "avatar_source": "profile",
        "labels": {},
        "separator": "",
        "label_align": "left",
        "icons": "none",
        "border": "none",
        "avatar_width": 100,
        "ascii_ramp": "BS#&@$%*!:.",
        "heatmap_weeks": 12,
        "theme": "auto",
        "color": True,
        "layout": "split",
        "presentation": "auto",
        "visual_preset": "balanced",
        "colors": {},
        "details": False,
        "show_empty": False,
        "margin": 0,
        "format": "ansi",
        "avatar_style": "ascii",
        "avatar_renderer": "text",
        "avatar_fit": "auto",
        "avatar_color": "auto",
        "svg_font_family": "Gitfetch, JetBrains Mono, monospace",
        "card_language_icons": True,
        "card_width": 720,
        "card_height": 360,
        "export_style": "auto",
        "export_avatar_fit": "auto",
        "export_avatar_style": "original",
        "svg_columns": 100,
        "svg_rows": 40,
    },
    "repo_filters": {
        "exclude_forks": True,
        "exclude_archived": True,
        "exclude_templates": True,
    },
    "modules": {
        "order": DEFAULT_MODULE_ORDER + OPTIONAL_MODULES,
        "identity": {
            "enabled": True,
            "hide_if_empty": True,
        },
        "stats": {
            "enabled": True,
            "hide_if_empty": True,
        },
        "languages": {
            "enabled": True,
            "hide_if_empty": True,
            "limit": 5,
            "workers": 4,
            "max_repos": 40,
        },
        "personal": {
            "enabled": False,
            "hide_if_empty": True,
            "days": 49,
            "fields": list(PERSONAL_FIELDS),
        },
        "contributions": {
            "style": "blocks",
            "enabled": True,
            "hide_if_empty": True,
        },
        "sparkline": {
            "enabled": False,
            "hide_if_empty": True,
            "days": 30,
        },
        "streaks": {
            "enabled": False,
            "hide_if_empty": True,
        },
        "pull_requests": {
            "enabled": False,
            "hide_if_empty": True,
        },
        "issues": {
            "enabled": False,
            "hide_if_empty": True,
        },
        "pinned": {
            "enabled": False,
            "hide_if_empty": True,
            "limit": 6,
        },
        "rate_limit": {
            "enabled": False,
            "hide_if_empty": True,
        },
        "social_accounts": {
            "enabled": False,
            "hide_if_empty": True,
            "limit": 5,
        },
        "organizations": {
            "enabled": False,
            "hide_if_empty": True,
            "limit": 8,
        },
        "starred": {
            "enabled": False,
            "hide_if_empty": True,
            "limit": 5,
        },
        "watched": {
            "enabled": False,
            "hide_if_empty": True,
            "limit": 5,
        },
        "gists": {
            "enabled": False,
            "hide_if_empty": True,
            "limit": 5,
        },
        "recent_activity": {
            "enabled": False,
            "hide_if_empty": True,
            "limit": 5,
        },
        "showcase": {
            "enabled": False,
            "hide_if_empty": True,
            "limit": 5,
        },
        "sponsors": {
            "enabled": False,
            "hide_if_empty": True,
        },
        "profile_readme": {
            "enabled": False,
            "hide_if_empty": True,
            "max_lines": 4,
        },
        "top_repos": {
            "enabled": False,
            "hide_if_empty": True,
            "limit": 5,
        },
        "releases": {
            "enabled": False,
            "hide_if_empty": True,
            "limit": 5,
            "repos_limit": 8,
        },
        "discussions": {
            "enabled": False,
            "hide_if_empty": True,
            "limit": 5,
            "repos_limit": 8,
        },
        "actions_status": {
            "enabled": False,
            "hide_if_empty": True,
            "limit": 5,
            "repos_limit": 8,
        },
        "repo_health": {
            "enabled": False,
            "hide_if_empty": True,
        },
        "topics": {
            "enabled": False,
            "hide_if_empty": True,
            "limit": 8,
        },
        "dependencies": {
            "enabled": False,
            "hide_if_empty": True,
            "limit": 6,
            "repos_limit": 5,
        },
        "security_advisories": {
            "enabled": False,
            "hide_if_empty": True,
            "limit": 5,
            "repos_limit": 8,
        },
        "packages": {
            "enabled": False,
            "hide_if_empty": True,
            "limit": 5,
            "types": ["container", "npm", "maven", "rubygems", "nuget"],
        },
        "contribution_breakdown": {
            "enabled": False,
            "hide_if_empty": True,
        },
        "commit_cadence": {
            "enabled": False,
            "hide_if_empty": True,
            "days": 30,
        },
        "maintainer_activity": {
            "enabled": False,
            "hide_if_empty": True,
        },
    },
}

PRESETS: dict[str, dict[str, Any]] = {
    "minimal": {
        "display": {"avatar": False},
        "modules": {
            "order": ["identity", "stats", "languages"],
            "identity": {"enabled": True},
            "stats": {"enabled": True},
            "languages": {"enabled": True},
            "contributions": {"enabled": False},
        },
    },
    "compact": {
        "display": {"avatar": True, "layout": "stack"},
        "modules": {
            "order": ["identity", "stats", "languages", "contributions"],
        },
    },
    "full": {
        "modules": {
            "identity": {"enabled": True},
            "stats": {"enabled": True},
            "languages": {"enabled": True},
            "contributions": {"enabled": True},
            "social_accounts": {"enabled": True},
            "organizations": {"enabled": True},
            "starred": {"enabled": True},
            "watched": {"enabled": True},
            "gists": {"enabled": True},
            "recent_activity": {"enabled": True},
            "showcase": {"enabled": True},
            "sponsors": {"enabled": True},
            "profile_readme": {"enabled": True},
            "top_repos": {"enabled": True},
        },
    },
    "showcase": {
        "modules": {
            "order": [
                "identity",
                "stats",
                "showcase",
                "top_repos",
                "profile_readme",
                "recent_activity",
                "social_accounts",
            ],
            "showcase": {"enabled": True},
            "top_repos": {"enabled": True},
            "profile_readme": {"enabled": True},
            "recent_activity": {"enabled": True},
            "social_accounts": {"enabled": True},
        },
    },
}

MODULE_METADATA: dict[str, dict[str, Any]] = {
    "identity": {"token_required": False, "description": "Name, bio, company, blog, and location."},
    "stats": {"token_required": False, "description": "Age, repo counts, followers, and recent activity."},
    "languages": {"token_required": False, "description": "Top languages rolled up across repositories."},
    "personal": {"token_required": True, "description": "Active days, busiest weekday and longest observed streak."},
    "contributions": {"token_required": True, "description": "GraphQL contribution heatmap."},
    "sparkline": {"token_required": True, "description": "Single-line cadence sparkline of recent days."},
    "streaks": {"token_required": True, "description": "Current and longest contribution streaks."},
    "pull_requests": {"token_required": True, "description": "Open / merged / closed pull request totals."},
    "issues": {"token_required": True, "description": "Open / closed issue totals."},
    "pinned": {"token_required": True, "description": "Pinned repositories and gists from the profile."},
    "rate_limit": {"token_required": False, "description": "Live API rate-limit usage and reset window."},
    "social_accounts": {"token_required": False, "description": "Public social links from the social accounts API."},
    "organizations": {"token_required": False, "description": "Public organizations the user belongs to."},
    "starred": {"token_required": False, "description": "Recently starred repositories."},
    "watched": {"token_required": False, "description": "Recently watched repositories."},
    "gists": {"token_required": False, "description": "Recent public gists."},
    "recent_activity": {"token_required": False, "description": "Recent public GitHub events."},
    "showcase": {"token_required": True, "description": "Pinned profile items via GraphQL."},
    "sponsors": {"token_required": True, "description": "Sponsor listing availability via GraphQL."},
    "profile_readme": {"token_required": False, "description": "Summary from the profile README repository."},
    "top_repos": {"token_required": False, "description": "Top repositories by stars."},
    "releases": {"token_required": False, "description": "Recent releases from owned repositories."},
    "discussions": {"token_required": True, "description": "Discussion counts across recent repositories."},
    "actions_status": {"token_required": False, "description": "Latest GitHub Actions run status by repository."},
    "repo_health": {"token_required": False, "description": "Repository hygiene and maintenance signals."},
    "topics": {"token_required": False, "description": "Top repository topics across the profile."},
    "dependencies": {"token_required": False, "description": "Dependency SBOM package summary for recent repositories."},
    "security_advisories": {"token_required": True, "description": "Repository security advisory summary."},
    "packages": {"token_required": False, "description": "Public GitHub Packages summary."},
    "contribution_breakdown": {"token_required": True, "description": "Commit, issue, PR, and review contribution totals."},
    "commit_cadence": {"token_required": False, "description": "Recent commit cadence from contribution data or public events."},
    "maintainer_activity": {"token_required": False, "description": "Recent repository maintenance activity."},
}


class ConfigError(RuntimeError):
    pass


def config_dir() -> Path:
    return Path.home() / ".config" / "gitfetch"


def config_path() -> Path:
    return config_dir() / "config.toml"


def legacy_config_path() -> Path:
    return config_dir() / ".gitfetchConfig"


def cache_dir() -> Path:
    return Path.home() / ".cache" / "gitfetch"


def _merge(base: dict[str, Any], override: dict[str, Any]) -> dict[str, Any]:
    for key, value in override.items():
        if isinstance(value, dict) and isinstance(base.get(key), dict):
            _merge(base[key], value)
        else:
            base[key] = value
    return base


def preset_config(name: str) -> dict[str, Any]:
    if name not in PRESETS:
        raise ConfigError(f"unknown preset: {name}")
    data = copy.deepcopy(DEFAULT_CONFIG)
    return _merge(data, copy.deepcopy(PRESETS[name]))


def migrate_legacy_username() -> str | None:
    legacy = legacy_config_path()
    if not legacy.exists():
        return None
    try:
        payload = json.loads(legacy.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    if not isinstance(payload, dict):
        return None
    username = payload.get("username")
    if isinstance(username, str) and username.strip():
        return username.strip()
    return None


def load_config(path: Path | None = None, *, explicit_display: set[str] | None = None) -> dict[str, Any]:
    target = path or config_path()
    data = copy.deepcopy(DEFAULT_CONFIG)
    if target.exists():
        try:
            parsed = tomllib.loads(target.read_text(encoding="utf-8"))
        except (OSError, UnicodeError, tomllib.TOMLDecodeError) as exc:
            raise ConfigError(f"invalid config at {target}: {exc}") from exc
        _merge(data, parsed)
        if explicit_display is not None and isinstance(parsed.get("display"), dict):
            explicit_display.update(parsed["display"])
    else:
        legacy_username = migrate_legacy_username()
        if legacy_username:
            data["profile"]["username"] = legacy_username
    normalize_config(data)
    return data


def _validate_known_config_types(value: Any, template: Any, path: str) -> None:
    """Validate values represented by the built-in configuration schema.

    Unknown plugin keys remain intentionally unconstrained.
    """
    if isinstance(template, dict):
        if not isinstance(value, dict):
            raise ConfigError(f"{path} must be a table")
        for key, child_template in template.items():
            if key in value:
                _validate_known_config_types(value[key], child_template, f"{path}.{key}")
        return
    if isinstance(template, list):
        if not isinstance(value, list):
            raise ConfigError(f"{path} must be an array")
        if template:
            item_template = template[0]
            for index, item in enumerate(value):
                _validate_known_config_types(item, item_template, f"{path}[{index}]")
        return
    if isinstance(template, bool):
        if not isinstance(value, bool):
            raise ConfigError(f"{path} must be a boolean")
    elif isinstance(template, int):
        if isinstance(value, bool) or not isinstance(value, int):
            raise ConfigError(f"{path} must be an integer")
    elif isinstance(template, str) and not isinstance(value, str):
        raise ConfigError(f"{path} must be a string")


def normalize_config(config: dict[str, Any]) -> None:
    for section in ("profile", "providers", "plugins", "cache", "display", "repo_filters", "modules"):
        if not isinstance(config.get(section), dict):
            raise ConfigError(f"{section} must be a table")
    _validate_known_config_types(config, DEFAULT_CONFIG, "config")
    modules = config["modules"]
    order = modules.get("order", DEFAULT_MODULE_ORDER + OPTIONAL_MODULES)
    if not isinstance(order, list) or not all(isinstance(name, str) for name in order):
        raise ConfigError("modules.order must be an array of module names")
    for name in MODULE_METADATA:
        if not isinstance(modules.get(name, {}), dict):
            raise ConfigError(f"modules.{name} must be a table")
    plugins = config["plugins"]
    if not isinstance(plugins.get("paths", []), list) or not isinstance(plugins.get("modules", []), list):
        raise ConfigError("plugins.paths and plugins.modules must be arrays")
    if not isinstance(config["repo_filters"], dict):
        raise ConfigError("repo_filters must be a table")
    seen: list[str] = []
    normalized_order: list[str] = []
    for name in order:
        if name in MODULE_METADATA and name not in seen:
            seen.append(name)
            normalized_order.append(name)
    for name in MODULE_METADATA:
        if name not in seen:
            normalized_order.append(name)
    modules["order"] = normalized_order
    provider = str(config["profile"].get("provider", "github")).lower()
    if provider not in SUPPORTED_PROVIDERS:
        raise ConfigError(f"profile.provider must be one of: {', '.join(SUPPORTED_PROVIDERS)}")
    config["profile"]["provider"] = provider
    providers = config.setdefault("providers", {})
    for name in SUPPORTED_PROVIDERS:
        provider_config = providers.setdefault(name, {})
        default_provider = DEFAULT_CONFIG["providers"][name]
        provider_config.setdefault("base_url", default_provider["base_url"])
        provider_config.setdefault("token_env", default_provider["token_env"])
        if name == provider and not str(provider_config.get("base_url", "")).strip():
            raise ConfigError(f"providers.{name}.base_url must not be empty")
        if name == "bitbucket" and provider_config.get("auth_mode") not in {"bearer", "basic"}:
            raise ConfigError("providers.bitbucket.auth_mode must be 'bearer' or 'basic'")
        if name == "bitbucket" and provider_config.get("auth_mode") == "basic" and not str(provider_config.get("auth_username", "")).strip():
            raise ConfigError("providers.bitbucket.auth_username is required when auth_mode is 'basic'")
    if config["profile"].get("mode") not in {"public", "viewer"}:
        raise ConfigError("profile.mode must be 'public' or 'viewer'")
    if config["display"].get("layout") not in {"split", "stack"}:
        raise ConfigError("display.layout must be 'split' or 'stack'")
    if config["display"].get("presentation", "auto") not in {"auto", "modern", "classic"}:
        raise ConfigError("display.presentation must be 'auto', 'modern', or 'classic'")
    for key, message, minimum in (
        ("avatar_width", "display.avatar_width must be greater than 0", 1),
        ("heatmap_weeks", "display.heatmap_weeks must be greater than 0", 1),
        ("margin", "display.margin must be non-negative", 0),
    ):
        value = config["display"].get(key)
        if isinstance(value, bool) or not isinstance(value, int) or value < minimum:
            raise ConfigError(message)
    from gitfetch.design import HEX_COLOR, THEMES, VISUAL_PRESETS, validate_colors
    display = config["display"]
    theme = display.get("theme", "auto")
    if theme not in THEMES:
        raise ConfigError(f"display.theme '{theme}' is not a known theme; see 'gitfetch themes'")
    # Older styles selected a separate Fields palette. Keep an explicit named
    # theme authoritative and preserve the old default or photo opt-out.
    if "palette" in display:
        legacy = display.pop("palette")
        if legacy not in ("profile", "theme"):
            raise ConfigError("display.palette has been replaced by display.theme")
        if theme in ("auto", "default"):
            display["theme"] = "auto" if legacy == "profile" else "default"
    if config["display"].get("visual_preset", "balanced") not in VISUAL_PRESETS:
        raise ConfigError("display.visual_preset must be balanced, compact, or showcase")
    try:
        validate_colors(config["display"].get("colors", {}))
        validate_appearance(config["display"])
    except (ValueError, TypeError) as exc:
        raise ConfigError(str(exc)) from exc
    from gitfetch.export_design import dimensions, export_colors
    if display.get("export_style", "auto") not in {"auto", "modern", "legacy"}:
        raise ConfigError("display.export_style must be auto, modern, or legacy")
    if display.get("export_avatar_fit", "auto") not in {"auto", "original", "visible"}:
        raise ConfigError("display.export_avatar_fit must be auto, original, or visible")
    if display.get("export_avatar_style", "original") not in {"original", "ascii", "halfblock", "braille"}:
        raise ConfigError("display.export_avatar_style must be original, ascii, halfblock, or braille")
    if not 20 <= display.get("svg_columns", 100) <= 240 or not 2 <= display.get("svg_rows", 40) <= 160:
        raise ConfigError("SVG viewport requires 20–240 columns and 2–160 rows")
    try:
        dimensions(display)
        export_colors(display)
        for key in ("svg_background", "svg_foreground"):
            if key in display and (not isinstance(display[key], str) or not HEX_COLOR.fullmatch(display[key])):
                raise ValueError(key + " must be a six-digit hexadecimal color")
    except (ValueError, TypeError) as exc:
        raise ConfigError(str(exc)) from exc
    from gitfetch.artwork import DESIGNS
    if display.get("avatar_source", "profile") not in {"profile", "fields"}:
        raise ConfigError("display.avatar_source must be profile or fields")
    artwork = config.get("artwork", {})
    if artwork.get("fields", "type-map") not in DESIGNS:
        raise ConfigError(f"artwork.fields must be one of: {', '.join(DESIGNS)}")
    if "\0" in artwork.get("repository", ""):
        raise ConfigError("artwork.repository contains a null character")
    style = config["display"].get("avatar_style", "ascii")
    if style not in {"ascii", "halfblock", "braille"}:
        raise ConfigError(f"display.avatar_style '{style}' is not a known style")
    if config["display"].get("avatar_renderer", "text") not in {"auto", "kitty", "text"}:
        raise ConfigError("display.avatar_renderer must be auto, kitty, or text")
    color_mode = config["display"].get("avatar_color", "auto")
    if config["display"].get("avatar_fit", "auto") not in {"auto", "original", "visible"}:
        raise ConfigError("display.avatar_fit must be auto, original, or visible")
    if color_mode not in {"auto", "none", "256", "truecolor"}:
        raise ConfigError(f"display.avatar_color '{color_mode}' must be auto, none, 256, or truecolor")
    personal = modules.get("personal", {})
    if not 1 <= personal.get("days", 49) <= 366:
        raise ConfigError("modules.personal.days must be between 1 and 366")
    fields = personal.get("fields", PERSONAL_FIELDS)
    if not fields or len(set(fields)) != len(fields) or set(fields) - set(PERSONAL_FIELDS):
        raise ConfigError(f"modules.personal.fields must select unique entries from: {', '.join(PERSONAL_FIELDS)}")
    if modules["contributions"].get("style", "blocks") not in GRAPH_STYLES:
        raise ConfigError("modules.contributions.style must be blocks, dots or braille")
    if config.get("startup", {}).get("refresh", "manual") not in {"manual", "background"}:
        raise ConfigError("startup.refresh must be manual or background")
    languages_config = modules["languages"]
    for key, minimum in (("limit", 1), ("workers", 1), ("max_repos", 0)):
        value = languages_config.get(key)
        if isinstance(value, bool) or not isinstance(value, int) or value < minimum:
            raise ConfigError(f"modules.languages.{key} must be an integer greater than or equal to {minimum}")

    ttl_seconds = config["cache"].get("ttl_seconds")
    if isinstance(ttl_seconds, bool) or not isinstance(ttl_seconds, int) or ttl_seconds < 0:
        raise ConfigError("cache.ttl_seconds must be a non-negative integer")


def get_token(cli_token: str | None, config: dict[str, Any]) -> str:
    if cli_token:
        return cli_token
    profile = config.get("profile", {})
    provider = str(profile.get("provider", "github")).lower()
    provider_config = config.get("providers", {}).get(provider, {})
    env_names: list[str] = []
    provider_env = str(provider_config.get("token_env") or PROVIDER_TOKEN_ENVS.get(provider, "GITHUB_TOKEN"))
    profile_env = str(profile.get("token_env") or "")
    if profile_env and (provider == "github" or profile_env != "GITHUB_TOKEN"):
        env_names.append(profile_env)
    if provider_env:
        env_names.append(provider_env)
    default_env = PROVIDER_TOKEN_ENVS.get(provider)
    if default_env:
        env_names.append(default_env)
    # Never send the implicit GitHub token to another hosting service. Explicit
    # provider token_env overrides and custom profile variable names still work.
    for env_name in dict.fromkeys(env_names):
        env_token = os.environ.get(env_name, "")
        if env_token:
            return env_token
    token_command = config.get("profile", {}).get("token_command", "")
    if token_command:
        import shlex
        import subprocess

        try:
            result = subprocess.run(
                shlex.split(token_command),
                check=False,
                capture_output=True,
                text=True,
                timeout=5,
            )
        except (OSError, ValueError, subprocess.SubprocessError):
            return ""
        if result.returncode == 0:
            return result.stdout.strip()
    if provider == "github":
        return _github_cli_token()
    return ""


def _github_cli_token() -> str:
    """Use an existing GitHub CLI login without persisting its token."""
    import shutil
    import subprocess

    if not shutil.which("gh"):
        return ""
    try:
        result = subprocess.run(
            ["gh", "auth", "token"],
            check=False,
            capture_output=True,
            text=True,
            timeout=5,
        )
    except (OSError, subprocess.SubprocessError):
        return ""
    return result.stdout.strip() if result.returncode == 0 else ""


def apply_named_profile(config: dict[str, Any], name: str | None) -> None:
    if not name:
        return
    profiles = config.get("profiles", {})
    profile = profiles.get(name)
    if not isinstance(profile, dict):
        raise ConfigError(f"unknown profile '{name}'")
    _merge(config["profile"], copy.deepcopy(profile))


def set_override(config: dict[str, Any], dotted_key: str, raw_value: str) -> None:
    parts = dotted_key.split(".")
    current = config
    for part in parts[:-1]:
        if part not in current or not isinstance(current[part], dict):
            current[part] = {}
        current = current[part]
    # Some editor themes, including 3024, have entirely numeric names.
    current[parts[-1]] = raw_value if dotted_key == "display.theme" else _coerce_value(raw_value)


def _coerce_value(value: str) -> Any:
    lowered = value.lower()
    if lowered == "true":
        return True
    if lowered == "false":
        return False
    if lowered == "null":
        return None
    try:
        return int(value)
    except ValueError:
        pass
    if value.startswith("[") and value.endswith("]"):
        try:
            return json.loads(value)
        except json.JSONDecodeError:
            return value
    return value


def write_config(path: Path, config: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    # A custom --config may be in a shared project directory.
    if path.parent == config_dir():
        try:
            path.parent.chmod(0o700)
        except OSError:
            pass
    temporary_path: str | None = None
    try:
        with tempfile.NamedTemporaryFile(
            "w", encoding="utf-8", dir=path.parent, prefix=f".{path.name}.", delete=False
        ) as temporary:
            temporary_path = temporary.name
            temporary.write(to_toml(config).rstrip() + "\n")
            temporary.flush()
            os.fsync(temporary.fileno())
        os.chmod(temporary_path, 0o600)
        os.replace(temporary_path, path)
    finally:
        if temporary_path:
            try:
                os.unlink(temporary_path)
            except FileNotFoundError:
                pass


def to_toml(config: dict[str, Any]) -> str:
    lines: list[str] = []
    _write_table(lines, [], config)
    return "\n".join(lines)


def _toml_key(key: str) -> str:
    return key if re.fullmatch(r"[A-Za-z0-9_-]+", key) else _format_toml_value(key)


def _write_table(lines: list[str], prefix: list[str], data: dict[str, Any]) -> None:
    scalars = {k: v for k, v in data.items() if not isinstance(v, dict)}
    tables = {k: v for k, v in data.items() if isinstance(v, dict)}

    if prefix:
        if lines and lines[-1] != "":
            lines.append("")
        lines.append(f"[{'.'.join(map(_toml_key, prefix))}]")
    for key, value in scalars.items():
        lines.append(f"{_toml_key(key)} = {_format_toml_value(value)}")
    for key, value in tables.items():
        _write_table(lines, prefix + [key], value)


def _format_toml_value(value: Any) -> str:
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        return str(value)
    if isinstance(value, (date, time)):
        return value.isoformat()
    if value is None:
        return '""'
    if isinstance(value, list):
        return "[" + ", ".join(_format_toml_value(item) for item in value) + "]"
    if isinstance(value, dict):
        return "{" + ", ".join(f"{_toml_key(k)} = {_format_toml_value(v)}" for k, v in value.items()) + "}"
    return json.dumps(str(value), ensure_ascii=False).replace("\x7f", "\\u007f")
