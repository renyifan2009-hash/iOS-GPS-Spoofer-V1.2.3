"""The setup guide on every release page: filled in, and pointing only at things that exist."""
import importlib.util
import os
import tempfile
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
spec = importlib.util.spec_from_file_location("notes", os.path.join(ROOT, "scripts", "make-release-notes.py"))
notes = importlib.util.module_from_spec(spec)
spec.loader.exec_module(notes)


class ReleaseNotesTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.dmg = os.path.join(folder.name, "AnyWhere-9.8.7.dmg")
        self.ipa = os.path.join(folder.name, "AnyWhere.ipa")
        for path in (self.dmg, self.ipa):
            open(path, "w").close()

    def make(self, **changes):
        return notes.make(changes.pop("tag", "v9.8.7"), self.dmg, self.ipa, **changes)

    def test_the_real_guide_fits_the_real_apps_and_readme(self):
        text = self.make()
        self.assertIn("/releases/download/v9.8.7/AnyWhere-9.8.7.dmg", text)
        self.assertIn("/releases/download/v9.8.7/AnyWhere.ipa", text)
        self.assertNotIn("{{", text)

    def test_a_mac_app_from_another_version_stops_it(self):
        with self.assertRaisesRegex(ValueError, "isn't the 9.9.9 Mac app"):
            self.make(tag="v9.9.9")

    def test_a_version_that_only_starts_the_same_stops_it(self):
        self.assertRaises(ValueError, self.make, tag="v9.8")
        self.dmg = self.dmg.replace("9.8.7", "9.8.71")
        open(self.dmg, "w").close()
        with self.assertRaisesRegex(ValueError, "isn't the 9.8.7 Mac app"):
            self.make()

    def test_a_link_to_another_release_stops_it(self):
        guide = notes.read("docs/release-guide.md") + "\n[x](https://github.com/{{REPO}}/releases/download/v1.0.0/AnyWhere.ipa)"
        with self.assertRaisesRegex(ValueError, "links to v1.0.0/AnyWhere.ipa"):
            self.make(guide=guide)

    def test_a_missing_file_stops_it(self):
        os.remove(self.ipa)
        with self.assertRaisesRegex(ValueError, "AnyWhere.ipa is missing"):
            self.make()

    def test_a_renamed_readme_section_stops_it(self):
        with self.assertRaisesRegex(ValueError, "no section #if-something-goes-wrong"):
            self.make(readme="## Something else\n")

    def test_a_link_to_a_file_not_in_the_release_stops_it(self):
        guide = notes.read("docs/release-guide.md") + "\n[x](https://github.com/{{REPO}}/releases/download/{{TAG}}/Old.zip)"
        with self.assertRaisesRegex(ValueError, "links to v9.8.7/Old.zip"):
            self.make(guide=guide)

    def test_a_button_the_guide_dropped_stops_it(self):
        guide = notes.read("docs/release-guide.md").replace("Set Up This iPhone", "Set It Up")
        with self.assertRaisesRegex(ValueError, "no longer mentions “Set Up This iPhone”"):
            self.make(guide=guide)


if __name__ == "__main__":
    unittest.main()
