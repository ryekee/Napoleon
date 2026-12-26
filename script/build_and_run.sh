#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-run}"
APP_NAME="Napoleon"
BUNDLE_ID="com.napoleon.Napoleon"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED_DATA_DIR="$ROOT_DIR/build"
APP_BUNDLE="$DERIVED_DATA_DIR/Build/Products/Debug/$APP_NAME.app"
APP_BINARY="$APP_BUNDLE/Contents/MacOS/$APP_NAME"

stop_existing_app() {
  # Let Sparkle finish any pending install on a normal quit. Never force quit.
  /usr/bin/swift - "$BUNDLE_ID" "$APP_NAME" <<'SWIFT'
import AppKit
let apps = NSWorkspace.shared.runningApplications.filter {
    $0.bundleIdentifier == CommandLine.arguments[1] || $0.executableURL?.lastPathComponent == CommandLine.arguments[2]
}
for app in apps where !app.isTerminated {
    if !app.terminate() { exit(1) }
}
for _ in 0..<100 where apps.contains(where: { !$0.isTerminated }) {
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
}
if apps.contains(where: { !$0.isTerminated }) {
    print("error: Napoleon is still running. Refusing to start a second instance.")
    exit(1)
}
SWIFT
}

build_app() {
  # project.yml is authoritative; never reuse stale generated signing settings.
  (cd "$ROOT_DIR" && xcodegen generate)
  xcodebuild \
    -project "$ROOT_DIR/Napoleon.xcodeproj" \
    -scheme "$APP_NAME" \
    -configuration Debug \
    -destination "platform=macOS" \
    -derivedDataPath "$DERIVED_DATA_DIR" \
    build
}

verify_build_number() {
  local expected actual
  expected="$(git -C "$ROOT_DIR" rev-list --count HEAD 2>/dev/null || echo 0)"
  actual="$(/usr/bin/plutil -extract CFBundleVersion raw "$APP_BUNDLE/Contents/Info.plist")"
  if [[ "$actual" != "$expected" ]]; then
    echo "error: Expected build $expected, found $actual. Refusing to launch." >&2
    return 1
  fi
}

verify_signing() {
  local expected_requirement='identifier "com.napoleon.Napoleon" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "JQTFJ8P2T7"'
  /usr/bin/codesign --verify --deep --strict -R "=$expected_requirement" "$APP_BUNDLE"

  local installed_app="/Applications/$APP_NAME.app"
  if [[ -d "$installed_app" ]]; then
    local installed_requirement
    installed_requirement=$(/usr/bin/codesign -d -r- "$installed_app" 2>&1 | sed -n 's/^designated => //p')
    if [[ -z "$installed_requirement" ]]; then
      echo "error: Cannot read installed app signing identity; refusing to launch." >&2
      return 1
    fi
    /usr/bin/codesign --verify -R "=$installed_requirement" "$APP_BUNDLE"
  fi
}

open_app() {
  if [[ "${2:-}" == "--settings" ]]; then
    /usr/bin/open -n "$APP_BUNDLE" --args --settings
  else
    /usr/bin/open -n "$APP_BUNDLE"
  fi
}

build_app
verify_build_number
verify_signing
# Keep the running app available if building or signature verification fails.
stop_existing_app

case "$MODE" in
  run)
    open_app "$@"
    ;;
  --debug|debug)
    lldb -- "$APP_BINARY"
    ;;
  --logs|logs)
    open_app "$@"
    /usr/bin/log stream --info --style compact --predicate "process == \"$APP_NAME\""
    ;;
  --telemetry|telemetry)
    open_app "$@"
    /usr/bin/log stream --info --style compact --predicate "subsystem == \"$BUNDLE_ID\""
    ;;
  --verify|verify)
    open_app "$@"
    sleep 1
    pid="$(pgrep -x "$APP_NAME")"
    [[ "$pid" =~ ^[0-9]+$ ]] && [[ "$(ps -p "$pid" -o comm=)" == "$APP_BINARY" ]] || {
      echo "error: Expected a single running instance at $APP_BINARY" >&2
      exit 1
    }
    echo "Running $APP_BINARY ($pid)"
    ;;
  *)
    echo "usage: $0 [run|--debug|--logs|--telemetry|--verify] [--settings]" >&2
    exit 2
    ;;
esac
