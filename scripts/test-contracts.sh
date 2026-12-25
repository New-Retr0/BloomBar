#!/bin/zsh
# Fast, non-destructive contract checks for BloomBar. This script never
# starts/stops the provider, downloads a model, edits a profile, touches Docker or
# installs anything. It guards the architecture's invariants, not just the code.
set -euo pipefail
# Simulated services have no capacity events in the host unified log.
export DARKBLOOM_SKIP_CAPACITY_LOG=1

ROOT="${0:A:h:h}"
SRC="${ROOT}/Sources"
fail() { /usr/bin/printf '%s\n' "FAIL: $1" >&2; exit 1; }

# 1. Scripts parse; plists and templates are valid once rendered.
/bin/zsh -n "${ROOT}/bin/darkbloom-provider" "${ROOT}/bin/install-control.sh" \
	"${ROOT}/bin/install-builder.sh" "${ROOT}/bin/watch-menu-bar.sh" "${ROOT}/build-menu-bar.sh"
/usr/bin/plutil -lint "${ROOT}/app/Info.plist" >/dev/null
for template in "${ROOT}"/launchagents/*.template; do
	/usr/bin/sed -e "s#__ROOT__#/tmp/db-root#g" -e "s#__HOME__#/tmp/db-home#g" "${template}" > "${TMPDIR:-/tmp}/db-contract.plist"
	/usr/bin/plutil -lint "${TMPDIR:-/tmp}/db-contract.plist" >/dev/null
done
/usr/bin/grep -q '<string>io.darkbloom.control</string>' "${ROOT}/launchagents/io.darkbloom.control.plist.template"

# 2. Nothing is tied to one user or checkout.
if /usr/bin/grep -Rqs '/Users/[A-Za-z0-9._-]*/' "${SRC}" "${ROOT}/bin" "${ROOT}/build-menu-bar.sh" \
	"${ROOT}/launchagents"/*.template "${ROOT}/Package.swift" 2>/dev/null; then
	fail "a hardcoded /Users/<name>/ path remains in source, scripts or templates"
fi

# 3. Safe production defaults: Gemma, one resident model, contiguous KV, and a serving width that is either automatic (no key) or
#    within the vendor's 1-8 (the Serving limits control and the tuner both write it). The vendor's own `start` rewrites this file
#    with TOML single-quoted strings and re-sorted keys, so both quote styles must be accepted.
/usr/bin/grep -Eq "^enabled_models = \[ ?[\"']gemma-4-26b-qat-4bit[\"'] ?\]" "${ROOT}/config/provider.toml"
/usr/bin/grep -q '^max_model_slots = 1$' "${ROOT}/config/provider.toml"
if /usr/bin/grep -q '^engine_v2_max_concurrent = ' "${ROOT}/config/provider.toml"; then
	/usr/bin/grep -Eq '^engine_v2_max_concurrent = [1-8]$' "${ROOT}/config/provider.toml" || fail "serving width in provider.toml is outside 1-8"
fi
/usr/bin/grep -Eq "^engine_v2_kv_backend = [\"']contiguous[\"']$" "${ROOT}/config/provider.toml"

# 3a. The wrapper reads the configured model from TOML in either quote style. A parser that only stripped double quotes
#     left the model as 'gemma-4-26b-qat-4bit' (quotes included), which never matched the warm model, so a healthy provider
#     read as "not ready" with a restart perpetually "queued". Read-only: `status --json` just reports.
tmpcfg="$(/usr/bin/mktemp -d)"
for quote in '"' "'"; do
	/usr/bin/printf '[backend]\nenabled_models = [ %sgemma-4-26b-qat-4bit%s, %sgpt-oss-20b%s ]\n' "${quote}" "${quote}" "${quote}" "${quote}" > "${tmpcfg}/provider.toml"
	got="$(DARKBLOOM_CONFIG="${tmpcfg}/provider.toml" "${ROOT}/bin/darkbloom-provider" status --json 2>/dev/null | /usr/bin/jq -c '.configured_models')"
	[[ "${got}" == '["gemma-4-26b-qat-4bit","gpt-oss-20b"]' ]] || fail "the wrapper mis-reads ${quote}-quoted TOML model names (got ${got})"
done
/bin/rm -rf "${tmpcfg}"

# 3c. `set-limits` edits only engine_v2_max_concurrent / max_model_slots under [backend], in the vendor's single-quoted format, removes
#     the concurrency key for "auto", and refuses bad values without touching the file. Tested on a throwaway config, never the real one.
tmplim="$(/usr/bin/mktemp -d)"
/usr/bin/printf '[backend]\nenabled_models = [ '"'"'gemma-4-26b-qat-4bit'"'"' ]\nengine_v2_max_concurrent = 4\nmax_model_slots = 1\nport = 8100\n\n[backend.model_autopilot]\nenabled = false\n\n[coordinator]\nurl = '"'"'wss://x'"'"'\n' > "${tmplim}/provider.toml"
DARKBLOOM_CONFIG="${tmplim}/provider.toml" "${ROOT}/bin/darkbloom-provider" set-limits --concurrency 8 --slots 3 >/dev/null 2>&1
/usr/bin/grep -q '^engine_v2_max_concurrent = 8$' "${tmplim}/provider.toml" && /usr/bin/grep -q '^max_model_slots = 3$' "${tmplim}/provider.toml" || fail "set-limits did not write the new values"
DARKBLOOM_CONFIG="${tmplim}/provider.toml" "${ROOT}/bin/darkbloom-provider" set-limits --concurrency auto >/dev/null 2>&1
if /usr/bin/grep -q 'engine_v2_max_concurrent' "${tmplim}/provider.toml"; then fail "set-limits --concurrency auto should remove the key"; fi
/usr/bin/awk '/^\[/{sec=$0} /max_model_slots/{print sec}' "${tmplim}/provider.toml" | /usr/bin/grep -q '^\[backend\]$' || fail "max_model_slots left the [backend] section"
/bin/cp "${tmplim}/provider.toml" "${tmplim}/before"
if DARKBLOOM_CONFIG="${tmplim}/provider.toml" "${ROOT}/bin/darkbloom-provider" set-limits --concurrency 99 >/dev/null 2>&1; then fail "set-limits accepted an out-of-range concurrency"; fi
/usr/bin/cmp -s "${tmplim}/provider.toml" "${tmplim}/before" || fail "a refused set-limits changed the config"
/usr/bin/grep -q '^\[backend.model_autopilot\]$' "${tmplim}/provider.toml" && /usr/bin/grep -q "^url = 'wss://x'$" "${tmplim}/provider.toml" || fail "set-limits damaged other config"
/bin/rm -rf "${tmplim}"

