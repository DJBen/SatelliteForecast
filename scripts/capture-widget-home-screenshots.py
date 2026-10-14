#!/usr/bin/env python3
"""Capture the Home Screen widget slot (06-widgets) in each store locale.

The simulator's system language, region and simulated location are switched per locale, the
simulator is rebooted so SpringBoard and the widget extension pick up the language, the app is
launched to refresh the shared widget forecast for that observer, and the first Home Screen
page (prepared beforehand with the medium and large Space Station widgets) is captured at
9:41 with a full battery. The widget data is the live forecast for the locale's observer at
capture time, not the reviewed historical pass moments used by the in-app slots.
"""
import argparse
import os
import json
import struct
import subprocess
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LOCALES = {
    'en-US': ('en-US', 'en_US', 37.486743, -122.226560, 'America/Los_Angeles'),
    'fr-FR': ('fr-FR', 'fr_FR', 45.764, 4.8357, 'Europe/Paris'),
    'es-ES': ('es-ES', 'es_ES', 40.4168, -3.7038, 'Europe/Madrid'),
    'pt-BR': ('pt-BR', 'pt_BR', -23.5505, -46.6333, 'America/Sao_Paulo'),
    'ru': ('ru-RU', 'ru_RU', 48.708, 44.5133, 'Europe/Volgograd'),
    'ja': ('ja-JP', 'ja_JP', 35.6762, 139.6503, 'Asia/Tokyo'),
    'ko': ('ko-KR', 'ko_KR', 37.5665, 126.978, 'Asia/Seoul'),
    'zh-Hans': ('zh-Hans-CN', 'zh_CN', 31.2304, 121.4737, 'Asia/Shanghai'),
}
BUNDLE = 'io.djben.SatelliteForecast'
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--locales', nargs='+', choices=LOCALES, default=list(LOCALES))
parser.add_argument('--simulator', default='0D39CA43-2212-46F4-AE51-A38A3DDDB9BC')
parser.add_argument('--output', type=Path, required=True)
parser.add_argument('--dimensions', nargs=2, type=int, default=(1320, 2868), metavar=('WIDTH', 'HEIGHT'))
parser.add_argument('--settle', type=float, default=35, help='seconds to let the app refresh and widgets reload')
parser.add_argument('--home-settle', type=float, default=45, help='seconds for native Home Screen widgets to render after reboot')
parser.add_argument('--restore-language', default='en-US')
parser.add_argument('--complete-onboarding', action='store_true', help='Skip onboarding on a dedicated screenshot simulator')
parser.add_argument('--allow-empty-forecast', action='store_true', help='Capture a completed, unexpired forecast with no visible passes')
args = parser.parse_args()
args.output = args.output.resolve()


def simctl(*a, check=True, capture=False):
    return subprocess.run(['xcrun', 'simctl', *a], check=check, capture_output=capture, text=True)


def set_language(language, region_locale, tz):
    simctl('spawn', args.simulator, 'defaults', 'write', '.GlobalPreferences', 'AppleLanguages', '-array', language)
    simctl('spawn', args.simulator, 'defaults', 'write', '.GlobalPreferences', 'AppleLocale', '-string', region_locale)


def reboot(tz):
    # launchd_sim inherits TZ from the boot command's environment; every process on the device
    # (SpringBoard, the widget host, the app) then formats times in that zone.
    simctl('shutdown', args.simulator, check=False)
    time.sleep(3)
    subprocess.run(['xcrun', 'simctl', 'boot', args.simulator], check=True, env={**os.environ, 'TZ': tz, 'SIMCTL_CHILD_TZ': tz})
    simctl('bootstatus', args.simulator, '-b')
    time.sleep(10)


try:
    for locale in args.locales:
        language, region_locale, lat, lon, tz = LOCALES[locale]
        folder = args.output / locale
        folder.mkdir(parents=True, exist_ok=True)
        simctl('boot', args.simulator, check=False)
        set_language(language, region_locale, tz)
        reboot(tz)
        simctl('ui', args.simulator, 'appearance', 'dark')
        simctl('location', args.simulator, 'set', f'{lat},{lon}')
        refresh_started = time.time()
        launch_arguments = ['-hasCompletedOnboarding', 'YES', '-hasCompletedHomeOnboarding', 'YES'] if args.complete_onboarding else []
        simctl('launch', args.simulator, BUNDLE, *launch_arguments)
        time.sleep(args.settle)
        # The first forecast can take longer while all sky charts are generated.
        # Never publish a setup placeholder just because a fixed delay elapsed.
        groups = simctl('get_app_container', args.simulator, BUNDLE, 'groups', capture=True).stdout
        group_path = next(line.split('\t', 1)[1] for line in groups.splitlines()
                          if line.startswith('group.io.djben.SatelliteForecast\t'))
        group_folder = Path(group_path)
        deadline = time.time() + 180
        while True:
            try:
                index = json.loads((group_folder / 'widget-forecast-places-v1.json').read_text())
                forecast_file = group_folder / f"widget-forecast-{index['active']}.json"
                forecast = json.loads(forecast_file.read_text())
                ready = (forecast_file.stat().st_mtime >= refresh_started
                         and (bool(forecast.get('passes')) or (args.allow_empty_forecast and 'passes' in forecast))
                         and forecast.get('expires', 0) + 978307200 > time.time()
                         and abs(forecast.get('latitude', 999) - lat) < 0.1
                         and abs(forecast.get('longitude', 999) - lon) < 0.1)
            except (OSError, ValueError, KeyError, TypeError):
                ready = False
            if ready:
                break
            if time.time() >= deadline:
                raise RuntimeError(f'{locale}: widget forecast was not ready; no screenshot captured')
            time.sleep(3)
        # Let WidgetKit finish archiving the refreshed timeline before restarting its host.
        time.sleep(30)
        # Stop the app before reboot so state restoration cannot reopen its foreground screen.
        # A clean reboot then opens the first page, where the widgets live.
        simctl('terminate', args.simulator, BUNDLE, check=False)
        reboot(tz)
        simctl('ui', args.simulator, 'appearance', 'dark')
        time.sleep(args.home_settle)
        simctl('status_bar', args.simulator, 'override', '--time', '9:41', '--dataNetwork', 'wifi', '--wifiMode', 'active',
               '--wifiBars', '3', '--cellularMode', 'active', '--cellularBars', '4', '--batteryState', 'discharging', '--batteryLevel', '100')
        time.sleep(6)
        path = folder / '06-widgets.png'
        simctl('io', args.simulator, 'screenshot', str(path), capture=True)
        png = path.read_bytes()
        if png[:8] != b'\x89PNG\r\n\x1a\n' or struct.unpack('>II', png[16:24]) != tuple(args.dimensions):
            raise RuntimeError(f'{path}: wrong image dimensions')
        print(f'{locale}: captured 06-widgets', flush=True)
finally:
    simctl('status_bar', args.simulator, 'clear', check=False)
    language, region_locale, lat, lon, tz = LOCALES[args.restore_language]
    set_language(language, region_locale, tz)
