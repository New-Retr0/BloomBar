#!/bin/zsh
# Exercise the production catalog and rollback logic without starting a real provider.
set -euo pipefail
root="${0:A:h:h}"
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
export DARKBLOOM_HOME="$sandbox" DARKBLOOM_CONFIG="$sandbox/config.toml" DARKBLOOM_BIN="$sandbox/vendor" DARKBLOOM_LAUNCHCTL=/usr/bin/false
mkdir "$sandbox/.darkbloom"
cp "$root/config/provider.example.toml" "$DARKBLOOM_CONFIG"
print -r -- $'\n[schedule]\nenabled = false\n# keep schedule' >> "$DARKBLOOM_CONFIG"
cat > "$sandbox/vendor" <<'VENDOR'
#!/bin/zsh
case "$1 $2" in
    'models catalog') cat "$DARKBLOOM_HOME/catalog" ;;
    'models list') cat "$DARKBLOOM_HOME/disk" ;;
    *) exit 2 ;;
esac
VENDOR
chmod +x "$sandbox/vendor"
# Take only function definitions. Replace every lifecycle command with a test double.
sed '/^case "${1:-}" in$/,$d' "$root/bin/darkbloom-provider" > "$sandbox/functions"
source "$sandbox/functions"
job_running() { [[ ! -f "$sandbox/stopped" ]]; }
# Check the real readiness predicate independently of the rollback stubs.
# A different model, a stale report or a previous PID cannot prove recovery.
provider_state() { cat "$sandbox/state"; }
print -r -- '{"running":true,"ready_to_serve":true,"state":{"fresh":true,"pid_matches":true},"configured_models":["vendor/new"],"warm_models":["vendor/new"]}' > "$sandbox/good"
cp "$sandbox/good" "$sandbox/state"
wait_for_ready_state 1 2 '["vendor/new"]'
for bad in '.configured_models=["other"]' '.warm_models=["other"]' '.state.pid_matches=false' '.state.fresh=false'; do
    jq "$bad" "$sandbox/good" > "$sandbox/state"
    if wait_for_ready_state 1 1 '["vendor/new"]'; then echo "accepted $bad"; exit 1; fi
done

# The last report from a stopped process must not trigger a 120-second drain.
(
    touch "$sandbox/stopped"
    print '{"inference_active":true}' > "$STATE_FILE"
    drain_provider() { echo "drained a stopped process" >&2; return 1; }
    stop_provider
    rm "$sandbox/stopped" "$STATE_FILE"
)
stop_provider() {
    print stop >> "$sandbox/events"
    [[ ! -f "$sandbox/unload-failed" ]] || ! grep -q 'vendor/next' "$CONFIG_FILE"
}
start_provider() {
    print start >> "$sandbox/events"
    [[ ! -f "$sandbox/restart-failed" ]]
}
launch_admitted_provider() {
    print start >> "$sandbox/events"
    [[ ! -f "$sandbox/launch-failed" ]]
}
wait_for_ready_state() {
    print -r -- "$3" >> "$sandbox/checks"
    if [[ -f "$sandbox/edit" ]] && grep -q 'vendor/next' "$CONFIG_FILE"; then
        print '# edited in another app' >> "$CONFIG_FILE"
        return 1
    fi
    [[ ! -f "$sandbox/unconfirmed" ]] || return 1
    [[ ! -f "$sandbox/late" ]] || ! grep -q 'vendor/next' "$CONFIG_FILE"
}
diagnose_provider() {
    if [[ -f "$sandbox/edit-on-check" ]]; then print '# edited in another app' >> "$CONFIG_FILE"; fi
    if [[ -f "$sandbox/refuse" ]]; then print '{"diagnostic":{"admission":"fail"}}'
    else print '{"diagnostic":{"admission":"pass"}}'; fi
}
print -r -- '[{"id":"vendor/new","active":true},{"id":"vendor/next"},{"id":"retired","active":false},{"id":"missing"},{"id":"replacement","hugging_face_id":"alt/replacement"}]' > "$sandbox/catalog"
print -r -- '{"models":[{"id":"vendor/new"},{"id":"vendor/next"},{"id":"retired"},{"id":"ALT/Replacement"}]}' > "$sandbox/disk"
cp "$CONFIG_FILE" "$sandbox/original"
for id in 'bad;id' '../bad' 'unknown' 'retired' 'missing'; do
    if select_catalog_model primary "$id" 2>/dev/null; then echo "accepted $id"; exit 1; fi
done
[[ ! -f "$sandbox/events" ]]
cmp "$CONFIG_FILE" "$sandbox/original"
select_catalog_model primary vendor/new
grep -Fq 'enabled_models = ["vendor/new"]' "$CONFIG_FILE"
grep -Fq 'preload_models = ["vendor/new"]' "$CONFIG_FILE"
grep -Fq '# keep schedule' "$CONFIG_FILE"
cp "$CONFIG_FILE" "$sandbox/saved"
for failure in refuse launch-failed late; do
    touch "$sandbox/$failure"
    if select_catalog_model primary vendor/next 2>"$sandbox/error"; then echo "missed rollback"; exit 1; fi
    grep -Fq 'The provider is ready.' "$sandbox/error"
    [[ "$(tail -1 "$sandbox/checks")" == '["vendor/new"]' ]]
    cmp "$CONFIG_FILE" "$sandbox/saved"
    [[ "$(tail -1 "$sandbox/events")" == start ]]
    rm "$sandbox/$failure"
