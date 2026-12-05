param([Parameter(Mandatory)][string]$Payload)

$ErrorActionPreference = 'Stop'
$age = Join-Path $PSScriptRoot 'age.exe'
Add-Type -AssemblyName System.IO.Compression

function Set-PrivateAcl([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return }
    $acl = [Security.AccessControl.FileSecurity]::new()
    $owner = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $acl.SetOwner($owner)
    $acl.SetAccessRuleProtection($true, $false)
    $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($owner, 'FullControl', 'Allow'))
    Set-Acl -LiteralPath $path -AclObject $acl
}

function Write-PrivateStream([IO.Stream]$source, [string]$path, [switch]$OverwriteConfig) {
    if ((Test-Path -LiteralPath $path) -and -not $OverwriteConfig) {
        Write-Warning "An existing identity file was preserved: $([IO.Path]::GetFileName($path))"
        return
    }
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    $temporary = "$path.$([guid]::NewGuid()).partial"
    $target = [IO.File]::Open($temporary, 'CreateNew', 'Write', 'None')
    $target.Dispose()
    try {
        Set-PrivateAcl $temporary
        $target = [IO.File]::Open($temporary, 'Open', 'Write', 'None')
        try {
            $source.CopyTo($target)
        } finally {
            $target.Dispose()
        }
        if (Test-Path -LiteralPath $path) {
            [IO.File]::Delete($path)
        }
        [IO.File]::Move($temporary, $path)
    } finally {
        if (Test-Path -LiteralPath $temporary) {
            [IO.File]::Delete($temporary)
        }
    }
}

function Apply-GitIdentity([string]$gitJsonPath) {
    if (-not (Test-Path -LiteralPath $gitJsonPath -PathType Leaf)) { return $false }
    $git = (Get-Command git.exe -ErrorAction SilentlyContinue | Select-Object -First 1).Source
    if (-not $git) {
        $git = @(
            "$env:ProgramFiles\Git\cmd\git.exe"
            "$env:LOCALAPPDATA\Programs\Git\cmd\git.exe"
            "$env:LOCALAPPDATA\Git\cmd\git.exe"
        ) | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    }
    if (-not $git) { return $true }
    $settings = Get-Content -LiteralPath $gitJsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($key in 'user.name', 'user.email', 'user.signingkey', 'commit.gpgsign', 'tag.gpgsign', 'gpg.format') {
        $entryValue = $settings.PSObject.Properties[$key]
        if (-not $entryValue) { continue }
        & $git config --global --get $key *> $null
        if ($LASTEXITCODE -eq 1) {
            & $git config --global --replace-all $key $entryValue.Value
            if ($LASTEXITCODE -ne 0) { throw "Could not apply Git setting $key." }
        } elseif ($LASTEXITCODE -ne 0) {
            throw "Could not read Git setting $key."
        }
    }
    $gnupg = @(
        "${env:ProgramFiles(x86)}\GnuPG\bin\gpg.exe"
        "$env:ProgramFiles\GnuPG\bin\gpg.exe"
    ) | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    if ($gnupg) {
        & $git config --global --get gpg.program *> $null
        if ($LASTEXITCODE -eq 1) {
            & $git config --global gpg.program $gnupg
            if ($LASTEXITCODE -ne 0) { throw 'Could not configure Git to use native GnuPG.' }
        }
    }
    return $false
}

