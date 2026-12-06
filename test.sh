#!/bin/zsh
set -e
cd "${0:A:h}"
mkdir -p build
swiftc -O -swift-version 5 -suppress-warnings -target arm64-apple-macosx14.0 -parse-as-library Core.swift Tests.swift -o build/tests
./build/tests
