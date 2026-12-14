#!/bin/bash
# The previous release command now builds TheOne with all shipped languages.
exec "$(dirname "$0")/release.sh" "$@"
