#!/bin/sh
# The per-turn hook converts the transcript its payload names, then every transcript changed since
# the hook last ran (the sessions whose own hook never fired), and a boundary converts before it
# publishes. Drives the worker half of funes-index.sh against a fake agy home, with a `funes` that
# only records what it is asked, so the conversion alone is under test.
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
BUNDLE=$(CDPATH= cd -- "$HERE/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT INT TERM
fail() {
    echo "agy hooks: $*" >&2
    exit 1
}

export HOME="$tmp/home"
mkdir -p "$HOME/.funes/agents" "$tmp/bin"
cat >"$tmp/bin/funes" <<'FAKE'
#!/bin/sh
printf '%s: %s\n' "${HF_HUB_USER_AGENT_ORIGIN:-}" "$*" >>"$FUNES_TEST_CLI_LOG"
# An index finds the memory busy, as funes reports it, while the test says so.
[ "$1" != index ] || [ ! -e "$FUNES_TEST_CLI_LOG.busy" ] || exit 75
FAKE
cat >"$tmp/bin/agy" <<'FAKE'
#!/bin/sh
[ "$*" = --version ] && echo 1.5.22
FAKE
chmod +x "$tmp/bin/funes" "$tmp/bin/agy"
export PATH="$tmp/bin:/usr/bin:/bin"
export FUNES_TEST_CLI_LOG="$tmp/cli.log"
# The origin comes from the scripts, not from whoever ran the test.
unset HF_HUB_USER_AGENT_ORIGIN
# All three Antigravity surfaces share one state directory, outside the copy of the plugin they run:
# `PLUGIN_DATA` is per surface and is ignored.
unset PLUGIN_DATA
data="$HOME/.gemini/antigravity-cli/plugin_data/funes"

# Installed with a memory bound: the `spool` record and the memory `setup add` writes beside the
# scripts.
cp -R "$BUNDLE" "$HOME/.funes/agents/agy"
plugin="$HOME/.funes/agents/agy/agy-plugin"
scripts="$plugin/scripts"
spool="$tmp/spool"
mkdir -p "$spool"
printf '%s\n' "$spool" >"$scripts/spool"
printf 'acme/kb\n' >"$scripts/memory"
brain="$HOME/.gemini/antigravity-cli/brain"
fixture="$BUNDLE/agy-plugin/test/session.jsonl"

# The converter, wrapped so a test can act on one session as the hook converts it:
# - `$ctl/<id>.fail` fails its conversion.
# - `$ctl/<id>.hold` holds its conversion until the file is removed, and `<id>.held` says it
#   started.
# - the lines of `$ctl/<id>.late` are appended to the transcript once its conversion is done, as a
#   session writes on while the hook reads.
ctl="$tmp/ctl"
mkdir -p "$ctl"
mv "$plugin/convert" "$plugin/convert.real"
cat >"$plugin/convert" <<WRAP
#!/bin/sh
out=
for arg; do src=\$out; out=\$arg; done
sid=\${out##*/}
sid=\${sid%.funes.jsonl}
[ ! -e "$ctl/\$sid.fail" ] || exit 1
if [ -e "$ctl/\$sid.hold" ]; then
    : >"$ctl/\$sid.held"
    while [ -e "$ctl/\$sid.hold" ]; do sleep 0.1; done
fi
sh "$plugin/convert.real" "\$@" || exit
if [ -e "$ctl/\$sid.late" ]; then
    sleep 2
    cat "$ctl/\$sid.late" >>"\$src"
    rm "$ctl/\$sid.late"
fi
WRAP
chmod +x "$plugin/convert"

# The transcript of the conversation `$1`, written now: `cp` would keep the fixture's stamp, and the
# sweep goes by stamps.
logs() { printf '%s/%s/.system_generated/logs\n' "$brain" "$1"; }
transcript() {
    mkdir -p "$(logs "$1")"
    cat "$fixture" >"$(logs "$1")/transcript_full.jsonl"
}
# The payload agy hands a hook of the conversation `$1`, which runs in /work/<id>.
payload() {
    printf '{"conversationId":"%s","transcriptPath":"%s/transcript_full.jsonl","cwd":"/work/%s","hookEventName":"Stop"}' \
        "$1" "$(logs "$1")" "$1"
}
# The worker half, as the foreground half runs it: the payload's file, then `--publish` at a
# boundary. The payload names `conv-a` unless told another. The worker takes the file with it.
fire() {
    payload "${2:-conv-a}" >"$tmp/payload"
    sh "$scripts/funes-index.sh" --worker "$tmp/payload" "${1:-}"
    [ ! -e "$tmp/payload" ] || fail "the worker left the payload's file"
}
# Filesystems stamp to the second at worst, and `find -newer` compares stamps.
tick() { sleep 2; }
# A worker in the background, its payload naming the conversation `$1`.
fire_in_background() {
    payload "$1" >"$tmp/payload-$1"
    sh "$scripts/funes-index.sh" --worker "$tmp/payload-$1" &
}
# Wait for a file a background worker creates, as long as a conversion could take.
await() {
    for _ in $(seq 1 100); do
        [ -e "$1" ] && return 0
        sleep 0.1
    done
    fail "$2"
}
cwd_of() { jq -r .cwd "$spool/$1.funes.jsonl" | sort -u; }

# The plugin as installed: every run below must leave it as it is.
: >"$tmp/installed"

# Two sessions written after the install: the hook fires for one of them only. The session the
# payload names runs where the payload says, and the other where no hook said yet.
tick
transcript conv-a
transcript conv-b
fire
[ -f "$spool/conv-a.funes.jsonl" ] || fail "the transcript the payload named was not converted"
[ -f "$spool/conv-b.funes.jsonl" ] || fail "the transcript whose hook never fired was not converted"
[ "$(cwd_of conv-a)" = /work/conv-a ] || fail "the session the payload named lost its working directory: $(cwd_of conv-a)"
[ "$(cwd_of conv-b)" = null ] || fail "a session no hook named took a working directory: $(cwd_of conv-b)"
[ -f "$data/converted" ] || fail "the sweep left no mark"

# A third, written after that run. The second, drained by funes meanwhile, is not re-emitted. The
# first, written on since its hook and swept by the hook of the third, keeps where it runs.
tick
transcript conv-c
transcript conv-a
rm "$spool/conv-a.funes.jsonl" "$spool/conv-b.funes.jsonl"
fire "" conv-c
[ -f "$spool/conv-c.funes.jsonl" ] || fail "a transcript written since the last sweep was not converted"
[ ! -e "$spool/conv-b.funes.jsonl" ] || fail "a transcript unchanged since the last sweep was converted again"
[ "$(cwd_of conv-a)" = /work/conv-a ] || fail "a session swept by another's hook lost its working directory: $(cwd_of conv-a)"

# A payload naming the compact copy agy keeps beside the transcript converts the full one, written
# before the last sweep, so this run's sweep leaves it alone.
transcript conv-k
head -n 1 "$fixture" >"$(logs conv-k)/transcript.jsonl"
touch -t 202001010000 "$(logs conv-k)/transcript_full.jsonl"
printf '{"conversationId":"conv-k","transcriptPath":"%s/transcript.jsonl"}' "$(logs conv-k)" >"$tmp/payload"
sh "$scripts/funes-index.sh" --worker "$tmp/payload"
[ "$(wc -l <"$spool/conv-k.funes.jsonl")" -eq 14 ] || fail "the compact copy the payload named was not read as the full transcript"

# A boundary: what was written since is converted first, then the index and the push to the
# memory recorded beside the scripts. Of the turns before it, the first had no push behind it and
# pushed after its index, and the others indexed alone.
tick
transcript conv-d
fire --publish
[ -f "$spool/conv-d.funes.jsonl" ] || fail "the boundary did not convert before publishing"
i="funes; agent/agy; agent_version/1.5.22: index --harness agy"
p="funes; agent/agy; agent_version/1.5.22: push acme/kb"
[ "$(cat "$FUNES_TEST_CLI_LOG")" = "$i
$p
$i
$i
$i
$p" ] || fail "funes was asked:
$(cat "$FUNES_TEST_CLI_LOG")"

# A session can stop without a next one starting on this host, so a turn pushes too, once the last
# push is an hour old: not right after the boundary's push, then at the turn after that push has
# aged, which leaves the next turn to index alone.
: >"$FUNES_TEST_CLI_LOG"
fire
touch -t 202001010000 "$data/pushed"
fire
fire
[ "$(cat "$FUNES_TEST_CLI_LOG")" = "$i
$i
$p
$i" ] || fail "funes was asked, turn after turn:
$(cat "$FUNES_TEST_CLI_LOG")"

# A turn whose index fails does not push, even when a push is due: it would miss that turn. The
# stamp stays as it was, so the next turn that indexes pushes.
: >"$FUNES_TEST_CLI_LOG"
touch -t 202001010000 "$data/pushed"
: >"$FUNES_TEST_CLI_LOG.busy"
fire
rm "$FUNES_TEST_CLI_LOG.busy"
fire
[ "$(cat "$FUNES_TEST_CLI_LOG")" = "$i
$i
$p" ] || fail "funes was asked, around a failed index:
$(cat "$FUNES_TEST_CLI_LOG")"

# A boundary whose index never goes through still pushes what the memory holds, and leaves the
# stamp as it was, so the next turn that indexes pushes what that push missed.
: >"$FUNES_TEST_CLI_LOG"
touch -t 202001010000 "$data/pushed"
: >"$FUNES_TEST_CLI_LOG.busy"
fire --publish
rm "$FUNES_TEST_CLI_LOG.busy"
fire
[ "$(cat "$FUNES_TEST_CLI_LOG")" = "$i
$i
$i
$i
$i
$p
$i
$p" ] || fail "funes was asked, around a boundary's failed index:
$(cat "$FUNES_TEST_CLI_LOG")"

# What a session writes while the hook converts the transcript it named is converted by the next
# sweep.
tick
transcript conv-f
printf '%s\n' '{"step_index":210,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-02T11:20:00Z","content":"<USER_REQUEST>\nlate\n</USER_REQUEST>"}' >"$ctl/conv-f.late"
fire "" conv-f
tick
fire
jq -r '.blocks[].text' "$spool/conv-f.funes.jsonl" | grep -qx late ||
    fail "a turn written while the hook converted its transcript was never converted"

# Two runs side by side: the first holds its sweep, a session is written, and the second stamps its
# mark before the first publishes. The session is newer than the first run's mark, so the second
# run's sweep converts it.
tick
transcript conv-p
: >"$ctl/conv-p.hold"
fire_in_background conv-a
first=$!
await "$ctl/conv-p.held" "the first run never reached its sweep"
tick
transcript conv-q
transcript conv-r
: >"$ctl/conv-r.hold"
tick
fire_in_background conv-r
second=$!
await "$ctl/conv-r.held" "the second run never converted the transcript it named"
rm "$ctl/conv-p.hold"
wait "$first"
rm "$ctl/conv-r.hold"
wait "$second"
[ -f "$spool/conv-q.funes.jsonl" ] ||
    fail "a session written while two runs swept side by side was never converted"

# A conversion that fails leaves the mark where it was, so the next sweep tries the session again,
# and the run leaves no stamp behind.
tick
transcript conv-x
: >"$ctl/conv-x.fail"
fire
[ -z "$(find "$data" -name 'converted.*')" ] || fail "a run left its stamp behind"
rm "$ctl/conv-x.fail"
tick
fire
[ -f "$spool/conv-x.funes.jsonl" ] ||
    fail "a transcript whose conversion failed was never converted again"

# Across Antigravity's surfaces: the desktop app fires the hook with its own `PLUGIN_DATA` and
# `workspacePaths` (no `cwd`), while an IDE session and a CLI session were written since the last
# sweep. All three share one mark and one set of working directories, so the CLI session keeps `/work/conv-a`
# and nothing is written into the app's `PLUGIN_DATA`.
tick
app_logs="$HOME/.gemini/antigravity/brain/conv-app/.system_generated/logs"
ide_logs="$HOME/.gemini/antigravity-ide/brain/conv-ide/.system_generated/logs"
mkdir -p "$app_logs" "$ide_logs"
cat "$fixture" >"$app_logs/transcript_full.jsonl"
cat "$fixture" >"$ide_logs/transcript_full.jsonl"
transcript conv-a
rm -f "$spool/conv-a.funes.jsonl"
printf '{"conversationId":"conv-app","transcriptPath":"%s/transcript_full.jsonl","workspacePaths":["/work/conv-app"],"hookEventName":"SessionStart"}' \
    "$app_logs" >"$tmp/payload"
PLUGIN_DATA="$HOME/.gemini/antigravity/plugin_data/funes" sh "$scripts/funes-index.sh" --worker "$tmp/payload"
[ -f "$spool/conv-app.funes.jsonl" ] || fail "the desktop app's transcript was not converted"
[ "$(cwd_of conv-app)" = /work/conv-app ] || fail "workspacePaths did not supply the working directory: $(cwd_of conv-app)"
[ -f "$spool/conv-ide.funes.jsonl" ] || fail "the IDE's transcript was not swept"
[ "$(cwd_of conv-a)" = /work/conv-a ] || fail "a hook fired from the desktop app clobbered a CLI session's working directory: $(cwd_of conv-a)"
[ ! -e "$HOME/.gemini/antigravity/plugin_data/funes" ] || fail "a hook wrote into the desktop app's PLUGIN_DATA"

# The foreground half, as agy runs the hook: in the plugin's directory, the payload on stdin
# (carrying a message larger than any argument could) handed to a detached worker, and the hook
# answers at once with the empty JSON object agy reads.
tick
transcript conv-e
: >"$FUNES_TEST_CLI_LOG"
: >"$data/funes-sync.log"
out=$(
    {
        printf '{"conversationId":"conv-e","transcriptPath":"%s/transcript_full.jsonl","cwd":"/work/conv-e","lastUserInput":"' "$(logs conv-e)"
        head -c 1100000 /dev/zero | tr '\0' x
        printf '"}'
    } | (cd "$plugin" && sh ./scripts/funes-index.sh)
)
[ "$out" = '{}' ] || fail "the hook answered $out"
for _ in $(seq 1 100); do
    grep -q 'index\[agy\]: ok' "$data/funes-sync.log" 2>/dev/null && break
    sleep 0.1
done
[ -f "$spool/conv-e.funes.jsonl" ] || fail "the detached worker never converted the transcript the hook named"
# The worker's sweep converts that transcript too. Only the payload names its working directory.
[ "$(cwd_of conv-e)" = /work/conv-e ] || fail "the hook did not hand its payload to the worker"
out=$(payload conv-e | (cd "$plugin" && sh ./scripts/funes-index.sh --publish))
[ "$out" = '{}' ] || fail "the publishing hook answered $out"
for _ in $(seq 1 100); do
    grep -q 'push: ok' "$data/funes-sync.log" 2>/dev/null && break
    sleep 0.1
done
[ "$(cat "$FUNES_TEST_CLI_LOG")" = "$i
$i
$p" ] || fail "the detached workers asked:
$(cat "$FUNES_TEST_CLI_LOG")"
# agy runs a copy of the plugin, which a reinstall replaces: no run wrote into it.
[ -z "$(find "$plugin" -newer "$tmp/installed")" ] || fail "a run wrote into the plugin: $(find "$plugin" -newer "$tmp/installed")"
echo "agy hooks: ok"
