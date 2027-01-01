#!/usr/bin/env python3
"""Mark a built app as one made for Orbylis, and as getting round parental controls.

usage: mark-oci.py <app-id> <image.oci> <files>

<files> is the built app's files/ directory. An app is "Made for Orbylis" only if it uses the system toolkit: a program
or library in it needs Granite or a Marble widget library, or a Python or JavaScript source in it loads one of them.
That adds `org.orbylis.made-for-orbylis` to the AppStream value in the image's `org.freedesktop.appstream.appdata`
label, which is what the remote's index serves; Orbylis Software says "Works on Orbylis" for every app without it.
apps/overlays/<app-id>.yml may carry `works-on-orbylis: true`, to keep that mark off an app that would otherwise get it,
and `bypasses-parental-controls: true`, which Software and the family service warn about.

The values are set on the finished image because AppStream compose, run by flatpak-builder, drops <custom> values from
the metainfo. Exit status 1 when the image has no AppStream data to mark.
"""
import importlib.util
import json
import os
import pathlib
import re
import sys

import yaml

HERE = pathlib.Path(__file__).resolve().parent
LABEL = "org.freedesktop.appstream.appdata"
MADE_KEY = "org.orbylis.made-for-orbylis"
# Software up to 27.0-30 calls every app "Made for Orbylis" unless it has this one: kept for computers not yet updated
WORKS_KEY = "org.orbylis.works-on-orbylis"
# libmarble-core has no widgets, so using it alone says nothing about how an app looks
LIBRARY = re.compile(r"lib(granite(-\d+)?|marble-\d+)\.so(\.|$)")
PYTHON = re.compile(r"""require_version\(\s*['"](Granite|Marble)['"]"""
                    r"""|^\s*from\s+gi\.repository\s+import\s+[^#\n]*\b(Granite|Marble)\b""", re.M)
JAVASCRIPT = re.compile(r"""['"]gi://(Granite|Marble)\b|\bimports\.gi\.(Granite|Marble)\b""")
SOURCES = {".py": PYTHON, ".js": JAVASCRIPT, ".mjs": JAVASCRIPT}


def load(name):
    """A script of this directory, whose name isn't a module name."""
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), HERE / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def toolkit_use(files):
    """Why an app counts as using the system toolkit, as "<file> <how>", or None."""
    needed = load("app-deps").needed
    for directory, folders, names in os.walk(files):
        folders.sort()
        for name in sorted(names):
            path = pathlib.Path(directory) / name
            if path.is_symlink() or not path.is_file():
                continue
            shown = path.relative_to(files)
            pattern = SOURCES.get(path.suffix)
            # Programs with no suffix are often scripts: told apart by their first line
            if pattern is None and not path.suffix and path.parent.name in ("bin", "libexec"):
                with open(path, "rb") as f:
                    line = f.readline(200)
                if line.startswith(b"#!"):
                    pattern = PYTHON if b"python" in line else JAVASCRIPT if b"gjs" in line else None
            if pattern is not None:
                match = pattern.search(path.read_text(errors="replace"))
                if match:
                    return f"{shown} loads {next(filter(None, match.groups()))}"
                continue
            for library in needed(path):
                if LIBRARY.match(library):
                    return f"{shown} needs {library}"
    return None


def mark(image, bypasses=True, made=False, values=None, works=False):
    ra = load("retarget-app")  # it marks Fedora's browsers the same way
    bl = ra.bl
    image = pathlib.Path(image)
    index = bl.read_json(image / "index.json")
    entry = index["manifests"][0]
    manifest = bl.read_json(bl.blob_path(image, entry["digest"]))
    config = bl.read_json(bl.blob_path(image, manifest["config"]["digest"]))
    labels = config.get("config", {}).get("Labels", {})
    if LABEL not in labels:
        raise SystemExit(f"{image}: no AppStream data to mark")
    extra = dict(values or {})
    if made:
        extra[MADE_KEY] = "true"
    if works:
        extra[WORKS_KEY] = "true"
    labels[LABEL] = ra.mark_appdata(labels[LABEL], extra=extra, marker=bypasses)
    manifest["config"]["digest"], manifest["config"]["size"] = bl.add_blob(image, json.dumps(config).encode())
    entry["digest"], entry["size"] = bl.add_blob(image, json.dumps(manifest).encode())
    (image / "index.json").write_text(json.dumps(index))


def decide(app_id, files):
    """What mark() takes for a built app, saying in the build log which label it gets and why."""
    overlay = HERE.parent / "apps" / "overlays" / f"{app_id}.yml"
    config = (yaml.safe_load(overlay.read_text()) or {}) if overlay.exists() else {}
    works = bool(config.get("works-on-orbylis"))
    if works:
        made, why = False, "its overlay says so"
    else:
        why = toolkit_use(files)
        made, why = why is not None, why or "nothing in it uses Granite or Marble"
    print(f"{app_id}: {'Made for' if made else 'Works on'} Orbylis ({why})", file=sys.stderr)
    return {"bypasses": bool(config.get("bypasses-parental-controls")), "made": made, "works": works}


def main(argv):
    if len(argv) != 4:
        print(__doc__, file=sys.stderr)
        return 2
    if not os.path.isdir(argv[3]):
        raise SystemExit(f"{argv[3]}: no built files to look at")
    marks = decide(argv[1], argv[3])
    if any(marks.values()):
        mark(argv[2], **marks)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
