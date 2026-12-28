#!/usr/bin/env bash
# Reads Config.VERSION from modules/core/config.lua, checks that it can be released, and
# writes its changelog section to release-notes.md. Prints version=x.y.z.
set -euo pipefail

version=$(tr -d '\r' < modules/core/config.lua | sed -nE "s/^Config\.VERSION = '([0-9]+\.[0-9]+\.[0-9]+)'$/\1/p")
if [ -z "$version" ]; then
  echo "::error::modules/core/config.lua has no line like: Config.VERSION = '1.2.3'" >&2
  exit 1
fi

tag_status=0
git ls-remote --exit-code --tags origin "refs/tags/v$version" > /dev/null || tag_status=$?
if [ "$tag_status" -eq 0 ]; then
  echo "::error::v$version is already released. Raise Config.VERSION in modules/core/config.lua." >&2
  exit 1
elif [ "$tag_status" -ne 2 ]; then # 2 means no such tag; anything else is a real failure
  echo "::error::Could not check the existing tags." >&2
  exit 1
fi

# Everything between this version's heading and the next one
tr -d '\r' < CHANGELOG.md | awk -v heading="## $version" '/^## / { found = ($0 == heading); next } found' > release-notes.md
if ! grep -q '[^[:space:]]' release-notes.md; then
  echo "::error::CHANGELOG.md has no notes for $version." >&2
  exit 1
fi

echo "version=$version"
