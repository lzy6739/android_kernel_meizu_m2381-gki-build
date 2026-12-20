#!/usr/bin/env python3
"""LRU-prune stale ccache entries while protecting toolchain caches."""

import datetime as dt
import json
import os
import subprocess
import sys

PRUNABLE_PREFIXES = ("ccache-lts-", "ccache-gki-")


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


def main() -> int:
    repo = os.environ["GITHUB_REPOSITORY"]
    max_bytes = int(os.environ.get("MAX_BYTES", str(7 * 1024**3)))
    target_bytes = int(os.environ.get("TARGET_BYTES", str(int(5.5 * 1024**3))))
    min_age = dt.timedelta(minutes=int(os.environ.get("MIN_AGE_MINUTES", "60")))
    keep_keys = {k.strip() for k in os.environ.get("KEEP_KEYS", "").splitlines() if k.strip()}
    dry_run = os.environ.get("DRY_RUN") == "1"
    cutoff = dt.datetime.now(dt.timezone.utc) - min_age

    caches = load_caches(repo)
    total = sum(int(c.get("size_in_bytes", 0)) for c in caches)
    print(f"Active caches: {len(caches)}, total={total / 1024**3:.2f} GiB (limit={max_bytes / 1024**3:.2f} GiB, target={target_bytes / 1024**3:.2f} GiB)")
    if total <= max_bytes:
        print("Within budget; nothing to prune.")
        return 0

    candidates = []
    for c in caches:
        key = c.get("key", "")
        if not key.startswith(PRUNABLE_PREFIXES) or key in keep_keys:
            continue
        created = dt.datetime.fromisoformat(c["created_at"].replace("Z", "+00:00"))
        if created > cutoff:
            continue
        candidates.append(c)

    candidates.sort(key=lambda c: c.get("last_accessed_at") or c["created_at"])
    pruned = 0
    for c in candidates:
        if total <= target_bytes:
            break
        size = int(c.get("size_in_bytes", 0))
        if dry_run:
            print(f"[DRY-RUN] Would prune {c['id']} ({size / 1024**2:.0f} MiB, last={c.get('last_accessed_at')}): {c['key']}")
            total -= size
            pruned += 1
            continue
        res = subprocess.run(
            ["gh", "api", "-X", "DELETE", f"repos/{repo}/actions/caches/{c['id']}"],
            capture_output=True,
            text=True,
        )
        if res.returncode == 0 or "404" in res.stderr:
            total -= size
            pruned += 1
            print(f"Pruned {c['id']} ({size / 1024**2:.0f} MiB, last={c.get('last_accessed_at')}): {c['key']}")
        else:
            print(f"Warning: failed to delete {c['id']}: {res.stderr.strip()}", file=sys.stderr)

    print(f"Done: pruned={pruned}, estimated_total={total / 1024**3:.2f} GiB")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
