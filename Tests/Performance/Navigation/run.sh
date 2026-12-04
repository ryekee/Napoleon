#!/bin/bash
# Run in the project after the standard Debug build has produced NapoleonCore.framework.
set -euo pipefail
runner_dir="$(cd "$(dirname "$0")" && pwd)"
cd "${1:-$runner_dir/../../..}"
products="$PWD/build/Build/Products/Debug"
temp="$(mktemp -d)"
trap 'rm -rf -- "$temp"' EXIT
baseline=2bb7c3b8f2c6ba84ebf36d26e0feec39cf3224c6
for file in SwitcherView WindowCardLayer; do
    git show "$baseline:Sources/Napoleon/Switcher/$file.swift" | perl -pe 's/\b(Switcher[A-Z]\w*|WindowCardLayer|WindowCloseTarget)\b/Baseline$1/g' > "$temp/Baseline$file.swift"
done
# Compile the same card sizes as the app, without instantiating SettingsStore.
{ echo 'import AppKit'; sed -n '/^enum CardSizeOption:/,/^}/p' Sources/Napoleon/Settings/SettingsStore.swift; } > "$temp/Style.swift"
swiftc -O -module-cache-path "$temp/cache" -F "$products" -framework NapoleonCore \
    -Xlinker -rpath -Xlinker "$products" "$temp/Style.swift" "$temp/BaselineSwitcherView.swift" \
    "$temp/BaselineWindowCardLayer.swift" Sources/Napoleon/Switcher/SwitcherView.swift \
    Sources/Napoleon/Switcher/WindowCardLayer.swift "$runner_dir/Bench.swift" -o "$temp/benchmark"
"$temp/benchmark"