done
touch "$sandbox/refuse"
for failure in stopped restart-failed unconfirmed; do
    touch "$sandbox/$failure"
    if select_catalog_model primary vendor/next 2>"$sandbox/error"; then exit 1; fi
    cmp "$CONFIG_FILE" "$sandbox/saved"
    case "$failure" in
        stopped)
            [[ "$(tail -1 "$sandbox/events")" == stop ]]
            grep -Fq 'remains stopped' "$sandbox/error" ;;
        restart-failed) grep -Fq 'Restart failed' "$sandbox/error" ;;
        unconfirmed) grep -Fq 'Readiness is unconfirmed' "$sandbox/error" ;;
    esac
    rm "$sandbox/$failure"
done
rm "$sandbox/refuse"

# Recovery still asks for a restart when there is no time left to verify it.
: > "$sandbox/checks"
report_model_recovery true '["vendor/new"]' "$SECONDS" 2>"$sandbox/error"
grep -Fq 'Readiness is unconfirmed' "$sandbox/error"
[[ ! -s "$sandbox/checks" ]]
[[ "$(tail -1 "$sandbox/events")" == start ]]
(
    schedule_open_now() { return 1; }
    report_model_recovery true '["vendor/new"]' "$(( SECONDS + 120 ))" 2>"$sandbox/error"
    grep -Fq 'outside scheduled hours' "$sandbox/error"
    [[ ! -s "$sandbox/checks" ]]
)

# Switching while stopped may launch the candidate. A late failure must
# unload it and restore settings without bringing the previous provider up.
touch "$sandbox/stopped" "$sandbox/late"
if select_catalog_model primary vendor/next 2>"$sandbox/error"; then exit 1; fi
grep -Fq 'remains stopped' "$sandbox/error"
[[ "$(tail -1 "$sandbox/events")" == stop ]]
cmp "$CONFIG_FILE" "$sandbox/saved"
rm "$sandbox/stopped" "$sandbox/late"

# Leave the backup intact if the candidate cannot stop or the config was edited.
for failure in unload-failed edit edit-on-check; do
    touch "$sandbox/$failure" "$sandbox/late"
    if select_catalog_model primary vendor/next 2>"$sandbox/error"; then exit 1; fi
    [[ "$(tail -1 "$sandbox/events")" == stop ]]
    backups=("$sandbox"/.darkbloom/provider.toml.switch.*)
    [[ ${#backups} == 1 ]]
    cmp "$backups[1]" "$sandbox/saved"
    grep -Fq "$backups[1]" "$sandbox/error"
    if [[ "$failure" == edit* ]]; then grep -Fq 'edited in another app' "$CONFIG_FILE"; fi
    mv "$backups[1]" "$CONFIG_FILE"
    rm "$sandbox/$failure" "$sandbox/late"
done
# Older CLI aliases follow the same rollback path.
touch "$sandbox/refuse" "$sandbox/stopped"
if legacy_secondary_model add oss 2>"$sandbox/error"; then exit 1; fi
grep -Fq 'remains stopped' "$sandbox/error"
cmp "$CONFIG_FILE" "$sandbox/saved"
rm "$sandbox/stopped" "$sandbox/refuse"
select_catalog_model add vendor/next
grep -Fq 'enabled_models = ["vendor/new", "vendor/next"]' "$CONFIG_FILE"
grep -Fq 'max_model_slots = 2' "$CONFIG_FILE"
select_catalog_model replace replacement
grep -Fq 'enabled_models = ["vendor/new", "replacement"]' "$CONFIG_FILE"
cp "$CONFIG_FILE" "$sandbox/parallel"
touch "$sandbox/late"
if select_catalog_model replace vendor/next 2>"$sandbox/error"; then exit 1; fi
grep -Fq 'The provider is ready.' "$sandbox/error"
[[ "$(tail -1 "$sandbox/checks")" == '["vendor/new","replacement"]' ]]
cmp "$CONFIG_FILE" "$sandbox/parallel"
rm "$sandbox/late"
if select_catalog_model replace replacement 2>/dev/null; then echo "accepted duplicate"; exit 1; fi
print '{"inference_active":true}' > "$STATE_FILE"
if select_catalog_model primary vendor/next 2>/dev/null; then echo "interrupted inference"; exit 1; fi
cmp "$CONFIG_FILE" "$sandbox/parallel"
rm "$STATE_FILE"
print -r -- $'[backend]\nenabled_models = [\n "vendor/next"\n]' > "$CONFIG_FILE"
if select_catalog_model primary vendor/new 2>/dev/null; then echo "rewrote a multiline array"; exit 1; fi
print 'PASS catalog selection, inactive and missing models, schedule preservation and rollback'
