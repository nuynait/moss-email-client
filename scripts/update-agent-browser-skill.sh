#!/bin/bash
# Re-copies the agent-browser skill that the Google setup session uses, from the npm package of the version the app ships
# (AB_V in scripts/vendor.sh), so skill and program always match. Usage: scripts/update-agent-browser-skill.sh
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(sed -nE 's/^AB_V=([0-9.]+) .*/\1/p' scripts/vendor.sh)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 3 "https://registry.npmjs.org/agent-browser/-/agent-browser-$version.tgz" | tar -xz -C "$work"
pkg="$work/package"
[ -f "$pkg/skills/agent-browser/SKILL.md" ] || { echo "no skill in agent-browser $version" >&2; exit 1; }
rm -rf Skills/agent-browser
cp -R "$pkg/skills/agent-browser" Skills/agent-browser
cp "$pkg/LICENSE" Skills/agent-browser/LICENSE
printf 'Copied unchanged from the agent-browser npm package %s (vercel-labs/agent-browser, Apache-2.0; LICENSE here).\nRefresh with scripts/update-agent-browser-skill.sh after raising AB_V in scripts/vendor.sh.\n' "$version" \
  > Skills/agent-browser/SOURCE.md
echo "agent-browser skill updated to $version"