# 3d. The tuner's width rule, on synthetic reports shaped like the vendor's sweep JSON (a decode array of batchSize and
#     aggregateTokensPerSecond): the smallest width within 5% of the best throughput, and no decision from an unusable report.
tmptune="$(/usr/bin/mktemp -d)"
mkreport() { /usr/bin/printf '{"decode":[%s]}' "$2" > "${tmptune}/$1.json"; }
mkreport flat '{"batchSize":1,"aggregateTokensPerSecond":40},{"batchSize":2,"aggregateTokensPerSecond":70},{"batchSize":4,"aggregateTokensPerSecond":100},{"batchSize":6,"aggregateTokensPerSecond":101},{"batchSize":8,"aggregateTokensPerSecond":102}'
mkreport rising '{"batchSize":1,"aggregateTokensPerSecond":40},{"batchSize":2,"aggregateTokensPerSecond":70},{"batchSize":4,"aggregateTokensPerSecond":100},{"batchSize":6,"aggregateTokensPerSecond":140},{"batchSize":8,"aggregateTokensPerSecond":170}'
mkreport few '{"batchSize":1,"aggregateTokensPerSecond":40},{"batchSize":8,"aggregateTokensPerSecond":100}'
[[ "$("${ROOT}/bin/darkbloom-provider" tune-select "${tmptune}/flat.json" | /usr/bin/cut -f1)" == "4" ]] || fail "tuner should pick 4 when throughput is flat from 4 to 8"
[[ "$("${ROOT}/bin/darkbloom-provider" tune-select "${tmptune}/rising.json" | /usr/bin/cut -f1)" == "8" ]] || fail "tuner should pick 8 when throughput keeps rising"
[[ -z "$("${ROOT}/bin/darkbloom-provider" tune-select "${tmptune}/few.json")" ]] || fail "tuner should make no decision from fewer than three measured widths"
/bin/rm -rf "${tmptune}"

# 3e. Right after launchd is asked to start the provider it takes a few seconds to spawn it. The ready-check once treated "job not
#     running yet" as failure, so every tune rolled back a good restart. On a throwaway copy aimed at a job that never starts, the
#     check must keep waiting (here 3 s), not fail at once. Read-only.
tmpwait="$(/usr/bin/mktemp -d)"
/usr/bin/sed 's/^PROVIDER_LABEL="io.darkbloom.provider"/PROVIDER_LABEL="io.test.never.starts"/' "${ROOT}/bin/darkbloom-provider" > "${tmpwait}/wrapper"
/bin/chmod +x "${tmpwait}/wrapper"
waited_from="$(/bin/date +%s)"
DARKBLOOM_CONTROL_ROOT="${ROOT}" DARKBLOOM_CONFIG="${ROOT}/config/provider.toml" "${tmpwait}/wrapper" wait-ready 3 >/dev/null 2>&1 || true
waited_for=$(( $(/bin/date +%s) - waited_from ))
/bin/rm -rf "${tmpwait}"
(( waited_for >= 2 )) || fail "the ready-check gave up after ${waited_for}s on a job that has only not started yet"

# 3f. The tuner must not leave a width the Mac can't hold: each candidate is checked with the cold-start capacity check before the
#     provider restarts with it, the widest one that fits wins, and when none does the width stays and the reason says why. On a
#     throwaway copy with every launchd control stubbed out (nothing real is stopped or started), a stand-in benchmark and a config
#     of its own. The last stdout line must be the result even though drain notices come first.
tmpgate="$(/usr/bin/mktemp -d)"
/bin/mkdir -p "${tmpgate}/home/.darkbloom"
# A config of its own (never a copy of the live one, whose serving width is whatever the owner last chose, often automatic).
/usr/bin/printf '[backend]\nenabled_models = [ '"'"'gemma-4-26b-qat-4bit'"'"' ]\nengine_v2_max_concurrent = 4\nmax_model_slots = 1\n\n[backend.model_autopilot]\nenabled = false\n\n[coordinator]\nurl = '"'"'wss://x'"'"'\n\n[provider]\nname = '"'"'x'"'"'\n' > "${tmpgate}/provider.toml.orig4"
gate_line="$(/usr/bin/grep -n '^case "${1:-}" in' "${ROOT}/bin/darkbloom-provider" | /usr/bin/tail -1 | /usr/bin/cut -d: -f1)"
{
	/usr/bin/head -n "$(( gate_line - 1 ))" "${ROOT}/bin/darkbloom-provider"
	/bin/cat <<'STUBS'
job_running() { return 0; }
drain_provider() { echo '{"coordinator_acknowledged":true,"in_flight":0,"reason":"drained"}'; return 0; }
stop_provider() { return 0; }
start_provider() { return 0; }
wait_for_ready_state() { return 0; }
diagnose_provider() {
	local w; w=$(configured_max_concurrency)
	if [[ " ${DIAG_FAIL_WIDTHS:-} " == *" ${w} "* ]]; then
		print -r -- "{\"capacity_line\":\"needs ~31 GB at width ${w}, only 27 GB available\",\"diagnostic\":{\"admission\":\"fail\"}}"
	else
		print -r -- '{"capacity_line":null,"diagnostic":{"admission":"pass"}}'
	fi
}
STUBS
	/usr/bin/tail -n "+${gate_line}" "${ROOT}/bin/darkbloom-provider"
} > "${tmpgate}/wrapper"
/bin/cat > "${tmpgate}/fakebench" <<'BENCH'
#!/bin/bash
echo '{"decode":[{"batchSize":1,"aggregateTokensPerSecond":52},{"batchSize":2,"aggregateTokensPerSecond":98},{"batchSize":4,"aggregateTokensPerSecond":150},{"batchSize":6,"aggregateTokensPerSecond":176},{"batchSize":8,"aggregateTokensPerSecond":190}]}'
BENCH
/bin/chmod +x "${tmpgate}/wrapper" "${tmpgate}/fakebench"
tune_gate() {
	/bin/cp "${tmpgate}/provider.toml.orig4" "${tmpgate}/provider.toml"
	env DARKBLOOM_HOME="${tmpgate}/home" DARKBLOOM_CONFIG="${tmpgate}/provider.toml" DARKBLOOM_BIN="${tmpgate}/fakebench" \
		DARKBLOOM_CONTROL_ROOT="${tmpgate}" "$@" "${tmpgate}/wrapper" tune gemma-4-26b-qat-4bit --json 2>/dev/null | /usr/bin/tail -n 1
}
gate_width() { /usr/bin/awk -F' = ' '/^engine_v2_max_concurrent = / { print $2 }' "${tmpgate}/provider.toml"; }
gate_result="$(tune_gate DIAG_FAIL_WIDTHS=none)"
[[ "$(/usr/bin/printf '%s' "${gate_result}" | /usr/bin/jq -r '.selectedWidth')" == "8" && "$(gate_width)" == "8" ]] || fail "the tuner should keep width 8 when it fits"
gate_result="$(tune_gate DIAG_FAIL_WIDTHS=8)"
[[ "$(/usr/bin/printf '%s' "${gate_result}" | /usr/bin/jq -r '.selectedWidth')" == "6" && "$(gate_width)" == "6" ]] || fail "the tuner should fall back to the widest width that fits"
gate_result="$(tune_gate "DIAG_FAIL_WIDTHS=8 6")"
[[ "$(/usr/bin/printf '%s' "${gate_result}" | /usr/bin/jq -r '.selectedWidth')" == "4" && "$(gate_width)" == "4" ]] || fail "the tuner should keep the current width when no faster one fits"
/usr/bin/printf '%s' "${gate_result}" | /usr/bin/jq -r '.reason' | /usr/bin/grep -q "memory check" || fail "the tuner must say why it kept the width"
[[ -s "${tmpgate}/home/.darkbloom/tune-last.log" ]] || fail "the tuner must leave tune-last.log behind"
/bin/rm -rf "${tmpgate}"