function Normalize-CodexConfig([string]$codexHome) {
    $codexConfig = Join-Path $codexHome 'config.toml'
    if (Test-Path -LiteralPath $codexConfig -PathType Leaf) {
        $raw = Get-Content -LiteralPath $codexConfig -Raw
        $fixed = $raw.Replace('/home/rin/', ($env:USERPROFILE.Replace('\', '/') + '/'))
        $fixed = $fixed.Replace('"/home/rin"', ('"' + $env:USERPROFILE.Replace('\', '/') + '"'))
        $fixed = [regex]::Replace($fixed, '(?m)^command\s*=\s*"/nix/store/[^"]*blender-mcp"\s*$', '')
        if ($fixed -ne $raw) {
            [IO.File]::WriteAllText($codexConfig, $fixed, [Text.UTF8Encoding]::new($false))
        }
    }
}

$codexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE '.codex' }
[Environment]::SetEnvironmentVariable('CODEX_HOME', $codexHome, 'User')
$env:CODEX_HOME = $codexHome
$claudeHome = Join-Path $env:USERPROFILE '.claude'
$flyHome = Join-Path $env:USERPROFILE '.fly'
$pgpHome = if ($env:GNUPGHOME) { $env:GNUPGHOME } else { Join-Path $env:APPDATA 'gnupg' }

Write-Host 'Enter the passphrase you chose when exporting the Windows identity and folders payload.'

if ($Payload.EndsWith('.tar.age', [StringComparison]::OrdinalIgnoreCase)) {
    $stage = Join-Path $env:USERPROFILE ".rin-restore-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    $null = New-Item -ItemType Directory -Path $stage
    try {
        $owner = [Security.Principal.WindowsIdentity]::GetCurrent().User
        $acl = [Security.AccessControl.DirectorySecurity]::new()
        $acl.SetOwner($owner)
        $acl.SetAccessRuleProtection($true, $false)
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            $owner, 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow'
        ))
        Set-Acl -LiteralPath $stage -AclObject $acl

        $decrypt = [Diagnostics.ProcessStartInfo]::new($age, "--decrypt `"$Payload`"")
        $decrypt.UseShellExecute = $false
        $decrypt.RedirectStandardOutput = $true
        $extract = [Diagnostics.ProcessStartInfo]::new("$env:SystemRoot\System32\tar.exe", "-xf - -C `"$stage`"")
        $extract.UseShellExecute = $false
        $extract.RedirectStandardInput = $true
        $ageProcess = [Diagnostics.Process]::Start($decrypt)
        try {
            $tarProcess = [Diagnostics.Process]::Start($extract)
            try {
                try {
                    $ageProcess.StandardOutput.BaseStream.CopyTo($tarProcess.StandardInput.BaseStream)
                } finally {
                    $tarProcess.StandardInput.Close()
                }
                $tarProcess.WaitForExit()
                $ageProcess.WaitForExit()
                if ($ageProcess.ExitCode -ne 0 -or $tarProcess.ExitCode -ne 0) {
                    throw 'Archive decryption or extraction failed.'
                }
            } finally {
                if (-not $tarProcess.HasExited) { $tarProcess.Kill(); $tarProcess.WaitForExit() }
                $tarProcess.Dispose()
            }
        } finally {
            if (-not $ageProcess.HasExited) { $ageProcess.Kill(); $ageProcess.WaitForExit() }
            $ageProcess.Dispose()
        }

        $mappings = @(
            @{ From = 'codex'; To = $codexHome; Private = $true }
            @{ From = 'claude'; To = $claudeHome; Private = $true }
            @{ From = 'fly'; To = $flyHome; Private = $true }
            @{ From = 'ssh'; To = (Join-Path $env:USERPROFILE '.ssh'); Private = $true }
            @{ From = 'pgp'; To = $pgpHome; Private = $true }
            @{ From = 'folders\Documents'; To = ([Environment]::GetFolderPath('MyDocuments', [Environment+SpecialFolderOption]::Create)); Private = $false }
            @{ From = 'folders\Downloads'; To = (Join-Path $env:USERPROFILE 'Downloads'); Private = $false }
            @{ From = 'folders\Videos'; To = ([Environment]::GetFolderPath('MyVideos', [Environment+SpecialFolderOption]::Create)); Private = $false }
            @{ From = 'folders\Pictures'; To = ([Environment]::GetFolderPath('MyPictures', [Environment+SpecialFolderOption]::Create)); Private = $false }
            @{ From = 'folders\Music'; To = ([Environment]::GetFolderPath('MyMusic', [Environment+SpecialFolderOption]::Create)); Private = $false }
            @{ From = 'folders\Desktop'; To = ([Environment]::GetFolderPath('DesktopDirectory', [Environment+SpecialFolderOption]::Create)); Private = $false }
        )
        foreach ($map in $mappings) {
            $src = Join-Path $stage $map.From
            if (-not (Test-Path -LiteralPath $src -PathType Container)) { continue }
            $dst = $map.To
            Write-Host "Restoring $($map.From) to $dst"
            if ($map.Private) {
                Get-ChildItem -LiteralPath $src -Recurse -File -Force | ForEach-Object {
                    $relative = $_.FullName.Substring($src.Length + 1)
                    $stream = $_.OpenRead()
                    try {
                        Write-PrivateStream $stream (Join-Path $dst $relative) -OverwriteConfig:(
                            $map.From -eq 'codex' -and $relative -ieq 'config.toml'
                        )
                    } finally {
                        $stream.Dispose()
                    }
                }
                continue
            }
            $null = New-Item -ItemType Directory -Path $dst -Force
            & robocopy.exe $src $dst /E /MOVE /COPY:DAT /DCOPY:DAT /XJ /XC /XN /XO /R:1 /W:1 /NFL /NDL | Out-Null
            if ($LASTEXITCODE -ge 8) { throw "Restoring $($map.From) failed with robocopy code $LASTEXITCODE." }
        }
        Normalize-CodexConfig $codexHome
        $gitPending = Apply-GitIdentity (Join-Path $stage 'git.json')
        if ($gitPending) { throw 'Git still needs to be installed to apply the saved Git identity.' }
    } finally {
        Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
    }
    return
}

$request = [Diagnostics.ProcessStartInfo]::new()
$request.FileName = $age
$request.Arguments = '--decrypt "' + $Payload + '"'
$request.UseShellExecute = $false
$request.RedirectStandardOutput = $true
$plain = [IO.MemoryStream]::new()
try {
    $process = [Diagnostics.Process]::Start($request)
    try {
        $process.StandardOutput.BaseStream.CopyTo($plain)
        $process.WaitForExit()
        if ($process.ExitCode -ne 0) { throw 'Identity decryption failed.' }
    } finally {
        $process.Dispose()
    }
    $plain.Position = 0
    $zip = [IO.Compression.ZipArchive]::new($plain, 'Read', $true)
    try {
        $gitPending = $false
        foreach ($entry in $zip.Entries) {
            $name = $entry.FullName
            $entryStream = $entry.Open()
            try {
                if ($name -cmatch '^codex/([A-Za-z0-9_./-]{1,180})$' -and $name -notmatch '\.\.') {
                    $rel = $Matches[1].Replace('/', '\')
                    Write-PrivateStream $entryStream (Join-Path $codexHome $rel) -OverwriteConfig:($rel -ieq 'config.toml')
                } elseif ($name -cmatch '^claude/([A-Za-z0-9_./-]{1,180})$' -and $name -notmatch '\.\.') {
                    $rel = $Matches[1].Replace('/', '\')
                    Write-PrivateStream $entryStream (Join-Path $claudeHome $rel)
                } elseif ($name -cmatch '^fly/(config\.yml|state\.yml)$') {
                    Write-PrivateStream $entryStream (Join-Path $flyHome $Matches[1])
                } elseif ($name -cmatch '^ssh/([A-Za-z0-9_-]{1,72}(?:\.pub)?)$') {
                    Write-PrivateStream $entryStream (Join-Path $env:USERPROFILE ".ssh\$($Matches[1])")
                } elseif ($name -match '^pgp/(common\.conf|pubring\.(?:kbx|gpg)|trustdb\.gpg|public-keys\.d/pubring\.db(?:-wal)?|private-keys-v1\.d/[0-9a-f]{40}\.key|openpgp-revocs\.d/[0-9a-f]{40}\.rev)$') {
                    Write-PrivateStream $entryStream (Join-Path $pgpHome $Matches[1].Replace('/', '\'))
                } elseif ($name -ceq 'git.json') {
                    $tmpGit = Join-Path $env:TEMP "rin-git-$([guid]::NewGuid()).json"
                    try {
                        Write-PrivateStream $entryStream $tmpGit -OverwriteConfig
                        $gitPending = Apply-GitIdentity $tmpGit
                    } finally {
                        Remove-Item -LiteralPath $tmpGit -Force -ErrorAction SilentlyContinue
                    }
                } else {
                    throw "The identity payload contains an unexpected entry: $name"
                }
            } finally {
                $entryStream.Dispose()
            }
        }
        Normalize-CodexConfig $codexHome
        if ($gitPending) { throw 'Git still needs to be installed to apply the saved Git identity.' }
    } finally {
        $zip.Dispose()
    }
} finally {
    [Array]::Clear($plain.GetBuffer(), 0, $plain.Capacity)
    $plain.Dispose()
}
