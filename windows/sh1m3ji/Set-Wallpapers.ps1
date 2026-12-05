$ErrorActionPreference = 'Stop'
$wallpaper = Join-Path $PSScriptRoot 'wallpaper.jpg'
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class RinDesktopDisplay {
    [DllImport("user32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    public static extern bool SystemParametersInfo(uint action, int parameter, string file, uint flags);

    [DllImport("user32.dll", SetLastError=true)]
    public static extern bool SystemParametersInfo(uint action, int parameter, IntPtr data, uint flags);
}
'@

# Enforce 125% (120 DPI) desktop scale instead of the 150% laptop panel default.
Set-ItemProperty -LiteralPath 'HKCU:\Control Panel\Desktop' -Name LogPixels -Type DWord -Value 120
Set-ItemProperty -LiteralPath 'HKCU:\Control Panel\Desktop' -Name Win8DpiScaling -Type DWord -Value 1
if (Test-Path -LiteralPath 'HKCU:\Control Panel\Desktop\WindowMetrics') {
    Set-ItemProperty -LiteralPath 'HKCU:\Control Panel\Desktop\WindowMetrics' -Name AppliedDPI -Type DWord -Value 120
}
if (Test-Path -LiteralPath 'HKCU:\Control Panel\Desktop\PerMonitorSettings') {
    Get-ChildItem -LiteralPath 'HKCU:\Control Panel\Desktop\PerMonitorSettings' -ErrorAction SilentlyContinue | ForEach-Object {
        Set-ItemProperty -LiteralPath $_.PSPath -Name DpiValue -Type DWord -Value ([uint32]::MaxValue)
    }
}
# SPI_SETLOGICALDPIOVERRIDE (0x009F) with -1 steps one notch down from 150% recommended to 125% live.
$null = [RinDesktopDisplay]::SystemParametersInfo(0x009F, -1, [IntPtr]::Zero, 1)

Set-ItemProperty -LiteralPath 'HKCU:\Control Panel\Desktop' -Name WallpaperStyle -Value '10'
Set-ItemProperty -LiteralPath 'HKCU:\Control Panel\Desktop' -Name TileWallpaper -Value '0'
$desktopSet = [RinDesktopDisplay]::SystemParametersInfo(20, 0, $wallpaper, 3)

Add-Type -AssemblyName System.Runtime.WindowsRuntime

$storage = [Windows.Storage.StorageFile, Windows.Storage, ContentType=WindowsRuntime]
$lockScreen = [Windows.System.UserProfile.LockScreen, Windows.System.UserProfile, ContentType=WindowsRuntime]
$extensions = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1
}

$operationBridge = $extensions | Where-Object {
    $_.IsGenericMethodDefinition -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
}
$pendingFile = $storage::GetFileFromPathAsync($wallpaper)
$fileTask = $operationBridge.MakeGenericMethod($storage).Invoke($null, @($pendingFile))
if (-not $fileTask.Wait(15000)) { throw 'Timed out opening the lock screen image.' }

$actionBridge = $extensions | Where-Object { $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncAction' }
$pendingSet = $lockScreen::SetImageFileAsync($fileTask.Result)
$actionTask = $actionBridge.Invoke($null, @($pendingSet))
if (-not $actionTask.Wait(15000)) { throw 'Timed out setting the lock screen image.' }
if (-not $desktopSet) { throw 'Windows could not refresh the desktop wallpaper for the current session.' }