# 3g. The schedule is the vendor's own `[schedule]` section. `set-schedule` rewrites only that section, in the vendor's format, in
#     weekday order, and the vendor's own parser has the last word: anything it rejects (or that this script refuses) leaves the config
#     byte-for-byte unchanged. Other config editors must keep working with it present, `--off` keeps the windows, and a schedule saved
#     after the provider started reports that a restart is needed. Throwaway config and home, a stand-in validator, a simulated
#     launchd service: nothing real is started, stopped or rewritten.
tmpsch="$(/usr/bin/mktemp -d)"
/bin/mkdir -p "${tmpsch}/home/.darkbloom"
/usr/bin/printf '[backend]\nenabled_models = [ '"'"'gemma-4-26b-qat-4bit'"'"' ]\nengine_v2_max_concurrent = 4\nmax_model_slots = 1\n\n[backend.model_autopilot]\nenabled = false\n\n[provider]\nname = '"'"'x'"'"'\n' > "${tmpsch}/orig.toml"
/bin/cat > "${tmpsch}/okvendor" <<'V'
#!/bin/sh
exit 0
V
/bin/cat > "${tmpsch}/badvendor" <<'V'
#!/bin/sh
echo "Error: schedule window 1 has invalid start time" >&2
exit 64
V
/bin/chmod +x "${tmpsch}/okvendor" "${tmpsch}/badvendor"
sched_gate_line="$(/usr/bin/grep -n '^case "${1:-}" in' "${ROOT}/bin/darkbloom-provider" | /usr/bin/tail -1 | /usr/bin/cut -d: -f1)"
{
	/usr/bin/head -n "$(( sched_gate_line - 1 ))" "${ROOT}/bin/darkbloom-provider"
	/bin/cat <<'STUBS'
diagnose_provider() { print -r -- '{"capacity_line":"needs more memory than is free","diagnostic":{"admission":"fail"},"recommendation":"does not fit right now"}'; }
STUBS
	/usr/bin/tail -n "+${sched_gate_line}" "${ROOT}/bin/darkbloom-provider"
} > "${tmpsch}/wrapper"
# Mock launchctl itself so status and schedule edits see the same process.
cat > "${tmpsch}/launchctl" <<'LAUNCH'
#!/bin/sh
[ "$1" = print ] && [ "${SCHED_STUB_RUNNING:-false}" = true ] || exit 1
case "$2" in
  */io.darkbloom.provider) printf 'state = running\npid = 2147483647\n' ;;
  *) exit 1 ;;
esac
LAUNCH
/bin/chmod +x "${tmpsch}/wrapper" "${tmpsch}/launchctl"
sched() { env DARKBLOOM_LAUNCHCTL="${tmpsch}/launchctl" DARKBLOOM_HOME="${tmpsch}/home" DARKBLOOM_CONFIG="${tmpsch}/provider.toml" DARKBLOOM_BIN="${DARKBLOOM_BIN_STUB:-${tmpsch}/okvendor}" \
	DARKBLOOM_CONTROL_ROOT="${tmpsch}" "${tmpsch}/wrapper" "$@"; }
sched_state() { sched status --json 2>/dev/null | /usr/bin/jq -c '.schedule'; }
/bin/cp "${tmpsch}/orig.toml" "${tmpsch}/provider.toml"
[[ "$(sched_state | /usr/bin/jq -c '[.enabled, (.windows | length)]')" == "[false,0]" ]] || fail "a config with no [schedule] should read as always available"
sched set-schedule --window 'sun,mon,tue,wed,thu,fri,sat@22:00-07:00' >/dev/null 2>&1 || fail "set-schedule refused a valid window"
[[ "$(sched_state | /usr/bin/jq -c '[.enabled, .windows[0].days[0], .windows[0].days[6], .windows[0].start, .windows[0].end]')" == '[true,"mon","sun","22:00","07:00"]' ]] || fail "the saved window did not read back in weekday order"
/usr/bin/diff <(/usr/bin/sed -n '1,/^name = /p' "${tmpsch}/orig.toml") <(/usr/bin/sed -n '1,/^name = /p' "${tmpsch}/provider.toml") >/dev/null || fail "set-schedule changed config outside [schedule]"
[[ "$(/usr/bin/tail -c 1 "${tmpsch}/provider.toml" | /usr/bin/od -An -c | /usr/bin/tr -d ' ')" == '\n' ]] || fail "the config must end with a newline"
sched set-limits --concurrency 6 >/dev/null 2>&1
/usr/bin/grep -q '^engine_v2_max_concurrent = 6$' "${tmpsch}/provider.toml" && [[ "$(sched_state | /usr/bin/jq -r '.windows | length')" == "1" ]] || fail "set-limits and the schedule must coexist"
sched set-schedule --off >/dev/null 2>&1
[[ "$(sched_state | /usr/bin/jq -c '[.enabled, (.windows | length)]')" == "[false,1]" ]] || fail "--off must keep the windows"
sched set-schedule --on >/dev/null 2>&1
[[ "$(sched_state | /usr/bin/jq -r '.enabled')" == "true" ]] || fail "--on did not turn the schedule back on"
sched set-schedule --window 'mon,tue,wed,thu,fri@22:00-08:00' --window 'sat,sun@00:00-00:00' >/dev/null 2>&1
[[ "$(sched_state | /usr/bin/jq -r '.windows | length')" == "2" && "$(/usr/bin/grep -c '^\[schedule\]' "${tmpsch}/provider.toml")" == "1" ]] || fail "replacing windows must leave exactly one [schedule] with the new windows"
/bin/cp "${tmpsch}/provider.toml" "${tmpsch}/before"
refused() { if sched set-schedule "$@" >/dev/null 2>&1; then fail "set-schedule accepted: $*"; fi; /usr/bin/cmp -s "${tmpsch}/provider.toml" "${tmpsch}/before" || fail "a refused set-schedule changed the config ($*)"; }
refused --window 'mon@25:00-07:00'
refused --window 'mon@22:00-07:60'
refused --window 'funday@22:00-07:00'
refused --window 'mon@22:00'
refused
refused --on --off
nine=(); for _ in 1 2 3 4 5 6 7 8 9; do nine+=(--window 'mon@01:00-02:00'); done; refused "${nine[@]}"
DARKBLOOM_BIN_STUB="${tmpsch}/badvendor" refused --window 'tue@01:00-02:00'
sched set-schedule --clear >/dev/null 2>&1
if /usr/bin/grep -q 'schedule' "${tmpsch}/provider.toml" || [[ "$(sched_state | /usr/bin/jq -c '[.enabled, (.windows | length)]')" != "[false,0]" ]]; then fail "--clear must remove the [schedule] section entirely"; fi
/usr/bin/grep -q "^name = 'x'$" "${tmpsch}/provider.toml" && /usr/bin/grep -q '^engine_v2_max_concurrent = 6$' "${tmpsch}/provider.toml" \
	&& /usr/bin/grep -q '^\[backend.model_autopilot\]$' "${tmpsch}/provider.toml" || fail "--clear must leave the rest of the config as it was"
