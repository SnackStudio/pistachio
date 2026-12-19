"""What release.sh checks about the checkout before it builds, so a release comes from the commit it claims to.

    python3 scripts/release_checks.py VERSION

Prints one line per problem, each ending with what to run next, and exits 1 if there are any."""
import pathlib
import subprocess
import sys

import release_notes


def git(repo, *args):
    run = subprocess.run(["git", *args], cwd=repo, capture_output=True, text=True)
    if run.returncode:
        raise RuntimeError(f"git {args[0]} failed: {run.stderr.strip()}")
    return run.stdout.strip()


def tagged(repo, version):
    """Where vVERSION points, locally and on origin: {"here": commit, "on origin": commit}, without the missing ones."""
    tag, found = f"v{version}", {}
    if git(repo, "tag", "--list", tag):
        found["here"] = git(repo, "rev-parse", f"refs/tags/{tag}^{{commit}}")
    refs = dict(reversed(line.split("\t")) for line in git(repo, "ls-remote", "--tags", "origin", tag, f"{tag}^{{}}").splitlines())
    # An annotated tag lists its own object and, as ^{}, the commit it points at.
    remote = refs.get(f"refs/tags/{tag}^{{}}") or refs.get(f"refs/tags/{tag}")
    if remote:
        found["on origin"] = remote
    return found


def problems(repo, version):
    out = []
    git(repo, "fetch", "--quiet", "origin", "main")
    head, main = git(repo, "rev-parse", "HEAD"), git(repo, "rev-parse", "FETCH_HEAD")
    if git(repo, "status", "--porcelain"):
        out.append("the working tree has uncommitted changes. Next: git status, then commit or stash them")
    if head != main:
        out.append(f"HEAD is {head[:7]} but origin/main is {main[:7]}. Next: git switch main && git pull --ff-only")
    for place, commit in tagged(repo, version).items():
        if commit != head:
            out.append(f"v{version} is already tagged {place}, at {commit[:7]}. Next: raise MARKETING_VERSION and "
                       "CURRENT_PROJECT_VERSION in App/project.yml")
    changelog = (pathlib.Path(repo) / "CHANGELOG.md").read_text()
    entry = release_notes.release(changelog, version)
    if not entry or not entry["date"]:
        out.append(f"CHANGELOG.md has no dated entry for {version}. Next: add \"## {version} (YYYY-MM-DD)\" above its changes")
    if any(r["version"].lower() == "unreleased" and any(s["items"] for s in r["sections"]) for r in release_notes.parse(changelog)):
        out.append(f"CHANGELOG.md still lists changes under Unreleased. Next: move them under \"## {version} (YYYY-MM-DD)\"")
    return out


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: release_checks.py VERSION")
    try:
        found = problems(pathlib.Path(__file__).resolve().parents[1], sys.argv[1])
    except RuntimeError as e:
        found = [f"couldn't check the checkout: {e}. Next: fix that and run scripts/release.sh again"]
    for line in found:
        print(f"release: {line}", file=sys.stderr)
    sys.exit(1 if found else 0)
