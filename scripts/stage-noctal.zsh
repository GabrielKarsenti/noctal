#!/bin/zsh
set -eu
cd "${0:A:h}/.."
out="${1:?Supply a new staging directory outside Applications}"
[[ ! -e "$out/Noctal.app" ]]
swift build -c release -j 4
bundle="$out/Noctal.app"
mkdir -p "$bundle/Contents/"{Resources,Helpers,MacOS}
cp -X Resources/Info.plist "$bundle/Contents/"
cp -X Resources/AppIcon.icns Analytics/*.{js,css,mjs,html} "$bundle/Contents/Resources/"
cp -X .build/release/Insomnia "$bundle/Contents/MacOS/Noctal"
swiftc -parse-as-library -O Companion/Tools/ClaudeUsage.swift -o "$bundle/Contents/Helpers/insomnia-usage"
codesign --force --sign - "$bundle/Contents/Helpers/insomnia-usage"
codesign --force --sign - "$bundle"
codesign --verify --strict --deep "$bundle"
