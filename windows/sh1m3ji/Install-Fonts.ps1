$ErrorActionPreference = 'Stop'
$fontsDir = Join-Path $PSScriptRoot 'Fonts'
if (-not (Test-Path -LiteralPath $fontsDir -PathType Container)) { return }

$files = @(Get-ChildItem -LiteralPath $fontsDir -File | Where-Object {
    $_.Extension -in '.ttf', '.otf', '.ttc'
})
if (-not $files.Count) { return }

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class RinFontInstaller {
    [DllImport("gdi32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    public static extern int AddFontResourceW(string lpszFilename);
}
'@

$systemFonts = Join-Path $env:WINDIR 'Fonts'
$registryKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts'
if (-not (Test-Path -LiteralPath $registryKey)) {
    New-Item -Path $registryKey -Force | Out-Null
}

foreach ($file in $files) {
    $target = Join-Path $systemFonts $file.Name
    if (-not (Test-Path -LiteralPath $target -PathType Leaf)) {
        Copy-Item -LiteralPath $file.FullName -Destination $target -Force
    }
    $suffix = if ($file.Extension -ieq '.otf') { 'OpenType' } else { 'TrueType' }
    $regName = "$($file.BaseName) ($suffix)"
    New-ItemProperty -LiteralPath $registryKey -Name $regName -Value $file.Name -PropertyType String -Force | Out-Null
    $null = [RinFontInstaller]::AddFontResourceW($target)
}
Write-Host "Installed $($files.Count) bundled fonts."
