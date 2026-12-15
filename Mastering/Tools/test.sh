#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build/p1
swiftc -O Editroom/Engine/Mastering/*.swift Editroom/Engine/Limiter.swift Mastering/Tests/main.swift -o build/p1/test
build/p1/test
