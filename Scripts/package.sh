#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="$1"
ext="$app/PlugIns/AevumWidgets.appex"
version=$(plutil -extract CFBundleShortVersionString raw -o - "$app/Info.plist")
build=$(plutil -extract CFBundleVersion raw -o - "$app/Info.plist")
[[ "$version" =~ ^[1-9][0-9]*\.[0-9]+$ && "$build" =~ ^[1-9][0-9]*$ ]]
if [[ -n "$(printenv GITHUB_REF_NAME_SAFE || true)" ]]; then test "v$version" = "$GITHUB_REF_NAME_SAFE"; fi
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
ipa="Aevum-$version-build$build-iOS-Unsigned.ipa"
mkdir "$stage/Payload"
for file in "$app/Aevum" "$ext/AevumWidgets"; do
 test -x "$file"
 test "$(xcrun lipo -archs "$file")" = arm64
 if codesign -dv "$file" 2>/dev/null; then exit 1; fi
done
COPYFILE_DISABLE=1 cp -R "$app" "$stage/Payload/"
(cd "$stage"; zip -qry -X "$ipa" Payload)
unzip -tq "$stage/$ipa"
python3 - "$stage/$ipa" <<'PY'
import sys,zipfile,plistlib
with zipfile.ZipFile(sys.argv[1]) as z:
 groups=set()
 for member in z.namelist():
  assert not member.endswith(('.mobileprovision','.p12','.pem','.key')) and '_CodeSignature/' not in member
  if member.endswith(("/Aevum","/AevumWidgets")):
   assert b"/Users/" not in z.read(member), "Private source path in binary"
  if member.endswith('/Info.plist') and member.count('/') in (2,4):
   info=plistlib.loads(z.read(member))
   assert 'AevumServiceURL' not in info
   groups.add(info['AevumAppGroup'])
 assert len(groups)==1 and next(iter(groups)).startswith('group.')
PY
bash Tests/test-release.sh "$stage/$ipa" "$version" "$build"
mkdir -p dist
cp "$stage/$ipa" dist/
(cd dist; shasum -a 256 "$ipa" > "$ipa.sha256"; shasum -a 256 -c "$ipa.sha256")
