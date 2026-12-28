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

gradle="android/app/build.gradle.kts"
if [[ -f "$gradle" ]]; then
  python3 - "$gradle" <<'PY'
from pathlib import Path
import re, sys
path = Path(sys.argv[1])
text = path.read_text()
if 'isCoreLibraryDesugaringEnabled' not in text:
    text, count = re.subn(r'(compileOptions\s*\{)', r'\1\n        isCoreLibraryDesugaringEnabled = true', text, count=1)
    if count == 0:
        raise SystemExit('Could not find compileOptions block in Android Gradle Kotlin DSL')
if 'desugar_jdk_libs' not in text:
    text, count = re.subn(r'(dependencies\s*\{)', r'\1\n    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")', text, count=1)
    if count == 0:
        text += '\n\ndependencies {\n    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")\n}\n'
path.write_text(text)
PY
else
  echo "Android Gradle Kotlin DSL file not found; call_log requires core library desugaring" >&2
  exit 1
fi
