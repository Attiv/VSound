# Run only against an unpacked release on a fresh hosted Windows runner.
param([Parameter(Mandatory)][string]$Exe)
$ErrorActionPreference = 'Stop'
$state = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'VSound\library.json'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or (Test-Path $state)) {
    throw 'The UI check requires a clean hosted runner, not a personal library.'
}
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing

function Wait-For([scriptblock]$condition, [string]$label) {
    $deadline = [DateTime]::UtcNow.AddSeconds(40)
    do {
        $app.Refresh()
        if ($app.HasExited) { throw "VSound exited with $($app.ExitCode) during $label" }
        if (& $condition) { return }
        Start-Sleep -Milliseconds 200
    } while ([DateTime]::UtcNow -lt $deadline)
    throw "Timeout during $label. Window: $($app.MainWindowTitle)"
}

function Control([string]$id) {
    $match = [System.Windows.Automation.PropertyCondition]::new(
        [System.Windows.Automation.AutomationElement]::AutomationIdProperty, $id)
    $window.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $match)
}

function Snapshot([int]$width, [int]$height) {
    $transform = $window.GetCurrentPattern([System.Windows.Automation.TransformPattern]::Pattern)
    $transform.Resize($width, $height)
    $transform.Move(0, 0)
    Start-Sleep -Milliseconds 450
    $rect = $window.Current.BoundingRectangle
    $button = (Control 'PlayAll').Current.BoundingRectangle
    if ($button.IsEmpty -or !$rect.Contains($button)) { throw "Play button clipped at $width" }
    try {
        $bitmap = [System.Drawing.Bitmap]::new([int]$rect.Width, [int]$rect.Height)
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        $graphics.CopyFromScreen([int]$rect.X, [int]$rect.Y, 0, 0, $bitmap.Size)
        $bitmap.Save((Join-Path $env:RUNNER_TEMP "VSound-$width.png"), [System.Drawing.Imaging.ImageFormat]::Png)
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
    Snapshot 1000 670
    Snapshot 750 540
    Write-Host "Playback status: $((Control 'Status').Current.Name)"
    if (!$app.CloseMainWindow() -or !$app.WaitForExit(15000) -or $app.ExitCode -ne 0) { throw 'Unclean exit' }
    $saved = Get-Content -Raw -Encoding UTF8 $state | ConvertFrom-Json
    if ($saved.Tracks.Count -ne 1 -or $saved.Queue.Current -ne $sample) { throw 'Session not saved' }
    Write-Host "PASS: launch, WAV import, search, resize, queue persistence and exit. Opened tracks: $($saved.Recent.Count)"
} finally {
    if (!$app.HasExited) { $app.Kill() }
    $app.Dispose()
}
