#!/usr/bin/env python3
"""Refresh CPython branch pins only when explicitly invoked by bazel run."""

import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


def resolve(remote, branches):
    refs = ["refs/heads/" + branch for branch in branches]
    output = subprocess.check_output(
        ["git", "ls-remote", "--heads", "--refs", "--", remote, *refs], text=True
    )
    heads = {}
    for line in output.splitlines():
        commit, ref = line.split("\t")
        if ref in refs and re.fullmatch(r"[0-9a-f]{40}|[0-9a-f]{64}", commit):
            heads[ref] = commit
    missing = sorted(set(refs) - heads.keys())
    if missing:
        raise SystemExit("Missing Git refs: " + ", ".join(missing))
    return {branch: heads["refs/heads/" + branch] for branch in branches}


def main(remote, lockfile, branches):
    path = Path(os.environ["BUILD_WORKSPACE_DIRECTORY"]) / lockfile
    pins = resolve(remote, json.loads(branches))
    contents = json.dumps(pins, indent=2, sort_keys=True) + "\n"
    if path.exists() and path.read_text() == contents:
        print(f"{lockfile} is up to date")
        return
    with tempfile.NamedTemporaryFile("w", dir=path.parent, delete=False) as tmp:
        tmp.write(contents)
    os.chmod(tmp.name, 0o644)
    os.replace(tmp.name, path)
    print(f"Updated {lockfile}")


if __name__ == "__main__":
    main(*sys.argv[1:])
