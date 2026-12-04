"""Build a signed umark release and publish its two assets on GitHub."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

REPO = "Grynn/umark"
RELEASES = f"https://github.com/{REPO}/releases"
FEED = f"{RELEASES}/latest/download/appcast.xml"
PLIST = Path("Resources/Info.plist")
SPARKLE = Path(".build/artifacts/sparkle/Sparkle/bin")
NS = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def output(*args):
    return run(*args, stdout=subprocess.PIPE, text=True).stdout.strip()


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def version_number(value):
    if not re.fullmatch(r"(0|[1-9][0-9]*)(\.(0|[1-9][0-9]*)){2}", value):
        raise ValueError(f"expected version X.Y.Z, got {value!r}")
    return tuple(map(int, value.split(".")))


def feed_items(path):
    items = {}
    for item in ET.parse(path).findall("./channel/item"):
        build = int(item.findtext(NS + "version", ""))
        enc = item.find("enclosure")
        if build in items or enc is None:
            raise ValueError(f"duplicate build or missing enclosure for build {build}")
        items[build] = (item.findtext(NS + "shortVersionString"),
                        enc.attrib["url"], enc.attrib[NS + "edSignature"])
    if not items:
        raise ValueError("appcast has no release items")
    return items


def check_build(build, previous):
    if previous and build <= max(previous):
        raise ValueError(f"build {build} must exceed published build {max(previous)}")


def download(url, dest):
    # Sparkle and Homebrew fetch anonymously, including across GitHub's redirects.
    code = output("curl", "--silent", "--show-error", "--location", "--proto", "=https",
                  "--retry", "3", "--max-time", "180", "--output", dest,
                  "--write-out", "%{http_code}", url)
    if code != "200":
        raise ValueError(f"{url} returned HTTP {code}. Private repositories return 404 "
                         "for anonymous release downloads. Check visibility and release assets.")


class Release:
    def __init__(self, version, dry=False):
        version_number(version)
        self.version = version
        self.tag = "v" + version
        self.zip = f"umark-{version}.zip"
        self.prefix = f"{RELEASES}/download/{self.tag}/"
        self.directory = Path("build", "dry-run" if dry else "release", self.tag)
        self.info = plistlib.loads(PLIST.read_bytes())
        self.account = self.info["CFBundleIdentifier"]
        self.dry = dry

    def verify_signature(self, path, *signature):
        run(SPARKLE / "sign_update", "--account", self.account, "--verify", path, *signature)

    def previous_feed(self, dest):
        if self.dry:
            # A local copy allows rehearsing a subsequent release entirely offline.
            previous = os.environ.get("UMARK_PREVIOUS_APPCAST")
            if not previous:
                return {}
            shutil.copyfile(previous, dest)
        else:
            if output("gh", "repo", "view", REPO, "--json", "visibility", "--jq", ".visibility") != "PUBLIC":
                raise ValueError("the repository must be public first; anonymous release URLs return 404")
            releases = output("gh", "release", "list", "-R", REPO, "--limit", "1",
                              "--exclude-drafts", "--exclude-pre-releases", "--json", "tagName")
            if not json.loads(releases):
                return {}
            download(FEED, dest)
        self.verify_signature(dest)
        return feed_items(dest)

    def verify_assets(self, directory, build):
        feed = directory / "appcast.xml"
        self.verify_signature(feed)
        version, url, signature = feed_items(feed)[build]
        if version != self.version or url != self.prefix + self.zip:
            raise ValueError("appcast version or download URL does not match the release")
        self.verify_signature(directory / self.zip, signature)

    def verify_bundle(self, archive, build):
        with tempfile.TemporaryDirectory() as tmp:
            run("ditto", "-x", "-k", archive, tmp)
            app = Path(tmp) / "umark.app"
            run("codesign", "--verify", "--deep", "--strict", app)
            if set(output("lipo", "-archs", app / "Contents/MacOS/umark").split()) != {"arm64", "x86_64"}:
                raise ValueError("archived app must support both Apple silicon and Intel")
            expected = dict(self.info, CFBundleShortVersionString=self.version, CFBundleVersion=str(build))
            if plistlib.loads((app / "Contents/Info.plist").read_bytes()) != expected:
                raise ValueError("archived app does not have the expected release plist")

    def write_cask(self, archive, dest):
        template = Path("scripts/umark.rb.in").read_text()
        dest.write_text(template.replace('"VERSION"', f'"{self.version}"')
                        .replace('"SHA256"', f'"{digest(archive)}"'))

    def prepare(self):
        if version_number(self.version) <= version_number(self.info["CFBundleShortVersionString"]):
            raise ValueError("release version must increase")
        if self.info["SUFeedURL"] != FEED:
            raise ValueError("Info.plist points to a different release feed")
        build = int(self.info["CFBundleVersion"]) + 1
        source = output("git", "rev-parse", "HEAD")
        run("swift", "test")
        run(sys.executable, "-B", "-m", "unittest", "discover", "-s", "scripts", "-p", "test_release.py")
        public_key = output(SPARKLE / "generate_keys", "--account", self.account, "-p")
        if public_key != self.info["SUPublicEDKey"]:
            raise ValueError("the Keychain public key differs from SUPublicEDKey")
        self.directory.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=self.directory) as work:
            stage = Path(work)
            feed = stage / "appcast.xml"
            previous = self.previous_feed(feed)
            check_build(build, previous)
            previous_hash = digest(feed) if previous else None
            env = dict(os.environ, UMARK_RELEASE="1", UMARK_VERSION=self.version, UMARK_BUILD=str(build))
            run("scripts/build.sh", "--no-install", env=env)
            run("ditto", "-c", "-k", "--norsrc", "--noextattr", "--keepParent",
                "build/umark.app", stage / self.zip)
            self.verify_bundle(stage / self.zip, build)
            run(SPARKLE / "generate_appcast", "--account", self.account, "--download-url-prefix",
                self.prefix, "--maximum-versions", "0", "--maximum-deltas", "0", stage)
            self.verify_assets(stage, build)
            generated = feed_items(feed)
            if any(generated.get(n) != item for n, item in previous.items()):
                raise ValueError("an earlier release item changed or disappeared")
            self.write_cask(stage / self.zip, stage / "umark.rb")
            state = dict(source=source, build=build, previous=previous_hash,
                         feed=digest(feed), archive=digest(stage / self.zip))
            (stage / "release.json").write_text(json.dumps(state) + "\n")
            for name in (self.zip, "appcast.xml", "umark.rb", "release.json"):
                (stage / name).replace(self.directory / name)
        print(f"Prepared {self.directory / self.zip} and appcast.xml (build {build})")

    def state(self):
        state = json.loads((self.directory / "release.json").read_text())
        if (digest(self.directory / self.zip) != state["archive"] or
                digest(self.directory / "appcast.xml") != state["feed"]):
            raise ValueError("prepared assets changed; prepare the release again")
        return state

    def tag_release(self):
        state = self.state()
        if output("git", "tag", "--list", self.tag):
            self.require_tag()
            return
        if output("git", "rev-parse", "HEAD") == state["source"]:
            # Only touch the source plist after the archive and appcast have passed verification.
            original = PLIST.read_bytes()
            try:
                for key, value in (("CFBundleShortVersionString", self.version), ("CFBundleVersion", state["build"])):
                    run("/usr/libexec/PlistBuddy", "-c", f"Set :{key} {value}", PLIST)
                run("git", "commit", "-m", f"Release umark {self.version}", "--", PLIST)
            except (OSError, subprocess.CalledProcessError):
                PLIST.write_bytes(original)
                raise
        else:
            # A previous invocation may have committed the bump and then failed to tag.
            self.check_release_commit(state)
        run("git", "tag", self.tag)

    def check_release_commit(self, state):
        original = plistlib.loads(run("git", "show", f"{state['source']}:{PLIST}", capture_output=True).stdout)
        expected = dict(original, CFBundleShortVersionString=self.version, CFBundleVersion=str(state["build"]))
        if (output("git", "rev-parse", "HEAD^") != state["source"]
                or output("git", "diff", "--name-only", "HEAD^", "HEAD") != str(PLIST)
                or self.info != expected):
            raise ValueError(f"expected {self.tag} at the prepared release commit")

    def require_tag(self):
        self.check_release_commit(self.state())
        if output("git", "rev-parse", self.tag + "^{commit}") != output("git", "rev-parse", "HEAD"):
            raise ValueError("tag does not point to the release commit")

    def push(self):
        self.require_tag()
        run("git", "push", "--atomic", "origin", "HEAD:refs/heads/main", "refs/tags/" + self.tag)

    def publish(self):
        self.require_tag()
        remote = output("gh", "api", f"repos/{REPO}/git/ref/tags/{self.tag}", "--jq", ".object.sha")
        if remote != output("git", "rev-parse", "HEAD"):
            raise ValueError("remote tag differs from the prepared commit")
        with tempfile.TemporaryDirectory() as tmp:
            previous = Path(tmp) / "appcast.xml"
            self.previous_feed(previous)
            if (digest(previous) if previous.exists() else None) != self.state()["previous"]:
                raise ValueError("published feed changed since prepare; review before publishing")
        # gh stages both assets on a draft before making the release latest.
        run("gh", "release", "create", self.tag, self.directory / self.zip, self.directory / "appcast.xml",
            "-R", REPO, "--verify-tag", "--latest", "--title", f"umark {self.version}", "--generate-notes")

    def verify_public(self, tap=False):
        state = self.state()
        with tempfile.TemporaryDirectory() as work:
            stage = Path(work)
            download(FEED, stage / "appcast.xml")
            download(self.prefix + self.zip, stage / self.zip)
            self.verify_assets(stage, state["build"])
            if digest(stage / self.zip) != state["archive"] or digest(stage / "appcast.xml") != state["feed"]:
                raise ValueError("public assets differ from the prepared release")
            if tap:
                repo = os.environ.get("TAP_DIR") or output("brew", "--repository", "grynn/tap")
                cask = Path(repo) / "Casks/umark.rb"
                self.write_cask(stage / self.zip, cask)
                print(f"Updated {cask} for review")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("steps", nargs="+", metavar="[command] X.Y.Z")
    parser.add_argument("--dry-run", action="store_true", help="build local review artifacts only")
    args = parser.parse_args()
    *steps, version = args.steps
    commands = ["prepare", "tag", "push", "publish", "verify", "tap"]
    if len(steps) > 1 or (steps and (args.dry_run or steps[0] not in commands)):
        parser.error("use --dry-run X.Y.Z or [" + "|".join(commands) + "] X.Y.Z")
    # Separate invocations share build/umark.app and the prepared release directory.
    Path("build").mkdir(exist_ok=True)
    with Path("build/release.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        for step in steps or (["prepare"] if args.dry_run else ["prepare", "tag", "push", "publish", "tap"]):
            if not args.dry_run and (output("git", "branch", "--show-current") != "main" or
                                     output("git", "status", "--porcelain")):
                raise ValueError("use a clean main checkout for a real release")
            release = Release(version, args.dry_run)
            actions = {"prepare": release.prepare, "tag": release.tag_release, "push": release.push,
                       "publish": release.publish, "verify": release.verify_public,
                       "tap": lambda: release.verify_public(tap=True)}
            actions[step]()


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, KeyError, ET.ParseError, subprocess.CalledProcessError) as error:
        sys.exit(f"release: {error}")
