#!/usr/bin/env python3
"""Run real iPhone UI journeys and export their screenshot attachments."""
import json
import os
import shutil
import subprocess
from pathlib import Path


def output(*args):
    return subprocess.check_output(args, text=True)


def run(*args, timeout=300):
    print("Running: " + " ".join(map(str, args)), flush=True)
    subprocess.run(args, check=True, timeout=timeout)


def stage_app_for_xctest(device, app):
    """Install the built app, but let XCTest own its launch and lifecycle.

    An optional pre-test simctl launch has twice failed on hosted iPhone
    simulators (service error and 300s timeout) before any UI tests could run.
    App installation remains a real setup gate; XCTest is the mandatory gate
    that must actually launch the app and pass each assigned UI journey.
    """
    run('xcrun', 'simctl', 'install', device, str(app))


def test_command(root, device, result, shard):
    """xcodebuild for the shard's tests, from the build's .xctestrun when there is one.

    Through the project, Xcode resolves every Swift package (Firebase and the rest, from GitHub) before the first
    test, 3.75 min on a hosted Mac (2026-12-18); the .xctestrun that build-for-testing leaves next to the app holds
    everything the tests need, so a CI shard needs neither the packages nor the project.
    """
    products = root / 'build' / 'DerivedData' / 'Build' / 'Products'
    runs = sorted(products.glob('*.xctestrun')) if products.is_dir() else []
    if runs:
        args = ['xcodebuild', 'test-without-building', '-xctestrun', str(runs[0])]
    else:
        args = ['xcodebuild', 'test-without-building', '-project', str(root / 'Lumen.xcodeproj'), '-scheme', 'Lumen',
                '-derivedDataPath', str(root / 'build' / 'DerivedData'),
                'CODE_SIGNING_ALLOWED=YES', 'CODE_SIGNING_REQUIRED=NO', 'CODE_SIGN_IDENTITY=-']
    args += [
        '-destination', f'id={device}',
        '-resultBundlePath', str(result), '-parallel-testing-enabled', 'NO',
        '-test-timeouts-enabled', 'YES', '-default-test-execution-time-allowance', '120',
        '-maximum-test-execution-time-allowance', '600',
        # Retry only failures on a transiently overloaded hosted simulator;
        # the retry still executes every assertion and a repeated failure
        # fails the entire shard, preserving the release gate.
        '-retry-tests-on-failure', '-test-iterations', '2',
    ]
    if shard != 'all':
        args += [f'-only-testing:LumenUITests/LumenUITests/{name}' for name in SHARDS[shard]]
    return args


def prepared_device_is_live(prepared, inventory, profile, runtime, device_type):
    """A cached setup file is only a hint, never proof a simulator still exists."""
    return (
        isinstance(prepared, dict)
        and prepared.get('profile') == profile
        and prepared.get('device') == device_type['name']
        and prepared.get('runtimeIdentifier') == runtime['identifier']
        and any(
            d.get('udid') == prepared.get('id')
            and d.get('state') == 'Booted'
            and d.get('isAvailable') is True
            and d.get('deviceTypeIdentifier') == device_type['identifier']
            for d in inventory.get('devices', {}).get(runtime['identifier'], [])
        )
    )


# Balanced by measured time, since the slower group sets how long CI takes. Averaged over runs 50192084753 and
# 50200760565 (2026-12-18): compact sync 808 s / features 784 s of tests, regular 887 s / 826 s. Compare groups on
# the same iPhone size: one test can differ by 2x between sizes and between runs. Every method runs exactly once on
# each size, with its own isolated Firebase emulator and fixture provider. Tests that feed a shard's data checks
# (collect_artifacts.CHECKS_BY_SHARD) stay in that shard.
SHARDS = {
    'sync': (
        'testALongHistoryLoadsOlderAndSendsOnlyBoundedRecentContext',
        'testAttachmentsPreviewRestoreAndSendActualTextAndImageBytes',
        'testConnectedSendWebHistorySyncAndSignOut',
        'testHistoryRenamePinArchiveAndSearchCachedMessages',
        'testDraftSurvivesWorkspaceNavigationAndRelaunch',
        'testComposerStaysAboveKeyboardAndDoesNotSubmitWithoutAModel',
        'testLargestTextSizeKeepsEveryChatControlUsable',
        'testAccessibilityAuditOfTheMainScreens',
        'testProjectsSyncWithTheWeb',
        'testVoiceSiriAndLinksStartChats',
        'testAnUpdateIsOfferedOnceAndInstallsInPlace',
    ),
    'features': (
        'testConnectedDeleteCleansTheCloudConversation',
        'testEditRegenerateAndReturnToTheOriginalVersion',
        'testTemporaryConversationClearsOnLeavingAndNeverAppearsInHistory',
        'testConnectedStopPersistsPartialReplyAfterRelaunch',
        'testConnectProviderWithAValidKeyAndSend',
        'testNativeScreensInLightAndDark',
        'testNewChatKeepsAnIndependentDraftAndRestoresIt',
        'testRejectedProviderKeyShowsErrorAndKeepsTheDraft',
        'testAutoPicksAModelForEachMessageAndSaysWhy',
        'testMemoryIsUsedAndRepliesCanSaveToIt',
        'testAReplyKeepsGoingAfterLeavingAndNotifiesWhenDone',
        'testTalkHoldsASpokenConversation',
        'testRepliesShowMathsDiagramsAndPages',
    ),
}


