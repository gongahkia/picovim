"""Private cache of public observations, independent of layout and credentials."""
from __future__ import annotations

import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import threading
import time
from dataclasses import replace
from pathlib import Path
from urllib.parse import urlsplit

from gitfetch.cache import CacheStore
from gitfetch.design import uses_photo_theme
from gitfetch.images import AvatarLoader, AvatarPolicy, _valid_url
from gitfetch.providers import create_provider_client, provider_base_url
from gitfetch.public_profile import collect_public

_REFRESH_TIMEOUT = 20
_FILTERS = ("exclude_forks", "exclude_archived", "exclude_templates")


def snapshot_key(config: dict) -> str:
    profile = config["profile"]
    provider = profile["provider"]
    return json.dumps(["public-profile-v1", provider, provider_base_url(config, provider), profile["username"].strip(),
                       [bool(config["repo_filters"].get(key)) for key in _FILTERS],
                       config["modules"]["languages"]["max_repos"]])


def save_snapshot(cache: CacheStore, config: dict, data: dict, policy: AvatarPolicy) -> None:
    if not cache.enabled or policy.offline or config["profile"]["mode"] != "public":
        return
    snapshot = dict(data)
    url = snapshot.pop("avatar_url", None)
    # Signed URLs and credentials do not belong in the startup cache.
    if isinstance(url, str) and _valid_url(url):
        parts = urlsplit(url)
        if not parts.fragment and all(re.fullmatch(r"(?:size|s|v)=\d+", p) for p in parts.query.split("&") if p):
            snapshot.update(avatar_url=url, avatar_scope=policy.scope)
    try:
        cache.set(snapshot_key(config), snapshot)
    except OSError:
        pass  # A failed optional cache write must not break a normal profile.


def read_snapshot(cache: CacheStore, config: dict, policy: AvatarPolicy, *, offline: bool) -> tuple[dict, AvatarPolicy] | None:
    if not cache.enabled or config["profile"]["mode"] != "public":
        return None
    key = snapshot_key(config)
    data = cache.get(key)
    stale = data is None
    if stale:
        data = cache.get(key, allow_expired=True)
    if not isinstance(data, dict):
        return None
    if stale and not offline and config["startup"]["refresh"] == "background":
        _launch_refresh(cache, config, key)
    scope = data.get("avatar_scope")
    if isinstance(scope, str) and re.fullmatch("[a-f0-9]{64}", scope):
        policy = replace(policy, scope=scope)
    return data, replace(policy, offline=True)


def _claim_refresh(marker: Path) -> bool:
    # Lock the same inode across cooldowns. Unlinking a stale marker could
    # remove the new marker created by another shell a moment earlier.
    flags = os.O_CREAT | os.O_WRONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
    with os.fdopen(os.open(marker, flags, 0o600), "wb") as file:
        if sys.platform == "win32":
            import msvcrt
            msvcrt.locking(file.fileno(), msvcrt.LK_NBLCK, 1)
        else:
            import fcntl
            fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        state = os.fstat(file.fileno())
        if state.st_size and 0 <= time.time() - state.st_mtime < 60:
            return False
        file.write(b"1")
        return True


def _launch_refresh(cache: CacheStore, config: dict, key: str) -> None:
    """One detached, bounded refresh per stale profile, with a retry cooldown."""
    profile = config["profile"]
    provider = profile["provider"]
    display = config["display"]
    languages = config["modules"]["languages"]
    # Pass only the necessary public inputs, through a private file, not argv.
    job = {
        "profile": {"username": profile["username"], "provider": provider, "mode": "public"},
        "providers": {provider: {"base_url": provider_base_url(config, provider)}},
        "repo_filters": {k: bool(config["repo_filters"].get(k)) for k in _FILTERS},
        "modules": {"languages": {k: languages[k] for k in ("enabled", "limit", "max_repos", "workers")}},
        "avatar": display["avatar"] and (display["avatar_source"] == "profile" or uses_photo_theme(display)),
        "directory": str(cache.directory), "ttl": cache.ttl_seconds,
    }
    marker = cache.directory / (hashlib.sha256(key.encode()).hexdigest() + ".refresh")
    try:
        if not _claim_refresh(marker):
            return
        with tempfile.TemporaryFile("w+", encoding="utf-8") as source:
            json.dump(job, source)
            source.seek(0)
            subprocess.Popen([sys.executable, "-m", "gitfetch.startup"], cwd=Path(__file__).resolve().parents[1],
                             stdin=source, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    except OSError:
        return


def _refresh(job: dict) -> None:
    cache = CacheStore(Path(job["directory"]), True, job["ttl"], bypass_read=True)
    provider = job["profile"]["provider"]
    client = create_provider_client(job, token="", cache=cache)
    data = collect_public(job, client, require_success=True)
    policy = AvatarPolicy.from_cache(cache, provider=provider, instance=provider_base_url(job, provider), token="")
    if job["avatar"] and data.get("avatar_url") and not AvatarLoader(policy).load(data["avatar_url"]).asset:
        return
    save_snapshot(cache, job, data, policy)


if __name__ == "__main__":
    timer = threading.Timer(_REFRESH_TIMEOUT, os._exit, (1,))
    timer.daemon = True
    timer.start()
    _refresh(json.load(sys.stdin))
