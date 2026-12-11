#!/bin/sh
# Runs swift-format at a pinned release, so every machine and CI format alike whatever Swift
# they have (the toolchain's own `swift format` follows its Swift version). Builds it once into
# build/tools/. Only the executable is built: its package's test support needs XCTest, which
# the Command Line Tools lack. Arguments go to swift-format; the pre-commit hook passes
# `format --in-place`.
set -eu

version=604.0.0

root="$(cd "$(dirname "$0")/.." && pwd)"
dir="$root/build/tools/swift-format-$version"
bin="$dir/.build/release/swift-format"

if [ ! -x "$bin" ]; then
    echo "Building swift-format $version (once; takes a few minutes)" >&2
    rm -rf "$dir"
    git clone --quiet --depth 1 --branch "$version" https://github.com/swiftlang/swift-format.git "$dir"
    swift build --package-path "$dir" --configuration release --product swift-format >&2
fi

exec "$bin" "$@"
