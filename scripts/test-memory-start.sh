#!/bin/zsh
# Exercise the real admission loop without a service, a network or a real home.
set -eu
root=${0:A:h:h}
tmp=$(mktemp -d)
export DARKBLOOM_CONTROL_ROOT=$tmp DARKBLOOM_HOME=$tmp DARKBLOOM_BIN=$tmp/vendor DARKBLOOM_LAUNCHCTL=/usr/bin/false
mkdir -p "$tmp/config" "$tmp/Library/LaunchAgents"
echo 0.95 > "$tmp/config/memory-cap"
sed '/^case "${1:-}" in/,$d;s@/bin/sleep 10 ||@true ||@' "$root/bin/darkbloom-provider" > "$tmp/functions"
source "$tmp/functions"
schedule_open_now() { return 0; }
job_running() { return 1; }
job_loaded() { return 1; }
diagnose_provider() {
    echo check >> "$tmp/calls"
    if [[ "$scenario" == error ]]; then echo '{"diagnostic":{"admission":"error"}}'
    elif [[ "$scenario" == recover && $(wc -l < "$tmp/calls") -ge 3 ]]; then echo '{"diagnostic":{"admission":"pass"}}'
    else echo '{"diagnostic":{"admission":"fail"},"capacity_line":"2.1 GB short for preload"}'; fi
}
scenario=recover
admit_cold_start retry
[[ $(wc -l < "$tmp/calls") -eq 3 ]]
for scenario in short error; do
    : > "$tmp/calls"
    if admit_cold_start retry 2>/dev/null; then exit 1; fi
    expected=5
    if [[ "$scenario" == error ]]; then expected=1; fi
    [[ $(wc -l < "$tmp/calls") -eq $expected ]]
done
plutil -create xml1 "$PROVIDER_PLIST"
plutil -insert Label -string "$PROVIDER_LABEL" "$PROVIDER_PLIST"
plutil -insert ProgramArguments -array "$PROVIDER_PLIST"
plutil -insert ProgramArguments.0 -string "$DARKBLOOM_BIN" "$PROVIDER_PLIST"
sync_memory_cap
sync_memory_cap
[[ $(plutil -extract EnvironmentVariables.DARKBLOOM_MEM_CAP_FRACTION raw "$PROVIDER_PLIST") == 0.95 ]]
cap_fraction=0.90
sync_memory_cap
[[ $(plutil -extract EnvironmentVariables.DARKBLOOM_MEM_CAP_FRACTION raw "$PROVIDER_PLIST") == 0.90 ]]
echo "PASS recovery, bounded retries, non-memory failure, service install and rollback"
mkdir -p "$tmp/Library/Group Containers/group.com.docker"
echo '{"MemoryMiB":40960}' > "$tmp/Library/Group Containers/group.com.docker/settings-store.json"
echo 'memory_reserve_gb = 2' > "$tmp/config/provider.toml"
cat > "$tmp/vendor" <<'VENDOR'
#!/bin/zsh
[[ "$DARKBLOOM_MEM_CAP_FRACTION" == 0.95 ]] || exit 2
echo '[FAIL] model fits in RAM — gemma-4-26b-qat-4bit needs ~26.6 GB but only 24.0 GB is usable now (2.6 GB short for preload).'
exit 1
VENDOR
chmod +x "$tmp/vendor"
"$root/bin/darkbloom-provider" diagnose --json | jq -e '
    .diagnostic.admission=="fail" and .cap_fraction==0.95 and .required_gb==26.6
    and .pressure_source.configured_allocation_constrains_admission==false
    and (.recommendation|contains("Docker")|not)' >/dev/null
echo 'PASS Docker ceiling is not a memory diagnosis'
