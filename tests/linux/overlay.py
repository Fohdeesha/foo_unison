#!/usr/bin/env python3
import json
import os
import sys


def entry(path):
    name = os.path.basename(path)
    if not os.path.isdir(path):
        return {"name": name, "type": "file", "external-contents": path}
    return {"name": name, "type": "directory", "contents": [entry(os.path.join(path, item)) for item in sorted(os.listdir(path))]}


def main():
    windows, tree = sys.argv[1:3]
    roots = [os.path.join(windows, part) for part in ("include", "ucrt", "shared", "um")] + [os.path.join(tree, "third_party")]
    listed = [{"name": root, "type": "directory", "contents": entry(root)["contents"]} for root in roots]
    with open("overlay.json", "w", encoding="utf-8") as file:
        json.dump({"version": 0, "case-sensitive": "false", "roots": listed}, file)


main()
