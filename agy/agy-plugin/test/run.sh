#!/bin/sh
# The converter's acceptance test: a real agy transcript, trimmed to a step of every kind, and the
# turns file it must produce.
#
#   sh <plugin>/test/run.sh
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT INT TERM

"$HERE/../convert" "$HERE/session.jsonl" "$out/got.funes.jsonl"
if ! diff -u "$HERE/expected.funes.jsonl" "$out/got.funes.jsonl"; then
    echo "agy converter: output changed — see the diff above" >&2
    exit 1
fi
if [ "$out/got.funes.jsonl" -nt "$HERE/session.jsonl" ] || [ "$out/got.funes.jsonl" -ot "$HERE/session.jsonl" ]; then
    echo "agy converter: the turns file does not carry the transcript's own time" >&2
    exit 1
fi

# Objects keyed `__type` in a call's arguments, a tool's output and a step: every turn kept, keys in
# their order. convert.ps1, whose JSON reader takes that key for a type to make, checks itself
# against the same turns.
"$HERE/../convert" "$HERE/reserved.jsonl" "$out/reserved.funes.jsonl"
if ! diff -u "$HERE/reserved.funes.jsonl" "$out/reserved.funes.jsonl"; then
    echo "agy converter: a __type key changed the turns — see the diff above" >&2
    exit 1
fi

# Where agy keeps it, a transcript is its conversation's: the directory names the session. The
# working directory is the one given.
logs="$out/brain/conv-1/.system_generated/logs"
mkdir -p "$logs"
cp "$HERE/session.jsonl" "$logs/transcript_full.jsonl"
got=$("$HERE/../convert" --cwd /work/app "$logs/transcript_full.jsonl" | head -n 1 | jq -r '"\(.session_id) \(.turn_uuid) \(.cwd)"')
if [ "$got" != "conv-1 conv-1-0 /work/app" ]; then
    echo "agy converter: a transcript agy keeps opens on $got, not on conv-1 conv-1-0 /work/app" >&2
    exit 1
fi

# Who wrote each step of `attribution.jsonl`, named by its step: one of every kind agy writes, an
# output left blank, which still answers its call, an output no call waits for, and a step of a kind
# the converter does not know.
cat >"$out/want" <<'EOF'
0 user text
1 assistant thinking,text,tool_use:run_command,tool_use:read_file,tool_use:search_web
2 tool tool_result:run_command
4 tool tool_result:search_web
5 system text
6 tool tool_result
7 system text
8 system text
9 system text
10 user text
EOF
"$HERE/../convert" "$HERE/attribution.jsonl" \
    | jq -r '[(.turn_uuid | ltrimstr("attribution-")), .role, (.blocks | map(.block_type + (if .tool_name then ":" + .tool_name else "" end)) | join(","))] | join(" ")' \
    >"$out/got"
if ! diff -u "$out/want" "$out/got"; then
    echo "agy converter: a turn has the wrong role or block type, see the diff above" >&2
    exit 1
fi

# A server restart where the old and new processes reuse `step_index` and interleave batches:
# repeated indices take `-2`, `-3`, a blank step neither takes `-1` nor leaves its call waiting,
# and interleaved responses keep their own calls' names.
cat >"$out/restart.jsonl" <<'EOF'
{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-02T10:00:00Z","content":"hi"}
{"step_index":1,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-12-02T10:00:01Z","content":"server restarted"}
{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-02T10:00:01Z","tool_calls":[{"name":"run_command","args":{}},{"name":"read_file","args":{}}]}
{"step_index":2,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-12-02T10:00:02Z","content":"cmd out"}
{"step_index":10,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-02T10:00:03Z","tool_calls":[{"name":"run_command","args":{}},{"name":"run_command","args":{}}]}
{"step_index":20,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-02T10:00:04Z","tool_calls":[{"name":"update_focus","args":{}},{"name":"read_file","args":{}}]}
{"step_index":21,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-12-02T10:00:05Z","content":"ok"}
{"step_index":11,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-12-02T10:00:06Z","content":"task-11"}
{"step_index":12,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-12-02T10:00:06Z","content":""}
{"step_index":12,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-12-02T10:00:07Z","content":"restarted 12"}
{"step_index":1,"source":"SYSTEM","type":"CHECKPOINT","status":"DONE","created_at":"2026-12-02T10:00:08Z","content":"third at 1"}
EOF
cat >"$out/want-restart" <<'EOF'
0 0 user text
1 1 system text
2 1-2 assistant tool_use:run_command,tool_use:read_file
3 2 tool tool_result:run_command
4 10 assistant tool_use:run_command,tool_use:run_command
5 20 assistant tool_use:update_focus,tool_use:read_file
6 21 tool tool_result:update_focus
7 11 tool tool_result:run_command
8 12 tool tool_result
9 1-3 system text
EOF
"$HERE/../convert" "$out/restart.jsonl" \
    | jq -r '[(.seq | tostring), (.turn_uuid | ltrimstr("restart-")), .role, (.blocks | map(.block_type + (if .tool_name then ":" + .tool_name else "" end)) | join(","))] | join(" ")' \
    >"$out/got-restart"
if ! diff -u "$out/want-restart" "$out/got-restart"; then
    echo "agy converter: repeated or interleaved steps were misattributed, see the diff above" >&2
    exit 1
fi
echo "agy converter: ok"
