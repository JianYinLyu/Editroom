#!/bin/bash
# Use the isolated ENABLE_SELFTEST build produced by legacy-check.sh candidate.
set -euo pipefail
cd "$(dirname "$0")/../.."
candidate=${1:?candidate self-test directory}
app="$candidate/Derived/Build/Products/Release/TheOne.app/Contents/MacOS/TheOne"
test -x "$app"
mkdir -p build/p6
root=$(mktemp -d "$PWD/build/p6/scrub.XXXXXX")
echo "$root"
for i in {1..10}; do
  run="$root/$i"
  mkdir -p "$run"/{home,input,out}
  log="$run/selftest.log"
  HOME="$run/home" CFFIXED_USER_HOME="$run/home" THEONE_SCRUB_TEST=1 \
    "$app" --selftest "$run/input" "$run/out" >"$log" 2>&1 || { cat "$log"; exit 1; }
  grep -qx 'SCRUB OK' "$log"
  for codec in ap4h muxa hvc1; do
    grep -Fxq "CACHE OK $codec cold/cold/warm=[13, 13, 13]" "$log"
    for stage in playback scrub export; do
      grep -q "^ALPHA OK $codec $stage " "$log"
    done
  done
  echo "Scrub $i/10 OK"
done
