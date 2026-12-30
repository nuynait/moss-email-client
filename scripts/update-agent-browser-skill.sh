#!/bin/bash
# Re-copies the agent-browser skill that the Google setup session uses, from the installed agent-browser package,
# so the skill matches the CLI version. Usage: scripts/update-agent-browser-skill.sh
set -euo pipefail
cd "$(dirname "$0")/.."
bin=$(command -v agent-browser) || { echo "agent-browser is not installed" >&2; exit 1; }
pkg=""
for candidate in "$(npm root -g 2>/dev/null)/agent-browser" "$(pnpm root -g 2>/dev/null)/agent-browser" \
                 "$(dirname "$(readlink -f "$bin")")/.."; do
  [ -f "$candidate/skills/agent-browser/SKILL.md" ] && { pkg=$candidate; break; }
done
[ -n "$pkg" ] || { echo "could not find the agent-browser package's skills folder" >&2; exit 1; }
version=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$pkg/package.json")
rm -rf Skills/agent-browser
cp -R "$pkg/skills/agent-browser" Skills/agent-browser
cp "$pkg/LICENSE" Skills/agent-browser/LICENSE
printf 'Copied unchanged from the agent-browser npm package %s (vercel-labs/agent-browser, Apache-2.0; LICENSE here).\nRefresh with scripts/update-agent-browser-skill.sh after upgrading agent-browser.\n' "$version" \
  > Skills/agent-browser/SOURCE.md
echo "agent-browser skill updated to $version"
