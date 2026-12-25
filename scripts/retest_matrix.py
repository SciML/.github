#!/usr/bin/env python3
"""Print the combined test matrix of SciML repositories' default branches as JSON.

Usage: retest_matrix.py REPOSITORY...

Each repository is cloned at its default branch. Its groups come from
compute_affected_sublibraries.jl --root-matrix, and `options` holds the
grouped-tests.yml inputs its workflow would run with (system packages,
container, ...), defaults included.
"""

import json
import pathlib
import re
import subprocess
import sys
import tempfile

import yaml

SCRIPTS = pathlib.Path(__file__).resolve().parent
GROUPED_TESTS = "SciML/.github/.github/workflows/grouped-tests.yml@"
# GitHub rejects a matrix with more jobs.
MAX_JOBS = 256


def default_options():
    workflow = yaml.safe_load((SCRIPTS.parent / ".github" / "workflows" / "grouped-tests.yml").read_text())
    # YAML 1.1 reads the key `on` as true.
    inputs = workflow[True]["workflow_call"]["inputs"]
    return {name: spec["default"] for name, spec in inputs.items()}


def caller_options(repository_dir):
    """Return the `with:` inputs of the workflow job that calls grouped-tests.yml."""
    workflows = pathlib.Path(repository_dir, ".github", "workflows")
    for path in sorted([*workflows.glob("*.yml"), *workflows.glob("*.yaml")]):
        jobs = (yaml.safe_load(path.read_text()) or {}).get("jobs") or {}
        for job in jobs.values():
            if str(job.get("uses", "")).startswith(GROUPED_TESTS):
                return job.get("with") or {}
    return {}


def retest_entries(repository, repository_dir, groups):
    options = {**default_options(), **caller_options(repository_dir)}
    return [{"repository": repository, "options": options, **group} for group in groups]


def root_groups(repository_dir):
    command = ["julia", str(SCRIPTS / "compute_affected_sublibraries.jl"), repository_dir, "--root-matrix"]
    return json.loads(subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True).stdout)


def main(repositories):
    if not repositories:
        sys.exit("no repositories given")
    matrix = []
    for repository in repositories:
        if not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9._-]*", repository):
            sys.exit(f"not a repository name: {repository!r}")
        with tempfile.TemporaryDirectory() as directory:
            url = f"https://github.com/SciML/{repository}.git"
            subprocess.run(["git", "clone", "--quiet", "--depth=1", url, directory], check=True)
            matrix += retest_entries(repository, directory, root_groups(directory))
    if len(matrix) > MAX_JOBS:
        sys.exit(f"{len(matrix)} jobs exceed GitHub's limit of {MAX_JOBS}; pass fewer repositories")
    print(json.dumps(matrix, separators=(",", ":")))


if __name__ == "__main__":
    main(sys.argv[1:])
