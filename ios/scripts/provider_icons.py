"""Writes the provider marks the web app vendors (src/lib/provider-icons.ts) into the iOS asset catalog as
template SVGs, so the native model picker shows the same icons. Run from the repo root after the web set changes:

    py -3 ios/scripts/provider_icons.py
"""
import json
import re
import shutil
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'src' / 'lib' / 'provider-icons.ts'
FOLDER = ROOT / 'ios' / 'Lumen' / 'Assets.xcassets' / 'ProviderIcons'


def icons() -> dict:
    text = SOURCE.read_text(encoding='utf-8')
    match = re.search(r'PROVIDER_ICONS[^=]*=\s*(\{.*?\});', text, re.S)
    if not match:
        raise SystemExit('PROVIDER_ICONS not found in ' + str(SOURCE))
    return json.loads(match.group(1))


def svg(paths) -> str:
    parts = []
    for entry in paths:
        d, evenodd, opacity = (list(entry) + [None, None])[:3]
        attrs = f' d="{d}"'
        if evenodd:
            attrs += ' fill-rule="evenodd" clip-rule="evenodd"'
        if opacity is not None:
            attrs += f' opacity="{opacity}"'
        parts.append(f'<path{attrs}/>')
    return ('<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="#000000">'
            + ''.join(parts) + '</svg>\n')


def write(path: Path, text: str) -> None:
    path.write_bytes(text.encode('utf-8'))


def main() -> None:
    if FOLDER.exists():
        shutil.rmtree(FOLDER)
    FOLDER.mkdir(parents=True)
    write(FOLDER / 'Contents.json', json.dumps({'info': {'author': 'xcode', 'version': 1}}, indent=2) + '\n')
    for name, paths in sorted(icons().items()):
        folder = FOLDER / f'provider-{name}.imageset'
        folder.mkdir()
        write(folder / f'{name}.svg', svg(paths))
        write(folder / 'Contents.json', json.dumps({
            'images': [{'filename': f'{name}.svg', 'idiom': 'universal'}],
            'info': {'author': 'xcode', 'version': 1},
            'properties': {'preserves-vector-representation': True, 'template-rendering-intent': 'template'},
        }, indent=2) + '\n')
    print('wrote', len(list(FOLDER.glob('*.imageset'))), 'provider icons')


if __name__ == '__main__':
    main()
