# agy's hooks. Stop indexes the turn just completed. With a memory bound, SessionStart publishes
# (`--publish`), and so does a turn once the last push is `$PushEvery` minutes old.
#
#   funes-index.ps1 [--publish]                       the hook: start the worker and return
#   funes-index.ps1 --worker <payload> [--publish]    the worker: convert, index, push
#
# No locking: `funes` serializes local-memory writes itself. A run that loses the lock exits
# non-zero, is logged, and the next turn re-sweeps the same content: indexing is idempotent.

$Here = $PSScriptRoot
$Harness = 'agy'
# How old the last push gets, in minutes, before a turn pushes too. A push compacts the remote once
# enough rows sit unindexed there, so many small pushes compact it more often than a few large ones.
$PushEvery = 60

. (Join-Path $Here 'common.ps1')

$Data = Get-AgyData
$FunesMark = Join-Path $Data 'converted'
$Log = Join-Path $Data 'funes-sync.log'
try { [void][IO.Directory]::CreateDirectory($Data) } catch {}

# One line into the log, appended whole: workers side by side share it.
function Write-FunesLog([string]$text) {
    $offset = [DateTimeOffset]::Now
    $invariant = [Globalization.CultureInfo]::InvariantCulture
    $line = $offset.ToString("yyyy-MM-dd'T'HH:mm:ss", $invariant) + $offset.ToString('zzz', $invariant).Replace(':', '') + ' ' + $text + "`n"
    Add-FunesLogText $line
}

function Add-FunesLogText([string]$text) {
    if (-not $text) { return }
    try {
        $stream = [System.IO.FileStream]::new($Log, [IO.FileMode]::Append, [Security.AccessControl.FileSystemRights]::AppendData,
            ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete), 4096, [IO.FileOptions]::None)
        try {
            $bytes = [System.Text.UTF8Encoding]::new($false).GetBytes($text)
            $stream.Write($bytes, 0, $bytes.Length)
        } finally {
            $stream.Dispose()
        }
    } catch {}
}

# The funes `setup.ps1` recorded. A recorded path that is gone falls back to `funes` on PATH.
function Find-RecordedFunes {
    $name = Get-FunesRecord 'funes-bin'
    if (-not $name) { $name = 'funes' }
    $exe = Find-Funes $name
    if ($exe -or $name -notmatch '[\\/]') { return $exe }
    Write-FunesLog "funes pinned at $name is gone; looking for funes on PATH"
    return Find-Funes 'funes'
}

# Run funes with `$arguments`, its output into the log, and return its exit status.
function Invoke-Funes([string[]]$arguments) {
    try {
        $run = Invoke-FunesProcess $script:Funes $arguments
    } catch {
        Write-FunesLog "funes failed to start: $($_.Exception.Message)"
        return 127
    }
    Add-FunesLogText ($run.Out + $run.Err)
    return $run.Code
}

# The transcript the payload `$hookEvent` names: the full one, transcript_full.jsonl, also when the
# payload names the compact copy beside it, whose long outputs agy cuts short.
function Get-AgyNamed($hookEvent) {
    if (-not ($hookEvent -is $script:FunesDict)) { return '' }
    $path = $hookEvent['transcriptPath']
    if (-not ($path -is [string]) -or -not $path) { return '' }
    try {
        $name = [IO.Path]::GetFileName($path)
        $logs = [IO.Path]::GetDirectoryName($path)
        if (($name -cne 'transcript_full.jsonl' -and $name -cne 'transcript.jsonl') -or [IO.Path]::GetFileName($logs) -cne 'logs' -or
            [IO.Path]::GetFileName([IO.Path]::GetDirectoryName($logs)) -cne '.system_generated') { return '' }
        return Join-Path $logs 'transcript_full.jsonl'
    } catch {
        return ''
    }
}

# The working directory the payload `$hookEvent` names: `cwd`, else the first of `workspacePaths`
# when a surface or event omits `cwd`.
function Get-AgyEventCwd($hookEvent) {
    if (-not ($hookEvent -is $script:FunesDict)) { return '' }
    if ($hookEvent['cwd'] -is [string] -and $hookEvent['cwd']) { return $hookEvent['cwd'] }
    $paths = $hookEvent['workspacePaths']
    if ($paths -is [object[]]) {
        foreach ($p in $paths) {
            if ($p -is [string] -and $p) { return $p }
        }
    }
    return ''
}

# Keep the working directory `$cwd` Antigravity names for the session `$sid`: its transcript records
# none, and a later run may convert it, from the hook of another session. A record left unwritten (a
# worker of the same session writing it, a scanner holding it) costs the turn its working
# directory, never its conversion.
function Save-AgyCwd([string]$sid, [string]$cwd) {
    if (-not $sid -or -not $cwd) { return }
    try {
        $dir = Join-Path $Data 'cwds'
        [void][IO.Directory]::CreateDirectory($dir)
        [IO.File]::WriteAllText((Join-Path $dir $sid), "$cwd`n", [System.Text.UTF8Encoding]::new($false))
    } catch {}
}

