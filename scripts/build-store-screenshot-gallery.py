#!/usr/bin/env python3
"""Build a local App Store screenshot gallery with links to untouched captures."""
import argparse
import html
import json
from pathlib import Path
from PIL import Image, ImageDraw

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--release-dir', type=Path, required=True)
parser.add_argument('--output', type=Path, required=True)
args = parser.parse_args()
root = args.release_dir.resolve()
output = args.output.resolve()
output.mkdir(parents=True, exist_ok=True)
order = json.loads((root / 'slot-order.json').read_text())
sections = []
for folder in sorted((root / 'screenshots').iterdir()):
    if not folder.is_dir():
        continue
    tiles = []
    sheet = Image.new('RGB', (6 * 420, 590), '#101217')
    draw = ImageDraw.Draw(sheet)
    for i, slot in enumerate(order):
        source = folder / f'{slot}.png'
        if not source.exists():
            continue
        with Image.open(source) as image:
            thumb = image.convert('RGB')
            thumb.thumbnail((408, 544), Image.Resampling.LANCZOS)
        sheet.paste(thumb, (i * 420 + 6, 24))
        draw.text((i * 420 + 6, 570), f'{i + 1}. {slot}', fill='white')
        url = source.as_uri()
        tiles.append(f'<a href="{html.escape(url)}"><img src="{html.escape(url)}"><span>{i + 1}. {slot}</span></a>')
    sheet.save(output / f'{folder.name}.jpg', quality=95)
    sections.append(f'<h2>{html.escape(folder.name)}</h2><div class="grid">{"".join(tiles)}</div>')
(output / 'index.html').write_text('<!doctype html><meta charset="utf-8"><title>2.2.0 iPad store screenshots</title>'
    '<style>body{background:#101217;color:#e8edf4;font:16px system-ui;margin:24px}.grid{display:grid;grid-template-columns:repeat(6,minmax(0,1fr));gap:12px}a{color:inherit;text-decoration:none}img{width:100%;border-radius:12px}span{display:block;margin:8px 0}h2{margin-top:36px}</style>'
    '<h1>2.2.0 iPad store screenshots</h1><p>Dark native captures in the iPhone gallery order. Click an image to inspect the original.</p>'
    + ''.join(sections))
print(output / 'index.html')
