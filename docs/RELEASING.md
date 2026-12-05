# Releasing MacDiskMap

I ship builds as GitHub Releases: a `.dmg` (drag the app to Applications) and a `.zip`, plus SHA-256 checksums. The default is an **unsigned** (ad-hoc signed) build, so every feature stays in and people use **Open Anyway** the first time. There is no App Store sandbox.

This has to run on a Mac with Xcode 16 or later and `gh` signed in (`gh auth login`). I use my Mac Mini.

## Before the first public download

The `sumeet2025/macdiskmap` repo is private, so its Releases are only visible to people who can see the repo. To let anyone download it I either:

- make this repo public, or
- create a public repo and pass `--repo owner/name` when I run the script.

## Unsigned release (default)

From a clean `main`, with the changes I want already pushed:

```bash
git pull
./scripts/release.sh 0.2.0
```

That builds a universal app (arm64 and x86_64), ad-hoc signs it, writes a DMG named **MacDiskMap 0.2.0**, a zip, and `SHA256SUMS.txt`, tags `v0.2.0`, pushes the tag, and creates the GitHub Release. The version in the app comes from the argument; `project.yml` is left alone.

Useful options:

```bash
# Build everything, leave files in build/release/0.2.0, don't tag or upload
./scripts/release.sh 0.2.0 --dry-run

# Upload to a different (public) repo
./scripts/release.sh 0.2.0 --repo myaccount/macdiskmap-releases

# Set CFBundleVersion yourself instead of using the commit count
./scripts/release.sh 0.2.0 --build 12
```

The script refuses to run if the git tree is dirty, if it isn't on macOS, or if the tag already exists. Artifacts land in `build/release/<version>/`, which is git-ignored.

After a `--dry-run` I open `build/release/0.2.0/MacDiskMap.app` once, then `open` the DMG and check that the Applications shortcut works.

## First launch (what I tell people)

This is also in the README:

1. Drag the app to Applications.
2. On macOS 15 or later, open the app, then System Settings → Privacy & Security → **Open Anyway**.
3. On macOS 14 or earlier, right-click the app and choose **Open**.
4. Or: `xattr -dr com.apple.quarantine /Applications/MacDiskMap.app`.
5. Grant Full Disk Access for a complete startup-disk scan.

## Signed and notarized releases (later)

When I have the paid Apple Developer Program, a Developer ID Application certificate, and a notary keychain profile (`xcrun notarytool store-credentials`), I set:

```bash
export DEVELOPER_ID="Developer ID Application: … (TEAMID)"
export NOTARY_PROFILE="macdiskmap-notary"
./scripts/release.sh 0.2.0
```

The script then signs with that identity (Hardened Runtime, timestamp, the existing entitlements file), submits with `notarytool submit --wait`, staples the app and the DMG, and still uploads the same kinds of files. I never put those values in the repo.

If only one of the two variables is set, the script exits so I don't accidentally ship an unsigned build when I meant to notarize.

## If something fails after the tag is pushed

The tag is pushed just before `gh release create`. If the upload fails, I can finish it without rebuilding:

```bash
gh release create v0.2.0 --title "MacDiskMap 0.2.0" \
  --notes-file build/release/0.2.0/release-notes.md \
  build/release/0.2.0/MacDiskMap-0.2.0.dmg \
  build/release/0.2.0/MacDiskMap-0.2.0.zip \
  build/release/0.2.0/SHA256SUMS.txt
```

I don't delete a published tag unless the build is badly broken; I cut a new version instead.
