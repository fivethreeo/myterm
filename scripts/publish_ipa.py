#!/usr/bin/env python3
"""Build locally (preferred) or use a GitHub build to publish MyTerm."""

import argparse
import json
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory
import time
import zipfile

if __package__:
    from .make_sidestore_source import publish as publish_standalone
    from .publish_to_webeasy import publish as publish_webeasy, source_base_url
else:
    from make_sidestore_source import publish as publish_standalone
    from publish_to_webeasy import publish as publish_webeasy, source_base_url


ROOT = Path(__file__).resolve().parents[1]
REPO = "fivethreeo/myterm"
WORKFLOW = "build-ios.yml"
ARTIFACT = "myterm-ios-sidestore-ipa"


def build_local(build_number):
    if not shutil.which("xcodebuild"):
        raise ValueError("Local builds require Xcode. Use --github to build on GitHub instead.")
    subprocess.run(["sh", ROOT / "scripts/build_ipa.sh", build_number], cwd=ROOT, check=True)
    return ROOT / "build/MyTerm.ipa"


def wait_for_github_run(run_id):
    command = ["gh", "run", "view", run_id, "--repo", REPO, "--json", "status"]
    for attempt in range(11):
        response = subprocess.run(command, capture_output=True, text=True)
        if response.returncode == 0:
            return
        if "HTTP 404" not in response.stderr or attempt == 10:
            raise ValueError(f"Could not read GitHub run {run_id}: {response.stderr.strip()}")
        time.sleep(3)


def download_github(destination, run_id):
    if not shutil.which("gh"):
        raise ValueError("Install the GitHub CLI (gh) and sign in with gh auth login.")
    if run_id is None:
        run = json.loads(subprocess.check_output(
            ["gh", "api", f"repos/{REPO}/actions/workflows/{WORKFLOW}/dispatches",
             "-H", "X-GitHub-Api-Version: 2026-03-10", "-f", "ref=main"],
            text=True,
        ))
        run_id = str(run["workflow_run_id"])
        print(f"Waiting for {run['html_url']}", flush=True)
        wait_for_github_run(run_id)
        subprocess.run(["gh", "run", "watch", run_id, "--repo", REPO,
                        "--interval", "10", "--exit-status"], check=True)
    elif run_id == "latest":
        runs = json.loads(subprocess.check_output(
            ["gh", "run", "list", "--repo", REPO, "--workflow", WORKFLOW, "--branch", "main",
             "--status", "success", "--limit", "1", "--json", "databaseId"],
            text=True,
        ))
        if not runs:
            raise ValueError("No successful iPhone builds were found on main.")
        run_id = str(runs[0]["databaseId"])
    else:
        run = json.loads(subprocess.check_output(
            ["gh", "run", "view", run_id, "--repo", REPO, "--json", "conclusion,headBranch,workflowName"],
            text=True,
        ))
        if (run["conclusion"], run["headBranch"], run["workflowName"]) != ("success", "main", "Build iOS sideload app"):
            raise ValueError("Choose a successful Build iOS sideload app run on main.")

    subprocess.run(
        ["gh", "run", "download", run_id, "--repo", REPO, "--name", ARTIFACT,
         "--dir", destination],
        check=True,
    )
    return destination / "MyTerm.ipa"


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--store-dir", type=Path, required=True)
    target = parser.add_mutually_exclusive_group(required=True)
    target.add_argument("--source-url", help="Standalone source URL including /source.json")
    target.add_argument("--webeasy", action="store_true", help="Update an existing WebEasy source")
    build = parser.add_mutually_exclusive_group(required=True)
    build.add_argument("--build-number", help="Build locally with this build number (preferred)")
    build.add_argument("--github", nargs="?", const="", metavar="latest|RUN_ID",
                       help="Start a build on main and wait, or reuse latest or RUN_ID")
    args = parser.parse_args(argv)
    number = args.build_number if args.github in (None, "latest") else args.github
    if number and (not number.isascii() or not number.isdecimal() or not int(number)):
        parser.error("Build numbers and GitHub run IDs must be positive integers.")
    if args.build_number == "":
        parser.error("Provide a positive build number.")

    def publish(ipa):
        if args.webeasy:
            return publish_webeasy(args.store_dir, ipa, prevent_downgrade=True)
        return publish_standalone(args.store_dir, ipa, args.source_url, prevent_downgrade=True)

    try:
        if args.source_url:
            source_base_url(args.source_url)
        if args.github is None:
            print(publish(build_local(args.build_number)))
        else:
            with TemporaryDirectory(prefix="myterm-artifact-") as directory:
                print(publish(download_github(Path(directory), args.github or None)))
    except (ValueError, KeyError, OSError, subprocess.CalledProcessError, zipfile.BadZipFile) as error:
        parser.exit(1, f"Could not publish MyTerm: {error}\n")


if __name__ == "__main__":
    main()