# Convert one transcript into the spool, under its session, in the working directory kept for it:
#   <brain>\<id>\.system_generated\logs\transcript_full.jsonl  ->  <spool>\<id>.funes.jsonl
# Returns whether the conversion went through. A missing transcript has nothing to convert.
function Convert-AgyOne([string]$src) {
    if (-not [IO.File]::Exists($src)) { return $true }
    $sid = Get-AgySession $src
    try {
        Convert-AgyTranscript $src ([IO.Path]::Combine($script:Spool, "$sid.funes.jsonl")) $sid (Get-AgyCwd $Data $sid)
        Write-FunesLog "convert: $sid"
        return $true
    } catch {
        Add-FunesLogText ("convert: " + $_.Exception.Message + "`n")
        Write-FunesLog "convert: FAILED for $src"
        return $false
    }
}

# Whether two paths name the same file, as Windows compares them.
function Test-FunesSamePath([string]$a, [string]$b) {
    if (-not $a -or -not $b) { return $false }
    try { return [string]::Equals([IO.Path]::GetFullPath($a), [IO.Path]::GetFullPath($b), [StringComparison]::OrdinalIgnoreCase) } catch { return $false }
}

# Convert the transcripts written since the `converted` mark, but `$named`: the sessions whose hook
# never fired (a timeout, a host that died mid-turn). Before the first mark, the sweep starts from
# the `spool` record, which `setup.ps1 add` writes before it converts the history. A failed
# conversion drops `$stamp`.
function Convert-AgyStale([string]$named, [string]$stamp) {
    $brains = Get-AgyBrains
    if (-not $brains.Count) { return }
    $since = $FunesMark
    if (-not [IO.File]::Exists($since)) { $since = Join-Path $FunesRecords 'spool' }
    foreach ($src in (Get-AgyTranscripts $brains ([IO.File]::GetLastWriteTimeUtc($since)))) {
        if (Test-FunesSamePath $src $named) { continue }
        if (-not (Convert-AgyOne $src)) { Remove-FunesFile $stamp }
    }
}

# Name funes, this agent and its version (when known) in funes's Hub requests: hf-hub appends
# HF_HUB_USER_AGENT_ORIGIN to its User-Agent. An origin already set is kept in front.
function Set-FunesHubOrigin([string]$version) {
    $origin = "funes; agent/$Harness"
    if ($version) { $origin += "; agent_version/$version" }
    if ($env:HF_HUB_USER_AGENT_ORIGIN) { $origin = "$($env:HF_HUB_USER_AGENT_ORIGIN); $origin" }
    $env:HF_HUB_USER_AGENT_ORIGIN = $origin
}

# The version of agy, which writes none into its transcripts.
function Get-AgyVersion {
    $exe = Find-Funes 'agy'
    if (-not $exe) { return '' }
    try { $run = Invoke-FunesProcess $exe @('--version') } catch { return '' }
    $m = [regex]::Match($run.Out, '[0-9][0-9.]*')
    if ($m.Success) { return $m.Value }
    return ''
}

# The memory this host is bound to, '' for the local memory. `setup.ps1 add` records it, and
# `funes bind` runs `setup.ps1 add` again.
function Get-FunesBoundMemory { return (Get-FunesRecord 'memory') -replace '\s', '' }

# Push what the local memory holds to the memory `$memory`. A first push to a memory this index
# shares no chunks with is refused off a terminal. funes does it once, interactively, when it binds
# the memory.
function Invoke-FunesPush([string]$memory) {
    Write-FunesLog "push: start ($memory)"
    $rc = Invoke-Funes @('push', $memory)
    if ($rc -eq 0) { Write-FunesLog 'push: ok' }
    elseif ($rc -eq 2) { Write-FunesLog 'push: WARN - secrets held back; run `funes scrub`, then it publishes next run' }
    else { Write-FunesLog "push: FAILED (exit $rc)" }
}

# A turn: index, then push to the bound memory once the last push is `$PushEvery` minutes old. agy
# has no hook at the end of a session, and the next one may never start on this host.
# - No push after a failed index: it would miss this turn.
# - The `pushed` stamp is taken whatever the push's outcome, so a failed push waits too.
# - Two runs may both push: funes lets one through.
function Invoke-FunesTurn {
    Write-FunesLog "index[$Harness]: start"
    $rc = Invoke-Funes @('index', '--harness', $Harness)
    if ($rc -ne 0) {
        Write-FunesLog "index[$Harness]: FAILED (exit $rc)"
        return
    }
    Write-FunesLog "index[$Harness]: ok"
    $memory = Get-FunesBoundMemory
    if (-not $memory) { return }
    $pushed = Join-Path $Data 'pushed'
    if ([IO.File]::Exists($pushed) -and [IO.File]::GetLastWriteTimeUtc($pushed) -gt [DateTime]::UtcNow.AddMinutes(-$PushEvery)) { return }
    New-FunesStamp $pushed
    Invoke-FunesPush $memory
}

