# Listing Antigravity's transcripts, the plugin's data directory, and the `converted` mark. Sourced:
# it sets GEMINI_DIR, AGY_SURFACES, DATA and MARK, and defines `have_brain`, `session_of` and
# `transcripts`.

# Antigravity keeps everything under ~/.gemini, and no variable moves it: one directory per surface
# — the CLI (`antigravity-cli`), the desktop app (`antigravity`) and the IDE (`antigravity-ide`) —
# while plugins and MCP servers under ~/.gemini/config are shared across all three.
GEMINI_DIR="$HOME/.gemini"
AGY_SURFACES="antigravity-cli antigravity antigravity-ide"

# Where the hooks write (their log, the `converted` mark, the `pushed` stamp, the working directory
# of each session) and where `setup` keeps the memory's rows, never into the plugin: `agy plugin
# install` runs a copy from ~/.gemini/config/plugins/funes that a reinstall replaces whole. All
# three surfaces share this one directory: `PLUGIN_DATA` is per surface and is not read, so a hook
# fired in the app or IDE shares the CLI's mark, push stamp and session working directories rather
# than sweeping another surface's transcripts without them.
DATA="$GEMINI_DIR/antigravity-cli/plugin_data/funes"

# The `converted` mark: every transcript written before its time is converted. A run stamps
# `converted.<pid>` before it reads a transcript, and its stamp becomes the mark only when every
# conversion went through. A transcript written while the run reads is newer than the stamp, so the
# next run converts it.
MARK="$DATA/converted"

# Whether any Antigravity surface has written a `brain` directory yet.
have_brain() {
    for surface in $AGY_SURFACES; do
        [ -d "$GEMINI_DIR/$surface/brain" ] && return 0
    done
    return 1
}

# The conversation a transcript `$1` under a `brain` directory belongs to.
session_of() {
    dir=${1%/.system_generated/logs/transcript_full.jsonl}
    printf '%s\n' "${dir##*/}"
}

# The transcripts across Antigravity's surfaces, one a line, those written after the file `$1` when
# it is given. Beside each, Antigravity keeps a compact copy, `transcript.jsonl`, whose long outputs
# it cuts short.
transcripts() {
    for surface in $AGY_SURFACES; do
        brain="$GEMINI_DIR/$surface/brain"
        [ -d "$brain" ] || continue
        if [ -n "${1:-}" ]; then
            find "$brain" -type f -path '*/.system_generated/logs/transcript_full.jsonl' -newer "$1" 2>/dev/null || true
        else
            find "$brain" -type f -path '*/.system_generated/logs/transcript_full.jsonl' 2>/dev/null || true
        fi
    done
}
