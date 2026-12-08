#!/usr/bin/env bash
# Builds build/im4.js, the JavaScript version of the library.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
dart compile js -O2 --no-source-maps -o build/im4.dart.js js/im4_js.dart
{ cat js/preamble.js build/im4.dart.js; printf ";\n"; cat js/wrapper.js; } > build/im4.js
rm -f build/im4.dart.js build/im4.dart.js.deps
echo "build/im4.js: $(wc -c < build/im4.js) bytes"
