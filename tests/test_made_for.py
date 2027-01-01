"""Which apps are "Made for Orbylis": the ones that use Granite or Marble."""
import json
import pathlib
import struct
import tempfile
import unittest
import xml.etree.ElementTree as ET

from test_pipeline import ROOT, load
from test_retarget_app import make_image, ra

mark_oci = load("mark_oci", ROOT / "scripts" / "mark-oci.py")


def elf(*libraries):
    """A 64-bit ELF file that is nothing but its DT_NEEDED entries."""
    strings, offsets = b"\0", []
    for name in libraries:
        offsets.append(len(strings))
        strings += name.encode() + b"\0"
    start = 64 + 2 * 56
    table = start + 16 * (len(libraries) + 2)
    dynamic = b"".join(struct.pack("<QQ", 1, offset) for offset in offsets)
    dynamic += struct.pack("<QQ", 5, table) + struct.pack("<QQ", 0, 0)
    size = table + len(strings)
    header = b"\x7fELF\x02\x01\x01".ljust(32, b"\0") + struct.pack("<Q", 64)
    header = header.ljust(54, b"\0") + struct.pack("<HH", 56, 2)
    load_segment = struct.pack("<IIQQQQQQ", 1, 4, 0, 0, 0, size, size, 8)
    dynamic_segment = struct.pack("<IIQQQQQQ", 2, 4, start, start, start, len(dynamic), len(dynamic), 8)
    return header.ljust(64, b"\0") + load_segment + dynamic_segment + dynamic + strings


class MadeForTest(unittest.TestCase):
    def use(self, files):
        with tempfile.TemporaryDirectory() as tmp:
            for name, data in files.items():
                path = pathlib.Path(tmp) / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(data if isinstance(data, bytes) else data.encode())
            return mark_oci.toolkit_use(tmp)

    def test_programs_and_libraries_that_need_granite_or_marble(self):
        for library in ("libgranite.so.6", "libgranite-7.so.7", "libgranite-9.so.9", "libmarble-6.so.1",
                        "libmarble-7.so.1", "libmarble-9.so.1"):
            self.assertEqual(self.use({"bin/app": elf("libc.so.6", library)}), f"bin/app needs {library}")
        self.assertIsNotNone(self.use({"lib/libapp.so": elf("libgranite-9.so.9")}))

    def test_other_libraries_do_not_count(self):
        # libmarble-core has no widgets
        self.assertIsNone(self.use({"bin/app": elf("libgtk-4.so.1", "libadwaita-1.so.0", "libmarble-core-1.so.1")}))

    def test_python_and_javascript_that_load_them(self):
        for name, text in (("share/app/main.py", "gi.require_version('Granite', '7.0')"),
                           ("share/app/main.py", "from gi.repository import Gtk, Marble"),
                           ("share/app/main.js", "import Granite from 'gi://Granite?version=7.0';"),
                           ("share/app/main.js", "const Marble = imports.gi.Marble;"),
                           ("bin/app", "#!/usr/bin/python3\nfrom gi.repository import Granite\n"),
                           ("bin/app", "#!/usr/bin/gjs\nconst Granite = imports.gi.Granite;\n")):
            self.assertIsNotNone(self.use({name: text}), text)

    def test_naming_them_is_not_loading_them(self):
        self.assertIsNone(self.use({"share/app/main.py": "# from gi.repository import Gtk  # not Granite\n",
                                    "share/app/credits.js": "const thanks = 'Granite and Marble';",
                                    "share/doc/README": "gi://Granite"}))

    def test_the_built_image_gets_the_mark(self):
        with tempfile.TemporaryDirectory() as tmp:
            files = pathlib.Path(tmp) / "files"
            (files / "bin").mkdir(parents=True)
            (files / "bin" / "app").write_bytes(elf("libgranite-9.so.9"))
            image = pathlib.Path(tmp) / "image.oci"
            make_image(image)
            self.assertEqual(mark_oci.main(["", "org.example.App", str(image), str(files)]), 0)
            bl = ra.bl
            digest = json.loads((image / "index.json").read_text())["manifests"][0]["digest"]
            config = json.loads(bl.blob_path(image, digest).read_text())["config"]["digest"]
            appdata = json.loads(bl.blob_path(image, config).read_text())["config"]["Labels"]
            values = ET.fromstring(appdata["org.freedesktop.appstream.appdata"]).findall(
                ".//custom/value[@key='org.orbylis.made-for-orbylis']")
            self.assertEqual([v.text for v in values], ["true"])
            self.assertNotIn("bypasses-parental-controls", appdata["org.freedesktop.appstream.appdata"])


if __name__ == "__main__":
    unittest.main()
