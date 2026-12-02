# Finding and running funes, listing agy's transcripts, the records kept beside this script, and the
# plugin's data directory. Dot-sourced, the script only defines its functions.

$FunesRecords = $PSScriptRoot

# The user's home, as agy finds it.
function Get-FunesHome {
    if ($env:USERPROFILE) { return $env:USERPROFILE }
    return [Environment]::GetFolderPath('UserProfile')
}

# Antigravity keeps everything under ~\.gemini, and no variable moves it: one directory per surface
# - the CLI (`antigravity-cli`), the desktop app (`antigravity`) and the IDE (`antigravity-ide`) -
# while plugins and MCP servers under ~\.gemini\config are shared across all three.
$AgySurfaces = @('antigravity-cli', 'antigravity', 'antigravity-ide')
function Get-GeminiHome { return Join-Path (Get-FunesHome) '.gemini' }

# Where the hooks write (their log, the `converted` mark, the `pushed` stamp, the working directory
# of each session) and where `setup.ps1` keeps the memory's rows, never into the plugin: `agy plugin
# install` runs a copy from ~\.gemini\config\plugins\funes that a reinstall replaces whole. All
# three surfaces share this one directory: `PLUGIN_DATA` is per surface and is not read, so a hook
# fired in the app or IDE shares the CLI's mark, push stamp and session working directories rather
# than sweeping another surface's transcripts without them.
function Get-AgyData { return [IO.Path]::Combine((Get-GeminiHome), 'antigravity-cli', 'plugin_data', 'funes') }

# Every `plugin_data\funes` directory Antigravity may create across its surfaces, for `setup.ps1
# remove` to clear: a surface creates its own `PLUGIN_DATA` directory before running a hook.
function Get-AgyDataDirs {
    $gemini = Get-GeminiHome
    return @($AgySurfaces | ForEach-Object { [IO.Path]::Combine($gemini, $_, 'plugin_data', 'funes') })
}

# The `converted` mark: every transcript written before its time is converted. A run stamps
# `converted.<pid>` before it reads a transcript, and its stamp becomes the mark only when every
# conversion went through. A transcript written while the run reads is newer than the stamp, so the
# next run converts it.
$FunesMark = Join-Path (Get-AgyData) 'converted'

# A record's text, trimmed, or '' when there is none.
function Get-FunesRecord([string]$name) {
    $path = Join-Path $FunesRecords $name
    try { if ([IO.File]::Exists($path)) { return ([IO.File]::ReadAllText($path)).Trim() } } catch {}
    return ''
}

function Set-FunesRecord([string]$name, [string]$value) {
    [IO.File]::WriteAllText((Join-Path $FunesRecords $name), "$value`n", [System.Text.UTF8Encoding]::new($false))
}

# A program to start, funes or agy, or $null: `$name` when it is a path, else `$name` in the
# absolute entries of PATH, then in ~\.local\bin, where funes's installer puts funes. A hook can run
# with a minimal PATH (launched from an IDE), and a relative entry would be read against the
# directory the agent works in.
function Find-Funes([string]$name) {
    if ($name -match '[\\/]') {
        if ([IO.File]::Exists($name)) { return $name }
        return $null
    }
    if (-not [IO.Path]::HasExtension($name)) { $name += '.exe' }
    foreach ($dir in ($env:PATH -split ';')) {
        $dir = $dir.Trim().Trim('"')
        if ($dir -notmatch '^([A-Za-z]:[\\/]|\\\\)') { continue }
        try { $exe = [IO.Path]::Combine($dir, $name) } catch { continue }
        if ([IO.File]::Exists($exe)) { return $exe }
    }
    $exe = [IO.Path]::Combine((Get-FunesHome), '.local', 'bin', $name)
    if ([IO.File]::Exists($exe)) { return $exe }
    return $null
}

