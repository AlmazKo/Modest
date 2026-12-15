#!/bin/bash
# Build an isolated timing probe. The regular editor and its session are independent.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
out=${1:?Usage: build.sh NEW_OUTPUT_DIRECTORY}
mkdir "$out"
out=$(cd "$out" && pwd)
mkdir "$out/source" "$out/logs" "$out/files"
cp -R "$root/Sources" "$root/Modest.xcodeproj" "$root/Info.plist" "$out/source/"
ln -s "$root/Resources" "$out/source/Resources"
ln -s "$root/Vendor" "$out/source/Vendor"
(cd "$out/source" && patch -p1 < "$here/timing.patch")
xcodebuild -project "$out/source/Modest.xcodeproj" -scheme Modest -configuration Release \
  -derivedDataPath "$out/build" PRODUCT_BUNDLE_IDENTIFIER=app.modest.startup-probe build > "$out/build.log" 2>&1
app="$out/build/Build/Products/Release/Modest.app"
python3 - "$app/Contents/Info.plist" "$out" <<'PY'
import plistlib,sys
from pathlib import Path
plist, out = map(Path, sys.argv[1:])
info = plistlib.loads(plist.read_bytes())
uti = 'app.modest.startup-probe.note'
info['UTExportedTypeDeclarations'] = [dict(UTTypeIdentifier=uti, UTTypeConformsTo=['public.plain-text'],
    UTTypeDescription='Modest benchmark note', UTTypeTagSpecification={'public.filename-extension':['modestbench']})]
info['CFBundleDocumentTypes'] = [dict(CFBundleTypeName='Benchmark note', CFBundleTypeRole='Editor',
    LSHandlerRank='Owner', LSItemContentTypes=[uti])]
info['LSEnvironment'] = {key: str(out/'logs'/file) for key,file in [('TIMING_FILE','trace'),('MODEST_STATE','state')]}
plist.write_bytes(plistlib.dumps(info))
(out/'logs/trace').touch()
(out/'files/First.modestbench').write_text('A short note for a launch measurement.\n'*41)
(out/'files/Second.modestbench').write_text('{\n'+',\n'.join(f'  "entry{i}": {i}' for i in range(56))+'\n}\n')
PY
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
xcrun swiftc -O "$here/workspace.swift" -o "$out/workspace"
xcrun swiftc -O -parse-as-library "$here/frames.swift" -o "$out/frames"
echo "$app"
