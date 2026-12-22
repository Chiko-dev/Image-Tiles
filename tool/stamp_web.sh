#!/bin/sh
# Puts a finished web build in a folder named after its contents, so browsers
# fetch every update at once. Run it after "flutter build web".
set -eu
cd "${1:-build/web}"
rm -rf build-*
id=$(find index.html main.dart.js assets -type f | sort | xargs cat | sha256sum | cut -c1-12)
mkdir "build-$id"
# The old addresses stay for pages that were stored before this existed.
cp -r main.dart.js assets "build-$id/"
sed -i "s/const build = 'dev'/const build = '$id'/" index.html
grep -q "const build = '$id'" index.html
echo "$id" > build.txt
echo "Stamped $id"
