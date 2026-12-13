"""Allowlisted, presentation-independent data for screenshots and shell startup."""
from __future__ import annotations

import re
from typing import Any
from urllib.parse import urlsplit

from gitfetch.appearance import FACT_LABELS, FactStyle
from gitfetch.config import ConfigError
from gitfetch.github_api import GitHubAPIError, GitHubContext, filter_repos
from gitfetch.modules.builtin import ModuleResult, language_result, module_languages
from gitfetch.providers import provider_base_url
from gitfetch.semantics import Measurement, profile_measurements

_TITLES = {"github": "GitHub", "gitlab": "GitLab", "bitbucket": "Bitbucket",
           "gitea": "Gitea", "forgejo": "Forgejo", "codeberg": "Codeberg"}
_HANDLE = re.compile(r"[\w.-]{1,256}")
_LANGUAGE = re.compile(r"[\w+# ()'-]{1,64}")


def _public_repo(repo: dict) -> bool:
    return (repo.get("private") is False and repo.get("is_private", False) is False
            and repo.get("visibility", "public") == "public" and not repo.get("internal"))


def _counts(user: dict, provider: str) -> dict[str, int]:
    return {key: m.value for key, m in profile_measurements(user, provider).items()
            if isinstance(m.value, int) and m.availability == "available"}


def public_data(context: GitHubContext, modules: list[ModuleResult]) -> dict[str, Any] | None:
    """Never copy rendered lines, URLs for repositories, or arbitrary module data."""
    user = context.user
    login = user.get("login")
    if (context.viewer_mode or context.authenticated_login or user.get("is_private") or user.get("private")
            or user.get("visibility", "public") != "public" or not isinstance(login, str)
            or not _HANDLE.fullmatch(login)):
        return None
    data: dict[str, Any] = {"login": login, "counts": _counts(user, context.provider)}
    avatar = user.get("avatar_url")
    if isinstance(avatar, str):
        data["avatar_url"] = avatar
    if not all(_public_repo(repo) for repo in context.repos):
        return data
    for result in modules:
        if result.name != "languages" or result.hidden:
            continue
        m = result.measurements.get("languages")
        if (not m or not m.language_totals or m.availability != "available"
                or not all(_LANGUAGE.fullmatch(name) for name, _ in m.language_totals)):
            continue
        data["languages"] = {
            "totals": list(m.language_totals), "sample": m.sample_size, "eligible": m.eligible_repositories,
            "attempted": m.attempted, "failed": m.failed, "missing": m.missing,
            "incomplete": bool(m.reason), "complete_profile": m.complete_profile,
        }
    return data


def collect_public(config: dict, client, *, require_success: bool = False) -> dict[str, Any]:
    """Anonymous endpoints only. Never resolve a viewer, activity feed or calendar."""
    username = config["profile"]["username"].strip()
    provider = config["profile"]["provider"]
    try:
        endpoint = urlsplit(provider_base_url(config, provider))
        if endpoint.username is not None or endpoint.password is not None or endpoint.query or endpoint.fragment:
            raise ConfigError("public profiles require a provider URL without credentials, query or fragment")
    except ValueError as exc:
        raise ConfigError("invalid public provider URL") from exc
    if client.token:
        raise ConfigError("public profile requests must be anonymous")
    client.session.trust_env = False  # requests otherwise reads credentials from .netrc
    user = client.get_user(username)
    context = GitHubContext(username, user, [], [], False, None, {}, provider=provider)
    modules = []
    if config["modules"]["languages"]["enabled"]:
        public = [r for r in client.get_repos(username, viewer_mode=False) if _public_repo(r)]
        if provider == "gitlab" and user.get("full_path"):
            path = user["full_path"].casefold()
            public = [r for r in public if (r.get("owner") or {}).get("login", "").casefold() == path]
        context.repos = filter_repos(public, config["repo_filters"])
        if context.repos:
            result = module_languages(config, context, client)
            if require_success and result.measurements["languages"].failed:
                raise GitHubAPIError("language refresh failed")
            modules.append(result)
    data = public_data(context, modules)
    if data is None:
        raise GitHubAPIError("public profile unavailable")
    return data


def _languages(data: Any, provider: str, limit: int) -> ModuleResult | None:
    if not isinstance(data, dict) or not isinstance(data.get("totals"), list) or not data["totals"]:
        return None
    totals = []
    for pair in data["totals"]:
        if (not isinstance(pair, (list, tuple)) or len(pair) != 2 or not isinstance(pair[0], str)
                or not _LANGUAGE.fullmatch(pair[0]) or type(pair[1]) is not int or pair[1] < 0):
            return None
        totals.append((pair[0], pair[1]))
    keys = ("sample", "eligible", "attempted", "failed", "missing")
    if any(type(data.get(k)) is not int or data[k] < 0 for k in keys):
        return None
    sample, eligible, attempted, failed, missing = (data[k] for k in keys)
    if not sample or sample + failed != attempted or attempted + missing > eligible:
        return None
    units = "repositories" if provider in {"bitbucket", "gitlab"} else "bytes"
    scope = {"gitlab": "language prevalence in selected public repositories",
             "bitbucket": "primary language of selected public repositories"}.get(provider, "public repository language bytes")
    incomplete = failed or missing or data.get("incomplete") is True
    partial = incomplete or attempted < eligible
    measurement = Measurement(
        provider=provider, unit=units, scope=scope, coverage="partial" if partial else "complete",
        denominator=sample if units == "repositories" else sum(value for _, value in totals),
        sample_size=sample, eligible_repositories=eligible, attempted=attempted, failed=failed, missing=missing,
        reason="incomplete public repository coverage" if incomplete else "",
        complete_profile=not partial and data.get("complete_profile") is True, language_totals=tuple(totals),
    )
    return language_result(measurement, limit)


def public_modules(config: dict, data: dict) -> tuple[dict, list[ModuleResult]]:
    """Apply the current module order, visibility and formatting on every read."""
    provider = config["profile"]["provider"]
    login = data.get("login")
    if not isinstance(login, str) or not _HANDLE.fullmatch(login) or not isinstance(data.get("counts"), dict):
        raise ValueError("invalid public snapshot")
    user: dict[str, Any] = {"login": login}
    if config["display"]["avatar"] and isinstance(data.get("avatar_url"), str):
        user["avatar_url"] = data["avatar_url"]
    results = []
    for name in config["modules"]["order"]:
        if name not in ("identity", "stats", "languages") or not config["modules"][name]["enabled"]:
            continue
        if name == "identity":
            results.append(ModuleResult("identity", "Identity", [f"@{login}", _TITLES[provider]],
                                        {"user": {"login": login}, "provider": provider}))
        elif name == "stats":
            counts = _counts(data["counts"], provider)
            if counts:
                user.update(counts)
                style = FactStyle.from_display(config["display"])
                lines = (style.lines({key: f"{n:,}" for key, n in counts.items()}) if style.active(counts)
                         else [f"{n:,} {FACT_LABELS[key].lower()}" for key, n in counts.items()])
                metrics = {k: m for k, m in profile_measurements(counts, provider).items() if k in counts}
                results.append(ModuleResult("stats", "Stats", lines, counts, measurements=metrics))
        else:
            result = _languages(data.get("languages"), provider, config["modules"]["languages"]["limit"])
            if result:
                results.append(result)
    return user, results
