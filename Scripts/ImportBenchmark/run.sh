#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
bench=Scripts/ImportBenchmark
sed '/^struct HistoryImporter:/,$d' Move/HistoryImport.swift > "$build/HistoryImport.swift"
rustc -O --crate-type staticlib "$bench/scan.rs" -o "$build/libscan.a"
echo 'unsigned long scan_csv(unsigned char *, unsigned long, unsigned char, unsigned long *);' > "$build/scan.h"
python3 - "$build" <<'PY'
from pathlib import Path
import sys
source = Path("Move/WorkoutCSV.swift").read_text()
start = source.index("    var values = [String]()")
end = source.index("    return values", start)
replacement = """    var ends = [UInt](repeating: 0, count: bytes.count + 1)
    let length = UInt(bytes.count)
    let count = scan_csv(&bytes, length, separator, &ends)
    guard count > 0 else { throw DatabaseError(errorDescription: "Unclosed CSV quote.") }
    var start = 0
    var values = [String]()
    values.reserveCapacity(Int(count))
    for end in ends.prefix(Int(count)) {
      values.append(field(bytes[start..<Int(end)]))
      start = Int(end)
    }
"""
Path(sys.argv[1], "WorkoutCSV.swift").write_text(source[:start] + replacement + source[end:])
PY
common=(-O -whole-module-optimization -enable-bare-slash-regex Move/{Catalog,ExerciseIndex,Store,Database,HistoryJSON}.swift "$build/HistoryImport.swift" "$bench/main.swift")
swiftc "${common[@]}" Move/WorkoutCSV.swift -o "$build/swift"
swiftc "${common[@]}" "$build/WorkoutCSV.swift" -import-objc-header "$build/scan.h" "$build/libscan.a" -o "$build/rust"
for variant in swift rust rust swift swift rust rust swift swift rust; do
  printf '%s ' "$variant"
  "$build/$variant"
done