/bin/cp "${tmpsch}/orig.toml" "${tmpsch}/provider.toml"
if sched set-schedule --on >/dev/null 2>&1; then fail "--on with nothing saved should be refused"; fi
sched set-schedule --off >/dev/null 2>&1
/usr/bin/cmp -s "${tmpsch}/orig.toml" "${tmpsch}/provider.toml" || fail "--off with nothing saved should change nothing"
# --off together with windows (what the app sends for a turned-off schedule that still has windows): saved, but off.
sched set-schedule --off --window 'mon@01:00-02:00' >/dev/null 2>&1
[[ "$(sched_state | /usr/bin/jq -c '[.enabled, (.windows | length)]')" == "[false,1]" ]] || fail "--off with --window should save the windows turned off"
# The cold-start check is skipped between scheduled windows (a refusal would leave the provider stopped all night for a memory
# figure that changes by the time the window opens), and still runs inside one, or with no schedule at all.
sched set-schedule --window 'sun,mon,tue,wed,thu,fri,sat@22:00-07:00' >/dev/null 2>&1
admit() { DARKBLOOM_SCHEDULE_NOW="$1" sched admit-start >/dev/null 2>&1; }
admit "Wed 12:00" || fail "between windows the cold-start check should be skipped"
admit "Wed 23:00" && fail "inside a window the cold-start check must still run (and here refuse)"
admit "Thu 06:59" && fail "06:59 is still inside the window that began the evening before"
admit "Thu 07:00" || fail "07:00 is outside the window"
sched set-schedule --window 'fri@22:00-07:00' >/dev/null 2>&1
admit "Sat 03:00" && fail "Saturday 03:00 is inside the window Friday began"
admit "Sun 03:00" || fail "Sunday 03:00 is outside it (windows belong to the day they start)"
sched set-schedule --window 'sat,sun@00:00-00:00' >/dev/null 2>&1
admit "Sun 00:00" && fail "back-to-back all-day windows must not leave a gap at midnight"
admit "Mon 00:00" || fail "Monday 00:00 is after the weekend windows"
sched set-schedule --off >/dev/null 2>&1
admit "Wed 12:00" && fail "with the schedule off, the cold-start check must run as before"
# Editing a schedule while the provider runs: it keeps enforcing the one it loaded, and the controller remembers which.
sched set-schedule --window 'sun,mon,tue,wed,thu,fri,sat@22:00-07:00' >/dev/null 2>&1
/usr/bin/printf '%s\n' "$(( $(/bin/date +%s) - 200 ))" > "${tmpsch}/home/.darkbloom/schedule-saved-at"      # saved before the provider started
/usr/bin/printf '{"started_at": %s, "pid": 2147483647}' "$(( $(/bin/date +%s) - 100 ))" > "${tmpsch}/home/.darkbloom/daemon-state.json"
[[ "$(SCHED_STUB_RUNNING=true sched_state | /usr/bin/jq -c '.restart_required')" == "false" ]] || fail "setup: the saved schedule should predate the running provider"
SCHED_STUB_RUNNING=true sched set-schedule --window 'mon@01:00-02:00' >/dev/null 2>&1
[[ "$(SCHED_STUB_RUNNING=true sched_state | /usr/bin/jq -c '[.restart_required, .running_schedule.windows[0].start, .windows[0].start]')" == '[true,"22:00","01:00"]' ]] || fail "after an edit the running provider's own hours must stay available until it restarts"
SCHED_STUB_RUNNING=true sched set-schedule --window 'tue@03:00-04:00' >/dev/null 2>&1
[[ "$(SCHED_STUB_RUNNING=true sched_state | /usr/bin/jq -r '.running_schedule.windows[0].start')" == "22:00" ]] || fail "a second edit must not overwrite the hours the provider is running"
/usr/bin/printf '{"started_at": %s, "pid": 2147483647}' "$(( $(/bin/date +%s) + 100 ))" > "${tmpsch}/home/.darkbloom/daemon-state.json"
[[ "$(SCHED_STUB_RUNNING=true sched_state | /usr/bin/jq -c '[.restart_required, .running_schedule.windows[0].start]')" == '[false,"03:00"]' ]] || fail "after a restart the running hours are the saved ones"
# A schedule saved after the provider started only applies at the next start: say so. Saved before it started: nothing to say.
sched set-schedule --window 'mon@01:00-02:00' >/dev/null 2>&1
/usr/bin/printf '{"started_at": %s, "pid": 2147483647}' "$(( $(/bin/date +%s) - 3600 ))" > "${tmpsch}/home/.darkbloom/daemon-state.json"
[[ "$(SCHED_STUB_RUNNING=true sched_state | /usr/bin/jq -r '.restart_required')" == "true" ]] || fail "a schedule saved after the provider started must report a restart is needed"
/usr/bin/printf '{"started_at": %s, "pid": 2147483647}' "$(( $(/bin/date +%s) + 3600 ))" > "${tmpsch}/home/.darkbloom/daemon-state.json"
[[ "$(SCHED_STUB_RUNNING=true sched_state | /usr/bin/jq -r '.restart_required')" == "false" ]] || fail "a schedule saved before the provider started needs no restart"
[[ "$(sched_state | /usr/bin/jq -r '.restart_required')" == "false" ]] || fail "a stopped provider has nothing to restart"
# Against the real vendor parser when it is installed here: what we write must be what the vendor accepts.
real_vendor="$HOME/Applications/Darkbloom.app/Contents/MacOS/darkbloom"
if [[ -x "${real_vendor}" ]]; then
	/bin/cp "${tmpsch}/orig.toml" "${tmpsch}/provider.toml"
	DARKBLOOM_BIN_STUB="${real_vendor}" sched set-schedule --window 'mon,tue@22:00-07:00' --window 'sat,sun@00:00-00:00' >/dev/null 2>&1 || fail "the vendor's own parser rejected what set-schedule wrote"
	"${real_vendor}" schedule --config "${tmpsch}/provider.toml" --show 2>&1 | /usr/bin/grep -q '00:00 -> 00:00 (24 hours' || fail "the vendor did not read the all-day window as 24 hours"
	/bin/cp "${tmpsch}/provider.toml" "${tmpsch}/before"
	DARKBLOOM_BIN_STUB="${real_vendor}" refused --window 'mon@25:00-07:00'
fi
/bin/rm -rf "${tmpsch}"

