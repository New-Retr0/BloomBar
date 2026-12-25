#!/bin/zsh
# Release-only, offline benchmarks. Each trial compares two paths on the same Mac.
set -euo pipefail
cd "${0:A:h:h}"
result=$(mktemp)
trap 'rm -f "$result"' EXIT
/usr/bin/swift test -c release --filter PerformanceRegressionTests 2>&1 | tee "$result"

# A renamed or excluded test can otherwise make swift test pass with zero measurements.
for check in earnings-windows hourly-chart model-scan; do
    grep -q "^BENCH $check " "$result" || { echo "Missing benchmark $check" >&2; exit 1; }
done
if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    {
        print '### BloomBar performance checks'
        print 'Median batch times from five trials on this runner. Each comparison must be at least three times faster.'
        grep '^BENCH ' "$result" | sed 's/^BENCH /- /'
    } >> "$GITHUB_STEP_SUMMARY"
fi
