# The converter's acceptance test: a real agy transcript, trimmed to a step of every kind, and the
# turns file it must produce, byte for byte.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File <plugin>/test/run.ps1

$ErrorActionPreference = 'Stop'
$Here = $PSScriptRoot
$Convert = Join-Path (Split-Path -Parent $Here) 'convert.ps1'
. $Convert

$out = Join-Path ([IO.Path]::GetTempPath()) ('funes-agy-convert.' + [IO.Path]::GetRandomFileName())
[void][IO.Directory]::CreateDirectory($out)

function Fail([string]$message) {
    [Console]::Error.WriteLine("agy converter: $message")
    exit 1
}

# The lines of two texts where they first differ, for a failure to show.
function Show-Difference([string]$want, [string]$got) {
    $a = $want.Split([char]10)
    $b = $got.Split([char]10)
    for ($i = 0; $i -lt [Math]::Max($a.Length, $b.Length); $i++) {
        if ($i -ge $a.Length -or $i -ge $b.Length -or $a[$i] -cne $b[$i]) {
            return "line $($i + 1)`n  want: $(if ($i -lt $a.Length) { $a[$i] })`n  got:  $(if ($i -lt $b.Length) { $b[$i] })"
        }
    }
    return 'no difference'
}

# The converter as a command, its stdout read as the UTF-8 it writes.
function Invoke-Convert([string[]]$arguments) {
    $info = [System.Diagnostics.ProcessStartInfo]::new((Join-Path $PSHOME 'powershell.exe'))
    $info.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $Convert + '" ' + [string]::Join(' ', @($arguments | ForEach-Object { '"' + $_ + '"' }))
    $info.UseShellExecute = $false
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $process = [System.Diagnostics.Process]::Start($info)
    $stderr = $process.StandardError.ReadToEndAsync()
    $stdout = $process.StandardOutput.ReadToEnd()
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) { Fail "convert.ps1 $arguments exited $($process.ExitCode): $($stderr.Result)" }
    return $stdout
}

