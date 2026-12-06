#Requires -RunAsAdministrator
# Run by "\RinSetup\Apply settings" (elevated, as Rin) at sign-in and daily: re-applies the O&O
# ShutUp10++ preset, then puts every declared setting (desired-state.json, from Nix) back.
# -Check only reports drift.
[CmdletBinding()]
param([switch]$Check)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $PSCommandPath
$state = Join-Path $env:LOCALAPPDATA 'RinSetup'
$log = Join-Path $state 'settings.log'
$null = New-Item -ItemType Directory -Path $state -Force
if ((Test-Path -LiteralPath $log) -and (Get-Item -LiteralPath $log).Length -gt 1MB) {
    Move-Item -LiteralPath $log -Destination "$log.old" -Force
}
Start-Transcript -LiteralPath $log -Append | Out-Null
try {
    $python = Join-Path $env:ProgramFiles 'Python314\python.exe'
    if (-not (Test-Path -LiteralPath $python -PathType Leaf)) { throw 'Python 3.14 is not installed.' }
    $arguments = @('-I', "$here\apply_state.py", '--state', "$here\desired-state.json")
    if ($Check) {
        $arguments += '--check'
    } else {
        $arguments += @('--status', (Join-Path $state 'settings-status.json'))
        $oosu, $preset = "$here\OOSU10.exe", "$here\ooshutup10.cfg"
        if ((Test-Path -LiteralPath $oosu) -and (Test-Path -LiteralPath $preset)) { $arguments += @('--oosu', $oosu, $preset) }
    }
    & $python @arguments | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "Some settings could not be applied (exit code $LASTEXITCODE)." }
} finally {
    Stop-Transcript | Out-Null
}
