"""Google Chrome: Flathub's package with the Chromium BaseApp replaced and marked for parental controls."""
import tempfile
import json
import pathlib
import unittest
import xml.etree.ElementTree as ET

import yaml

from test_pipeline import ROOT, load, retarget
from test_retarget_app import make_image, ra

APP = "com.google.Chrome"
mark_oci = load("mark_oci", ROOT / "scripts" / "mark-oci.py")


def upstream():
    """The shape of Flathub's manifest."""
    return {"app-id": APP, "base": "org.chromium.Chromium.BaseApp", "base-version": "26.08",
            "finish-args": ["--filesystem=host-etc"], "modules": [
                {"name": "dconf"}, {"name": "zypak"}, {"name": "chrome"}]}


class ChromeTest(unittest.TestCase):
    def test_the_base_apps_tools_are_built_and_zypak_is_the_platforms(self):
        manifest = retarget.build(upstream(), "27.0", APP)[0]
        self.assertNotIn("base", manifest)
        self.assertEqual([m["name"] for m in manifest["modules"]], ["flextop", "cobalt", "dconf", "chrome"])
        self.assertEqual(manifest["finish-args"], ["--filesystem=host-etc"])

    def test_the_built_image_gets_the_parental_controls_marker(self):
        with tempfile.TemporaryDirectory() as tmp:
            image = pathlib.Path(tmp) / "image.oci"
            make_image(image)
            self.assertEqual(mark_oci.main(["", APP, str(image), tmp]), 0)
            bl = ra.bl
            digest = json.loads((image / "index.json").read_text())["manifests"][0]["digest"]
            config = json.loads(bl.blob_path(image, digest).read_text())["config"]["digest"]
            appdata = json.loads(bl.blob_path(image, config).read_text())["config"]["Labels"]
            values = ET.fromstring(appdata["org.freedesktop.appstream.appdata"]).findall(
                ".//custom/value[@key='org.orbylis.bypasses-parental-controls']")
            self.assertEqual([v.text for v in values], ["web"])

    def test_the_built_image_is_not_called_made_for_orbylis(self):
        # Chrome's overlay says works-on-orbylis, so not even a Granite library in it would earn the mark
        with tempfile.TemporaryDirectory() as tmp:
            image = pathlib.Path(tmp) / "image.oci"
            make_image(image)
            (pathlib.Path(tmp) / "tool.py").write_text("gi.require_version('Granite', '7.0')\n")
            self.assertEqual(mark_oci.main(["", APP, str(image), tmp]), 0)
            bl = ra.bl
            digest = json.loads((image / "index.json").read_text())["manifests"][0]["digest"]
            config = json.loads(bl.blob_path(image, digest).read_text())["config"]["digest"]
            appdata = json.loads(bl.blob_path(image, config).read_text())["config"]["Labels"]
            self.assertNotIn("org.orbylis.made-for-orbylis", appdata["org.freedesktop.appstream.appdata"])
            # what Software from before the change reads
            values = ET.fromstring(appdata["org.freedesktop.appstream.appdata"]).findall(
                ".//custom/value[@key='org.orbylis.works-on-orbylis']")
            self.assertEqual([v.text for v in values], ["true"])

    def test_other_apps_are_left_alone(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(mark_oci.main(["", "org.example.Plain", "/nonexistent", tmp]), 0)

    def test_flatpak_binds_a_policy_for_it(self):
        patch = (ROOT.parent / "packages" / "specs" / "orbylis-flatpak" / "orbylis-flatpak-browser-policy.patch")
        if patch.is_file():
            self.assertIn(f'"{APP}"', patch.read_text())


if __name__ == "__main__":
    unittest.main()
