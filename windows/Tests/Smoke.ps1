# Run only against an unpacked release on a fresh hosted Windows runner.
param([Parameter(Mandatory)][string]$Exe)
$ErrorActionPreference = 'Stop'
$state = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'VSound\library.json'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or (Test-Path $state)) {
    throw 'The UI check requires a clean hosted runner, not a personal library.'
}
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing
Get-Service AudioEndpointBuilder, Audiosrv | Format-Table Name, Status, StartType
if ((Get-Service Audiosrv).Status -ne 'Running') { Start-Service Audiosrv -ErrorAction Continue }
$devices = @(Get-CimInstance Win32_SoundDevice).Count
Write-Host "Windows sound devices: $devices"

function Wait-For([scriptblock]$condition, [string]$label) {
    $deadline = [DateTime]::UtcNow.AddSeconds(40)
    do {
        $app.Refresh()
        if ($app.HasExited) { throw "VSound exited with $($app.ExitCode) during $label" }
        if (& $condition) { return }
        Start-Sleep -Milliseconds 200
    } while ([DateTime]::UtcNow -lt $deadline)
    $status = if ($window) { (Control 'Status').Current.Name }
    throw "Timeout during $label. Window: $($app.MainWindowTitle). Status: $status"
}

function Control([string]$id) {
    $match = [System.Windows.Automation.PropertyCondition]::new(
        [System.Windows.Automation.AutomationElement]::AutomationIdProperty, $id)
    $window.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $match)
}

function Snapshot([int]$width, [int]$height, [string]$control = 'PlayAll') {
    $transform = $window.GetCurrentPattern([System.Windows.Automation.TransformPattern]::Pattern)
    $transform.Resize($width, $height)
    $transform.Move(0, 0)
    Start-Sleep -Milliseconds 450
    $rect = $window.Current.BoundingRectangle
    $button = (Control $control).Current.BoundingRectangle
    if ($button.IsEmpty -or !$rect.Contains($button)) { throw "$control clipped at $width" }
    foreach ($id in 'PlaylistPage', 'OnlinePage', 'CloudPage', 'SettingsPage') {
        $item = (Control $id).Current
        if ($item.IsOffscreen -or $item.BoundingRectangle.IsEmpty) { throw "$id hidden at $width" }
    }
    # The invisible resize border extends beyond the app surface on Windows.
    $rect.Inflate(-10, -10)
    try {
        $bitmap = [System.Drawing.Bitmap]::new([int]$rect.Width, [int]$rect.Height)
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        $graphics.CopyFromScreen([int]$rect.X, [int]$rect.Y, 0, 0, $bitmap.Size)
        $bitmap.Save((Join-Path $env:RUNNER_TEMP "VSound-$control-$width.png"), [System.Drawing.Imaging.ImageFormat]::Png)
    } catch { Write-Warning "No interactive screen: $_" }
    finally {
        if ($graphics) { $graphics.Dispose() }
        if ($bitmap) { $bitmap.Dispose() }
    }
}

# Four seconds of mono 16-bit PCM silence at 8 kHz.
$sample = Join-Path $env:RUNNER_TEMP 'VSound sample #1.wav'
$writer = [IO.BinaryWriter]::new([IO.File]::Create($sample))
try {
    $writer.Write([Text.Encoding]::ASCII.GetBytes('RIFF'))
    $writer.Write(64036)
    $writer.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt '))
    $writer.Write(16); $writer.Write([int16]1); $writer.Write([int16]1)
    $writer.Write(8000); $writer.Write(16000); $writer.Write([int16]2); $writer.Write([int16]16)
    $writer.Write([Text.Encoding]::ASCII.GetBytes('data'))
    $writer.Write(64000); $writer.Write([byte[]]::new(64000))
} finally { $writer.Dispose() }

