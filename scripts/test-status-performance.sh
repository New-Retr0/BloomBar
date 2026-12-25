#!/bin/zsh
# Exercise the lightweight status path with isolated config and launchd state.
set -euo pipefail
root=${0:A:h:h}
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
mkdir -p "$sandbox/.darkbloom"
export DARKBLOOM_HOME="$sandbox" DARKBLOOM_CONFIG="$sandbox/provider.toml" DARKBLOOM_LAUNCHCTL="$sandbox/launchctl"
export DARKBLOOM_SKIP_CAPACITY_LOG=1 DARKBLOOM_CONTROL_ROOT="$sandbox"
mkdir "$sandbox/config"
print 0.95 > "$sandbox/config/memory-cap"
cat > "$DARKBLOOM_LAUNCHCTL" <<'FAKE'
#!/bin/zsh
[[ $1 == print ]] || exit 1
print -r -- "$2" >> "$DARKBLOOM_HOME/queries"
print 'state = running'
print 'pid = 2147483647'
FAKE
chmod +x "$DARKBLOOM_LAUNCHCTL"
print -r -- $'[backend]\nenabled_models = ["vendor/test"]' > "$DARKBLOOM_CONFIG"
file="$sandbox/.darkbloom/daemon-state.json"
report() { "$root/bin/darkbloom-provider" status --json; }

/usr/bin/jq -n '{
    pid: 2147483647, started_at: (now - 120), written_at: now,
    current_model: "vendor/test", warm_models: ["vendor/test"], inference_active: true,
    stats: {requests_served: 23, tokens_generated: 81, prompt_tokens_processed: 92,
            cached_input_tokens: 0, concurrency: 2},
    trust: {status: "online", reason: "one\ntwo\tthree"},
    capacity: {gpu_memory_active_gb: 1.25, gpu_memory_cache_gb: 0.5, total_memory_gb: 32, load_headroom_gb: 5.25}
}' > "$file"
report | /usr/bin/jq -e '
    .state.present and .state.pid_matches and .state.fresh and .ready_to_serve
    and .inference_active and .current_model == "vendor/test" and .pending_models == []
    and .requests_served == 23 and .tokens_generated == 81 and .prompt_tokens == 92
    and .cached_input_tokens == 0 and .concurrency == 2 and .trust_reason == "one\ntwo\tthree"
    and .memory == {gpu_active_gb:1.25, gpu_cache_gb:0.5, total_gb:32, cap_fraction:0.95, load_headroom_gb:5.25}
    and .last_capacity_event == null and .watchdog.running
' >/dev/null
# A single launchd read per job keeps the PID and running flag consistent.
[[ $(wc -l < "$sandbox/queries") -eq 2 ]] || exit 1

print -r -- '{"last_model_load_error":{"message":"line 1\nline 2\tquoted \"x\""},"stats":{}}' > "$file"
report | /usr/bin/jq -e '
    .state.present and .last_model_load_error == "line 1\nline 2\tquoted \"x\""
    and .cached_input_tokens == null and .requests_served == 0 and .warm_models == []
' >/dev/null
for partial in '' '{"pid":' '[]' '{}{}'; do
    print -r -- "$partial" > "$file"
    report | /usr/bin/jq -e '.running and (.state.present | not) and (.ready_to_serve | not)' >/dev/null
done
print 'PASS lightweight provider status, counters, multiline diagnostics and interrupted state writes'
