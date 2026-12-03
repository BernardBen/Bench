#!/usr/bin/env python3
"""Verify a built app without launching it or changing LaunchServices/TCC."""
import hashlib
import pathlib
import plistlib
import subprocess
import sys


def require(condition, message):
    if not condition:
        raise SystemExit('FAIL: ' + message)


app = pathlib.Path(sys.argv[1]).resolve()
require(app.is_dir(), 'app directory missing')
with (app / 'Contents/Info.plist').open('rb') as f:
    info = plistlib.load(f)
preview = info.get('BenchPreviewBuild') is True
expected_id = 'com.ben.bench.preview' if preview else 'com.ben.bench'
expected_scheme = 'bench-preview' if preview else 'bench'
require(info['CFBundleIdentifier'] == expected_id, 'unexpected bundle identity')
require(info.get('BenchDataDirectoryName') == ('Bench Preview' if preview else 'Bench'), 'data directory isolation')
require(info['CFBundleURLTypes'][0]['CFBundleURLSchemes'] == [expected_scheme], 'URL scheme isolation')
subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
result = subprocess.run(['codesign', '-d', '-r-', str(app)], capture_output=True, text=True, check=True)
requirements = result.stdout + result.stderr
# Never accept the previous identifier-only trust shortcut.
for line in requirements.splitlines():
    if line.startswith('designated =>'):
        require(line.strip() != f'designated => identifier "{expected_id}"', 'identifier-only designated requirement is unsafe')
require('cdhash H"' in requirements or 'certificate ' in requirements or 'anchor ' in requirements,
        'designated requirement has no hash/certificate identity constraint')
manifest = (app.parent / 'build-manifest.txt').read_text()
binary = app / 'Contents/MacOS' / info['CFBundleExecutable']
require(hashlib.sha256(binary.read_bytes()).hexdigest() in manifest, 'binary does not match build manifest')
root = pathlib.Path(__file__).resolve().parent.parent
source_hash = hashlib.sha256()
files = sorted([root / 'Package.swift', *root.glob('Sources/**/*.swift'), *root.glob('Scripts/*')])
for path in files:
    if path.is_file():
        source_hash.update(path.relative_to(root).as_posix().encode() + b'\0')
        source_hash.update(path.read_bytes())
        source_hash.update(b'\0')
require(source_hash.hexdigest() in manifest, 'artifact is stale relative to the current source tree')
print('PASS: artifact identity, URL/data isolation, signature, source and binary manifest hashes')
print('NOTE: signature validation is not notarization or UI/TCC authorization acceptance.')
