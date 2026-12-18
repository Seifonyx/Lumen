#!/usr/bin/env python3
"""On a push to main: find the pull request run that already verified exactly this iPhone code.

A merge commit whose ios/ folder and native workflow are identical to the pull request's head was built by that
pull request's run. Publishing that verified build instead of rebuilding saves a rebuild on every release.

A release needs only the run's Swift tests, builds and IPA check ("Verify the release IPA"); its iPhone UI shards
may still be running, and report on the pull request. A pull request labelled `full-tests` (a big redesign) needs
the whole run, UI shards included, to have passed. A run that has already failed is never reused. Prints `run=<id>` for GitHub's step outputs when a run can be reused, and
nothing otherwise (main then runs everything, as before).
"""
import argparse
import json
import os
import subprocess

WATCHED = ('ios', '.github/workflows/ios-native.yml')
RELEASE_CHECK = 'Verify the release IPA'
FULL_TESTS_LABEL = 'full-tests'
# Changed on main by the publish job itself, and not part of the app.
IGNORED = ('ios/sidestore-source.json', 'ios/README.md')


def git(*args):
    return subprocess.check_output(['git', *args], text=True).strip()


def gh(path):
    return json.loads(subprocess.check_output(['gh', 'api', path], text=True))


def code_changes(changed_paths):
    """The paths, between the pull request's head and the merge, that could change what was built and tested."""
    return [p for p in changed_paths
            if p not in IGNORED and any(p == w or p.startswith(w + '/') for w in WATCHED)]


def releasable(run, jobs_of, full):
    """Whether a pull_request run has checked enough to publish its build."""
    if run.get('event') != 'pull_request':
        return False
    if run.get('conclusion') == 'success':
        return True
    if full or run.get('status') == 'completed':
        return False
    jobs = jobs_of(run['id'])
    # A UI shard that has already failed stops the release, even while others still run.
    if any(job.get('conclusion') == 'failure' for job in jobs):
        return False
    return any(job.get('name') == RELEASE_CHECK and job.get('conclusion') == 'success' for job in jobs)


def choose_run(runs, artifacts_of, jobs_of=lambda run_id: [], full=True):
    """The newest releasable pull_request run of the native workflow that still has its verified artifact."""
    for run in sorted(runs, key=lambda r: r['run_number'], reverse=True):
        if not releasable(run, jobs_of, full):
            continue
        names = [a['name'] for a in artifacts_of(run['id']) if not a.get('expired')]
        verified = [n for n in names if n.startswith('verified-native-ios-')]
        if len(verified) == 1:
            return run['id'], verified[0]
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--sha', required=True)
    args = parser.parse_args()
    repository = os.environ['GITHUB_REPOSITORY']
    pulls = [p for p in gh(f'repos/{repository}/commits/{args.sha}/pulls') if p.get('merge_commit_sha') == args.sha]
    if len(pulls) != 1:
        return
    head = pulls[0]['head']['sha']
    full = any(label.get('name') == FULL_TESTS_LABEL for label in pulls[0].get('labels', []))

    changed = git('diff', '--name-only', head, args.sha).splitlines()
    if code_changes(changed):
        return
    runs = gh(f'repos/{repository}/actions/workflows/ios-native.yml/runs?head_sha={head}&per_page=20')['workflow_runs']
    found = choose_run(runs, lambda run_id: gh(f'repos/{repository}/actions/runs/{run_id}/artifacts')['artifacts'],
                       lambda run_id: gh(f'repos/{repository}/actions/runs/{run_id}/jobs?per_page=50')['jobs'],
                       full)
    if found:
        print(f'run={found[0]}')
        print(f'artifact={found[1]}')


if __name__ == '__main__':
    main()
