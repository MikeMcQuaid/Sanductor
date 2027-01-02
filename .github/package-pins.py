"""Prepare separate SwiftPM proposals for pins Dependabot skips."""
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

# Last reviewed releases. Python and CSS 0.25.0 omit scanner sources.
reviewed = {
    "tree-sitter-ruby": "0.23.1",
    "tree-sitter-python": "0.25.0",
    "tree-sitter-css": "0.25.0",
    "tree-sitter-php": "0.26.0",
}
textual = "https://github.com/gonzalezreal/textual"


def refs(url):
    output = subprocess.check_output(["git", "ls-remote", "--refs", url], text=True)
    return {ref: sha for sha, ref in map(str.split, output.splitlines())}


def latest(remote, current):
    tags = (re.fullmatch(r"refs/tags/v?(\d+\.\d+\.\d+)", ref) for ref in remote)
    versions = (tuple(map(int, tag[1].split("."))) for tag in tags if tag)
    baseline = tuple(map(int, current.split(".")))
    newest = max(versions, default=baseline)
    if newest > baseline:
        return ".".join(map(str, newest))


def candidate(pin, remote):
    name = pin["identity"]
    if name == "textual" and pin["location"] == textual:
        return latest(remote, "0.5.0")
    state = pin["state"]
    if name in reviewed and "version" not in state:
        if version := latest(remote, reviewed[name]):
            return version
    if branch := state.get("branch"):
        head = remote[f"refs/heads/{branch}"]
        if head != state["revision"]:
            return head


def release_manifest(manifest, pin, version):
    url = pin["location"]
    if pin["identity"] == "textual":
        fork = '.package(url: "https://github.com/MikeMcQuaid/textual", branch: "sanductor", traits: [])'
        if manifest.count(fork) != 1:
            raise ValueError("Expected the sanductor branch of Textual")
        # A release without traits rejects an explicit empty list.
        return manifest.replace(fork, f'.package(url: "{url}", exact: "{version}")')
    # Retire the workaround comment with its branch or revision pin.
    edited, count = re.subn(
        rf'(?m)^(?:        //[^\n]*\n)*        \.package\(\s*url: "{re.escape(url)}",\s*'
        r'(?:branch|revision): "[^"]+",?\s*\),',
        f'        .package(url: "{url}", exact: "{version}"),', manifest,
    )
    if count != 1:
        raise ValueError(f"Expected one package declaration for {url}")
    return edited


def resolve(package, version, pins, directory):
    name = package["identity"]
    branch = re.fullmatch("[0-9a-f]{40}", version) is not None
    manifest = Path("Package.swift").read_text()
    if not branch:
        manifest = release_manifest(manifest, package, version)

    with tempfile.TemporaryDirectory(dir=".build") as scratch:
        root = Path(scratch)
        (root / "Package.swift").write_text(manifest)
        lock = root / "Package.resolved"
        lock.write_bytes(Path("Package.resolved").read_bytes())
        command = ["update", name] if branch else ["resolve"]
        subprocess.run(["swift", "package", *command], cwd=root, check=True)
        updated = {pin["identity"]: pin for pin in json.loads(lock.read_text())["pins"]}
        state = updated[name]["state"]
        if updated[name]["location"] != package["location"] or state["revision" if branch else "version"] != version:
            raise ValueError(f"Unexpected resolution for {name}")
        if any(updated.get(key) != old for key, old in pins.items() if key != name):
            raise ValueError(f"Updating {name} changed unrelated pins")
        if name == "tree-sitter-ruby":
            # Never drop the heredoc scanner fix on a release or a branch rewind.
            subprocess.run(["git", "merge-base", "--is-ancestor", "ad907a69da0c8a4f7a943a7fe012712208da6dee",
                            state["revision"]], cwd=root / ".build/checkouts" / name, check=True)
        directory.mkdir(parents=True, exist_ok=True)
        (directory / "Package.swift").write_text(manifest)
        (directory / "Package.resolved").write_bytes(lock.read_bytes())


def main():
    pins = {pin["identity"]: pin for pin in json.loads(Path("Package.resolved").read_text())["pins"]}
    proposals = []
    Path(".build").mkdir(exist_ok=True)
    failed = False
    packages = [pin for pin in pins.values() if "version" not in pin["state"]]
    if any(pin["identity"] == "textual" for pin in packages):
        packages.append({"identity": "textual", "location": textual})
    for pin in packages:
        name = pin["identity"]
        try:
            if version := candidate(pin, refs(pin["location"])):
                resolve(pin, version, pins, Path(".build/pin-updates") / f"{name}-{version}")
                proposals.append({"name": name, "version": version})
        except (ValueError, KeyError, subprocess.CalledProcessError) as error:
            print(f"::error::{name}: {error}")
            failed = True

    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        print("proposals=" + json.dumps(proposals), file=output)
        print(f"failed={str(failed).lower()}", file=output)


if __name__ == "__main__":
    main()