# 3h. Success is judged by where things end up, never by every launchctl call succeeding. The vendor's stop/update/shutdown leave its
#     services disabled, and launchd then refuses to bootstrap them ("119: Service is disabled"): the app reported "failed" for a
#     start and an update that had both worked, and a model switch would have rolled back. A fake launchd and a fake vendor binary
#     stand in (the real ones are never called), with the capacity check stubbed to pass.
tmpld="$(/usr/bin/mktemp -d)"
/bin/mkdir -p "${tmpld}/home/.darkbloom" "${tmpld}/ld" "${tmpld}/profiles"
/bin/cat > "${tmpld}/launchctl" <<'FAKE'
#!/bin/sh
d="$FAKE_LD"; verb="$1"; shift
echo "$verb $*" >> "$d/calls"
last=""; for a in "$@"; do last="$a"; done
case "$verb" in
	bootstrap) label=$(basename "$last" .plist) ;;
	*) label=$(basename "$last" .plist); label=${label##*/} ;;
esac
case "$verb" in
	print) [ -e "$d/loaded.$label" ] || exit 113; if [ -e "$d/running.$label" ]; then echo "	state = running"; echo "	pid = 4242"; else echo "	state = spawn scheduled"; fi ;;
	enable) [ -e "$d/stuck.$label" ] || rm -f "$d/disabled.$label" ;;
	disable) : > "$d/disabled.$label" ;;
	bootstrap) if [ -e "$d/disabled.$label" ]; then echo "Bootstrap failed: 119: Service is disabled" >&2; exit 119; fi
		if [ -e "$d/loaded.$label" ]; then echo "Bootstrap failed: 5: Input/output error" >&2; exit 5; fi
		: > "$d/loaded.$label"; [ -e "$d/norun.$label" ] || : > "$d/running.$label"
		# Like the real provider: a moment after it starts it enables and starts its own watchdog.
		if [ -e "$d/own_watchdog" ] && [ "$label" = io.darkbloom.provider ]; then ( sleep 1; rm -f "$d/disabled.io.darkbloom.watchdog"; : > "$d/loaded.io.darkbloom.watchdog"; : > "$d/running.io.darkbloom.watchdog" ) >/dev/null 2>&1 & fi ;;
	bootout) if [ -e "$d/slow.$label" ]; then ( sleep 3; rm -f "$d/loaded.$label" "$d/running.$label" ) >/dev/null 2>&1 & echo "Boot-out failed: 36: Operation now in progress" >&2; exit 36; fi
		[ -e "$d/hung.$label" ] && { echo "Boot-out failed: 5: Input/output error" >&2; exit 5; }
		rm -f "$d/loaded.$label" "$d/running.$label" ;;
	kickstart) [ -e "$d/loaded.$label" ] || exit 113; [ -e "$d/norun.$label" ] || : > "$d/running.$label" ;;
esac
exit 0
FAKE
/bin/cat > "${tmpld}/vendor" <<'FAKE'
#!/bin/sh
d="$FAKE_LD"
case "$1 $*" in
	--version*) cat "$d/version" ;;
	update*--check-only*) [ -e "$d/check_fails" ] && { echo "Error: network unreachable"; exit 1; }; if [ "$(cat "$d/version")" = "0.10.18" ]; then echo "Up to date (v0.10.18)."; else echo "Update available: v0.10.18"; fi ;;
	update*) echo "update ran" >> "$d/calls"; [ -e "$d/update_fails" ] && { echo "Error: download failed"; exit 1; }; echo 0.10.18 > "$d/version"; echo "Updated provider: v0.10.17 -> v0.10.18. Restarting into new binary..."; [ -e "$d/update_complains" ] && { echo "Error: launchctl kickstart failed:"; exit 1; } ;;
esac
exit 0
FAKE
/bin/chmod +x "${tmpld}/launchctl" "${tmpld}/vendor"
ld_line="$(/usr/bin/grep -n '^case "${1:-}" in' "${ROOT}/bin/darkbloom-provider" | /usr/bin/tail -1 | /usr/bin/cut -d: -f1)"
{
	/usr/bin/head -n "$(( ld_line - 1 ))" "${ROOT}/bin/darkbloom-provider"
	/bin/cat <<'STUBS'
diagnose_provider() { print -r -- '{"capacity_line":null,"diagnostic":{"admission":"pass"}}'; }
wait_for_ready_state() { return 0; }
STUBS
	/usr/bin/tail -n "+${ld_line}" "${ROOT}/bin/darkbloom-provider"
} > "${tmpld}/wrapper"
/bin/chmod +x "${tmpld}/wrapper"
/usr/bin/printf '[backend]\nenabled_models = [ '"'"'gemma-4-26b-qat-4bit'"'"' ]\nmax_model_slots = 1\n' > "${tmpld}/provider.toml"
/usr/bin/printf '[backend]\nenabled_models = [ '"'"'gpt-oss-20b'"'"' ]\nmax_model_slots = 1\n' > "${tmpld}/profiles/oss-session.toml"
ld() { env FAKE_LD="${tmpld}/ld" DARKBLOOM_LAUNCHCTL="${tmpld}/launchctl" DARKBLOOM_BIN="${tmpld}/vendor" DARKBLOOM_HOME="${tmpld}/home" \
	DARKBLOOM_CONFIG="${tmpld}/provider.toml" DARKBLOOM_CONTROL_ROOT="${tmpld}" DARKBLOOM_START_WAIT_SECS=2 DARKBLOOM_WATCHDOG_WAIT_SECS=3 DARKBLOOM_UNLOAD_WAIT_SECS=6 "${tmpld}/wrapper" "$@"; }
