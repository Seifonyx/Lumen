#!/usr/bin/env python3
"""Publish the verified native IPA and update its separate SideStore feed."""
import argparse
import hashlib
import json
import os
import subprocess
import tempfile
from pathlib import Path


def gh(*args):
    return subprocess.check_output(['gh', *args], text=True)


def privacy_permissions(ipa):
    """The app's privacy usage descriptions, as SideStore's listing must declare them: SideStore refuses an update
    whose permissions differ from its source."""
    import plistlib
    import re
    import zipfile
    with zipfile.ZipFile(ipa) as archive:
        name = next(n for n in archive.namelist() if re.fullmatch(r'Payload/[^/]+\.app/Info\.plist', n))
        info = plistlib.loads(archive.read(name))
    return {key: value for key, value in sorted(info.items())
            if key.startswith('NS') and key.endswith('UsageDescription') and isinstance(value, str)}


def feed_version(manifest, release, asset, release_notes):
    """The feed's entry for this release. Its SHA-256 lets Lumen check an update it installs itself (inside
    LiveContainer) before replacing anything; SideStore ignores the extra key. The notes follow the summary, so
    SideStore's and Lumen's What's New show them too."""
    description = release_notes['description']
    if release_notes.get('notes'):
        description += '\n\n' + '\n'.join('• ' + note for note in release_notes['notes'])
    return {
        'version': manifest['version'], 'date': release['published_at'][:10],
        'downloadURL': asset['browser_download_url'], 'size': asset['size'],
        'sha256': manifest['sha256'],
        'minOSVersion': manifest['minimumOSVersion'],
        'localizedDescription': description,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--artifacts', type=Path, required=True)
    # The main commit being published. A build reused from its pull request's run was made from that run's
    # temporary merge commit, with the same iPhone code; the release is tagged on main's commit.
    parser.add_argument('--commit')
    args = parser.parse_args()
    repository = os.environ['GITHUB_REPOSITORY']
    release_notes = json.loads(Path('ios/release-notes.json').read_text())
    ipa = args.artifacts / 'release' / 'Lumen.ipa'
    manifest_file = args.artifacts / 'release' / 'build-manifest.json'
    manifest = json.loads(manifest_file.read_text())
    if hashlib.sha256(ipa.read_bytes()).hexdigest() != manifest['sha256'] or ipa.stat().st_size != manifest['size']:
        raise SystemExit('Downloaded IPA does not match the verified build manifest')
    if manifest['bundleIdentifier'] != 'io.github.seifonyx.lumen' or manifest['platform'] != 'iPhoneOS':
        raise SystemExit('Not a native Lumen iPhone artifact')
    commit = args.commit or manifest['sourceCommit']
    tag = 'native-ios-v' + manifest['version']
    existing = subprocess.run(['gh', 'release', 'view', tag, '--repo', repository],
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if existing.returncode == 0:
        reference = json.loads(gh('api', f'repos/{repository}/git/ref/tags/{tag}'))
        if reference['object']['sha'] not in {commit, manifest['sourceCommit']}:
            raise SystemExit('This version was already published from another commit; bump MARKETING_VERSION')
    else:
        with tempfile.TemporaryDirectory() as temp:
            notes = Path(temp) / 'notes.md'
            notes.write_text(
                '\n\n'.join(release_notes['notes']) + '\n\n' +
                f'Source: `{commit}`' +
                (f' (tested as `{manifest["sourceCommit"]}`)' if commit != manifest['sourceCommit'] else '') + '\n' +
                f'IPA SHA-256: `{manifest["sha256"]}`\n\n'
                'Install Lumen.ipa with SideStore.' +
                (' Simulator captures are in native-screenshots.zip.' if (args.artifacts / 'screenshots').is_dir() else '') + '\n')
            assets = [str(ipa), str(manifest_file)]
            # A release published before the iPhone UI shards finish has no captures; they stay on the run.
            if (args.artifacts / 'screenshots').is_dir():
                screenshots_zip = args.artifacts / 'native-screenshots.zip'
                import shutil
                shutil.make_archive(str(screenshots_zip.with_suffix('')), 'zip', args.artifacts / 'screenshots')
                assets.append(str(screenshots_zip))
            gh('release', 'create', tag, *assets,
               '--repo', repository, '--target', commit,
               '--title', f'Lumen iOS {manifest["version"]} · {release_notes["title"]}',
               '--notes-file', str(notes), '--prerelease', '--latest=false')
    release = json.loads(gh('api', f'repos/{repository}/releases/tags/{tag}'))
    asset = next(a for a in release['assets'] if a['name'] == 'Lumen.ipa')
    if asset['size'] != manifest['size']:
        raise SystemExit('Published IPA size does not match the build')
    source_path = Path('ios/sidestore-source.json')
    source = json.loads(source_path.read_text())
    versions = source.get('apps', [{}])[0].get('versions', []) if source.get('apps') else []
    versions = [v for v in versions if v['version'] != manifest['version']]
    versions.append(feed_version(manifest, release, asset, release_notes))
    versions.sort(key=lambda v: tuple(int(p) for p in v['version'].split('.')), reverse=True)
    source['apps'] = [{
        'name': 'Lumen', 'bundleIdentifier': manifest['bundleIdentifier'], 'developerName': 'Lumen',
        'subtitle': 'Your native AI workspace',
        'localizedDescription': 'Native AI conversations with your Lumen account and your choice of provider.',
        'iconURL': f'https://raw.githubusercontent.com/{repository}/main/public-canvas/icon-512.png',
        'tintColor': '0b0b0c', 'versions': versions,
        'appPermissions': {'entitlements': [], 'privacy': privacy_permissions(ipa)},
    }]
    source_path.write_text(json.dumps(source, indent=2) + '\n')
    # The original feed (root sidestore-source.json, from the retired Capacitor line) lists the same native app,
    # so people who added that source get the SwiftUI app and its updates too. Its own name and URL are kept.
    legacy_path = Path('sidestore-source.json')
    if legacy_path.exists():
        legacy = json.loads(legacy_path.read_text())
        legacy['apps'] = source['apps']
        legacy_path.write_text(json.dumps(legacy, indent=2) + '\n')
    print(asset['browser_download_url'])


if __name__ == '__main__':
    main()