def main():
    from native_test_server import start, seed
    server = start()
    root = Path(__file__).resolve().parents[1]
    shard = os.environ.get('LUMEN_QA_SHARD', 'all')
    if shard not in {*SHARDS, 'all'}:
        raise SystemExit(f'Unknown native UI shard: {shard}')
    inventory = json.loads(output('xcrun', 'simctl', 'list', '--json'))
    from prepare_simulator import PROFILES, select_device
    profiles = PROFILES
    requested = os.environ.get('LUMEN_QA_PROFILE')
    if requested:
        if requested not in profiles: raise SystemExit('Unknown iPhone QA profile')
        profiles = {requested: profiles[requested]}
    provenance = []
    failed = []
    for profile, candidates in profiles.items():
        seed()
        runtime, device_type = select_device(inventory, profile)
        prepared_file = root / 'build' / f'prepared-{profile}.json'
        try:
            prepared = json.loads(prepared_file.read_text()) if prepared_file.exists() else None
        except (OSError, ValueError):
            prepared = None
        if not prepared_device_is_live(prepared, inventory, profile, runtime, device_type):
            if prepared_file.exists():
                print(f'Ignoring stale prepared simulator for {profile}; creating a new one', flush=True)
                prepared_file.unlink(missing_ok=True)
            prepared = None
        if prepared:
            device = prepared['id']
        else:
            device = output('xcrun', 'simctl', 'create', f'Lumen {profile}', device_type['identifier'], runtime['identifier']).strip()
        provenance.append({'profile': profile, 'shard': shard,
                           'device': device_type['name'], 'runtime': runtime['version'], 'id': device,
                           # Hosted Macs come from one image, so a reused preinstalled simulator has the same
                           # UUID on every machine; the runner tells the machines apart.
                           'runner': os.environ.get('RUNNER_NAME', 'local')})
        (root / 'build' / 'qa-devices.json').write_text(json.dumps(provenance, indent=2) + '\n')
        result = root / 'build' / f'{profile}.xcresult'
        screenshots = root / 'build' / 'screenshots' / profile
        screenshots.mkdir(parents=True, exist_ok=True)
        try:
            if not prepared: run('xcrun', 'simctl', 'boot', device)
            run('xcrun', 'simctl', 'bootstatus', device, '-b', timeout=600)
            run('xcrun', 'simctl', 'status_bar', device, 'override', '--time', '9:41',
                '--dataNetwork', 'wifi', '--wifiMode', 'active', '--wifiBars', '3',
                '--batteryState', 'charged', '--batteryLevel', '100')
            log = root / 'build' / 'logs' / f'{profile}-tests.log'
            # Do not pre-launch: a hung OPTIONAL simctl launch used to abort the
            # whole shard before XCTest. XCTest launches and checks the actual app.
            app = root / 'build/DerivedData/Build/Products/Debug-iphonesimulator/Lumen.app'
            stage_app_for_xctest(device, app)
            args = test_command(root, device, result, shard)
            print(f'Testing {profile}/{shard}: {len(SHARDS.get(shard, ()))} selected methods', flush=True)
            with log.open('w') as stream:
                test = subprocess.run(args, stdout=stream, stderr=subprocess.STDOUT, timeout=2000)
            output_text = log.read_text()
            print(output_text[-16000:], flush=True)
            if test.returncode:
                failed.append(profile)
            elif shard != 'all':
                # Xcode can exit 0 if -only-testing accidentally matches zero tests.
                # Require each intended XCTest method to report a successful result.
                missing = [name for name in SHARDS[shard]
                           if f'{name}]\' passed (' not in output_text]
                if missing:
                    failed.append(profile)
                    print(f'Missing XCTest passes for {profile}/{shard}: {missing}', flush=True)
        except subprocess.TimeoutExpired as error:
            failed.append(profile)
            print(f'{profile} timed out after {error.timeout}s: {error.cmd}', flush=True)
        finally:
            try:
                container = output('xcrun', 'simctl', 'get_app_container', device, 'io.github.seifonyx.lumen', 'data').strip()
                traces = list(Path(container).rglob('IntegrationDiagnostics.json'))
                if traces: shutil.copyfile(traces[0], root / 'build/logs' / f'{profile}-fixture-diagnostics.json')
            except (subprocess.CalledProcessError, OSError): pass
            with (root / 'build/logs' / f'{profile}-fixture-console.log').open('w') as console:
                subprocess.run(['xcrun', 'simctl', 'spawn', device, 'log', 'show', '--last', '30m', '--info',
                                '--style', 'compact', '--predicate', 'subsystem == "io.github.seifonyx.lumen.qa"'],
                               stdout=console, stderr=subprocess.STDOUT, check=False, timeout=60)
            if result.exists():
                subprocess.run(['xcrun', 'xcresulttool', 'export', 'attachments', '--path', str(result),
                                '--output-path', str(screenshots)], check=False, timeout=180)
            subprocess.run(['xcrun', 'simctl', 'shutdown', device], check=False)
            subprocess.run(['xcrun', 'simctl', 'delete', device], check=False)
    if not failed:
        from native_test_server import verify_roundtrip
        checks = verify_roundtrip(shard)
        tests = [name for group in SHARDS.values() for name in group] if shard == 'all' else list(SHARDS[shard])
        checks['uiTestCount'] = len(tests)
        checks['uiTestNames'] = tests
        (root / 'build' / 'logs' / 'connected-roundtrip.json').write_text(json.dumps(checks, indent=2) + '\n')
        print(json.dumps(checks), flush=True)
    server.shutdown()
    if failed:
        raise SystemExit('UI journeys failed on: ' + ', '.join(failed))


if __name__ == '__main__':
    main()
