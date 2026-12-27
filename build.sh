#!/usr/bin/env bash
# Builds both versions of the addon into dist/:
#   dist/workshop/          the folder to publish on the Steam Workshop
#   dist/heimdall-gmod.zip  the GitHub version, extracted over garrysmod/
#   dist/heimdall-core.lua  the code the GitHub version updates itself with
#
# ./build.sh [--no-modules]   --no-modules leaves GWSockets out of the zip
set -euo pipefail
cd "$(dirname "$0")"

version=$(tr -d '[:space:]' < VERSION)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "VERSION must look like 1.2.3" >&2; exit 1; }

rm -rf dist
mkdir -p dist

# One file, each part in its own block, so no part can run into Lua's limit of 200 locals.
{
  echo "-- heimdall-core $version"
  echo "-- Built from core/ in https://github.com/Bifrostdotgg/heimdall-gmod"
  for part in core/*.lua; do
    echo
    echo "do -- $part"
    sed "s/VERSION_STRING/\"$version\"/" "$part"
    echo "end"
  done
} > dist/heimdall-core.lua

workshop=dist/workshop
mkdir -p "$workshop/lua/heimdall_workshop"
cp -r addon/. builds/workshop/. "$workshop/"
cp dist/heimdall-core.lua "$workshop/lua/heimdall_workshop/core.lua"

github=dist/github/addons/heimdall
mkdir -p "$github/lua/heimdall_github"
cp -r addon/. builds/github/. "$github/"
cp dist/heimdall-core.lua "$github/lua/heimdall_github/core.lua"
cp LICENSE "$github/"

if [[ ${1:-} != --no-modules ]]; then
  # GWSockets (MIT), for WebSocket connections. The hashes pin the files that were tested.
  modules=dist/github/lua/bin
  mkdir -p "$modules"
  while read -r hash name; do
    curl -fsSL --max-time 120 -o "$modules/$name" \
      "https://github.com/FredyH/GWSockets/releases/download/1.3.0/$name"
    echo "$hash  $modules/$name" | sha256sum -c --quiet
  done < modules.sha256
  cp third-party/GWSockets-LICENSE "$github/"
fi

# Lua only reports a typing mistake when it runs, so read every file once here.
if command -v luajit > /dev/null; then
  find dist/workshop "$github" -name '*.lua' -print0 | xargs -0 -I{} luajit -bl {} /dev/null
fi

(cd dist/github && zip -qr ../heimdall-gmod.zip .)
echo "Built $version"
