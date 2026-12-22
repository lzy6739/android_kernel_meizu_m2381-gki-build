#!/usr/bin/env python3
"""Prune GitHub Actions ccache entries by variant with a global LRU budget.

Phase 1 (replace-own): before saving a new cache, delete every entry that
matches OWN_PREFIX but is not in KEEP_KEYS, regardless of age. When saving a
``-partial-`` key, an existing successful primary cache for the same base key
is protected from deletion.

Toolchain cleanup: every invocation keeps only the newest cache for each
toolchain prefix (plus any explicitly protected KEEP_KEYS), removing historical
leftovers such as old NDK revisions.

Phase 2 (lru-budget): when the total is still over MAX_BYTES, keep the newest
entry of every variant plus protected primaries and all toolchain caches, then
delete the remaining ccache entries oldest-first (LRU) until the total drops
to TARGET_BYTES.
"""

import datetime as dt
import json
import os
import subprocess
import sys

# Longest prefix first: "ccache-lts-debug-oot-" must not be shadowed by
# "ccache-lts-debug-", and "...-oot-" must not be shadowed by "ccache-lts-".
VARIANT_PREFIXES = (
    "ccache-lts-debug-oot-",
    "ccache-lts-debug-",
    "ccache-lts-oot-",
    "ccache-lts-",
    "ccache-gki-",
)

# Toolchain caches keep only their newest entry (plus explicit KEEP_KEYS).
TOOLCHAIN_PREFIXES = (
    "tools-bin-",
    "lts-bindgen-",
    "pahole-",
    "aosp-clang-",
    "gki-tools-",
)


def load_caches(repo: str) -> list[dict]:
    raw = subprocess.check_output(
        ["gh", "api", "--paginate", f"repos/{repo}/actions/caches?per_page=100"],
        text=True,
    )
    caches: list[dict] = []
    dec = json.JSONDecoder()
    idx = 0
    while idx < len(raw):
        while idx < len(raw) and raw[idx].isspace():
            idx += 1
        if idx >= len(raw):
            break
        obj, idx = dec.raw_decode(raw, idx)
        caches.extend(obj.get("actions_caches", []))
    return caches


def variant_of(key: str) -> str | None:
    for prefix in VARIANT_PREFIXES:
        if key.startswith(prefix):
            return prefix
    return None


def sort_key(c: dict) -> str:
    """LRU order: last access time, falling back to creation time."""
    return c.get("last_accessed_at") or c["created_at"]


def primary_base_key(key: str) -> str:
    """Strip a trailing ``-partial-<run_id>-<attempt>`` suffix if present."""
    marker = "-partial-"
    idx = key.rfind(marker)
    return key[:idx] if idx != -1 else key


def delete_cache(repo: str, c: dict, dry_run: bool) -> bool:
    size = int(c.get("size_in_bytes", 0))
    label = f"{c['id']} ({size / 1024**2:.0f} MiB, last={c.get('last_accessed_at')}): {c['key']}"
    if dry_run:
        print(f"[DRY-RUN] Would prune {label}")
        return True
    res = subprocess.run(
        ["gh", "api", "-X", "DELETE", f"repos/{repo}/actions/caches/{c['id']}"],
        capture_output=True,
        text=True,
    )
    if res.returncode == 0 or "404" in res.stderr:
        print(f"Pruned {label}")
        return True
    print(f"Warning: failed to delete {c['id']}: {res.stderr.strip()}", file=sys.stderr)
    return False


