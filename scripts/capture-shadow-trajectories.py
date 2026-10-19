#!/usr/bin/env python3
"""Capture real ISS/Tiangong shadow transitions in native dark pass charts."""
import argparse
import json
from pathlib import Path
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--output', type=Path, required=True)
parser.add_argument('--phase', choices=['before', 'after'], required=True)
parser.add_argument('--simulator', default='0D39CA43-2212-46F4-AE51-A38A3DDDB9BC')
parser.add_argument('--derived-data', default='/tmp/SatelliteForecast-build')
parser.add_argument('--planetarium', action='store_true', help='Also verify and capture native Metal pass labels')
args = parser.parse_args()
root = Path(__file__).resolve().parents[1]
output = args.output.expanduser().resolve() / args.phase
if output.is_relative_to(root):
    parser.error('--output must be outside the repository')
output.mkdir(parents=True, exist_ok=True)
plan = root / 'SatelliteForecast.xctestplan'
original = plan.read_text()
try:
    data = json.loads(original)
    entries = data['defaultOptions']['environmentVariableEntries']
    overrides = {'SHADOW_TRAJECTORY_REVIEW': '1', 'SNAPSHOT_DARK_ONLY': '1',
                 'SNAPSHOT_OUTPUT': str(output), 'SHADOW_REVIEW_PLANETARIUM': '1' if args.planetarium else '0'}
    entries[:] = [entry for entry in entries if entry['key'] not in overrides]
    entries.extend({'key': key, 'value': value} for key, value in overrides.items())
    plan.write_text(json.dumps(data, indent=2) + '\n')
    subprocess.run(['xcodebuildmcp', 'simulator-management', 'set-appearance',
                    '--simulator-id', args.simulator, '--mode', 'dark'], check=True)
    tests = ['-only-testing:SatelliteForecastTests/ScreenSnapshotTests/testShadowTrajectoryReview']
    if args.phase == 'after':
        tests.append('-only-testing:SatelliteForecastTests/ForecastTests')
        if args.planetarium:
            tests.extend('-only-testing:SatelliteForecastTests/PlanetariumTests/' + name for name in [
                'testStarLabelStabilityAndCollisionHysteresis', 'testSatelliteTrackAndMarkerAgree',
                'testMotionToManualHandoff', 'testGPUStarTwinkleStability'])
    result = subprocess.run(['xcodebuildmcp', 'simulator', 'test', '--project-path',
        str(root / 'SatelliteForecast.xcodeproj'), '--scheme', 'SatelliteForecastApp',
        '--simulator-id', args.simulator, '--derived-data-path', args.derived_data,
        '--json', json.dumps({'extraArgs': ['-disableAutomaticPackageResolution',
            '-onlyUsePackageVersionsFromResolvedFile', '-skipPackageUpdates',
            '-parallel-testing-enabled', 'NO', '-collect-test-diagnostics', 'never'] + tests})],
        cwd=root, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    (output / 'tests.log').write_text(result.stdout)
    print(result.stdout)
    if result.returncode or 'test succeeded' not in result.stdout.lower():
        raise SystemExit(1)
    captures = sorted(output.glob('*-dark.png'))
    cards = ''.join(f'<figure><a href="{args.phase}/{file.name}"><img src="{args.phase}/{file.name}"></a>'
                    f'<figcaption>{file.stem}</figcaption></figure>' for file in captures)
    (output.parent / 'index.html').write_text(
        '<!doctype html><meta charset="utf-8"><title>Pass annotation review</title>'
        '<style>body{background:#111214;color:#eceef2;font:16px system-ui;margin:30px}'
        '.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(280px,1fr));gap:24px}'
        'figure{margin:0}img{width:100%;max-width:440px}figcaption{margin:10px 0}</style>'
        '<h1>Pass annotations · dark native captures</h1><p>Sky chart and native Metal planetarium. '
        'Fixed ISS/Tiangong TLEs, observer locations and UTC times are recorded in moments.json.</p>'
        '<div class="grid">' + cards + '</div>')
finally:
    plan.write_text(original)