# An argument as a Windows program reads it back from its command line.
function ConvertTo-FunesArgument([string]$a) {
    if ($a -and $a -notmatch '[\s"]') { return $a }
    return '"' + ($a -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
}

# Run the program at `$exe` with `$arguments` and an empty standard input (given a terminal, funes
# asks and waits), its output read as the UTF-8 it writes. Returns its exit status (`Code`),
# standard output (`Out`) and standard error (`Err`). Throws when it does not start.
function Invoke-FunesProcess([string]$exe, [string[]]$arguments) {
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $info = [System.Diagnostics.ProcessStartInfo]::new($exe)
    $info.Arguments = [string]::Join(' ', @($arguments | ForEach-Object { ConvertTo-FunesArgument $_ }))
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = $utf8
    $info.StandardErrorEncoding = $utf8
    $process = [System.Diagnostics.Process]::Start($info)
    $process.StandardInput.Close()
    $stderr = $process.StandardError.ReadToEndAsync()
    $stdout = $process.StandardOutput.ReadToEnd()
    $process.WaitForExit()
    return [pscustomobject]@{ Code = $process.ExitCode; Out = $stdout; Err = $stderr.Result }
}

# The files under `$root` whose name `$keep` accepts, written after `$since` when it is given. A
# directory link is not followed.
function Get-FunesFiles([string]$root, [scriptblock]$keep, $since) {
    $found = [System.Collections.Generic.List[string]]::new()
    $dirs = [System.Collections.Generic.Stack[System.IO.DirectoryInfo]]::new()
    $dirs.Push([System.IO.DirectoryInfo]::new($root))
    while ($dirs.Count) {
        $dir = $dirs.Pop()
        try { $entries = $dir.GetFileSystemInfos() } catch { continue }
        foreach ($entry in $entries) {
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            if ($entry -is [System.IO.DirectoryInfo]) { $dirs.Push($entry); continue }
            if (-not (& $keep $entry.Name)) { continue }
            if ($null -ne $since -and $entry.LastWriteTimeUtc -le $since) { continue }
            $found.Add($entry.FullName)
        }
    }
    return , $found
}

# Where Antigravity keeps its conversations: `<surface>\brain\<conversation id>` under ~\.gemini.
# Returns the `brain` directories that exist across its surfaces.
function Get-AgyBrains {
    $gemini = Get-GeminiHome
    $brains = [System.Collections.Generic.List[string]]::new()
    foreach ($surface in $AgySurfaces) {
        $brain = [IO.Path]::Combine($gemini, $surface, 'brain')
        if ([IO.Directory]::Exists($brain)) { $brains.Add($brain) }
    }
    return , $brains
}

# The transcripts across `$brains`, written after `$since` when it is given: each conversation's
# .system_generated\logs\transcript_full.jsonl. Beside each, Antigravity keeps a compact copy,
# `transcript.jsonl`, whose long outputs it cuts short.
function Get-AgyTranscripts($brains, $since) {
    $keep = { param($name) $name -ceq 'transcript_full.jsonl' }
    $transcripts = [System.Collections.Generic.List[string]]::new()
    foreach ($brain in $brains) {
        foreach ($src in (Get-FunesFiles $brain $keep $since)) {
            $logs = [IO.Path]::GetDirectoryName($src)
            if ([IO.Path]::GetFileName($logs) -ceq 'logs' -and [IO.Path]::GetFileName([IO.Path]::GetDirectoryName($logs)) -ceq '.system_generated') {
                $transcripts.Add($src)
            }
        }
    }
    return , $transcripts
}

# The working directory kept for the session `$sid` under the data directory `$data`, or ''.
function Get-AgyCwd([string]$data, [string]$sid) {
    $path = [IO.Path]::Combine($data, 'cwds', $sid)
    try { if ([IO.File]::Exists($path)) { return @([IO.File]::ReadAllLines($path))[0] } } catch {}
    return ''
}

function New-FunesStamp([string]$path) {
    [IO.File]::WriteAllBytes($path, [byte[]]@())
    [IO.File]::SetLastWriteTimeUtc($path, [DateTime]::UtcNow)
}

function Remove-FunesFile([string]$path) {
    try { if ([IO.File]::Exists($path)) { [IO.File]::Delete($path) } } catch {}
}

# `$from` into the place of `$to` in one step: a run never finds `$to` missing.
function Move-FunesFile([string]$from, [string]$to) {
    try {
        if ([IO.File]::Exists($to)) { [IO.File]::Replace($from, $to, [NullString]::Value) } else { [IO.File]::Move($from, $to) }
    } catch {}
}
