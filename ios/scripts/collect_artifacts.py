#!/usr/bin/env python3
"""Verify the exact-commit IPA for publication, and (in full mode) all 4 isolated iPhone UI shards.

A release publishes once Swift tests, both builds and this IPA check pass; the iPhone UI shards keep running
afterwards and report on the pull request. `--release-only` is that check; the full check backs `full-tests`.
"""
import argparse
import hashlib
import json
import shutil
from pathlib import Path

PROFILES = ('compact', 'regular')
SHARDS = ('sync', 'features')
ALL_PAIRS = tuple((profile, shard) for profile in PROFILES for shard in SHARDS)
# Routine pull requests run each UI group once, on one iPhone size (the workflow's matrix).
SPLIT_PAIRS = (('compact', 'sync'), ('regular', 'features'))
CHECKS_BY_SHARD = {
    'sync': ('firebaseSDKRoundtrip', 'unknownMetadataPreserved', 'existingMessageFieldsPreserved',
             'webOrderingPreserved', 'attachmentRoundtrip', 'longHistoryPreserved', 'metadataRoundtrip',
             'projectsRoundtrip', 'voiceAndShortcutsSent'),
    'features': ('deletedContentCleaned', 'revisionVersionsPreserved', 'temporaryContentAbsent', 'autoRouteRecorded',
                 'memoryRoundtrip'),
}
# The same lists the shards run (scripts/test_simulators.py), so adding a UI test cannot desynchronise them.
import sys
sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_simulators import SHARDS as UI_SHARDS
TEST_COUNTS = {shard: len(names) for shard, names in UI_SHARDS.items()}


def verify_release(source, expected_commit):
    """The release folder, after checking the IPA is native Lumen, from this commit, and matches its manifest."""
    release = source / f'native-ios-{expected_commit}-release' / 'release'
    manifest = json.loads((release / 'build-manifest.json').read_text())
    ipa = release / 'Lumen.ipa'
    if manifest['sourceCommit'] != expected_commit:
        raise ValueError('Artifact source does not match the publishing commit')
    if manifest['bundleIdentifier'] != 'io.github.seifonyx.lumen' or manifest['platform'] != 'iPhoneOS' or manifest['architecture'] != 'arm64':
        raise ValueError('Not a native Lumen iPhone artifact')
    if tuple(map(int, manifest['minimumOSVersion'].split('.'))) < (26, 0):
        raise ValueError('Invalid native deployment target')
    if ipa.stat().st_size != manifest['size'] or hashlib.sha256(ipa.read_bytes()).hexdigest() != manifest['sha256']:
        raise ValueError('IPA does not match its own build manifest')
    return release


def collect_release(source, destination, expected_commit):
    release = verify_release(source, expected_commit)
    destination.mkdir(parents=True, exist_ok=False)
    shutil.copytree(release, destination / 'release')
    shutil.copytree(source / f'native-ios-{expected_commit}-release' / 'logs', destination / 'logs/release')


def collect(source, destination, expected_commit, pairs=ALL_PAIRS):
    selected = {}
    devices = []
    seen_device_ids = set()
    for profile, shard in pairs:
        folder = source / f'native-ios-{expected_commit}-{profile}-{shard}'
        if not folder.is_dir():
            raise ValueError(f'Missing verified {profile}/{shard} artifact')
        checks = json.loads((folder / 'logs/connected-roundtrip.json').read_text())
        if not all(checks.get(key) is True for key in CHECKS_BY_SHARD[shard]):
            raise ValueError(f'Connected integration checks failed on {profile}/{shard}')
        if checks.get('uiTestCount') != TEST_COUNTS[shard] or len(set(checks.get('uiTestNames', []))) != TEST_COUNTS[shard]:
            raise ValueError(f'Incomplete XCTest coverage on {profile}/{shard}')
        if not list((folder / f'screenshots/{profile}').glob('*.png')):
            raise ValueError(f'Missing {profile}/{shard} simulator screenshots')
        inventory = json.loads((folder / 'qa-devices.json').read_text())
        if len(inventory) != 1 or inventory[0]['profile'] != profile or inventory[0].get('shard') != shard:
            raise ValueError(f'Simulator provenance does not match {profile}/{shard}')
        device_id = inventory[0].get('id')
        # A shard is one simulator on one machine: the same pair twice means a copied result.
        placement = (inventory[0].get('runner', ''), device_id)
        if not device_id or placement in seen_device_ids:
            raise ValueError('Each isolated simulator shard needs its own simulator on its own runner')
        seen_device_ids.add(placement)
        devices.extend(inventory)
        selected[profile, shard] = folder

    # Archive only once, concurrently with the independently seeded simulator runs.
    # A missing shard or missing/incorrect checks cannot be concealed by a good IPA.
    release = verify_release(source, expected_commit)
    destination.mkdir(parents=True, exist_ok=False)
    shutil.copytree(release, destination / 'release')
    for (profile, shard), folder in selected.items():
        shutil.copytree(folder / f'screenshots/{profile}', destination / f'screenshots/{profile}', dirs_exist_ok=True)
        shutil.copytree(folder / 'logs', destination / f'logs/{profile}/{shard}')
    shutil.copytree(source / f'native-ios-{expected_commit}-release' / 'logs', destination / 'logs/release')
    (destination / 'qa-devices.json').write_text(json.dumps(devices, indent=2) + '\n')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--artifacts', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--source-commit', required=True)
    parser.add_argument('--release-only', action='store_true', help='Check only the IPA, not the UI shards')
    parser.add_argument('--split', action='store_true', help='Each UI group ran on one iPhone size, not both')
    args = parser.parse_args()
    if args.release_only:
        collect_release(args.artifacts, args.output, args.source_commit)
        print('Verified the exact-commit IPA; the iPhone UI shards report separately')
        return
    collect(args.artifacts, args.output, args.source_commit, SPLIT_PAIRS if args.split else ALL_PAIRS)
    print('Verified the iPhone UI shards, Swift and the exact-commit IPA')


if __name__ == '__main__':
    main()