# A session boundary: index, retrying while a turn's worker holds the memory lock, then push to the
# bound memory. A push after a failed index misses the last turns, so it leaves the `pushed` stamp
# alone, and the next turn that indexes pushes them.
function Invoke-FunesBoundary {
    $indexed = $false
    for ($attempt = 1; $attempt -le 5; $attempt++) {
        if ((Invoke-Funes @('index', '--harness', $Harness)) -eq 0) {
            Write-FunesLog "index[$Harness]: ok (before push)"
            $indexed = $true
            break
        }
        Write-FunesLog "index[$Harness]: busy or failed, retry $attempt"
        Start-Sleep -Seconds 2
    }
    $memory = Get-FunesBoundMemory
    if (-not $memory) {
        Write-FunesLog 'push: skipped (no memory bound)'
        return
    }
    if ($indexed) { New-FunesStamp (Join-Path $Data 'pushed') }
    Invoke-FunesPush $memory
}

# The worker: convert the transcript the payload names and the stale ones, then index and push, as a
# turn or, with `--publish`, as a boundary. It takes the payload's file with it.
function Invoke-FunesWorker([string]$payload, [string]$mode) {
    $stamp = "$FunesMark.$PID"
    try {
        . (Join-Path (Split-Path -Parent $Here) 'convert.ps1')
        $script:Funes = Find-RecordedFunes
        if (-not $script:Funes) {
            Write-FunesLog 'index ABORT: funes not found; skipping.'
            return
        }
        $script:Spool = Get-FunesRecord 'spool'
        if (-not $script:Spool) {
            Write-FunesLog 'convert ABORT: no spool recorded; re-run `funes add agy`.'
            return
        }
        try { $hookEvent = ConvertFrom-FunesJson (Read-FunesText $payload) } catch { $hookEvent = $null }
        $named = Get-AgyNamed $hookEvent
        if ($named) { Save-AgyCwd (Get-AgySession $named) (Get-AgyEventCwd $hookEvent) }
        Set-FunesHubOrigin (Get-AgyVersion)
        New-FunesStamp $stamp
        if (-not $named) {
            Write-FunesLog 'convert: the payload named no transcript'
        } elseif (-not (Convert-AgyOne $named)) {
            Remove-FunesFile $stamp
        }
        Convert-AgyStale $named $stamp
        if ([IO.File]::Exists($stamp)) { Move-FunesFile $stamp $FunesMark }
        if ($mode -ceq '--publish') { Invoke-FunesBoundary } else { Invoke-FunesTurn }
    } catch {
        Write-FunesLog "index ABORT: $($_.Exception.Message)"
    } finally {
        Remove-FunesFile $payload
        Remove-FunesFile $stamp
    }
}

# The hook: copy the payload into a file, start the worker on it and return, so a turn never waits
# on the conversion or the embedder: agy runs its hooks in line with the turn. The payload carries
# the human's last message, which can outgrow a command line. Started through the shell, the worker
# holds none of the hook's handles, so agy sees the hook end at once, and the worker outlives agy.
# It runs in the temporary directory, as Windows deletes no directory a process runs in. A failed
# launch is logged: it is not worth failing the turn over.
function Start-FunesWorker([string]$mode) {
    try {
        $payload = Join-Path ([IO.Path]::GetTempPath()) ('funes-payload.' + [IO.Path]::GetRandomFileName())
        $file = [IO.File]::Create($payload)
        try { [Console]::OpenStandardInput().CopyTo($file) } finally { $file.Dispose() }
        $line = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" --worker "' + $payload + '"'
        if ($mode) { $line += ' ' + $mode }
        Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $line -WindowStyle Hidden -WorkingDirectory ([IO.Path]::GetTempPath())
    } catch {
        Write-FunesLog "index ABORT: $($_.Exception.Message)"
    }
}

# Entry point: `--worker <payload> [--publish]` runs the worker, anything else is the hook, which
# answers agy with an empty JSON object: nothing to block, nothing to add.
if ($args.Count -ge 2 -and $args[0] -ceq '--worker') {
    Invoke-FunesWorker $args[1] $args[2]
} else {
    Start-FunesWorker $args[0]
    [Console]::Out.WriteLine('{}')
}
exit 0
