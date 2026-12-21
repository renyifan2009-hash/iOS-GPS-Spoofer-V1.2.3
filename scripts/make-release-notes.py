#!/usr/bin/env python3
"""Write the setup guide that goes on top of every GitHub Release.

A release has to take someone new from nothing to a working app, so its page starts with
docs/release-guide.md, filled in for that release. The "What's Changed" list follows it.

    scripts/make-release-notes.py --tag v2.6.11 --dmg AnyWhere-2.6.11.dmg --ipa AnyWhere.ipa > notes.md

It stops the release when the guide would send people somewhere that isn't there: a file that isn't
in this release, a README section that was renamed, or a menu item the Mac app no longer has.
"""
import argparse
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REPO = "renyifan2009-hash/iOS-GPS-Spoofer-V1.2.3"
# Words the guide tells people to click or tap, and the source file that has to show them.
BUTTONS = {
    "Set Up AnyWhere on iPhone…": "Sources/iosgpsspoofer-gui/App.swift",
    "AnyWhere stopped opening? Install it again…": "Sources/iosgpsspoofer-gui/PhoneInstallSheet.swift",
    "Set Up This iPhone": "iPhoneRemote/SpoofRemote/IntroView.swift",
    "Get from My Mac": "iPhoneRemote/SpoofRemote/OnDevice/PhoneOnlySetupView.swift",
    "Pair Here": "iPhoneRemote/SpoofRemote/OnDevice/PhoneOnlySetupView.swift",
    "Get LocalDevVPN": "iPhoneRemote/SpoofRemote/OnDevice/PhoneOnlySetupView.swift",
    "Start Here": "iPhoneRemote/SpoofRemote/ContentView.swift",
}


def read(path):
    with open(os.path.join(ROOT, path), encoding="utf-8") as f:
        return f.read()


def anchors(markdown):
    """The #links GitHub makes from a page's headings."""
    found = set()
    for heading in re.findall(r"^#{1,6} +(.+?) *$", markdown, re.M):
        plain = re.sub(r"[^\w\- ]", "", heading.lower())
        found.add(plain.replace(" ", "-"))
    return found


def make(tag, dmg, ipa, repo=REPO, guide=None, readme=None):
    guide = read("docs/release-guide.md") if guide is None else guide
    readme = read("README.md") if readme is None else readme
    problems = []
    version = tag.removeprefix("v")
    dmg_name, ipa_name = os.path.basename(dmg), os.path.basename(ipa)
    if dmg_name != f"AnyWhere-{version}.dmg":
        problems.append(f"{dmg_name} isn't the {version} Mac app")
    for path in (dmg, ipa):
        if not os.path.isfile(path):
            problems.append(f"{path} is missing")

    notes = guide.replace("{{REPO}}", repo).replace("{{TAG}}", tag).replace("{{DMG}}", dmg_name)
    problems += [f"nothing fills in {left}" for left in sorted(set(re.findall(r"\{\{.*?\}\}", notes)))]
    for link in re.findall(rf"github\.com/{re.escape(repo)}/releases/download/([^)\s]+)", notes):
        if link not in (f"{tag}/{dmg_name}", f"{tag}/{ipa_name}"):
            problems.append(f"the guide links to {link}, which isn't in this release")
    for anchor in re.findall(rf"github\.com/{re.escape(repo)}#([\w\-]+)", notes):
        if anchor not in anchors(readme):
            problems.append(f"the README has no section #{anchor}")
    for label, path in BUTTONS.items():
        if label not in guide:
            problems.append(f"the guide no longer mentions “{label}”")
        elif label not in read(path):
            problems.append(f"the guide says “{label}”, but {path} doesn't have it")
    if problems:
        raise ValueError("\n".join(problems))
    return notes


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--tag", required=True, help="release tag, for example v2.6.11")
    parser.add_argument("--dmg", required=True, help="the release's Mac app")
    parser.add_argument("--ipa", required=True, help="the release's AnyWhere.ipa")
    parser.add_argument("--repo", default=os.environ.get("GITHUB_REPOSITORY", REPO))
    args = parser.parse_args()
    try:
        print(make(args.tag, args.dmg, args.ipa, repo=args.repo))
    except ValueError as error:
        sys.exit(f"The setup guide isn't right for {args.tag}:\n{error}")


if __name__ == "__main__":
    main()
