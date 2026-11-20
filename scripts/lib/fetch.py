#!/usr/bin/env python3
"""Parallel, retrying manifest downloader.

curl to GitHub release assets proved unreliable on this network (multi-minute
hangs). urllib with a socket timeout plus retries and parallel workers is both
faster and easier to reason about; failures are explicit.

Usage: fetch.py --out DIR name=url [name=url ...]
Prints: "<sha256>  <name>  <url>" per file (consumed by scripts/lib/manifests.sh).
"""
from __future__ import annotations

import argparse
import hashlib
import shutil
import sys
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


def download(url: str, dest: Path, attempts: int = 4, timeout: int = 60) -> None:
    last_error: Exception | None = None
    for attempt in range(1, attempts + 1):
        try:
            request = urllib.request.Request(url, headers={"User-Agent": "gitops-mlops-kserve-canary/1.0"})
            with urllib.request.urlopen(request, timeout=timeout) as response, open(f"{dest}.tmp", "wb") as handle:
                shutil.copyfileobj(response, handle, length=1 << 16)
            size = Path(f"{dest}.tmp").stat().st_size
            if size < 1024:
                raise ValueError(f"suspiciously small download ({size} bytes)")
            Path(f"{dest}.tmp").replace(dest)
            return
        except (urllib.error.URLError, TimeoutError, OSError, ValueError) as exc:
            last_error = exc
            print(f"  retry {attempt}/{attempts} {url}: {type(exc).__name__}: {exc}", file=sys.stderr)
            time.sleep(min(2 * attempt, 8))
    raise RuntimeError(f"failed to download {url}: {last_error}")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", required=True)
    parser.add_argument("pairs", nargs="+", help="name=url")
    args = parser.parse_args()

    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    jobs = []
    for pair in args.pairs:
        name, _, url = pair.partition("=")
        jobs.append((name, url, out / f"{name}.yaml"))

    with ThreadPoolExecutor(max_workers=5) as pool:
        futures = {pool.submit(download, url, dest): (name, url) for name, url, dest in jobs}
        for future in futures:
            name, url = futures[future]
            try:
                future.result()
            except Exception as exc:  # noqa: BLE001
                print(f"FAIL {name}: {exc}", file=sys.stderr)
                return 1

    for name, url, dest in jobs:
        digest = hashlib.sha256(dest.read_bytes()).hexdigest()
        print(f"{digest}  {name}  {url}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