$app = Start-Process -FilePath $Exe -ArgumentList ('"{0}"' -f $sample) -PassThru
try {
    Wait-For { $app.MainWindowTitle -like '*VSound*' -and $app.Responding -and (Test-Path $state) } 'startup and import'
    $window = [System.Windows.Automation.AutomationElement]::FromHandle($app.MainWindowHandle)
    Wait-For { (Control 'PlayAll').Current.IsEnabled } 'track list'
    $search = (Control 'Search').GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern)
    $search.SetValue('no-such-track-91b8')
    Wait-For { !(Control 'PlayAll').Current.IsEnabled } 'empty search'
    $search.SetValue('sample')
    Wait-For { (Control 'PlayAll').Current.IsEnabled } 'matching search'
    $range = (Control 'Seek').GetCurrentPattern([System.Windows.Automation.RangeValuePattern]::Pattern)
    Wait-For {
        $message = (Control 'Status').Current.Name
        if ($devices -eq 0 -and $message -match '0xC00D(36FA|4E84)') { return $true }
        if ($message -match '0x[0-9A-F]{8}|SourceNotSupported') { throw "Playback failed: $message" }
        $range.Current.Value -gt 0.2
    } 'WAV playback progress'
    $noOutput = $devices -eq 0 -and (Control 'Status').Current.Name -match '0xC00D(36FA|4E84)'
    if ($noOutput) {
        Write-Host "SKIP: no sound device; hardware playback unavailable. $((Control 'Status').Current.Name)"
    } else {
        Write-Host "PASS: WAV playback reached $($range.Current.Value) of $($range.Current.Maximum) seconds"
        $play = (Control 'PlayButton').GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
        $play.Invoke()
        Start-Sleep -Milliseconds 500
        $paused = $range.Current.Value
        Start-Sleep -Milliseconds 600
        if ([Math]::Abs($range.Current.Value - $paused) -gt 0.1) { throw 'Pause did not stop playback' }
        $play.Invoke()
        Wait-For { $range.Current.Value -gt ($paused + 0.15) } 'resume'
    }
    $favorite = (Control 'Favorite').GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
    $favorite.Invoke()
    Wait-For { (Get-Content -Raw -Encoding UTF8 $state | ConvertFrom-Json).Tracks[0].Favorite } 'favorite'
    if (!$app.CloseMainWindow() -or !$app.WaitForExit(15000) -or $app.ExitCode -ne 0) { throw 'Unclean exit' }
    $saved = Get-Content -Raw -Encoding UTF8 $state | ConvertFrom-Json
    if ($saved.Tracks.Count -ne 1 -or $saved.Queue.Current -ne $sample) { throw 'Session not saved' }
    if (!$noOutput -and $saved.Recent -notcontains $sample) { throw 'Missing playback history' }
    Write-Host "PASS: launch, WAV import, search, queue persistence and exit. Opened tracks: $($saved.Recent.Count)"
    # Seed one catalog entry without contacting a music service or needing a script.
    $id = 'stream:tx:fixture'
    $saved.OnlineTracks = @(@{
        Path = $id; Title = 'Catalog fixture'; Artist = 'Artist'; Album = 'Album'; Seconds = 70; Favorite = $false
        Online = @{ Title = 'Catalog fixture'; Artist = 'Artist'; Platform = 'QQ'; Provider = 'tx'; Id = 'fixture'; Duration = 70 }
    })
    $saved.Queue.Tracks += $id
    [IO.File]::WriteAllText($state, ($saved | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
    $app.Dispose()
    $app = Start-Process -FilePath $Exe -PassThru
    Wait-For { $app.MainWindowTitle -like '*VSound*' -and $app.Responding } 'relaunch'
    $window = [System.Windows.Automation.AutomationElement]::FromHandle($app.MainWindowHandle)
    Wait-For { (Control 'NowTitle').Current.Name -like '*sample*' } 'restored queue'
    if ((Control 'Status').Current.Name -or (Control 'Seek').Current.IsEnabled) { throw 'Unexpected playback on relaunch' }
    Snapshot 1000 670
    Snapshot 750 540
    (Control 'QueuePage').GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
    $search = (Control 'Search').GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern)
    $search.SetValue('Catalog fixture')
    Wait-For { (Control 'PlayAll').Current.IsEnabled -and (Control 'Favorite').Current.IsEnabled } 'catalog song actions'
    (Control 'Favorite').GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Wait-For { (Get-Content -Raw -Encoding UTF8 $state | ConvertFrom-Json).OnlineTracks[0].Favorite } 'catalog favorite saved'
    (Control 'PlaylistPage').GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
    Wait-For { (Control 'NewList').Current.IsEnabled } 'playlist page'
    (Control 'NewList').GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Wait-For { (Control 'ListName').Current.IsEnabled } 'new playlist'
    (Control 'ListName').GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue('Mixed')
    (Control 'IncludeQueue').GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern).Toggle()
    (Control 'SaveList').GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Wait-For {
        $data = Get-Content -Raw -Encoding UTF8 $state | ConvertFrom-Json
        $data.Playlists.Count -eq 1 -and $data.Playlists[0].Tracks.Count -eq 2 -and $data.Playlists[0].Tracks[1] -eq $id
    } 'mixed playlist saved'
    Snapshot 750 540 'NewList'
    Snapshot 1000 670 'NewList'
    (Control 'RenameList').GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Wait-For { (Control 'ListName').Current.IsEnabled } 'rename playlist'
    (Control 'ListName').GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue('Renamed')
    (Control 'SaveList').GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Wait-For { (Get-Content -Raw -Encoding UTF8 $state | ConvertFrom-Json).Playlists[0].Name -eq 'Renamed' } 'playlist renamed'
    Write-Host 'PASS: favorite a catalog song, save mixed queue as playlist and rename'
    foreach ($page in 'OnlinePage', 'CloudPage', 'SettingsPage') {
        $nav = (Control $page).GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
        $nav.Select()
        $button = @{ OnlinePage = 'FindOnline'; CloudPage = 'SyncedFolder'; SettingsPage = 'Resume' }[$page]
        Wait-For { (Control $button).Current.IsEnabled } $page
        Snapshot 1000 670 $button
        Snapshot 750 540 $button
    }
    (Control 'Resume').GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern).Toggle()
    Wait-For { (Get-Content -Raw -Encoding UTF8 $state | ConvertFrom-Json).ResumePosition -eq $false } 'save settings'
    (Control 'OnlinePage').GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
    Wait-For { (Control 'ManageSources').Current.IsEnabled } 'LX source shortcut'
    (Control 'ManageSources').GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Wait-For { (Control 'ScriptUrl').Current.IsEnabled } 'LX settings'
    (Control 'ScriptUrl').GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue('file:///bad.js')
    (Control 'AddScript').GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Wait-For { (Control 'ScriptStatus').Current.Name -like '*HTTPS*' } 'reject unsafe LX address'
    Snapshot 750 540 'ImportScript'
    Snapshot 1000 670 'ImportScript'
    Write-Host 'PASS: LX settings shortcut, compact layout and script address validation'
    Write-Host 'PASS: online, cloud and settings navigation and preference persistence'
    if (!$app.CloseMainWindow() -or !$app.WaitForExit(15000) -or $app.ExitCode -ne 0) { throw 'Unclean second exit' }
    $app.Dispose()
    $app = Start-Process -FilePath $Exe -PassThru
    Wait-For { $app.MainWindowTitle -like '*VSound*' -and $app.Responding } 'playlist relaunch'
    $window = [System.Windows.Automation.AutomationElement]::FromHandle($app.MainWindowHandle)
    Wait-For { (Control 'NowTitle').Current.Name -like '*sample*' } 'mixed queue relaunch'
    foreach ($page in 'FavoritesPage', 'PlaylistPage') {
        (Control $page).GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
        (Control 'Search').GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue('Catalog fixture')
        Wait-For { (Control 'PlayAll').Current.IsEnabled -and (Control 'AddTrack').Current.IsEnabled } "catalog entry in $page"
    }
    if (!$app.CloseMainWindow() -or !$app.WaitForExit(15000) -or $app.ExitCode -ne 0) { throw 'Unclean third exit' }
    Write-Host 'PASS: catalog entry restored in favorites and playlist after restart'
    Write-Host 'PASS: favorite, restore without autoplay, both window sizes and clean exit'
} finally {
    if (!$app.HasExited) { $app.Kill() }
    $app.Dispose()
}
