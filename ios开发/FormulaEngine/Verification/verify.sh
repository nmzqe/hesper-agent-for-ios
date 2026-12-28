#!/bin/bash
set -euo pipefail
engine_dir="$(cd "$(dirname "$0")/.." && pwd)"
output_dir="$engine_dir/.build/formula-verification"
if [ "$#" -gt 0 ]; then output_dir="$1"; fi
mkdir -p "$output_dir"
swiftc "$engine_dir"/Sources/WenxiaFormula/*.swift "$engine_dir/Verification/RenderGallery.swift" -o "$output_dir/render-gallery"
"$output_dir/render-gallery" "$engine_dir/Tests/WenxiaFormulaTests/Fixtures" "$output_dir"
