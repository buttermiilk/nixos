param(
    [Parameter(Mandatory)][string]$Destination,
    [Parameter(Mandatory)][string]$Cache
)

$ErrorActionPreference = 'Stop'
$catalog = Get-Content -LiteralPath "$PSScriptRoot\apps.json" -Raw | ConvertFrom-Json
$selected = @(Select-String -LiteralPath "$PSScriptRoot\apps.md" -Pattern '^- \[[xX]\] ' |
    ForEach-Object { $_.Line.Substring(6).Trim() })
$plan = @($catalog | Where-Object {
    $label = $_.name
    ($_.requiredBy -and $_.requiredBy -in $selected) -or
        ($null -ne ($selected | Where-Object { $_ -eq $label -or $_.StartsWith("$label (") }))
})
foreach ($label in $selected) {
    if (-not ($plan | Where-Object { $label -eq $_.name -or $label.StartsWith("$($_.name) (") })) {
        throw "No installer or source has been configured for $label."
    }
}
if (-not $plan.Count) { return }

$null = New-Item -ItemType Directory -Path $Cache, $Destination -Force
foreach ($app in $plan) {
    Write-Host "Staging $($app.name)"
    if ($app.kind -eq 'visualstudio') {
        $layout = Join-Path $Cache 'visual-studio-layout'
        if (-not (Test-Path -LiteralPath "$layout\vs_community.exe" -PathType Leaf)) {
            $bootstrapper = Join-Path $Cache 'vs_community.exe'
            if (-not (Test-Path -LiteralPath $bootstrapper -PathType Leaf)) {
                Invoke-WebRequest -UseBasicParsing -Uri $app.url -OutFile $bootstrapper
            }
            if ((Get-FileHash -LiteralPath $bootstrapper).Hash -ne $app.sha256 -or
                (Get-AuthenticodeSignature -LiteralPath $bootstrapper).Status -ne 'Valid') {
                throw 'The Visual Studio bootstrapper signature failed validation.'
            }
            $layoutArgs = "--layout `"$layout`" --add Microsoft.VisualStudio.Workload.NativeDesktop --includeRecommended --lang en-US --quiet --wait --norestart"
            $result = Start-Process -FilePath $bootstrapper -ArgumentList $layoutArgs -Wait -PassThru
            if ($result.ExitCode -notin 0, 3010) { throw "Visual Studio layout failed with code $($result.ExitCode)." }
        }
        if ((Get-FileHash -LiteralPath "$layout\vs_community.exe").Hash -ne $app.sha256) {
            throw "Use the Visual Studio layout created with the pinned $($app.version) bootstrapper."
        }
        $verifyArgs = "--layout `"$layout`" --verify --quiet --wait"
        $result = Start-Process -FilePath "$layout\vs_community.exe" -ArgumentList $verifyArgs -Wait -PassThru
        if ($result.ExitCode -notin 0, 3010) { throw "Visual Studio layout verification failed with code $($result.ExitCode)." }
        $archive = Join-Path $Destination 'visual-studio-layout.tar'
        & tar.exe -cf $archive -C $layout .
        if ($LASTEXITCODE -ne 0) { throw "Archiving the Visual Studio layout failed with code $LASTEXITCODE." }
        $app | Add-Member -NotePropertyName archiveSha256 -NotePropertyValue (Get-FileHash -LiteralPath $archive).Hash
        continue
    }
    if (-not $app.file) { throw "The $($app.name) catalog entry is missing a filename." }
    $local = Join-Path $Cache $app.file
    if (-not (Test-Path -LiteralPath $local -PathType Leaf)) {
        if (-not $app.url) { throw "Prepare the $($app.name) bundle in $Cache before building." }
        $partial = "$local.$([guid]::NewGuid()).partial"
        try {
            Invoke-WebRequest -UseBasicParsing -Uri $app.url -OutFile $partial
            if ((Get-FileHash -LiteralPath $partial).Hash -ne $app.sha256) { throw "$($app.name) installer hash mismatch." }
            Move-Item -LiteralPath $partial -Destination $local
        } finally {
            Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue
        }
    }
    if ((Get-FileHash -LiteralPath $local).Hash -ne $app.sha256) { throw "$($app.name) cached installer hash mismatch." }
    Copy-Item -LiteralPath $local -Destination $Destination
}
ConvertTo-Json -InputObject $plan -Depth 6 | Set-Content -LiteralPath "$Destination\install.json" -Encoding UTF8