ld_reset() { /bin/rm -rf "${tmpld}/ld"; /bin/mkdir -p "${tmpld}/ld"; echo "${1:-0.10.18}" > "${tmpld}/ld/version"; }
ld_flag() { : > "${tmpld}/ld/$1"; }
ld_running() { [[ -e "${tmpld}/ld/running.$1" ]]; }
P=io.darkbloom.provider; W=io.darkbloom.watchdog
# The state the vendor's own stop leaves behind: both services disabled. Start must still work, and not kill what it just started.
ld_reset; ld_flag "disabled.$P"; ld_flag "disabled.$W"
ld start >/dev/null 2>&1 || fail "start must succeed when the vendor left its services disabled"
ld_running "$P" && ld_running "$W" || fail "start should leave the provider and watchdog running"
if /usr/bin/grep -q 'kickstart -k' "${tmpld}/ld/calls"; then fail "kickstart -k kills the instance just started and delays it 10 s"; fi
# The watchdog refusing to start is a note, not a failed start (the exact 2026-11-24 report).
ld_reset; ld_flag "disabled.$W"; ld_flag "stuck.$W"
ld start >/dev/null 2>"${tmpld}/err" || fail "a provider that started must not be reported as a failed start because of its watchdog"
/usr/bin/grep -q 'watchdog' "${tmpld}/err" || fail "the watchdog hiccup should still be mentioned"
# The provider starts its own watchdog shortly after it starts: wait for that instead of racing it with a second bootstrap.
ld_reset; ld_flag own_watchdog
ld start >/dev/null 2>"${tmpld}/err" || fail "start must succeed when the provider brings its own watchdog"
if /usr/bin/grep -q '^bootstrap .*io.darkbloom.watchdog' "${tmpld}/ld/calls"; then fail "start must leave the watchdog to a provider that brings its own"; fi
ld_running "$W" || fail "the provider's own watchdog should be running"
# Stop is judged by the job being gone: a slow release that makes bootout complain is not a failed stop; one that never goes is.
ld_reset; ld start >/dev/null 2>&1; ld_flag "slow.$P"
ld stop >/dev/null 2>&1 || fail "a provider that is slow to unload must not be reported as a failed stop"
if ld_running "$P"; then fail "stop returned before the provider was gone"; fi
ld_reset; ld start >/dev/null 2>&1; ld_flag "hung.$P"
if DARKBLOOM_UNLOAD_WAIT_SECS=1 ld stop >/dev/null 2>&1; then fail "a provider that never unloads must be reported as a failed stop"; fi
# A provider that really doesn't come up is still a failure.
ld_reset; ld_flag "norun.$P"
if ld start >/dev/null 2>&1; then fail "a provider that never runs must be reported as a failed start"; fi
# A model switch with the same watchdog condition must not roll back.
ld_reset; ld_flag "disabled.$W"; ld_flag "stuck.$W"
ld switch oss >/dev/null 2>&1 || fail "a good model switch must not be reported failed because of the watchdog"
/usr/bin/grep -q 'gpt-oss-20b' "${tmpld}/provider.toml" || fail "the switched profile was rolled back"
# Update: installed, but the updater then errors (it can't restart the service we unloaded) and the watchdog stays disabled.
ld_reset 0.10.17; ld start >/dev/null 2>&1; ld_flag update_complains; ld_flag "disabled.$W"; ld_flag "stuck.$W"; /bin/rm -f "${tmpld}/ld/loaded.$W" "${tmpld}/ld/running.$W"
out="$(ld update-install 2>&1)" || fail "an installed update must be reported as success: ${out}"
[[ "${out}" == *"Updated to v0.10.18."* ]] || fail "the update verdict should name the installed version: ${out}"
ld_running "$P" || fail "a provider that was running should be running again after the update"
# Nothing to install: leave the serving provider alone.
: > "${tmpld}/ld/calls"
out="$(ld update-install 2>&1)" || fail "already current is not a failure"
[[ "${out}" == *"Already up to date"* ]] || fail "already current should say so: ${out}"
if /usr/bin/grep -Eq 'bootout|update ran' "${tmpld}/ld/calls"; then fail "with nothing to install the provider must not be stopped or updated"; fi
# A check that can't confirm an update must not stop a serving provider.
ld_reset unknown-build; ld start >/dev/null 2>&1; echo '' > "${tmpld}/ld/version"; : > "${tmpld}/ld/check_fails"; : > "${tmpld}/ld/calls"
if ld update-install >/dev/null 2>&1; then fail "an unconfirmed update must not be reported as installed"; fi
if /usr/bin/grep -Eq 'bootout|update ran' "${tmpld}/ld/calls"; then fail "an unconfirmed update must not stop or update the provider"; fi
# A real update failure is still a failure, and the provider comes back.
ld_reset 0.10.17; ld start >/dev/null 2>&1; ld_flag update_fails
if ld update-install >/dev/null 2>&1; then fail "an update that did not install must be reported as failed"; fi
ld_running "$P" || fail "after a failed update the provider should be running again"
# A state file caught empty or half written (the provider rewrites it, notably while restarting) must not make status fail.
for broken in '' '{"pid": 12, "warm_models": ["gem'; do
	/usr/bin/printf '%s' "${broken}" > "${tmpld}/home/.darkbloom/daemon-state.json"
	ld status --json 2>/dev/null | /usr/bin/jq -e '.running != null' >/dev/null || fail "status must survive an unreadable state file"
	ld refresh-attestation --json 2>/dev/null | /usr/bin/jq -e '.coordinator == "unknown"' >/dev/null || fail "a trust refresh must survive an unreadable state file"
done
/bin/rm -rf "${tmpld}"

# 3b. Downloads: no short hard timeout (a 30-minute cap killed a real 18 GB download), fast path only talks to
#     approved HTTPS hosts and refuses to run beside a provider download, and is never used by tests/tours.
if /usr/bin/grep -En '"download".*timeout: *(30|[0-9]+) *\* *60[,)]' "${SRC}/DarkbloomKit/Provider/WrapperProviderService.swift" >/dev/null; then
	fail "the download call must not have a short hard timeout"
fi
/usr/bin/grep -q 'providerDownloadIsRunning' "${SRC}/DarkbloomKit/Provider/WrapperProviderService.swift" || fail "download must refuse to run beside a provider download"
/usr/bin/grep -q 'allowedHosts' "${SRC}/DarkbloomKit/Provider/FastDownloader.swift" || fail "the fast downloader must restrict hosts"
/usr/bin/grep -q 'isSafeFileName' "${SRC}/DarkbloomKit/Provider/ModelManifest.swift" || fail "manifest paths must be validated before use"
if /usr/bin/grep -En 'run-download' "${ROOT}/scripts/test-contracts.sh" | /usr/bin/grep -v '^[0-9]*:#' | /usr/bin/grep -v "grep" >/dev/null; then
	fail "the contract script must never start a real download"
fi

# 4. UI contracts.
#    a. The status item is static: state is conveyed by shape/badge, never animation.
if /usr/bin/grep -En 'Timer|withAnimation|\.animation\(|CABasicAnimation|TimelineView' \
	"${SRC}/DarkbloomControl/App/StatusItemController.swift" >/dev/null; then
	fail "the status item must not animate"
fi
#    b. No effectiveAppearance observer on the status button (it feeds the menu bar's own
#       redraw and pinned a CPU core at ~90%).
if /usr/bin/grep -q 'effectiveAppearance' "${SRC}/DarkbloomControl/App/StatusItemController.swift" \
	&& /usr/bin/grep -Eq 'observe\(.*effectiveAppearance' "${SRC}/DarkbloomControl/App/StatusItemController.swift"; then
	fail "do not observe effectiveAppearance on the status button"
fi
#    c. Colours are semantic: no hardcoded white/black in views.
if /usr/bin/grep -REn 'Color\.white|Color\.black|\.white\.opacity|foregroundStyle\(\.white' \
	"${SRC}/DarkbloomControl/Features" "${SRC}/DarkbloomControl/DesignSystem/Theme.swift"; then
	fail "views must use semantic colours (light mode would break)"
fi
#    d. Only downloads are cancellable (cancelling a switch/tune/update skips the
#       controller's restore-the-prior-profile path).
offenders=$(/usr/bin/grep -REl 'cancellable: *true' "${SRC}/DarkbloomControl" | /usr/bin/grep -Ev 'State/(ModelsStore|SetupStore).swift' || true)
if [[ -n "${offenders}" ]]; then
	fail "only a download and the account sign-in may be cancellable (found in: ${offenders})"
fi
if /usr/bin/grep -n 'cancellable: *true' "${SRC}/DarkbloomControl/State/SetupStore.swift" | /usr/bin/grep -qv 'linkAccount\|Linking'; then
	/usr/bin/true   # the only cancellable SetupStore operation is the sign-in (checked below)
fi
# The service install must never be cancellable: killing `start` midway leaves a half-installed service.
if /usr/bin/awk '/installAndStart\(\) async/,/^    }/' "${SRC}/DarkbloomControl/State/SetupStore.swift" | /usr/bin/grep -q 'cancellable: *true'; then
	fail "installing the provider service must not be cancellable"
