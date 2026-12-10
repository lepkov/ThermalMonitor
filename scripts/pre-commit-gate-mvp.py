#!/usr/bin/env python3
"""Lightweight pre-commit gate for MVP Fast-Track.

Blocks only real footguns during rapid MVP prototyping:
- secrets / API keys / private keys / .env files
- runtime logs and scratch artifacts (logs/, state/, *.bak, *.key, *.log)
- raw `assert` in production Python code (outside tests/)

Does NOT block pragmatic MVP workarounds or demand heavy test coverage.
Usage:
  python scripts/pre-commit-gate.py         # staged files (git hook)
  python scripts/pre-commit-gate.py --all   # all tracked files
"""

from __future__ import annotations

import os
import re
import subprocess
import sys
from pathlib import Path

FORBIDDEN_PATH_PREFIXES = ("logs/", "state/", ".worktrees/")
FORBIDDEN_EXACT_NAMES = {".env", ".env.local", ".env.production"}
FORBIDDEN_SUFFIXES = (".log", ".bak", ".key", ".pem", ".p12")

SECRET_PATTERNS = [
    ("private-key", re.compile(r"-----BEGIN (?:RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----")),
    ("openai-key", re.compile(r"sk-[A-Za-z0-9_-]{20,}")),
    ("github-token", re.compile(r"(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}")),
    ("google-api-key", re.compile(r"AIza[0-9A-Za-z_-]{35}")),
    (
        "secret-provider-literal",
        re.compile(
            r"""(?:OPENAI|ANTHROPIC|GEMINI|DEEPSEEK|STRIPE|AWS_SECRET|OMNIROUTE)_[A-Z0-9_]*(?:KEY|TOKEN|SECRET)\s*[:=]\s*["'](?!\s*$|TEST_|DUMMY_|FAKE_|MOCK_|YOUR_|PLACEHOLDER|EXAMPLE|changeme|<)[A-Za-z0-9_\-./+=]{12,}["']""",
            re.IGNORECASE,
        ),
    ),
]

PY_ASSERT_RE = re.compile(r"^\s*assert")


def clean_env() -> dict[str, str]:
    env = os.environ.copy()
    if os.name == "nt":
        for key in ("PATH", "Path"):
            if key in env:
                parts = [p for p in env[key].split(os.pathsep) if "agent-payload" not in p.lower()]
                env[key] = os.pathsep.join(parts)
    return env


def git_files(check_all: bool) -> list[str]:
    cmd = ["git", "ls-files"] if check_all else ["git", "diff", "--cached", "--name-only", "--diff-filter=ACMR"]
    res = subprocess.run(cmd, capture_output=True, text=True, env=clean_env(), check=False)
    if res.returncode != 0:
        print(f"[pre-commit-gate-mvp] git error: {res.stderr.strip()}", file=sys.stderr)
        sys.exit(1)
    return [line.strip().replace("\\", "/") for line in res.stdout.splitlines() if line.strip()]


def is_test_file(path: str) -> bool:
    low = path.lower()
    name = Path(low).name
    return (
        "/tests/" in f"/{low}"
        or "/test/" in f"/{low}"
        or name.startswith("test_")
        or name.endswith("_test.py")
        or ".test." in name
        or ".spec." in name
    )


def main() -> int:
    check_all = "--all" in sys.argv[1:]
    files = git_files(check_all)
    violations: list[str] = []

    for rel in files:
        if rel == "scripts/pre-commit-gate.py" or rel.endswith("/pre-commit-gate-mvp.py"):
            continue
        name = Path(rel).name
        if any(rel.startswith(pref) for pref in FORBIDDEN_PATH_PREFIXES):
            violations.append(f"{rel}: forbidden runtime/log directory")
            continue
        if name in FORBIDDEN_EXACT_NAMES or any(rel.lower().endswith(suf) for suf in FORBIDDEN_SUFFIXES):
            violations.append(f"{rel}: forbidden secret/artifact file")
            continue

        p = Path(rel)
        if not p.is_file() or p.stat().st_size > 2 * 1024 * 1024:
            continue

        try:
            content = p.read_text(encoding="utf-8", errors="ignore")
        except OSError:
            continue

        for lineno, line in enumerate(content.splitlines(), start=1):
            for rule_name, rx in SECRET_PATTERNS:
                if rx.search(line):
                    violations.append(f"{rel}:{lineno}: [{rule_name}] potential secret detected")
            if rel.endswith(".py") and not is_test_file(rel) and PY_ASSERT_RE.match(line):
                violations.append(f"{rel}:{lineno}: [prod-assert] use explicit validation/raise instead of assert")

    if violations:
        print("MVP pre-commit gate FAILED:", file=sys.stderr)
        for v in violations:
            print(f"  - {v}", file=sys.stderr)
        return 1

    print(f"MVP pre-commit gate PASSED ({len(files)} files checked).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
