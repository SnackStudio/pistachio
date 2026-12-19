import pathlib
import subprocess
import sys
import tempfile
import unittest

SCRIPTS = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import release_checks  # noqa: E402

DATED = "# Changelog\n\n## 1.2.0 (2026-12-18)\n\n### App\n\n- A change.\n"


class ReleaseChecksTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = pathlib.Path(folder.name)
        self.origin, self.repo = root / "origin.git", root / "repo"
        self.git("init", "-q", "--bare", "-b", "main", str(self.origin), cwd=root)
        self.git("init", "-q", "-b", "main", str(self.repo), cwd=root)
        self.git("remote", "add", "origin", str(self.origin))
        self.commit(DATED)
        self.git("push", "-q", "origin", "main")

    def git(self, *args, cwd=None):
        subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.test", "-c", "commit.gpgsign=false",
                        "-c", "tag.gpgsign=false", *args], cwd=cwd or self.repo, check=True, capture_output=True)

    def commit(self, changelog):
        (self.repo / "CHANGELOG.md").write_text(changelog)
        self.git("add", "-A")
        self.git("commit", "-q", "--allow-empty", "-m", "change")

    def assertOneProblem(self, *words):
        found = release_checks.problems(self.repo, "1.2.0")
        self.assertEqual(len(found), 1, found)
        for word in (*words, "Next: "):
            self.assertIn(word, found[0])

    def test_current_main_with_a_dated_entry_passes(self):
        self.assertEqual(release_checks.problems(self.repo, "1.2.0"), [])

    def test_uncommitted_changes_are_refused(self):
        (self.repo / "new.txt").write_text("x")
        self.assertOneProblem("uncommitted changes")

    def test_a_checkout_behind_origin_main_is_refused(self):
        self.commit(DATED)
        self.git("push", "-q", "origin", "main")
        self.git("reset", "-q", "--hard", "HEAD~1")
        self.assertOneProblem("origin/main is", "git pull --ff-only")

    def test_commits_not_on_origin_are_refused(self):
        self.commit(DATED)
        self.assertOneProblem("origin/main is")

    def test_a_version_tagged_at_another_commit_is_refused_here_and_on_origin(self):
        self.git("tag", "-a", "v1.2.0", "-m", "1.2.0")
        self.git("push", "-q", "origin", "v1.2.0")
        self.assertEqual(release_checks.problems(self.repo, "1.2.0"), [], "the tag is at this commit")
        self.commit(DATED)
        self.git("push", "-q", "origin", "main")
        found = release_checks.problems(self.repo, "1.2.0")
        self.assertEqual(len(found), 2, found)
        self.assertIn("already tagged here", found[0])
        self.git("tag", "-d", "v1.2.0")
        self.assertOneProblem("already tagged on origin", "MARKETING_VERSION")

    def test_the_changelog_needs_a_dated_entry_and_nothing_unreleased(self):
        for text, words in (("# Changelog\n\n## 1.2.0\n\n### App\n\n- A change.\n", "no dated entry"),
                            (DATED.replace("## 1.2.0", "## Unreleased\n\n### App\n\n- Later.\n\n## 1.2.0"), "under Unreleased")):
            self.commit(text)
            self.git("push", "-q", "origin", "main")
            self.assertOneProblem(words)

    def test_an_unreachable_origin_is_an_error_not_a_pass(self):
        self.git("remote", "set-url", "origin", str(self.origin) + "-gone")
        with self.assertRaises(RuntimeError):
            release_checks.problems(self.repo, "1.2.0")


if __name__ == "__main__":
    unittest.main()
