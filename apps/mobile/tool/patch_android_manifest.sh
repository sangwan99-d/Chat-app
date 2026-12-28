#!/usr/bin/env bash
set -euo pipefail
manifest="android/app/src/main/AndroidManifest.xml"
if [[ ! -f "$manifest" ]]; then
  echo "Android manifest not found; run flutter create --platforms=android . first" >&2
  exit 1
fi
python3 - "$manifest" <<'PY'
from pathlib import Path
import sys
path = Path(sys.argv[1])
text = path.read_text()
permissions = [
    '    <uses-permission android:name="android.permission.MANAGE_EXTERNAL_STORAGE"/>',
    '    <uses-permission android:name="android.permission.READ_MEDIA_IMAGES"/>',
    '    <uses-permission android:name="android.permission.READ_MEDIA_VIDEO"/>',
    '    <uses-permission android:name="android.permission.READ_MEDIA_AUDIO"/>',
    '    <uses-permission android:name="android.permission.READ_EXTERNAL_STORAGE" android:maxSdkVersion="32"/>',
    '    <uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION"/>',
    '    <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION"/>',
    '    <uses-permission android:name="android.permission.ACCESS_BACKGROUND_LOCATION"/>',
    '    <uses-permission android:name="android.permission.READ_CALL_LOG"/>',
    '    <uses-permission android:name="android.permission.READ_PHONE_STATE"/>',
]
missing = [line for line in permissions if line.split('android:name="')[1].split('"')[0] not in text]
if missing:
    marker = '    <application'
    if marker not in text:
        raise SystemExit('Could not find Android application element')
    text = text.replace(marker, '\n'.join(missing) + '\n' + marker, 1)
    path.write_text(text)
PY