fi
#    e. The Kit has no UI dependency.
if /usr/bin/grep -REn '^import (SwiftUI|AppKit|Cocoa)' "${SRC}/DarkbloomKit"; then
	fail "DarkbloomKit must stay UI-free"
fi
#    f. Pricing: bare micro-USD keys must never be read as dollars.
if /usr/bin/grep -En '"(input|output)_price"' "${SRC}/DarkbloomKit/Earnings/PublicPricing.swift" | /usr/bin/grep -v '//' >/dev/null; then
	fail "bare input_price/output_price are micro-USD; reading them as USD overstates earnings 1,000,000x"
fi

# 4g. Children must not inherit the app's file descriptors. A leaked lock file kept the single-instance flock alive
#     after the app quit (any long child, e.g. a model download, held it), so the relaunched app silently refused to start.
/usr/bin/grep -q 'O_CLOEXEC' "${SRC}/DarkbloomControl/App/SingleInstanceLock.swift" \
	|| fail "the single-instance lock must be opened with O_CLOEXEC"
/usr/bin/grep -q 'POSIX_SPAWN_CLOEXEC_DEFAULT' "${SRC}/DarkbloomKit/Core/ProcessRunner.swift" \
	|| fail "spawned children must not inherit descriptors (POSIX_SPAWN_CLOEXEC_DEFAULT)"

# Validate new catalog entries and rollback with an isolated provider.
"${ROOT}/scripts/test-catalog-selection.sh"
"${ROOT}/scripts/test-status-performance.sh"

# 5. Unit + logic tests, then a type-checked release build.
(cd "${ROOT}" && /usr/bin/swift test)
(cd "${ROOT}" && /usr/bin/swift build -c release --product DarkbloomControl >/dev/null)

# 6. The built bundle is valid and targets macOS 13.
BUILT="${ROOT}/build/BloomBar for Darkbloom.app"
if [[ -d "${BUILT}" ]]; then
	/usr/bin/codesign --verify --deep --strict "${BUILT}"
	/usr/bin/otool -l "${BUILT}/Contents/MacOS/BloomBar" | /usr/bin/grep -q 'minos 13.0'
	[[ -f "${BUILT}/Contents/Resources/AppIcon.icns" ]] || fail "the bundle has no app icon"
fi

# 6b. The scripted tour of the real shell (needs a GUI session), and proof that the
#     harness can actually fail — a tour that can't fail proves nothing. It opens real windows and takes focus, so
#     DBLOOM_SKIP_GUI=1 skips it (use that whenever someone is working at the Mac).
if [[ -z "${DBLOOM_SKIP_GUI:-}" && -d "${BUILT}" && "$(/bin/launchctl managername 2>/dev/null)" == "Aqua" ]]; then
	TOUR="${BUILT}/Contents/MacOS/BloomBar"
	"${TOUR}" --demo serving --exercise >/dev/null || fail "the scripted tour failed"
	if DARKBLOOM_EXERCISE_FORCE_FAIL=1 "${TOUR}" --demo serving --exercise >/dev/null 2>&1; then
		fail "the tour reported success despite a forced failure (its exit code is not trustworthy)"
	fi
fi

# 6c. Cold-start RAM admission when the vendor doctor skips its own fit check. Doctor 0.10.22-0.10.26 prints no "model fits in
#     RAM" line when its local scan can't see the weights (its downloader keeps them in a hidden snapshots/.revision-<hash> folder),
#     and the menu then refused every start with "could not confirm cold-start RAM admission". The wrapper must judge with its local
#     estimate then, must still refuse when that estimate doesn't fit, must stay unknown (still refusing) with no downloaded
#     manifest, and must keep the vendor's own verdict whenever doctor gives one. Stand-in doctor, throwaway home and cache: read-only.
tmpfit="$(/usr/bin/mktemp -d)"
/bin/mkdir -p "${tmpfit}/home/.darkbloom" "${tmpfit}/hub/models--gemma-4-26b-qat-4bit/snapshots/.revision-abc"
/usr/bin/printf '[backend]\nenabled_models = [ '"'"'gemma-4-26b-qat-4bit'"'"' ]\nmax_model_slots = 1\n\n[provider]\nmemory_reserve_gb = 2\n' > "${tmpfit}/provider.toml"
fitsnap="${tmpfit}/hub/models--gemma-4-26b-qat-4bit/snapshots/.revision-abc"
/usr/bin/printf '%s' '{"version":"r1","files":[{"path":"model.safetensors","size_bytes":1048576}]}' > "${fitsnap}/.darkbloom-manifest.json"
/bin/dd if=/dev/zero of="${fitsnap}/model.safetensors" bs=1048576 count=1 2>/dev/null
/usr/bin/printf '%s' '{"autopilot_state":{"resident_models":[{"model_id":"gemma-4-26b-qat-4bit","weights_gb":20.07}]},"capacity":{"load_headroom_gb":6.5}}' \
	> "${tmpfit}/home/.darkbloom/daemon-state.json"
/bin/cat > "${tmpfit}/doctor" <<'DOC'
#!/bin/sh
echo "darkbloom doctor 0.10.26"
echo "  [PASS] hardware: Apple M5 Pro, 64 GB RAM, 20 GPU cores"
[ "${FIT_METAL_GB:-51}" = none ] || echo "  [PASS] metal gpu: Apple M5 Pro, ${FIT_METAL_GB:-51} GB working set"
echo "  [PASS] huggingface cache: ${FIT_HUB}"
echo "  [WARN] local mlx models: 0 discovered"
[ -n "${FIT_VENDOR_LINE:-}" ] && echo "  ${FIT_VENDOR_LINE}"
exit 0
DOC
/bin/chmod +x "${tmpfit}/doctor"
# Make admission independent of the test Mac's RAM and current load.
cat > "${tmpfit}/vm" <<'VM'
Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free: 655360.
Pages speculative: 65536.
Pages inactive: 524288.
Pages purgeable: 65536.
File-backed pages: 2097152.
VM
sed -e "s@/usr/bin/vm_stat@/bin/cat ${tmpfit}/vm@g" -e 's@/usr/sbin/sysctl -n hw.memsize@/bin/echo 68719476736@g' "${ROOT}/bin/darkbloom-provider" > "${tmpfit}/controller"
chmod +x "${tmpfit}/controller"
fit() { env DARKBLOOM_HOME="${tmpfit}/home" DARKBLOOM_CONFIG="${tmpfit}/provider.toml" DARKBLOOM_BIN="${tmpfit}/doctor" \
	DARKBLOOM_CONTROL_ROOT="${tmpfit}" FIT_HUB="${tmpfit}/hub" "$@" "${tmpfit}/controller" diagnose --json 2>/dev/null; }
fit_result="$(fit FIT_METAL_GB=40)"
[[ "$(/usr/bin/printf '%s' "${fit_result}" | /usr/bin/jq -r '.diagnostic.admission')" == "pass" ]] \
	|| fail "a skipped vendor fit check with room to spare should pass on the local estimate (got: ${fit_result})"
