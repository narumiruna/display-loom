set shell := ["bash", "-eu", "-o", "pipefail", "-c"]

developer_dir := env_var_or_default("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
derived_data := ".derivedData"
app_path := derived_data / "Build/Products/Debug/Display Loom.app"

# List available recipes.
default:
    @just --list

# Install the latest official DMG without replacing an existing app.
install:
    #!/usr/bin/env bash
    set -euo pipefail
    applications=/Applications
    app_name='Display Loom.app'
    destination="$applications/$app_name"
    if [[ -e "$destination" || -L "$destination" ]]; then
      printf 'Already exists (not replaced): %s\n' "$destination"
      exit 0
    fi
    if [[ ! -w "$applications" ]]; then
      printf 'No write access to %s. Use the manual install steps in README.md.\n' "$applications" >&2
      exit 1
    fi

    fetch() { curl --proto '=https' --proto-redir '=https' -fsSL "$@"; }
    releases=https://github.com/narumiruna/display-loom/releases
    release=$(fetch --head --output /dev/null --write-out '%{url_effective}' "$releases/latest")
    version=${release#"$releases/tag/v"}
    if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      printf 'Could not find the latest stable release.\n' >&2
      exit 1
    fi

    work=$(mktemp -d "${TMPDIR:-/tmp}/display-loom.XXXXXXXX")
    mount="$work/mount"
    mounted=0
    cleanup() {
      if [[ "$mounted" == 1 ]]; then hdiutil detach -quiet "$mount" || return; fi
      rm -rf -- "$work"
    }
    trap cleanup EXIT

    dmg="Display-Loom-$version.dmg"
    url="$releases/download/v$version/$dmg"
    (
      cd "$work"
      fetch --output "$dmg" "$url"
      fetch --output "$dmg.sha256" "$url.sha256"
      if ! read -r digest filename < "$dmg.sha256" ||
        [[ "$filename" != "$dmg" || ! "$digest" =~ ^[[:xdigit:]]{64}$ ]]; then
        printf 'Invalid checksum file for %s\n' "$dmg" >&2
        exit 1
      fi
      printf '%s  %s\n' "$digest" "$dmg" | shasum -a 256 -c -
    )

    mkdir "$mount"
    hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$mount" "$work/$dmg" </dev/null
    mounted=1
    app="$work/$app_name"
    ditto "$mount/$app_name" "$app"
    codesign --verify --deep --strict "$app"
    if ! xattr -p com.apple.quarantine "$app" >/dev/null 2>&1; then
      xattr -w com.apple.quarantine "0081;$(printf '%x' "$(date +%s)");GitHub;" "$app"
    fi
    hdiutil detach -quiet "$mount"
    mounted=0

    mv -n "$app" "$applications/"
    if [[ -e "$app" ]]; then
      printf 'Already exists (not replaced): %s\n' "$destination"
    else
      printf 'Installed Display Loom %s at %s\n' "$version" "$destination"
    fi

# Regenerate the Xcode project from project.yml.
generate:
    xcodegen generate

# Build the Debug app without requiring a signing identity.
build:
    DEVELOPER_DIR="{{developer_dir}}" xcodebuild \
      -project DisplayLoom.xcodeproj \
      -scheme DisplayLoom \
      -configuration Debug \
      -derivedDataPath "{{derived_data}}" \
      CODE_SIGNING_ALLOWED=NO \
      build

# Build and launch the menu bar app.
run: build
    open "{{app_path}}"

# Run unit tests without creating a real virtual display.
test:
    DEVELOPER_DIR="{{developer_dir}}" xcodebuild \
      -project DisplayLoom.xcodeproj \
      -scheme DisplayLoom \
      -derivedDataPath "{{derived_data}}" \
      CODE_SIGNING_ALLOWED=NO \
      test

# Check release versioning, packaging, publication, and credential cleanup with mocks.
test-release:
    uv run --no-project --with pyyaml python scripts/test-changenote.py
    uv run python scripts/tests/test_release.py

# Compile production code and run display-safe regression checks with Command Line Tools.
test-performance:
    ./scripts/check-performance.sh

# Check Swift source formatting and lint without modifying files.
lint:
    swift format lint --strict --recursive --parallel DisplayLoom DisplayLoomTests scripts/PerformanceCheckMain.swift
    DEVELOPER_DIR="{{developer_dir}}" swiftlint lint --strict

# Run the opt-in test that creates and switches a real virtual display.
test-live:
    DEVELOPER_DIR="{{developer_dir}}" xcodebuild \
      -project DisplayLoom.xcodeproj \
      -scheme DisplayLoom \
      -derivedDataPath "{{derived_data}}" \
      CODE_SIGNING_ALLOWED=NO \
      RUN_VIRTUAL_DISPLAY_TESTS=1 \
      -only-testing:DisplayLoomTests/LiveVirtualDisplayTests/testCreatesAndSwitchesARealVirtualDisplayWhenExplicitlyEnabled \
      test

# Show the release plan for pending change notes.
changes:
    changenote status

# Update the release version and changelog, then consume pending notes.
version:
    changenote version

# Build a universal Release app without requiring a signing identity.
build-release:
    DEVELOPER_DIR="{{developer_dir}}" xcodebuild \
      -project DisplayLoom.xcodeproj \
      -scheme DisplayLoom \
      -configuration Release \
      -derivedDataPath "{{derived_data}}" \
      CODE_SIGNING_ALLOWED=NO \
      build

# Build a universal app, apply ad-hoc signing, and package a verified DMG.
package-release version:
    DEVELOPER_DIR="{{developer_dir}}" ./scripts/package-release.sh "{{version}}"

# Upload a packaged DMG to an existing GitHub Release after explicit confirmation.
publish-release version:
    ./scripts/publish-release.sh "{{version}}"

# Remove local Xcode build products and release artifacts.
clean:
    rm -rf "{{derived_data}}" .release
