#!/bin/bash
set -e
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/docs" "$tmp/src"
echo "Hello, World!" > "$tmp/README.txt"
echo "print('hello')" > "$tmp/src/main.py"
printf 'lorem ipsum dolor sit amet %.0s' {1..50} > "$tmp/docs/lorem.txt"
echo "日本語ファイル名テスト" > "$tmp/日本語.txt"
(cd "$tmp" && zip -qr "$OLDPWD/data/sample.zip" .)
