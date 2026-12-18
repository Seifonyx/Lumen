"""Copies Lumen's diagnostics log off the owner's iPhone over USB and summarises it.

Lumen runs inside LiveContainer, so its files live in LiveContainer's container under
Documents/Data/Application/<LCDataUUID>/Library/Application Support/Lumen/Logs. Reading them needs only USB
and a trusted pairing (pymobiledevice3's house_arrest service); nothing goes over the network.

    D:/Development/Tools/pmd/Scripts/python.exe ios/scripts/pull_phone_logs.py --out <folder>
    python ios/scripts/pull_phone_logs.py --summarize <folder>   # a folder already pulled

The log never holds messages or keys (see LumenCore/Diagnostics.swift), but keep pulled copies out of git.
"""
import argparse
import asyncio
import inspect
import json
import plistlib
import statistics
import sys
from collections import Counter, defaultdict
from pathlib import Path

LIVECONTAINER = 'com.kdt.livecontainer.7938U8PBVR'
LUMEN_APP = 'io.github.seifonyx.lumen.app'


async def maybe(value):
    return await value if inspect.isawaitable(value) else value


async def pull(out: Path, bundle: str) -> None:
    from pymobiledevice3.lockdown import create_using_usbmux
    from pymobiledevice3.services.house_arrest import HouseArrestService

    lockdown = await create_using_usbmux()
    afc = await maybe(HouseArrestService.create(lockdown=lockdown, bundle_id=bundle, documents_only=False))
    app = f'/Documents/Applications/{LUMEN_APP}'
    info = plistlib.loads(await maybe(afc.get_file_contents(f'{app}/Info.plist')))
    record = plistlib.loads(await maybe(afc.get_file_contents(f'{app}/LCAppInfo.plist')))
    data = record.get('LCDataUUID')
    print(f"Lumen {info.get('CFBundleShortVersionString')} in LiveContainer, data {data}")
    logs = f'/Documents/Data/Application/{data}/Library/Application Support/Lumen/Logs'
    out.mkdir(parents=True, exist_ok=True)
    names = [n for n in await maybe(afc.listdir(logs)) if n not in ('.', '..')]
    for name in names:
        if name.endswith('.jsonl') or name.endswith('.json') or name in ('session-open', 'crash-signal'):
            (out / name).write_bytes(await maybe(afc.get_file_contents(f'{logs}/{name}')))
    print(f'Copied {len(names)} files to {out}')


def events(folder: Path):
    for file in sorted(folder.glob('lumen-*.jsonl')):
        for line in file.read_text(encoding='utf-8').splitlines():
            try:
                yield json.loads(line)
            except json.JSONDecodeError:
                continue


def summarize(folder: Path, sessions: int = 3) -> None:
    all_events = list(events(folder))
    if not all_events:
        print('No events.')
        return
    order = []
    for event in all_events:
        if event.get('s') not in order:
            order.append(event.get('s'))
    keep = set(order[-sessions:])
    recent = [e for e in all_events if e.get('s') in keep]
    print(f'{len(all_events)} events, {len(order)} sessions; showing the last {len(keep)}.\n')

    for event in recent:
        if event.get('a') == 'app' and event.get('e') in ('launch', 'previous_session_crashed', 'previous_session_ended_unexpectedly', 'exception', 'memory_warning', 'system_report'):
            fields = {k: v for k, v in event.items() if k not in ('t', 's', 'a', 'l')}
            print(event['t'], event['s'], fields)

    hangs = [e for e in recent if e.get('a') == 'hang']
    print(f'\nFreezes (main thread stuck 250 ms or more): {len(hangs)}')
    for event in sorted(hangs, key=lambda e: -float(e.get('ms', 0)))[:10]:
        print(f"  {event['t']} {event['e']} {event.get('ms')} ms on {event.get('screen')} after {event.get('crumbs')}")

    stutters = [e for e in recent if e.get('a') == 'frame']
    lost = sum(float(e.get('lostMs', 0)) for e in stutters)
    print(f'\nStutter windows: {len(stutters)}, {lost:.0f} ms lost in all')
    by_screen = Counter()
    for event in stutters:
        by_screen[event.get('screen')] += float(event.get('lostMs', 0))
    for screen, ms in by_screen.most_common(6):
        print(f'  {screen}: {ms:.0f} ms')
    for event in sorted(stutters, key=lambda e: -float(e.get('lostMs', 0)))[:5]:
        print(f"  worst: {event['t']} lost {event.get('lostMs')} ms, worst frame {event.get('worstMs')} ms, {event.get('screen')}, {event.get('crumbs')}")

    slow_saves = [e for e in recent if e.get('a') == 'store' and e.get('e') == 'save_slow']
    if slow_saves:
        print(f"\nSlow saves: {len(slow_saves)}, worst {max(float(e.get('ms', 0)) for e in slow_saves):.0f} ms")

    first_words = defaultdict(list)
    failures = Counter()
    for event in recent:
        if event.get('a') != 'reply':
            continue
        if event.get('e') == 'first_word':
            first_words[event.get('model')].append(float(event.get('ms', 0)))
        if event.get('e') == 'attempt_failed':
            failures[(event.get('model'), event.get('error'))] += 1
    print('\nFirst word, by model (median ms, count):')
    for model, values in sorted(first_words.items(), key=lambda item: statistics.median(item[1])):
        print(f'  {model}: {statistics.median(values):.0f} ({len(values)})')
    print('\nFailed attempts:')
    for (model, error), count in failures.most_common(12):
        print(f'  {model} {error}: {count}')
    replies = [e for e in recent if e.get('a') == 'reply' and e.get('e') in ('done', 'failed')]
    failed = [e for e in replies if e.get('e') == 'failed']
    print(f'\nReplies: {len(replies)}, failed {len(failed)}')
    for event in failed[-5:]:
        print(f"  {event['t']} {event.get('message')}")

    errors = [e for e in recent if e.get('l') == 'e' and e.get('a') not in ('hang',)]
    print(f'\nOther errors: {len(errors)}')
    for event in errors[-12:]:
        fields = {k: v for k, v in event.items() if k not in ('t', 's', 'l')}
        print(f"  {event['t']} {fields}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--out', type=Path, help='Folder to copy the phone\'s logs into, then summarise')
    parser.add_argument('--summarize', type=Path, help='Only summarise a folder pulled earlier')
    parser.add_argument('--bundle', default=LIVECONTAINER, help='LiveContainer\'s bundle ID on this phone')
    parser.add_argument('--sessions', type=int, default=3, help='How many recent launches to summarise')
    args = parser.parse_args()
    if args.summarize:
        summarize(args.summarize, args.sessions)
        return 0
    if not args.out:
        parser.error('give --out or --summarize')
    asyncio.run(pull(args.out, args.bundle))
    summarize(args.out, args.sessions)
    return 0


if __name__ == '__main__':
    sys.exit(main())
