"""Export the named XCTest attachments from an xcresult bundle."""
import argparse
import json
import math
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

LANGUAGES = ("en", "zh-Hans", "zh-Hant", "ja")
SCREENS = ("1", "2", "3", "04-record", "05-effects", "06-video", "07-tune", "08-share", "09-text", "10-portrait")
EXPECTED = {f"store-{language}-{screen}" for language in LANGUAGES for screen in SCREENS} | {"paid-01-paywall"}
FLOW = {f"store-en-{screen}" for screen in ("06-my-voices", "07-live", "08-walkie")}
FLOW.add("paid-02-consent")
FLOW |= {f"flow-challenge-{step}" for step in ("01-start", "02-recording", "03-score", "04-next")}
SHOT_NAME = re.compile(r"^(store-(?:zh-Hans|zh-Hant|en|ja)-(?:[1-3]|\d{2}-[a-z-]+)|paid-(?:01-paywall|02-consent)|flow-challenge-\d{2}-[a-z]+)(?=[_.]|$)")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("result", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--require-store", action="store_true")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)

    exported = set()
    with tempfile.TemporaryDirectory(prefix="xcresult-", dir=args.output) as temp:
        raw = Path(temp) / "attachments"
        subprocess.run(["xcrun", "xcresulttool", "export", "attachments", "--path", str(args.result),
                        "--output-path", str(raw)], check=True)
        manifest = raw / "manifest.json"
        if manifest.is_file():
            for test in json.loads(manifest.read_text(encoding="utf-8")):
                for attachment in test["attachments"]:
                    match = SHOT_NAME.match(attachment.get("suggestedHumanReadableName", ""))
                    source = raw / attachment["exportedFileName"]
                    if match and match[1] in EXPECTED | FLOW and source.suffix.lower() == ".png" and source.is_file():
                        shutil.copy2(source, args.output / (match[1] + ".png"))
                        exported.add(match[1])

    missing = EXPECTED - exported
    if args.require_store and missing:
        parser.exit(1, "Missing screenshot attachments: " + ", ".join(sorted(missing)) + "\n")
    print(f"Exported {len(exported)} named screenshots to {args.output}")



EFFECT_WAV_SAMPLES = ('zh-male', 'zh-female', 'zh-child', 'zh-male-low', 'en-female')
LEGACY_EFFECT_SAMPLES = ('english-male', 'english-female', 'japanese', 'chinese', 'white-noise', 'silence-gap')
EFFECT_PRESETS = ('chipmunk', 'deep', 'robot', 'phone')
EFFECT_PAIRS = {(sample + suffix, effect) for sample in EFFECT_WAV_SAMPLES
                for suffix in ('', '-noise') for effect in EFFECT_PRESETS}
LEGACY_EFFECT_PAIRS = {(sample, effect) for sample in LEGACY_EFFECT_SAMPLES for effect in EFFECT_PRESETS}
EFFECT_STEMS = {f'effect-{sample}-{effect}' for sample, effect in EFFECT_PAIRS | LEGACY_EFFECT_PAIRS}
EFFECT_NAME = re.compile(r'^(effect-[a-z0-9-]+)(?=[_.\s]|$)')


def export_effect_manifest(source, destination):
    """Extract a complete comparison matrix and every AAC recorded in its summary."""
    manifest = json.loads((source / 'manifest.json').read_text(encoding='utf-8'))
    files = {}
    for test in manifest:
        for attachment in test.get('attachments', []):
            match = EFFECT_NAME.match(attachment.get('suggestedHumanReadableName') or '')
            if not match:
                continue
            stem = match[1]
            filename = attachment['exportedFileName']
            suffix = Path(filename).suffix.lower()
            # 11-30：xcresulttool 给 MPEG-4 音频附件的后缀不一定是 .m4a（云测里 40 个音频全被当成缺失），按文件头认
            if (stem != 'effect-summary' and suffix != '.png' and Path(filename).name == filename
                    and (source / filename).is_file()):
                with (source / filename).open('rb') as stream:
                    if stream.read(12)[4:8] == b'ftyp':
                        suffix = '.m4a'
            if stem != 'effect-summary' and (stem not in EFFECT_STEMS or suffix not in ('.png', '.m4a')):
                continue
            name = 'effect.json' if stem == 'effect-summary' else stem + suffix
            if name in files:
                raise ValueError(f'Duplicate effect attachment: {name}')
            file = source / filename
            if (Path(filename).name != filename or '/' in filename or '\\' in filename
                    or not file.resolve().is_relative_to(source.resolve())):
                raise ValueError(f'Invalid effect attachment path: {filename}')
            if name.endswith('.png'):
                with file.open('rb') as stream:
                    header = stream.read(24)
                    complete = False
                    if file.stat().st_size >= 45:
                        stream.seek(-12, 2)
                        complete = stream.read(12) == bytes.fromhex('0000000049454e44ae426082')
                if not complete or header[:8] != b'\x89PNG\r\n\x1a\n' or header[12:16] != b'IHDR':
                    raise ValueError(f'Expected effect PNG: {name}')
            files[name] = file
    if 'effect.json' not in files:
        raise ValueError('Missing effect attachments: effect.json')

    rows = json.loads(files['effect.json'].read_text(encoding='utf-8'))
    if not isinstance(rows, list) or len(rows) not in (len(EFFECT_PAIRS), len(LEGACY_EFFECT_PAIRS)):
        raise ValueError('Expected exactly one result per speech sample and effect')
    legacy = len(rows) == len(LEGACY_EFFECT_PAIRS)
    expected_pairs = LEGACY_EFFECT_PAIRS if legacy else EFFECT_PAIRS
    stems = {f'effect-{sample}-{effect}' for sample, effect in expected_pairs}
    output_names = {stem + '.png' for stem in stems} | {'effect.json'}
    audio_names = {stem + '.m4a' for stem in stems}
    if missing := output_names - files.keys():
        raise ValueError('Missing effect attachments: ' + ', '.join(sorted(missing)))
    if unexpected := files.keys() - output_names - audio_names:
        raise ValueError('Unexpected effect attachments: ' + ', '.join(sorted(unexpected)))

    pairs, expected_audio = set(), {}
    for row in rows:
        if (not isinstance(row, dict)
                or not all(isinstance(row.get(key), str) and row[key].strip()
                           for key in ('sample', 'effect', 'target'))
                or type(row.get('passed')) is not bool
                or not isinstance(row.get('failures'), list)
                or row['passed'] == bool(row['failures'])):
            raise ValueError('Invalid effect result')
        pair = row['sample'], row['effect']
        if pair not in expected_pairs or pair in pairs:
            raise ValueError('Unexpected or duplicated sample/effect in effect.json')
        pairs.add(pair)
        if not legacy:
            sample = pair[0]
            noise_db = -20 if sample.endswith('-noise') else None
            if (row.get('sourceWAV') != sample.removesuffix('-noise') + '.wav'
                    or row.get('noiseRelativeDB') != noise_db
                    or not all(isinstance(row.get(key), str) and row[key].strip()
                               for key in ('language', 'voice'))):
                raise ValueError('Invalid bundled speech metadata')

        for field in ('originalBytes', 'outputBytes'):
            size = row.get(field)
            if size is None and not row['passed']:
                continue
            if type(size) is not int or size <= 0:
                raise ValueError(f'Invalid size in effect result: {field}')
        if row.get('outputBytes') is not None:
            expected_audio[f'effect-{pair[0]}-{pair[1]}.m4a'] = row['outputBytes']
        if row['passed']:
            metrics = ['durationErrorSeconds', 'rmsDeltaDB', 'outputPeakDBFS']
            if pair[1] in ('chipmunk', 'deep'):
                metrics.append('pitchRelativeError')
            if any(type(row.get(key)) not in (int, float) or not math.isfinite(row[key]) for key in metrics):
                raise ValueError('Invalid effect metrics')
            if row.get('isAAC') is not True:
                raise ValueError('Invalid AAC metadata')
            if legacy:
                voice = row.get('voice')
                if (not isinstance(voice, dict) or not voice.get('name')
                        or type(voice.get('usedFallback')) is not bool
                        or (voice['usedFallback'] and not voice.get('fallbackReason'))):
                    raise ValueError('Invalid speech voice metadata')

    if missing := expected_audio.keys() - files.keys():
        raise ValueError('Missing effect attachments: ' + ', '.join(sorted(missing)))
    if unexpected := (files.keys() & audio_names) - expected_audio.keys():
        raise ValueError('Unexpected effect audio: ' + ', '.join(sorted(unexpected)))
    for name, size in expected_audio.items():
        file = files[name]
        with file.open('rb') as stream:
            header = stream.read(12)
        if len(header) != 12 or header[4:8] != b'ftyp' or file.stat().st_size != size:
            raise ValueError(f'Invalid effect M4A or mismatched size: {name}')

    folder = destination / 'effect'
    folder.mkdir(parents=True, exist_ok=True)
    for name, file in files.items():
        shutil.copy2(file, folder / name)
    for name in audio_names - expected_audio.keys():
        (folder / name).unlink(missing_ok=True)
    return set(files)


def export_video_frames(source, destination):
    """Copy the challenge-video frames the unit test attaches, so they can be looked at."""
    for test in json.loads((source / 'manifest.json').read_text(encoding='utf-8')):
        for attachment in test.get('attachments', []):
            match = re.match(r'^(challenge_video_[a-z]+)(?=[_.\s]|$)', attachment.get('suggestedHumanReadableName') or '')
            file = source / attachment['exportedFileName']
            if match and file.suffix.lower() == '.png' and file.is_file():
                (destination / 'video').mkdir(parents=True, exist_ok=True)
                shutil.copy2(file, destination / 'video' / (match[1] + '.png'))


def export_effects(result, destination):
    with tempfile.TemporaryDirectory(prefix='effect-attachments-') as folder:
        raw = Path(folder) / 'attachments'
        subprocess.run(['xcrun', 'xcresulttool', 'export', 'attachments', '--path', str(result),
                        '--output-path', str(raw)], check=True)
        export_video_frames(raw, destination)
        return export_effect_manifest(raw, destination)


if __name__ == '__main__' and '--effects' in sys.argv:
    if len(sys.argv) != 4 or sys.argv[3] != '--effects':
        sys.exit('Usage: export_shots.py <unit.xcresult> <output-directory> --effects')
    print(f'Exported {len(export_effects(Path(sys.argv[1]), Path(sys.argv[2])))} effect attachments')
    sys.exit(0)


if __name__ == "__main__":
    main()