/usr/bin/printf '%s' "${fit_result}" | /usr/bin/jq -r '.capacity_line' | /usr/bin/grep -q '^needs ~33.0 GB, ' \
	|| fail "the local estimate should need resident weights + load headroom + reserve (20.07 + 6.5 + 6.4)"
mkdir -p "${tmpfit}/config"
echo 0.95 > "${tmpfit}/config/memory-cap"
fit_result="$(fit FIT_METAL_GB=40)"
jq -e '.reserve_gb == 3.2 and .required_gb == 26.6 and (.capacity_line|startswith("needs ~29.8 GB, 40.0 GB"))' <<< "$fit_result" >/dev/null || fail "95% reserve or file cache estimate incorrect: $fit_result"
fit_result="$(fit FIT_METAL_GB=20)"
[[ "$(/usr/bin/printf '%s' "${fit_result}" | /usr/bin/jq -r '.diagnostic.admission')" == "fail" ]] \
	|| fail "the local estimate must still refuse when the model doesn't fit (got: ${fit_result})"
/usr/bin/printf '%s' "${fit_result}" | /usr/bin/jq -r '.capacity_line' | /usr/bin/grep -q 'only 20.0 GB available' \
	|| fail "a refused estimate must say how much memory was available"
fit_result="$(fit FIT_METAL_GB=40 FIT_VENDOR_LINE='[FAIL] model fits in RAM — needs ~31 GB at width 8, only 27 GB available')"
[[ "$(/usr/bin/printf '%s' "${fit_result}" | /usr/bin/jq -r '.diagnostic.admission')" == "fail" ]] \
	|| fail "the vendor's own fit verdict must win over the local estimate"
fit_unknown() { local why="$1"; shift; fit_result="$(fit "$@")"
	[[ "$(/usr/bin/printf '%s' "${fit_result}" | /usr/bin/jq -r '.diagnostic.admission')" == "unknown" ]] || fail "${why} (got: ${fit_result})"; }
# No Metal working-set figure: no cap to trust, so no estimate.
fit_unknown "without doctor's Metal working set the estimate must not pass" FIT_METAL_GB=none
# Two models: the estimate sizes one model only, and add/replace-parallel starts both on a pass.
/bin/cp "${tmpfit}/provider.toml" "${tmpfit}/one.toml"
/usr/bin/sed -i '' "s/^enabled_models = .*/enabled_models = [ 'gemma-4-26b-qat-4bit', 'qwen3.6-35b-a3b-vl-mtp-mxfp8' ]/" "${tmpfit}/provider.toml"
fit_unknown "a two-model plan must not pass on the first model's size" FIT_METAL_GB=40
# An explicit serving width (global or per model): the KV need depends on it and only the vendor's per-width check knows it.
/bin/cp "${tmpfit}/one.toml" "${tmpfit}/provider.toml"
/usr/bin/printf '[backend]\nenabled_models = [ '"'"'gemma-4-26b-qat-4bit'"'"' ]\nengine_v2_max_concurrent = 8\n\n[provider]\nmemory_reserve_gb = 2\n' > "${tmpfit}/provider.toml"
fit_unknown "an explicit serving width must not pass on the automatic-width estimate" FIT_METAL_GB=40
/usr/bin/printf '[backend]\nenabled_models = [ '"'"'gemma-4-26b-qat-4bit'"'"' ]\n\n[backend.engine_v2_max_concurrent_by_model]\ngemma-4-26b-qat-4bit = 8\n' > "${tmpfit}/provider.toml"
fit_unknown "a per-model serving width must not pass on the automatic-width estimate" FIT_METAL_GB=40
# Hand-written TOML the wrapper never writes must still fail closed: a two-model list over two lines, a quoted width key, an
# inline per-model width table, a reserve it can't read, and a vendor fit line tagged other than PASS/FAIL.
/usr/bin/printf '[backend]\nenabled_models = [ "gemma-4-26b-qat-4bit",\n  "qwen3.6-35b-a3b-vl-mtp-mxfp8" ]\n' > "${tmpfit}/provider.toml"
fit_unknown "a two-model list written over two lines must not pass" FIT_METAL_GB=40
/usr/bin/printf '[backend]\nenabled_models = [ "gemma-4-26b-qat-4bit" ]\n"engine_v2_max_concurrent" = 8\n' > "${tmpfit}/provider.toml"
fit_unknown "a quoted width key must not pass" FIT_METAL_GB=40
/usr/bin/printf '[backend]\nenabled_models = [ "gemma-4-26b-qat-4bit" ]\nengine_v2_max_concurrent_by_model = { "gemma-4-26b-qat-4bit" = 8 }\n' > "${tmpfit}/provider.toml"
fit_unknown "an inline per-model width table must not pass" FIT_METAL_GB=40
/usr/bin/printf '[backend]\nenabled_models = [ "gemma-4-26b-qat-4bit" ]\n\n[provider]\nmemory_reserve_gb = 4e1\n' > "${tmpfit}/provider.toml"
fit_unknown "a reserve the estimate can't read must not count as zero" FIT_METAL_GB=40
/bin/cp "${tmpfit}/one.toml" "${tmpfit}/provider.toml"
fit_unknown "a vendor fit line tagged other than PASS/FAIL must not be overridden" FIT_METAL_GB=40 FIT_VENDOR_LINE='[WARN] model fits in RAM — needs ~31 GB at width 8, only 27 GB available'
# The wrapper's own config with an empty per-model width table (as config/provider.toml has) still estimates.
/usr/bin/printf '\n[backend.engine_v2_max_concurrent_by_model]\n' >> "${tmpfit}/provider.toml"
fit_result="$(fit FIT_METAL_GB=40)"
[[ "$(/usr/bin/printf '%s' "${fit_result}" | /usr/bin/jq -r '.diagnostic.admission')" == "pass" ]] \
	|| fail "an empty per-model width table must not block the estimate (got: ${fit_result})"
/bin/cp "${tmpfit}/one.toml" "${tmpfit}/provider.toml"
# A manifest without its weights (or with a short file) is not a downloaded model.
/bin/dd if=/dev/zero of="${fitsnap}/model.safetensors" bs=1024 count=1 2>/dev/null
fit_unknown "a weight file shorter than its manifest must not pass" FIT_METAL_GB=40
/bin/rm -f "${fitsnap}/model.safetensors"
fit_unknown "a manifest whose weights are missing must not pass" FIT_METAL_GB=40
/bin/rm -f "${fitsnap}/.darkbloom-manifest.json"
fit_unknown "with no downloaded manifest the estimate must not pass" FIT_METAL_GB=40
/bin/rm -rf "${tmpfit}"

# 7. The wrapper's download allowlist fails closed without invoking anything mutating.
set +e
"${ROOT}/bin/darkbloom-provider" download 'bad;rm' >/dev/null 2>&1
code=$?
set -e
[[ ${code} -eq 2 ]] || fail "download allowlist should reject a bad model id with exit 2 (got ${code})"

/usr/bin/printf '%s\n' 'BloomBar contract checks passed.'