try {
    $session = Join-Path $Here 'session.jsonl'
    $got = Join-Path $out 'got.funes.jsonl'
    [void](Invoke-Convert @($session, $got))
    $want = [IO.File]::ReadAllText((Join-Path $Here 'expected.funes.jsonl'))
    $text = [IO.File]::ReadAllText($got)
    if ($text -cne $want) { Fail "output changed: $(Show-Difference $want $text)" }
    if ([IO.File]::GetLastWriteTimeUtc($got) -ne [IO.File]::GetLastWriteTimeUtc($session)) {
        Fail "the turns file does not carry the transcript's own time"
    }
    if ((Invoke-Convert @($session)) -cne $want) { Fail 'the turns on stdout differ from the turns file' }

    # Over a turns file already there, as the hooks convert a session again: replaced whole, in one
    # step, and stamped with the transcript's time.
    [IO.File]::WriteAllText($got, 'stale')
    [void](Invoke-Convert @($session, $got))
    if ([IO.File]::ReadAllText($got) -cne $want -or [IO.File]::GetLastWriteTimeUtc($got) -ne [IO.File]::GetLastWriteTimeUtc($session)) {
        Fail 'a turns file already there was not replaced'
    }

    # Objects keyed `__type`, which .NET's JSON reader takes for the name of a type to make and its
    # writer moves to the front: every turn kept, keys in their order.
    $reserved = Join-Path $out 'reserved.funes.jsonl'
    [void](Invoke-Convert @((Join-Path $Here 'reserved.jsonl'), $reserved))
    $want = [IO.File]::ReadAllText((Join-Path $Here 'reserved.funes.jsonl'))
    $text = [IO.File]::ReadAllText($reserved)
    if ($text -cne $want) { Fail "a __type key changed the turns: $(Show-Difference $want $text)" }

    # Where agy keeps it, a transcript is its conversation's: the directory names the session. The
    # working directory is the one given.
    $logs = Join-Path $out 'brain\conv-1\.system_generated\logs'
    [void][IO.Directory]::CreateDirectory($logs)
    Copy-Item -LiteralPath $session -Destination (Join-Path $logs 'transcript_full.jsonl')
    $first = $script:FunesJson.DeserializeObject((Invoke-Convert @('--cwd', 'C:\work\app', (Join-Path $logs 'transcript_full.jsonl'))).Split([char]10)[0])
    $opening = "$($first['session_id']) $($first['turn_uuid']) $($first['cwd'])"
    if ($opening -cne 'conv-1 conv-1-0 C:\work\app') { Fail "a transcript agy keeps opens on $opening, not on conv-1 conv-1-0 C:\work\app" }

    # Who wrote each step of `attribution.jsonl`, named by its step: one of every kind agy writes, an
    # output left blank, which still answers its call, an output no call waits for, and a step of a
    # kind the converter does not know.
    $want = @(
        '0 user text'
        '1 assistant thinking,text,tool_use:run_command,tool_use:read_file,tool_use:search_web'
        '2 tool tool_result:run_command'
        '4 tool tool_result:search_web'
        '5 system text'
        '6 tool tool_result'
        '7 system text'
        '8 system text'
        '9 system text'
        '10 user text'
    ) -join "`n"
    $turns = ConvertFrom-AgyTranscript ([IO.File]::ReadAllText((Join-Path $Here 'attribution.jsonl'))) 'attribution' '' 'agy'
    $got = @(foreach ($line in $turns) {
            $turn = $script:FunesJson.DeserializeObject($line)
            $blocks = @(foreach ($b in $turn['blocks']) { $b['block_type'] + $(if ($b['tool_name']) { ':' + $b['tool_name'] }) }) -join ','
            "$($turn['turn_uuid'].Substring('attribution-'.Length)) $($turn['role']) $blocks"
        }) -join "`n"
    if ($got -cne $want) { Fail "a turn has the wrong role or block type: $(Show-Difference $want $got)" }

    # A server restart where the old and new processes reuse `step_index` and interleave batches:
    # repeated indices take `-2`, `-3`, a blank step neither takes `-1` nor leaves its call waiting,
    # and interleaved responses keep their own calls' names.
    $restart = @(
        '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-02T10:00:00Z","content":"hi"}'
        '{"step_index":1,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-12-02T10:00:01Z","content":"server restarted"}'
        '{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-02T10:00:01Z","tool_calls":[{"name":"run_command","args":{}},{"name":"read_file","args":{}}]}'
        '{"step_index":2,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-12-02T10:00:02Z","content":"cmd out"}'
        '{"step_index":10,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-02T10:00:03Z","tool_calls":[{"name":"run_command","args":{}},{"name":"run_command","args":{}}]}'
        '{"step_index":20,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-02T10:00:04Z","tool_calls":[{"name":"update_focus","args":{}},{"name":"read_file","args":{}}]}'
        '{"step_index":21,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-12-02T10:00:05Z","content":"ok"}'
        '{"step_index":11,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-12-02T10:00:06Z","content":"task-11"}'
        '{"step_index":12,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-12-02T10:00:06Z","content":""}'
        '{"step_index":12,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-12-02T10:00:07Z","content":"restarted 12"}'
        '{"step_index":1,"source":"SYSTEM","type":"CHECKPOINT","status":"DONE","created_at":"2026-12-02T10:00:08Z","content":"third at 1"}'
    ) -join "`n"
    $want = @(
        '0 0 user text'
        '1 1 system text'
        '2 1-2 assistant tool_use:run_command,tool_use:read_file'
        '3 2 tool tool_result:run_command'
        '4 10 assistant tool_use:run_command,tool_use:run_command'
        '5 20 assistant tool_use:update_focus,tool_use:read_file'
        '6 21 tool tool_result:update_focus'
        '7 11 tool tool_result:run_command'
        '8 12 tool tool_result'
        '9 1-3 system text'
    ) -join "`n"
    $turns = ConvertFrom-AgyTranscript $restart 'restart' '' 'agy'
    $got = @(foreach ($line in $turns) {
            $turn = $script:FunesJson.DeserializeObject($line)
            $blocks = @(foreach ($b in $turn['blocks']) { $b['block_type'] + $(if ($b['tool_name']) { ':' + $b['tool_name'] }) }) -join ','
            "$($turn['seq']) $($turn['turn_uuid'].Substring('restart-'.Length)) $($turn['role']) $blocks"
        }) -join "`n"
    if ($got -cne $want) { Fail "repeated or interleaved steps were misattributed: $(Show-Difference $want $got)" }
} finally {
    Remove-Item -LiteralPath $out -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Output 'agy converter: ok'
