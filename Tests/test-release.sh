#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
{
 echo 'import Foundation'
 sed -n '/^import CryptoKit/p; /^import zlib/p; /^enum ServiceConfig/,/^}/p; /^struct VersionManifest/,/^private final class UpdateDownload/{ /^private final class UpdateDownload/!p; }' Aevum/Views/Community.swift
 cat <<'SWIFT'
let path = CommandLine.arguments[1]
let ipa = try Data(contentsOf: URL(fileURLWithPath: path))
let hash = SHA256.hash(data: ipa).map { String(format: "%02x",$0) }.joined()
let version = CommandLine.arguments[2], build = CommandLine.arguments[3]
func fixture(_ base: String, _ digest: String, draft: Bool = false) throws -> VersionManifest {
 let name = "Aevum-\(version)-build\(build)-iOS-Unsigned.ipa"
 let asset: [String: Any] = ["name":name,"size":ipa.count,"digest":digest,
    "browser_download_url":base+"/releases/download/v"+version+"/"+name]
 let data = try JSONSerialization.data(withJSONObject: ["tag_name":"v"+version, "assets":[asset], "draft":draft, "prerelease":false])
 return try JSONDecoder().decode(GitHubRelease.self,from:data).manifest()
}
let base = ServiceConfig.base.absoluteString
let release = try fixture(base,"sha256:"+hash)
try UpdatePackage.verify(ipa,release:release)
precondition((try? fixture(base,"bad")) == nil)
precondition((try? fixture(base,"sha256:"+hash,draft:true)) == nil)
precondition((try? fixture("https://example.org","sha256:"+hash)) == nil)
precondition(!release.allowsRedirect(from:release.url,to:URL(string:"https://example.org/fake")))
precondition(release.allowsRedirect(from:release.url,to:URL(string:"https://release-assets.githubusercontent.com/file")))
var damaged = ipa
damaged[0] ^= 1
do {try UpdatePackage.verify(damaged,release:release); fatalError("accepted damaged IPA")} catch UpdateIssue.digest {}
print("PASS GitHub metadata, redirects, checksum, app & widget")
SWIFT
} > "$d/test.swift"
swift -module-cache-path "$d/cache" "$d/test.swift" "$@"