def main() -> int:
    repo = os.environ["GITHUB_REPOSITORY"]
    max_bytes = int(os.environ.get("MAX_BYTES", str(int(8.8 * 1024**3))))
    target_bytes = int(os.environ.get("TARGET_BYTES", str(int(7.8 * 1024**3))))
    min_age = dt.timedelta(minutes=int(os.environ.get("MIN_AGE_MINUTES", "60")))
    keep_keys = {k.strip() for k in os.environ.get("KEEP_KEYS", "").splitlines() if k.strip()}
    own_prefix = os.environ.get("OWN_PREFIX", "")
    dry_run = os.environ.get("DRY_RUN") == "1"
    cutoff = dt.datetime.now(dt.timezone.utc) - min_age

    caches = load_caches(repo)
    total = sum(int(c.get("size_in_bytes", 0)) for c in caches)
    print(f"Active caches: {len(caches)}, total={total / 1024**3:.2f} GiB "
          f"(limit={max_bytes / 1024**3:.2f} GiB, target={target_bytes / 1024**3:.2f} GiB)")

    removed: set[int] = set()
    protected_primary_ids: set[int] = set()

    # Phase 1: replace-own. MIN_AGE_MINUTES is deliberately ignored here so a
    # stale entry for this exact variant cannot survive into the save below.
    # A failed build saving a -partial- key must never evict an existing
    # successful primary for the same base key.
    if own_prefix:
        partial_bases = {
            primary_base_key(k) for k in keep_keys if "-partial-" in k
        }
        for base_key in sorted(partial_bases):
            for c in caches:
                if c.get("key") == base_key:
                    protected_primary_ids.add(c["id"])
                    print(f"Protecting existing primary {c['id']} for partial save: {base_key}")
        owned = [c for c in caches
                 if c.get("key", "").startswith(own_prefix)
                 and c["key"] not in keep_keys
                 and c["id"] not in protected_primary_ids]
        for c in sorted(owned, key=sort_key):
            if delete_cache(repo, c, dry_run):
                total -= int(c.get("size_in_bytes", 0))
                removed.add(c["id"])
        print(f"Phase 1 (replace-own, {own_prefix}): selected {len(owned)}")

    # Toolchain cleanup: retain only the newest cache per toolchain prefix,
    # plus any explicitly protected keys. Run on every invocation so old
    # toolchains cannot accumulate during upgrades. Other caches (including
    # ak3-scheduled-* markers) are never matched here.
    for prefix in TOOLCHAIN_PREFIXES:
        group = [c for c in caches
                 if c.get("key", "").startswith(prefix) and c["id"] not in removed]
        if not group:
            print(f"Toolchain {prefix}: none")
            continue
        keep_ids = {c["id"] for c in group if c["key"] in keep_keys}
        keep_ids.add(max(group, key=sort_key)["id"])
        pruned = 0
        for c in sorted(group, key=sort_key):
            if c["id"] in keep_ids:
                continue
            if delete_cache(repo, c, dry_run):
                total -= int(c.get("size_in_bytes", 0))
                removed.add(c["id"])
                pruned += 1
        print(f"Toolchain {prefix}: kept {len(group) - pruned}/{len(group)}, pruned {pruned}")

    if total <= max_bytes:
        print("Within budget; no LRU pruning needed.")
        print(f"Done: estimated_total={total / 1024**3:.2f} GiB")
        return 0

    # Phase 2: global LRU budget. Toolchain caches never match a ccache
    # prefix, so they are protected automatically. Pin the newest entry of
    # each variant as well so no variant loses its whole cache at once.
    protected: set[int] = set(protected_primary_ids)
    for prefix in VARIANT_PREFIXES:
        group = [c for c in caches
                 if c.get("key", "").startswith(prefix) and c["id"] not in removed]
        if group:
            protected.add(max(group, key=sort_key)["id"])

    candidates = []
    for c in caches:
        key = c.get("key", "")
        if (variant_of(key) is None or key in keep_keys
                or c["id"] in removed or c["id"] in protected):
            continue
        created = dt.datetime.fromisoformat(c["created_at"].replace("Z", "+00:00"))
        if created > cutoff:
            continue  # too young to evict
        candidates.append(c)

    candidates.sort(key=sort_key)
    pruned = 0
    for c in candidates:
        if total <= target_bytes:
            break
        size = int(c.get("size_in_bytes", 0))
        if delete_cache(repo, c, dry_run):
            total -= size
            pruned += 1

    print(f"Phase 2 (lru-budget): pruned={pruned}")
    print(f"Done: estimated_total={total / 1024**3:.2f} GiB")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
