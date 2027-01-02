"""Exercise the weekly update policy without network or GitHub credentials."""
from pathlib import Path
import re
import runpy
import unittest

policy = runpy.run_path(".github/package-pins.py")
candidate = policy["candidate"]
release_manifest = policy["release_manifest"]


class PackagePinTests(unittest.TestCase):
    def test_workflow_allows_every_reviewed_package(self):
        workflow = Path(".github/workflows/package-pins.yml").read_text()
        guard = re.search(r'"\$\{PACKAGE\}" =~ (\S+)', workflow)[1]
        for name in (*policy["reviewed"], "textual"):
            self.assertRegex(name, guard)
        self.assertNotRegex("tree-sitter-unknown", guard)

    def test_leave_ordinary_releases_to_dependabot(self):
        pin = {"identity": "tree-sitter-css", "state": {"version": "0.25.1"}}
        self.assertIsNone(candidate(pin, {"refs/tags/v0.26.0": "sha"}))

    def test_ruby(self):
        ruby = {"identity": "tree-sitter-ruby", "state": {"revision": "old", "branch": "master"}}
        refs = {"refs/heads/master": "old", "refs/tags/v0.23.1": "sha"}
        self.assertIsNone(candidate(ruby, refs))
        refs["refs/heads/master"] = "a" * 40
        self.assertEqual(candidate(ruby, refs), "a" * 40)
        refs["refs/tags/v0.24.0"] = "sha"
        self.assertEqual(candidate(ruby, refs), "0.24.0")
        with self.assertRaises(KeyError):
            candidate(ruby, {})

    def test_revision_releases(self):
        for name, current, newer in (("tree-sitter-css", "0.25.0", "0.25.1"),
                                     ("tree-sitter-python", "0.25.0", "0.25.1"),
                                     ("tree-sitter-php", "0.26.0", "0.26.1")):
            pin = {"identity": name, "location": name, "state": {"revision": "old"}}
            self.assertIsNone(candidate(pin, {f"refs/tags/v{current}": "sha"}))
            version = candidate(pin, {f"refs/tags/v{newer}": "sha"})
            self.assertEqual(version, newer)
            manifest = f'''other
        // Pin until the next release.
        .package(
            url: "{name}",
            revision: "old",
        ),'''
            self.assertEqual(release_manifest(manifest, pin, version),
                             f'other\n        .package(url: "{name}", exact: "{newer}"),')
            with self.assertRaises(ValueError):
                release_manifest("other", pin, version)

    def test_leave_generated_swift_releases_to_dependabot(self):
        pin = {"identity": "tree-sitter-swift", "state": {"version": "0.7.6-with-generated-files"}}
        self.assertIsNone(candidate(pin, {"refs/tags/0.7.10-with-generated-files": "sha"}))

    def test_textual_branch_ignores_tags(self):
        pin = {"identity": "textual", "location": "https://github.com/MikeMcQuaid/textual",
               "state": {"branch": "sanductor", "revision": "old"}}
        refs = {"refs/heads/sanductor": "old", "refs/tags/0.6.0": "sha"}
        self.assertIsNone(candidate(pin, refs))
        refs["refs/heads/sanductor"] = "a" * 40
        self.assertEqual(candidate(pin, refs), "a" * 40)

    def test_upstream_textual_release(self):
        pin = {"identity": "textual", "location": policy["textual"]}
        self.assertIsNone(candidate(pin, {"refs/tags/0.5.0": "sha"}))
        version = candidate(pin, {"refs/tags/0.6.0": "sha"})
        self.assertEqual(version, "0.6.0")
        manifest = '        .package(url: "https://github.com/MikeMcQuaid/textual", branch: "sanductor", traits: []),'
        self.assertEqual(release_manifest(manifest, pin, version),
                         '        .package(url: "https://github.com/gonzalezreal/textual", exact: "0.6.0"),')


if __name__ == "__main__":
    unittest.main()
