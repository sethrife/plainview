#!/bin/bash
# Prints the license notices of Plainview and everything built into the app, as HTML. Needs the packages `swift build` downloads.
set -euo pipefail
cd "$(dirname "$0")/.."

notice() {
    [ -s "$2" ] || { echo "Missing license: $2" >&2; exit 1; }
    echo "<h3>$1</h3><pre>"
    sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' "$2"
    echo "</pre>"
}

echo '<!DOCTYPE html><html><head><meta charset="utf-8"><style>body { font: 11px -apple-system; } pre { font: 10px Menlo; white-space: pre-wrap; }</style></head><body>'
notice "Plainview" LICENSE
echo '<p>Plainview includes this open source software:</p>'
notice "SwiftTreeSitter" .build/checkouts/SwiftTreeSitter/LICENSE
notice "Tree-sitter" .build/checkouts/tree-sitter/LICENSE
notice "Unicode data in Tree-sitter" .build/checkouts/tree-sitter/lib/src/unicode/LICENSE
notice "tree-sitter-json" .build/checkouts/tree-sitter-json/LICENSE
notice "tree-sitter-yaml" Sources/TreeSitterYAML/LICENSE
notice "Yams" .build/checkouts/Yams/LICENSE
notice "libyaml" scripts/licenses/libyaml.txt
echo '</body></html>'
