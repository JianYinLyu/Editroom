#!/bin/bash
# Upload a verified TheOne build to a draft release for review.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# != 3 ]]; then
  echo "Usage: $0 <tag> <version> <notes-file>" >&2
  exit 2
fi
tag=$1
version=$2
notes=$3
name="TheOne-$version-arm64.dmg"
(cd dist && shasum -a 256 -c "$name.sha256")
gh release create "$tag" "dist/$name" "dist/$name.sha256" \
  --repo JianYinLyu/Editroom --verify-tag --draft --title "TheOne $version" --notes-file "$notes"
