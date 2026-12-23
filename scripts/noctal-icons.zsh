#!/bin/zsh
set -eu
cd "${0:A:h}/.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
swiftc Sources/Insomnia/UI/EyeMoonGeometry.swift Companion/Tools/Icon.swift -o "$d/render"
python3 Companion/Tools/PhoneIcon.py
"$d/render" Resources/AppIcon-1024.png --mac
mkdir "$d/AppIcon.iconset"
for n in 16 32 128 256 512; do
  for scale in 1 2; do
    suffix=""
    if (( scale == 2 )); then suffix="@2x"; fi
    sips -Z $((n * scale)) Resources/AppIcon-1024.png --out "$d/AppIcon.iconset/icon_${n}x${n}${suffix}.png" >/dev/null
  done
done
iconutil -c icns "$d/AppIcon.iconset" -o Resources/AppIcon.icns
