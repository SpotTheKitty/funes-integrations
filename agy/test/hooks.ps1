# The per-turn hook converts the transcript its payload names, then every transcript changed since
# the hook last ran (the sessions whose own hook never fired), and a boundary converts before it
# publishes. Drives the worker half against a fake agy home, with a `funes` that only records what
# it is asked, so the conversion alone is under test.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File agy/test/hooks.ps1

$ErrorActionPreference = 'Stop'
$Here = $PSScriptRoot
$Bundle = Split-Path -Parent $Here
. (Join-Path $Here 'fake.ps1')
. (Join-Path $Bundle 'agy-plugin\convert.ps1')

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('funes-agy-hooks.' + [IO.Path]::GetRandomFileName())
$utf8 = [System.Text.UTF8Encoding]::new($false)

function Fail([string]$message) {
    [Console]::Error.WriteLine("agy hooks: $message")
    exit 1
}

function Write-Text([string]$path, [string]$text) { [IO.File]::WriteAllText($path, $text, $utf8) }
function Read-Text([string]$path) { if ([IO.File]::Exists($path)) { [IO.File]::ReadAllText($path) } else { '' } }
function Test-File([string]$path) { [IO.File]::Exists($path) }

try {
    $userHome = Join-Path $tmp 'home'
    $bin = Join-Path $tmp 'bin'
    [void][IO.Directory]::CreateDirectory((Join-Path $userHome '.funes\agents'))
    # A profile's own AppData\Local, where Windows PowerShell keeps its module cache: without one,
    # it writes the cache into the directory it runs in.
    [void][IO.Directory]::CreateDirectory((Join-Path $userHome 'AppData\Local'))
    New-FunesFake $bin @('funes', 'agy')
    $env:USERPROFILE = $userHome
    $env:PATH = Get-FunesTestPath $bin
    $log = Join-Path $tmp 'cli.log'
    $env:FUNES_TEST_CLI_LOG = $log
    Remove-Item Env:FUNES_TEST_PAGES -ErrorAction SilentlyContinue
    # The origin comes from the scripts, not from whoever ran the test.
    Remove-Item Env:HF_HUB_USER_AGENT_ORIGIN -ErrorAction SilentlyContinue
    # All three Antigravity surfaces share one state directory, outside the copy of the plugin they
    # run: `PLUGIN_DATA` is per surface and is ignored.
    Remove-Item Env:PLUGIN_DATA -ErrorAction SilentlyContinue
    $data = Join-Path $userHome '.gemini\antigravity-cli\plugin_data\funes'

    # Installed with a memory bound: the `spool` record and the memory `setup.ps1 add` writes beside
    # the scripts.
    $installed = Join-Path $userHome '.funes\agents\agy'
    Copy-Item -LiteralPath $Bundle -Destination $installed -Recurse
    $plugin = Join-Path $installed 'agy-plugin'
    $scripts = Join-Path $plugin 'scripts'
    $script = Join-Path $scripts 'funes-index.ps1'
    $spool = Join-Path $tmp 'spool'
    [void][IO.Directory]::CreateDirectory($spool)
    Write-Text (Join-Path $scripts 'spool') "$spool`n"
    Write-Text (Join-Path $scripts 'memory') "acme/kb`n"
    $brain = Join-Path $userHome '.gemini\antigravity-cli\brain'
    $fixture = Read-Text (Join-Path $Bundle 'agy-plugin\test\session.jsonl')

    # The converter, wrapped so a test can act on one session as the hook converts it:
    # - `$ctl\<id>.fail` fails its conversion.
    # - `$ctl\<id>.hold` holds its conversion until the file is removed, and `<id>.held` says it
    #   started.
    # - the lines of `$ctl\<id>.late` are appended to the transcript once its conversion is done, as
    #   a session writes on while the hook reads.
    $ctl = Join-Path $tmp 'ctl'
    [void][IO.Directory]::CreateDirectory($ctl)
    Move-Item -LiteralPath (Join-Path $plugin 'convert.ps1') -Destination (Join-Path $plugin 'convert.real.ps1')
    Write-Text (Join-Path $plugin 'convert.ps1') (@'
. (Join-Path $PSScriptRoot 'convert.real.ps1')
$script:RealConvert = ${function:Convert-AgyTranscript}
function Convert-AgyTranscript([string]$src, [string]$out, [string]$sid = '', [string]$cwd = '') {
    $ctl = 'CTL'
    $stem = [IO.Path]::GetFileName($out) -replace '\.funes\.jsonl$', ''
    if ([IO.File]::Exists("$ctl\$stem.fail")) { throw "failed $stem, as the test asks" }
    if ([IO.File]::Exists("$ctl\$stem.hold")) {
        [IO.File]::WriteAllText("$ctl\$stem.held", '')
        while ([IO.File]::Exists("$ctl\$stem.hold")) { Start-Sleep -Milliseconds 100 }
    }
    & $script:RealConvert $src $out $sid $cwd
    if ([IO.File]::Exists("$ctl\$stem.late")) {
        Start-Sleep -Seconds 2
        [IO.File]::AppendAllText($src, [IO.File]::ReadAllText("$ctl\$stem.late"))
        [IO.File]::Delete("$ctl\$stem.late")
    }
}
'@).Replace('CTL', $ctl)

    # Where agy keeps the transcript of the conversation `$id`.
    function Get-Logs([string]$id) { Join-Path $brain "$id\.system_generated\logs" }
    # The transcript of the conversation `$id`, written now: a copy would keep the fixture's stamp,
    # and the sweep goes by stamps.
    function New-Transcript([string]$id) {
        [void][IO.Directory]::CreateDirectory((Get-Logs $id))
        Write-Text (Join-Path (Get-Logs $id) 'transcript_full.jsonl') $fixture
    }
    # The payload agy hands a hook of the conversation `$id`, which runs in C:\work\<id>.
    function New-Payload([string]$path, [string]$id, [string]$transcript = 'transcript_full.jsonl') {
        $payload = $script:FunesJson.DeserializeObject('{"hookEventName":"Stop"}')
        $payload['conversationId'] = $id
        $payload['transcriptPath'] = [string](Join-Path (Get-Logs $id) $transcript)
        $payload['cwd'] = "C:\work\$id"
        Write-Text $path ($script:FunesJson.Serialize($payload))
    }
    # The worker half, as the foreground half runs it: the payload's file, then `--publish` at a
    # boundary. The payload names `conv-a` unless told another. The worker takes the file with it.
    function Invoke-Fire([string]$mode, [string]$id = 'conv-a') {
        $payload = Join-Path $tmp 'payload'
        New-Payload $payload $id
        $arguments = @('--worker', $payload)
        if ($mode) { $arguments += $mode }
        [void](Invoke-FunesTestScript $script $arguments)
        if (Test-File $payload) { Fail "the worker left the payload's file" }
    }
    # The filesystem stamps to the 100 ns, and the sweep compares stamps: a second is plenty.
    function Wait-Tick { Start-Sleep -Seconds 1 }
    # A worker in the background, its payload naming the conversation `$id`.
    function Start-Fire([string]$id) {
        $payload = Join-Path $tmp "payload-$id"
        New-Payload $payload $id
        $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        Start-Process -FilePath $powershell -ArgumentList "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$script`" --worker `"$payload`"" -WindowStyle Hidden -PassThru
    }
    # Wait for a file a background worker creates, as long as a conversion could take.
    function Wait-File([string]$path, [string]$message) {
        for ($i = 0; $i -lt 300; $i++) {
            if (Test-File $path) { return }
            Start-Sleep -Milliseconds 100
        }
        Fail $message
    }
    # The working directories the turns of the session `$id` carry, one each.
    function Get-Cwds([string]$id) {
        @([IO.File]::ReadAllLines("$spool\$id.funes.jsonl") | ForEach-Object { [string]$script:FunesJson.DeserializeObject($_)['cwd'] } | Sort-Object -Unique) -join ' '
    }
    $index = 'funes; agent/agy; agent_version/1.5.22: index --harness agy'
    $push = 'funes; agent/agy; agent_version/1.5.22: push acme/kb'
    function Assert-Asked([string[]]$want, [string]$when) {
        $got = Read-Text $log
        if ($got -cne ([string]::Join("`n", $want) + "`n")) { Fail "$when, funes was asked:`n$got" }
        Write-Text $log ''
    }
    function Set-Aged([string]$path) { [IO.File]::SetLastWriteTimeUtc($path, [DateTime]::Parse('2020-01-01T00:00:00Z').ToUniversalTime()) }
    # The plugin's paths, each file with its stamp: every run below must leave them as they are. A
    # directory's own stamp is left out, which NTFS settles a moment after a copy fills it.
    function Get-PluginState {
        @(Get-ChildItem -LiteralPath $plugin -Recurse -Force | Sort-Object FullName | ForEach-Object {
                if ($_ -is [System.IO.DirectoryInfo]) { $_.FullName } else { "$($_.FullName) $($_.LastWriteTimeUtc.Ticks)" }
            }) -join "`n"
    }
    $installedState = Get-PluginState

    # Two sessions written after the install: the hook fires for one of them only. The session the
    # payload names runs where the payload says, and the other where no hook said yet.
    Wait-Tick
    New-Transcript 'conv-a'
    New-Transcript 'conv-b'
    Invoke-Fire
    if (-not (Test-File "$spool\conv-a.funes.jsonl")) { Fail 'the transcript the payload named was not converted' }
    if (-not (Test-File "$spool\conv-b.funes.jsonl")) { Fail 'the transcript whose hook never fired was not converted' }
    if ((Get-Cwds 'conv-a') -cne 'C:\work\conv-a') { Fail "the session the payload named lost its working directory: $(Get-Cwds 'conv-a')" }
    if (Get-Cwds 'conv-b') { Fail "a session no hook named took a working directory: $(Get-Cwds 'conv-b')" }
    if (-not (Test-File (Join-Path $data 'converted'))) { Fail 'the sweep left no mark' }

    # A third, written after that run. The second, drained by funes meanwhile, is not re-emitted. The
    # first, written on since its hook and swept by the hook of the third, keeps where it runs.
    Wait-Tick
    New-Transcript 'conv-c'
    New-Transcript 'conv-a'
    Remove-Item -LiteralPath "$spool\conv-a.funes.jsonl", "$spool\conv-b.funes.jsonl"
    Invoke-Fire '' 'conv-c'
    if (-not (Test-File "$spool\conv-c.funes.jsonl")) { Fail 'a transcript written since the last sweep was not converted' }
    if (Test-File "$spool\conv-b.funes.jsonl") { Fail 'a transcript unchanged since the last sweep was converted again' }
    if ((Get-Cwds 'conv-a') -cne 'C:\work\conv-a') { Fail "a session swept by another's hook lost its working directory: $(Get-Cwds 'conv-a')" }

    # A payload naming the compact copy agy keeps beside the transcript converts the full one, written
    # before the last sweep, so this run's sweep leaves it alone.
    New-Transcript 'conv-k'
    Write-Text (Join-Path (Get-Logs 'conv-k') 'transcript.jsonl') ($fixture.Split([char]10)[0] + "`n")
    Set-Aged (Join-Path (Get-Logs 'conv-k') 'transcript_full.jsonl')
    $payload = Join-Path $tmp 'payload'
    New-Payload $payload 'conv-k' 'transcript.jsonl'
    [void](Invoke-FunesTestScript $script @('--worker', $payload))
    if (-not (Test-File "$spool\conv-k.funes.jsonl") -or [IO.File]::ReadAllLines("$spool\conv-k.funes.jsonl").Count -ne 14) {
        Fail 'the compact copy the payload named was not read as the full transcript'
    }

    # A boundary: what was written since is converted first, then the index and the push to the
    # memory recorded beside the scripts. Of the turns before it, the first had no push behind it
    # and pushed after its index, and the others indexed alone.
    Wait-Tick
    New-Transcript 'conv-d'
    Invoke-Fire '--publish'
    if (-not (Test-File "$spool\conv-d.funes.jsonl")) { Fail 'the boundary did not convert before publishing' }
    Assert-Asked @($index, $push, $index, $index, $index, $push) 'by the boundary'

    # A session can stop without a next one starting on this host, so a turn pushes too, once the
    # last push is an hour old: not right after the boundary's push, then at the turn after that
    # push has aged, which leaves the next turn to index alone.
    Invoke-Fire
    Set-Aged (Join-Path $data 'pushed')
    Invoke-Fire
    Invoke-Fire
    Assert-Asked @($index, $index, $push, $index) 'turn after turn'

    # A turn whose index fails does not push, even when a push is due: it would miss that turn. The
    # stamp stays as it was, so the next turn that indexes pushes.
    Set-Aged (Join-Path $data 'pushed')
    Write-Text "$log.busy" ''
    Invoke-Fire
    Remove-Item -LiteralPath "$log.busy"
    Invoke-Fire
    Assert-Asked @($index, $index, $push) 'around a failed index'

    # A boundary whose index never goes through still pushes what the memory holds, and leaves the
    # stamp as it was, so the next turn that indexes pushes what that push missed.
    Set-Aged (Join-Path $data 'pushed')
    Write-Text "$log.busy" ''
    Invoke-Fire '--publish'
    Remove-Item -LiteralPath "$log.busy"
    Invoke-Fire
    Assert-Asked @($index, $index, $index, $index, $index, $push, $index, $push) "around a boundary's failed index"

    # What a session writes while the hook converts the transcript it named is converted by the next
    # sweep.
    Wait-Tick
    New-Transcript 'conv-f'
    Write-Text (Join-Path $ctl 'conv-f.late') ('{"step_index":210,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE",' +
        '"created_at":"2026-12-02T11:20:00Z","content":"<USER_REQUEST>\nlate\n</USER_REQUEST>"}' + "`n")
    Invoke-Fire '' 'conv-f'
    Wait-Tick
    Invoke-Fire
    if (-not (Read-Text "$spool\conv-f.funes.jsonl").Contains('"text":"late"')) { Fail 'a turn written while the hook converted its transcript was never converted' }

    # Two runs side by side: the first holds its sweep, a session is written, and the second stamps
    # its mark before the first publishes. The session is newer than the first run's mark, so the
    # second run's sweep converts it.
    Wait-Tick
    New-Transcript 'conv-p'
    Write-Text (Join-Path $ctl 'conv-p.hold') ''
    $first = Start-Fire 'conv-a'
    Wait-File (Join-Path $ctl 'conv-p.held') 'the first run never reached its sweep'
    Wait-Tick
    New-Transcript 'conv-q'
    New-Transcript 'conv-r'
    Write-Text (Join-Path $ctl 'conv-r.hold') ''
    Wait-Tick
    $second = Start-Fire 'conv-r'
    Wait-File (Join-Path $ctl 'conv-r.held') 'the second run never converted the transcript it named'
    Remove-Item -LiteralPath (Join-Path $ctl 'conv-p.hold')
    $first.WaitForExit()
    Remove-Item -LiteralPath (Join-Path $ctl 'conv-r.hold')
    $second.WaitForExit()
    if (-not (Test-File "$spool\conv-q.funes.jsonl")) { Fail 'a session written while two runs swept side by side was never converted' }

    # A conversion that fails leaves the mark where it was, so the next sweep tries the session
    # again, and the run leaves no stamp behind.
    Wait-Tick
    New-Transcript 'conv-x'
    Write-Text (Join-Path $ctl 'conv-x.fail') ''
    Invoke-Fire
    if (@(Get-ChildItem -LiteralPath $data | Where-Object { $_.Name -like 'converted.*' }).Count) { Fail 'a run left its stamp behind' }
    Remove-Item -LiteralPath (Join-Path $ctl 'conv-x.fail')
    Wait-Tick
    Invoke-Fire
    if (-not (Test-File "$spool\conv-x.funes.jsonl")) { Fail 'a transcript whose conversion failed was never converted again' }

    # The funes `setup.ps1` recorded, pinned off PATH, is the one the worker runs.
    $pinned = Join-Path $tmp 'pinned dir'
    [void][IO.Directory]::CreateDirectory($pinned)
    Copy-Item -LiteralPath (Join-Path $bin 'funes.exe') -Destination $pinned
    Write-Text (Join-Path $scripts 'funes-bin') ((Join-Path $pinned 'funes.exe') + "`n")
    Write-Text $log ''
    $env:PATH = Get-FunesTestPath ''
    Invoke-Fire
    $env:PATH = Get-FunesTestPath $bin
    Remove-Item -LiteralPath (Join-Path $scripts 'funes-bin')
    if ((Read-Text $log) -notmatch 'index --harness agy') { Fail "the pinned funes did not run:`n$(Read-Text (Join-Path $data 'funes-sync.log'))" }
    Write-Text $log ''

    # Across Antigravity's surfaces: the desktop app fires the hook with its own `PLUGIN_DATA` and
    # `workspacePaths` (no `cwd`), while an IDE session and a CLI session were written since the
    # last sweep. All three share one mark and one set of working directories, so the CLI session
    # keeps `C:\work\conv-a` and nothing is written into the app's `PLUGIN_DATA`.
    Wait-Tick
    $appLogs = Join-Path $userHome '.gemini\antigravity\brain\conv-app\.system_generated\logs'
    $ideLogs = Join-Path $userHome '.gemini\antigravity-ide\brain\conv-ide\.system_generated\logs'
    [void][IO.Directory]::CreateDirectory($appLogs)
    [void][IO.Directory]::CreateDirectory($ideLogs)
    Write-Text (Join-Path $appLogs 'transcript_full.jsonl') $fixture
    Write-Text (Join-Path $ideLogs 'transcript_full.jsonl') $fixture
    New-Transcript 'conv-a'
    Remove-Item -LiteralPath "$spool\conv-a.funes.jsonl"
    $appPayload = Join-Path $tmp 'payload'
    $appEvent = $script:FunesJson.DeserializeObject('{"conversationId":"conv-app","hookEventName":"SessionStart"}')
    $appEvent['transcriptPath'] = [string](Join-Path $appLogs 'transcript_full.jsonl')
    $appEvent['workspacePaths'] = @('C:\work\conv-app')
    Write-Text $appPayload ($script:FunesJson.Serialize($appEvent))
    $appPluginData = Join-Path $userHome '.gemini\antigravity\plugin_data\funes'
    $env:PLUGIN_DATA = $appPluginData
    try { [void](Invoke-FunesTestScript $script @('--worker', $appPayload)) } finally { Remove-Item Env:PLUGIN_DATA -ErrorAction SilentlyContinue }
    if (-not (Test-File "$spool\conv-app.funes.jsonl")) { Fail "the desktop app's transcript was not converted" }
    if ((Get-Cwds 'conv-app') -cne 'C:\work\conv-app') { Fail "workspacePaths did not supply the working directory: $(Get-Cwds 'conv-app')" }
    if (-not (Test-File "$spool\conv-ide.funes.jsonl")) { Fail "the IDE's transcript was not swept" }
    if ((Get-Cwds 'conv-a') -cne 'C:\work\conv-a') { Fail "a hook fired from the desktop app clobbered a CLI session's working directory: $(Get-Cwds 'conv-a')" }
    if (Test-Path -LiteralPath $appPluginData) { Fail "a hook wrote into the desktop app's PLUGIN_DATA" }

    # The foreground half, as agy runs the hook on Windows: the hook's command, through cmd, in the
    # plugin's directory, with the payload on stdin carrying a message larger than any command line
    # could. It hands the payload to a detached worker and answers at once with the empty JSON object
    # agy reads.
    Wait-Tick
    New-Transcript 'conv-e'
    $hooks = $script:FunesJson.DeserializeObject((Read-Text (Join-Path $Bundle 'hooks-local.windows.json')))
    $command = $hooks['funes']['Stop'][0]['command']
    $payload = $script:FunesJson.DeserializeObject('{"conversationId":"conv-e"}')
    $payload['transcriptPath'] = [string](Join-Path (Get-Logs 'conv-e') 'transcript_full.jsonl')
    $payload['cwd'] = 'C:\work\conv-e'
    $payload['lastUserInput'] = [string]::new([char]'x', 1100000)
    $cmd = Join-Path $env:SystemRoot 'System32\cmd.exe'
    Write-Text $log ''
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $before = [Environment]::CurrentDirectory
    [Environment]::CurrentDirectory = $plugin
    try { $run = Invoke-FunesTestProgram $cmd @('/c', $command) ($script:FunesJson.Serialize($payload)) } finally { [Environment]::CurrentDirectory = $before }
    if ($run.Code -ne 0) { Fail "the hook exited $($run.Code): $($run.Out)" }
    if ($run.Out.Trim() -cne '{}') { Fail "the hook answered $($run.Out)" }
    if ($clock.Elapsed.TotalSeconds -gt 10) { Fail "the hook took $($clock.Elapsed.TotalSeconds) s to return" }
    Wait-File "$spool\conv-e.funes.jsonl" 'the detached worker never converted the transcript the hook named'
    # The worker's sweep converts that transcript too. Only the payload names its working directory.
    if ((Get-Cwds 'conv-e') -cne 'C:\work\conv-e') { Fail 'the hook did not hand its payload to the worker' }
    for ($i = 0; $i -lt 300 -and -not (Read-Text $log); $i++) { Start-Sleep -Milliseconds 100 }
    Assert-Asked @($index) 'from the detached worker'
    $cwd = Read-Text "$log.cwd"
    if ($cwd -ne [IO.Path]::GetTempPath().TrimEnd('\')) { Fail "the worker ran in $cwd, not the temporary directory" }
    # agy runs a copy of the plugin, which a reinstall replaces: no run wrote into it.
    Start-Sleep -Seconds 2
    $state = Get-PluginState
    if ($state -cne $installedState) {
        $changed = Compare-Object ($installedState.Split([char]10)) ($state.Split([char]10)) | ForEach-Object { "$($_.SideIndicator) $($_.InputObject)" }
        Fail "a run wrote into the plugin:`n$($changed -join "`n")"
    }
} finally {
    # A worker still running holds its files. What it leaves, the temporary directory keeps.
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Output 'agy hooks: ok'
