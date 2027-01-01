#!/bin/bash
# Run all tests at the same time. Use BASH_BIN=/path/to/bash for another version.
cd "$(dirname "$0")" || exit 1
pids=() code=0
for file in test_*.sh; do "${BASH_BIN:-bash}" "$file" & pids+=($!); done
for pid in "${pids[@]}"; do wait "$pid" || code=1; done
exit $code
