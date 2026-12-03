"""The app ships every third-party package it links with that package's license (App/Pistachio/ThirdPartyNotices.txt).
Adding or upgrading a package without updating the notices fails here."""
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]


class ThirdPartyNoticesTests(unittest.TestCase):
    def test_every_package_has_a_notice_for_its_pinned_version(self):
        project = (ROOT / "App/project.yml").read_text()
        notices = (ROOT / "App/Pistachio/ThirdPartyNotices.txt").read_text()
        packages = re.search(r"^packages:\n(.*?)^\S", project, re.S | re.M).group(1)
        remote = re.findall(r"^  (\w+):\n    url: (\S+)\n    exactVersion: \"?([\d.]+)\"?", packages, re.M)
        self.assertTrue(remote, "no remote packages found; update this test if that's intended")
        for name, url, version in remote:
            self.assertIn(f"{name} {version}", notices, f"{name} {version} ({url}) needs its license in ThirdPartyNotices.txt")
            self.assertIn("=" * 80 + f"\n{name}\n", notices, f"{name} needs its own section")


if __name__ == "__main__":
    unittest.main()
