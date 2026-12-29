#!/usr/bin/env python3
"""Write what of the runtime a built app uses, as a JSON list of names.

usage: app-deps.py <app files tree> <out.json> [<flatpak-builder state dir>]
Libraries: these are the libraries its 64-bit binaries link to (DT_NEEDED) and it doesn't bring itself, plus libpython for an
app that installs Python modules (they live in a directory named after the Python version). The app is rebuilt when
one of them changes (check-upstream.py). Libraries opened at run time are picked up without a rebuild.
Build dependencies: given the state directory of a `flatpak-builder --keep-build-dirs` build, also
"pkgconfig:<name>" for each pkg-config dependency Meson resolved, header-only ones included. Other build systems keep
no such record.
Headers: with SDK_HEADERS naming the SDK's list of "<header>\t<package>" lines, also "rpm:<package>" for every package
whose headers the compiler read, from the dependency files of the build (Ninja, CMake, Automake). That covers
header-only libraries and any build system that keeps them; a new Fedora release of such a package rebuilds the app.
"""
import glob
import json
import os
import re
import struct
import sys

PT_LOAD, PT_DYNAMIC, DT_NULL, DT_NEEDED, DT_STRTAB = 1, 2, 0, 1, 5


def needed(path):
    """DT_NEEDED names of a little-endian 64-bit ELF file; [] for anything else."""
    with open(path, "rb") as f:
        head = f.read(64)
        if len(head) < 64 or head[:6] != b"\x7fELF\x02\x01":
            return []
        phoff, phentsize, phnum = struct.unpack_from("<Q", head, 32)[0], *struct.unpack_from("<HH", head, 54)
        loads, dynamic = [], None
        for i in range(phnum):
            f.seek(phoff + i * phentsize)
            kind, _, offset, address, _, size = struct.unpack("<IIQQQQ", f.read(40))
            if kind == PT_LOAD:
                loads.append((address, offset, size))
            elif kind == PT_DYNAMIC:
                dynamic = (offset, size)
        if dynamic is None:
            return []
        f.seek(dynamic[0])
        data = f.read(dynamic[1])
        names, table = [], None
        for tag, value in struct.iter_unpack("<QQ", data[:len(data) // 16 * 16]):
            if tag == DT_NULL:
                break
            if tag == DT_NEEDED:
                names.append(value)
            elif tag == DT_STRTAB:
                table = value
        start = next((o + table - a for a, o, s in loads if table is not None and a <= table < a + s), None)
        if start is None:
            return []
        result = []
        for name in names:
            f.seek(start + name)
            result.append(f.read(256).split(b"\0")[0].decode(errors="replace"))
        return result


def app_deps(tree):
    own, wanted = set(), set()
    for directory, _, files in os.walk(tree):
        match = re.fullmatch(r"python(\d+\.\d+)", os.path.basename(directory))
        if match and os.path.basename(os.path.dirname(directory)) in ("lib", "lib64"):
            wanted.add(f"libpython{match.group(1)}.so.1.0")
        for name in files:
            if ".so" in name:
                own.add(name)
            path = os.path.join(directory, name)
            if not os.path.islink(path) and os.path.isfile(path):
                wanted.update(needed(path))
    return sorted(wanted - own)


def meson_deps(state):
    """"pkgconfig:<name>" for every such dependency of every Meson module built under <state>/build."""
    names = set()
    for path in glob.glob(os.path.join(glob.escape(state), "build", "*", "**", "meson-info",
                                       "intro-dependencies.json"), recursive=True):
        with open(path) as f:
            names.update("pkgconfig:" + d["name"] for d in json.load(f) if d.get("type") == "pkgconfig")
    return sorted(names)


# The compiler's and C library's own headers are read by every program: their patch releases don't rebuild
BASE_PACKAGES = ("glibc", "gcc", "libgcc", "libstdc++", "kernel-headers", "libxcrypt")


def ninja_paths(data):
    """The paths in a Ninja dependency log: records of a size, then either a path (NUL-padded, then a checksum) or,
    with the size's high bit set, numbers only."""
    if not data.startswith(b"# ninjadeps\n"):
        return
    offset = 16
    while offset + 4 <= len(data):
        size = struct.unpack_from("<I", data, offset)[0]
        offset += 4
        if not size & 0x80000000 and size >= 4:
            yield data[offset:offset + size - 4].rstrip(b"\0").decode(errors="replace")
        offset += size & 0x7FFFFFFF


def header_deps(state, listing):
    """"rpm:<package>" for every package that owns a header the build under <state>/build read."""
    owners = {}
    with open(listing) as f:
        for line in f:
            path, _, package = line.rstrip("\n").partition("\t")
            if package and not package.startswith(BASE_PACKAGES):
                owners[path] = package
    found = set()
    for directory, _, files in os.walk(os.path.join(state, "build")):
        for name in files:
            if not (name == ".ninja_deps" or name == "depend.make" or name.endswith((".d", ".Po", ".Plo"))):
                continue
            path = os.path.join(directory, name)
            if os.path.islink(path) or not os.path.isfile(path):
                continue
            with open(path, "rb") as f:
                data = f.read()
            read = (ninja_paths(data) if name == ".ninja_deps"
                    else re.findall(r"/usr/[^\s:\\]+", data.decode(errors="replace")))
            found.update(owners[p] for p in map(os.path.normpath, read) if p in owners)
    return sorted("rpm:" + p for p in found)


if __name__ == "__main__":
    if len(sys.argv) not in (3, 4):
        sys.exit(__doc__)
    with open(sys.argv[2], "w") as out:
        deps = app_deps(sys.argv[1])
        if len(sys.argv) == 4:
            deps += meson_deps(sys.argv[3])
            headers = os.environ.get("SDK_HEADERS")
            if headers and os.path.isfile(headers):
                deps += header_deps(sys.argv[3], headers)
        json.dump(deps, out)
