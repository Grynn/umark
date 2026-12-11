#!/usr/bin/env python3
"""Make private umark file links without needing a running Mac app."""

import argparse
import re
from urllib.parse import quote


def file_link(path, root=None):
    """Match the root/path query items understood by Linker.resolve."""
    if not path.startswith("/") or path.startswith("//"):
        raise ValueError("path must begin with a single '/'")
    if any(ord(char) < 32 or ord(char) == 127 for char in path):
        raise ValueError("path cannot contain control characters")
    if any(part in (".", "..") for part in path.split("/")):
        raise ValueError("path cannot contain '.' or '..' components")
    if root is not None and not re.fullmatch(r"[a-z0-9]+", root):
        raise ValueError("root must be a provider name such as dropbox or icloud")
    # Preserve path slashes, but encode all query delimiters and literal plus.
    query = f"root={root}&" if root is not None else ""
    return f"umark://file?{query}path={quote(path, safe='/')}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    link = commands.add_parser("link", help="print one raw umark://file URL")
    link.add_argument("--root", help="provider of the synced folder on the receiving Mac")
    link.add_argument("path", help="slash-prefixed path within --root, or an absolute Mac path")
    args = parser.parse_args()
    try:
        result = file_link(args.path, args.root)
    except ValueError as error:
        link.error(str(error))
    print(result)


if __name__ == "__main__":
    main()
