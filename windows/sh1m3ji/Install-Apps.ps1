param([switch]$RestorePrerequisitesOnly)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$assets = Join-Path $PSScriptRoot 'Apps'
if (-not (Test-Path -LiteralPath "$assets\install.json" -PathType Leaf)) { return }

$state = Join-Path $env:LOCALAPPDATA 'RinSetup\apps'
$portable = Join-Path $env:LOCALAPPDATA 'Programs\RinSetup'
$bin = Join-Path $portable 'bin'
$menu = Join-Path ([Environment]::GetFolderPath('Programs')) 'Rin Setup'
$installerDrop = Join-Path $env:USERPROFILE 'Downloads\Installers'
$null = New-Item -ItemType Directory -Path $state, $bin, $menu, $installerDrop -Force
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
if ($bin -notin ($userPath -split ';')) {
    [Environment]::SetEnvironmentVariable('Path', "$bin;$userPath", 'User')
}
$env:Path = "$bin;$env:Path"

function New-Shortcut([string]$shortcutPath, [string]$targetPath, [string]$arguments = '', [string]$description = '', [string]$iconLocation = '') {
    $null = New-Item -ItemType Directory -Path (Split-Path -Parent $shortcutPath) -Force
    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($shortcutPath)
    $shortcut.TargetPath = $targetPath
    $shortcut.WorkingDirectory = Split-Path -Parent $targetPath
    if ($arguments) { $shortcut.Arguments = $arguments }
    if ($description) { $shortcut.Description = $description }
    if ($iconLocation) { $shortcut.IconLocation = $iconLocation }
    $shortcut.Save()
}

function Run-Installer([string]$file, [string]$arguments, [switch]$InstallerOnly) {
    # Start-Process -Wait also waits for everything the installer starts. -InstallerOnly is for
    # installers that open their app when done, which would otherwise hold setup until it closes.
    $launch = @{ FilePath = $file; PassThru = $true }
    if (-not $InstallerOnly) { $launch.Wait = $true }
    if ($arguments) { $launch.ArgumentList = $arguments }
    $result = Start-Process @launch
    if ($InstallerOnly) {
        $null = $result.Handle  # keeps the exit code readable after the process ends
        $result.WaitForExit()
    }
    if ($result.ExitCode -notin 0, 1641, 3010) {
        throw "Installer exited with code $($result.ExitCode)."
    }
}

function Install-Portable($app, [string]$source) {
    $directory = Join-Path $portable "$($app.id)-$($app.version)"
    $null = New-Item -ItemType Directory -Path $directory -Force
    if ($app.kind -in 'zip', 'codex') {
        Expand-Archive -LiteralPath $source -DestinationPath $directory -Force
    } else {
        Copy-Item -LiteralPath $source -Destination (Join-Path $directory $app.file) -Force
    }
    if ($app.commands) {
        foreach ($alias in $app.commands.PSObject.Properties) {
            $command = Join-Path $directory $alias.Value
            if (-not (Test-Path -LiteralPath $command -PathType Leaf)) { throw "Missing packaged executable for $($alias.Name)." }
            Set-Content -LiteralPath "$bin\$($alias.Name).cmd" -Value "@`"$command`" %*" -Encoding ASCII
        }
    }
    if ($app.shortcut) {
        $path = Join-Path $directory $app.shortcut
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw 'Missing GUI entry point.' }
        New-Shortcut "$menu\$($app.name).lnk" $path
    }
}

function Install-PowerShell7($app, [string]$source) {
    $pwshDir = Join-Path $env:ProgramFiles 'PowerShell\7'
    $null = New-Item -ItemType Directory -Path $pwshDir -Force
    Expand-Archive -LiteralPath $source -DestinationPath $pwshDir -Force
    $pwshExe = Join-Path $pwshDir 'pwsh.exe'
    if (-not (Test-Path -LiteralPath $pwshExe -PathType Leaf)) {
        throw 'PowerShell 7 extraction did not produce pwsh.exe.'
    }
    $machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    if ($pwshDir -notin ($machinePath -split ';')) {
        [Environment]::SetEnvironmentVariable('Path', "$pwshDir;$machinePath", 'Machine')
    }
    $env:Path = "$pwshDir;$env:Path"
    $programs = [Environment]::GetFolderPath('Programs')
    New-Shortcut (Join-Path $programs 'PowerShell\PowerShell 7 (x64).lnk') $pwshExe '-ExecutionPolicy RemoteSigned' 'PowerShell 7' "$pwshExe,0"
}

function Install-OhMyPosh($app, [string]$source) {
    $ompExe = Join-Path $bin 'oh-my-posh.exe'
    Copy-Item -LiteralPath $source -Destination $ompExe -Force

    $ompHome = Join-Path $env:LOCALAPPDATA 'Programs\oh-my-posh'
    $themesDir = Join-Path $ompHome 'themes'
    $null = New-Item -ItemType Directory -Path $themesDir -Force
    $themesArchive = Join-Path $assets $app.themesFile
    Expand-Archive -LiteralPath $themesArchive -DestinationPath $themesDir -Force
    if (-not (Test-Path -LiteralPath (Join-Path $themesDir 'powerlevel10k_classic.omp.json') -PathType Leaf)) {
        throw 'The Oh My Posh archive is missing the Powerlevel10k Classic theme.'
    }
    [Environment]::SetEnvironmentVariable('POSH_THEMES_PATH', $themesDir, 'User')
    $env:POSH_THEMES_PATH = $themesDir

    $profileBlock = @'
$ompExe = Join-Path $env:LOCALAPPDATA 'Programs\RinSetup\bin\oh-my-posh.exe'
$ompTheme = Join-Path $env:LOCALAPPDATA 'Programs\oh-my-posh\themes\powerlevel10k_classic.omp.json'
if ((Test-Path -LiteralPath $ompExe) -and (Test-Path -LiteralPath $ompTheme)) {
    & $ompExe init pwsh --config $ompTheme | Invoke-Expression
}
Clear-Host
Write-Host 'Hey there!'
Write-Host "I'm Yomikawa in a terminal. Work your heart out!"
Write-Host ''
'@
    $documents = [Environment]::GetFolderPath('MyDocuments', [Environment+SpecialFolderOption]::Create)
    foreach ($folder in 'PowerShell', 'WindowsPowerShell') {
        $profileDir = Join-Path $documents $folder
        $null = New-Item -ItemType Directory -Path $profileDir -Force
        $profilePath = Join-Path $profileDir 'Microsoft.PowerShell_profile.ps1'
        [IO.File]::WriteAllText($profilePath, $profileBlock, [Text.UTF8Encoding]::new($false))
    }
    # Windows PowerShell 5.1 defaults to Restricted, which refuses the profile above with an error
    # in every window. RemoteSigned for this user, as PowerShell 7 uses. (The registry value is what
    # Set-ExecutionPolicy -Scope CurrentUser writes; the cmdlet errors under a Bypass process.)
    $policyKey = 'HKCU:\Software\Microsoft\PowerShell\1\ShellIds\Microsoft.PowerShell'
    if (-not (Test-Path -LiteralPath $policyKey)) { $null = New-Item -Path $policyKey -Force }
    New-ItemProperty -Path $policyKey -Name ExecutionPolicy -Value 'RemoteSigned' -PropertyType String -Force | Out-Null
}

function Write-WindowsTerminalSettings {
    $pwshExe = Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe'
    $pwshGuid = '{574e775e-4f2a-5b96-ac1e-a2962a402336}'
    $settings = [ordered]@{
        '$help' = 'https://aka.ms/terminal-documentation'
        '$schema' = 'https://aka.ms/terminal-profiles-schema'
        defaultProfile = $pwshGuid
        initialCols = 80
        initialRows = 27
        launchMode = 'default'
        windowingBehavior = 'useNew'
        firstWindowPreference = 'defaultProfile'
        profiles = [ordered]@{
            defaults = [ordered]@{
                font = [ordered]@{
                    face = 'FantasqueSansM Nerd Font Mono'
                    size = 13
                }
            }
            list = @(
                [ordered]@{
                    guid = $pwshGuid
                    name = 'PowerShell 7'
                    commandline = "`"$pwshExe`" -ExecutionPolicy RemoteSigned"
                    startingDirectory = '%USERPROFILE%'
                    hidden = $false
                }
                [ordered]@{
                    guid = '{61c54bbd-c2c6-5271-96e7-009a87ff44bf}'
                    name = 'Windows PowerShell'
                    commandline = '%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe'
                    hidden = $false
                }
                [ordered]@{
                    guid = '{0caa0dad-35be-5f56-a8ff-afceeeaa6101}'
                    name = 'Command Prompt'
                    commandline = '%SystemRoot%\System32\cmd.exe'
                    hidden = $false
                }
            )
        }
    }
    $json = $settings | ConvertTo-Json -Depth 8
    foreach ($dir in @(
        (Join-Path $env:LOCALAPPDATA 'Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState')
        (Join-Path $env:LOCALAPPDATA 'Microsoft\Windows Terminal')
    )) {
        $null = New-Item -ItemType Directory -Path $dir -Force
        [IO.File]::WriteAllText((Join-Path $dir 'settings.json'), $json, [Text.UTF8Encoding]::new($false))
    }
}

function Install-WindowsTerminal($app, [string]$source) {
    Install-Appx $app $source
    Write-WindowsTerminalSettings
}

function Update-CodexWindowsConfig {
    $codexHome = Join-Path $env:USERPROFILE '.codex'
    $null = New-Item -ItemType Directory -Path $codexHome -Force
    [Environment]::SetEnvironmentVariable('CODEX_HOME', $codexHome, 'User')
    $env:CODEX_HOME = $codexHome

    $configPath = Join-Path $codexHome 'config.toml'
    if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) { return }
    $content = Get-Content -LiteralPath $configPath -Raw
    $updated = $content.Replace('/home/rin/', ($env:USERPROFILE.Replace('\', '/') + '/'))
    $updated = $updated.Replace('"/home/rin"', ('"' + $env:USERPROFILE.Replace('\', '/') + '"'))
    # Replace Nix store blender-mcp command if present; Install-BlenderMcp registers the Windows venv server.
    $updated = [regex]::Replace(
        $updated,
        '(?m)^command\s*=\s*"/nix/store/[^"]*blender-mcp"\s*$',
        ''
    )
    if ($updated -ne $content) {
        [IO.File]::WriteAllText($configPath, $updated, [Text.UTF8Encoding]::new($false))
    }
}

function Install-Codex($app, [string]$source) {
    Copy-Item -LiteralPath $source -Destination (Join-Path $installerDrop $app.file) -Force
    Install-Portable $app $source
    $directory = Join-Path $portable "$($app.id)-$($app.version)"
    $exe = Join-Path $directory 'codex-x86_64-pc-windows-msvc.exe'
    if (Test-Path -LiteralPath $exe -PathType Leaf) {
        Copy-Item -LiteralPath $exe -Destination (Join-Path $bin 'codex.exe') -Force
    }
    Update-CodexWindowsConfig
}

function Install-Roblox($app, [string]$source) {
    $staged = Join-Path $installerDrop 'RobloxPlayerInstaller.exe'
    Copy-Item -LiteralPath $source -Destination $staged -Force

    # RobloxPlayerInstaller.exe blocks installation when invoked with Administrator privileges.
    # Run the installer de-elevated under Rin's interactive user token via Scheduled Tasks, then ensure shortcuts exist.
    $taskName = "RinRobloxInstall-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    $action = New-ScheduledTaskAction -Execute $staged -Argument $app.args
    $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Limited
    Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Force | Out-Null
    try {
        Start-ScheduledTask -TaskName $taskName
        $deadline = (Get-Date).AddMinutes(3)
        while ((Get-Date) -lt $deadline) {
            $task = Get-ScheduledTask -TaskName $taskName
            if ($task.State -ne 'Running') { break }
            Start-Sleep -Seconds 2
        }
    } finally {
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
    }

    $robloxPlayer = Get-ChildItem -Path "$env:LOCALAPPDATA\Roblox\Versions\*\RobloxPlayerBeta.exe" -File -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    $targetExe = if ($robloxPlayer) {
        $launcher = Join-Path $robloxPlayer.DirectoryName 'RobloxPlayerLauncher.exe'
        if (Test-Path -LiteralPath $launcher -PathType Leaf) { $launcher } else { $robloxPlayer.FullName }
    } else {
        $staged
    }
    $targetArgs = if ($robloxPlayer) { '-app' } else { '' }
    $desktopShortcut = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Roblox Player.lnk'
    $startMenuShortcut = Join-Path ([Environment]::GetFolderPath('Programs')) 'Roblox\Roblox Player.lnk'
    if (-not (Test-Path -LiteralPath $desktopShortcut -PathType Leaf)) {
        New-Shortcut $desktopShortcut $targetExe $targetArgs 'Roblox Player' "$targetExe,0"
    }
    if (-not (Test-Path -LiteralPath $startMenuShortcut -PathType Leaf)) {
        New-Shortcut $startMenuShortcut $targetExe $targetArgs 'Roblox Player' "$targetExe,0"
    }
}

function Install-DiscordPhoenix($app, [string]$source) {
    Copy-Item -LiteralPath $source -Destination (Join-Path $installerDrop 'DiscordPhoenixSetup.exe') -Force
    # The Phoenix installer opens Discord Phoenix when it finishes; close it again.
    Run-Installer $source $app.args -InstallerOnly
    $phoenixExe = Join-Path $env:LOCALAPPDATA 'DiscordPhoenix\app\Discord.exe'
    for ($i = 0; $i -lt 30; $i++) {
        $running = @(Get-Process -Name 'Discord' -ErrorAction SilentlyContinue | Where-Object {
            $_.Path -and $_.Path -ieq $phoenixExe
        })
        if ($running.Count) {
            $running | Stop-Process -Force -ErrorAction SilentlyContinue
            break
        }
        Start-Sleep -Seconds 1
    }
}

function Install-Vencord($app, [string]$source) {
    # DiscordSetup.exe --silent may still be unpacking or have launched Discord.exe, which locks app.asar.
    $discordDir = Join-Path $env:LOCALAPPDATA 'Discord'
    for ($i = 0; $i -lt 30; $i++) {
        $asar = Get-ChildItem -Path "$discordDir\app-*\resources\app.asar" -File -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($asar) { break }
        Start-Sleep -Seconds 1
    }
    Get-Process -Name 'Discord' -ErrorAction SilentlyContinue | Where-Object {
        $_.Path -and $_.Path -like "$discordDir\*"
    } | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 1

    $prevErrorAction = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $argList = $app.args -split '\s+'
        $output = & $source @argList 2>&1
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevErrorAction
    }
    if ($output) { $output | ForEach-Object { Write-Host "$_" } }
    if ($code -ne 0) {
        throw "Installer exited with code $code."
    }
}

function Install-ZenBrowser($app, [string]$source) {
    Run-Installer $source $app.args

    $zenExe = @(
        (Join-Path $env:ProgramFiles 'Zen Browser\zen.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Zen Browser\zen.exe')
    ) | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    if (-not $zenExe) { throw 'Zen Browser installed, but zen.exe was not found.' }

    # Mirror NixOS home/rin/modules/browser.nix policies and force-installed extensions.
    $extensionSlugs = [ordered]@{
        'firefox@tampermonkey.net'      = 'tampermonkey'
        '@windscribeff'                 = 'windscribe'
        'addon@darkreader.org'          = 'darkreader'
        'sponsorBlocker@ajay.app'       = 'sponsorblock'
        'authenticator@mymindstorm'     = 'auth-helper'
        'redirector@einaregilsson.com'  = 'redirector'
        'deArrow@ajay.app'              = 'dearrow'
        'uBlock0@raymondhill.net'       = 'ublock-origin'
    }
    $extensionSettings = [ordered]@{}
    foreach ($id in $extensionSlugs.Keys) {
        $slug = $extensionSlugs[$id]
        $extensionSettings[$id] = [ordered]@{
            install_url       = "https://addons.mozilla.org/firefox/downloads/latest/$slug/latest.xpi"
            installation_mode = 'force_installed'
        }
    }
    $policiesDir = Join-Path (Split-Path -Parent $zenExe) 'distribution'
    $null = New-Item -ItemType Directory -Path $policiesDir -Force
    $policies = [ordered]@{
        policies = [ordered]@{
            DisableTelemetry        = $true
            DontCheckDefaultBrowser = $true
            ExtensionSettings       = $extensionSettings
        }
    }
    [IO.File]::WriteAllText(
        (Join-Path $policiesDir 'policies.json'),
        ($policies | ConvertTo-Json -Depth 6),
        [Text.UTF8Encoding]::new($false)
    )

    # Bind Zen's exact Windows install hash to Profiles/default so first launch does not
    # replace a restored profile with a brand-new empty one.
    $zenData = Join-Path $env:APPDATA 'zen'
    $defaultProfile = Join-Path $zenData 'Profiles\default'
    $null = New-Item -ItemType Directory -Path $defaultProfile -Force
    foreach ($stale in 'compatibility.ini', 'pkcs11.txt', 'lock', '.parentlock', 'parent.lock') {
        Remove-Item -LiteralPath (Join-Path $defaultProfile $stale) -Force -ErrorAction SilentlyContinue
    }

    $installsPath = Join-Path $zenData 'installs.ini'
    $profilesPath = Join-Path $zenData 'profiles.ini'
    $hashes = @()
    $dummyFolders = @()
    $bootstrapped = $false
    if (-not (Test-Path -LiteralPath $installsPath -PathType Leaf)) {
        $bootstrapped = $true
        $proc = Start-Process -FilePath $zenExe -ArgumentList '--headless' -PassThru
        try {
            $deadline = (Get-Date).AddSeconds(20)
            while ((Get-Date) -lt $deadline -and -not (Test-Path -LiteralPath $installsPath -PathType Leaf)) {
                Start-Sleep -Milliseconds 500
            }
            Start-Sleep -Seconds 1
        } finally {
            Get-Process -Name 'zen' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
            if ($proc -and -not $proc.HasExited) { $proc.WaitForExit(5000) | Out-Null }
            Start-Sleep -Seconds 1
        }
    }
    if (Test-Path -LiteralPath $installsPath -PathType Leaf) {
        foreach ($line in (Get-Content -LiteralPath $installsPath)) {
            if ($line -match '^\[([0-9A-Fa-f]+)\]\s*$') {
                $hashes += $Matches[1]
            } elseif ($line -match '^Default=(.+)$') {
                $rel = $Matches[1].Trim()
                if ($rel -and $rel -ine 'Profiles/default' -and $rel -ine 'Profiles\default') {
                    $dummyFolders += Join-Path $zenData ($rel.Replace('/', '\'))
                }
            }
        }
    }
    if ($bootstrapped) {
        $dummyFolders += @(Get-ChildItem -LiteralPath (Join-Path $zenData 'Profiles') -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -ine 'default' } | Select-Object -ExpandProperty FullName)
    }
    foreach ($dummy in ($dummyFolders | Sort-Object -Unique)) {
        if (Test-Path -LiteralPath $dummy -PathType Container) {
            Remove-Item -LiteralPath $dummy -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    $profilesIni = @()
    $installsIni = @()
    foreach ($hash in ($hashes | Sort-Object -Unique)) {
        $installsIni += "[$hash]"
        $installsIni += 'Default=Profiles/default'
        $installsIni += 'Locked=1'
        $installsIni += ''
        $profilesIni += "[Install$hash]"
        $profilesIni += 'Default=Profiles/default'
        $profilesIni += 'Locked=1'
        $profilesIni += ''
    }
    $profilesIni += @(
        '[Profile0]',
        'Name=default',
        'IsRelative=1',
        'Path=Profiles/default',
        'Default=1',
        '',
        '[General]',
        'StartWithLastProfile=1',
        'Version=2'
    )
    [IO.File]::WriteAllText($profilesPath, ($profilesIni -join "`r`n") + "`r`n", [Text.UTF8Encoding]::new($false))
    if ($installsIni.Count) {
        [IO.File]::WriteAllText($installsPath, ($installsIni -join "`r`n") + "`r`n", [Text.UTF8Encoding]::new($false))
    }
}

function Install-Sunbird($app, [string]$source) {
    $sunbirdHome = Join-Path $env:LOCALAPPDATA 'Sunbird'
    $null = New-Item -ItemType Directory -Path $sunbirdHome -Force
    $stagedDrop = Join-Path $installerDrop 'SunbirdSetup.exe'
    # Exclude Sunbird's directory and staged copy before writing binaries so Defender does not
    # false-positively quarantine sunbird.exe / phoenix.dll (open-source Discord Phoenix loader).
    foreach ($excludePath in $sunbirdHome, $stagedDrop) {
        try {
            Add-MpPreference -ExclusionPath $excludePath -ErrorAction Stop
        } catch {
            Write-Warning "Could not add Defender exclusion for ${excludePath}: $($_.Exception.Message)"
        }
    }
    Copy-Item -LiteralPath $source -Destination $stagedDrop -Force
    $launcher = Join-Path $sunbirdHome 'sunbird.exe'
    Copy-Item -LiteralPath $source -Destination $launcher -Force

    if ($app.loaderFile) {
        $loaderSource = Join-Path $assets $app.loaderFile
        if (Test-Path -LiteralPath $loaderSource -PathType Leaf) {
            Copy-Item -LiteralPath $loaderSource -Destination (Join-Path $sunbirdHome 'phoenix.dll') -Force
            Set-Content -LiteralPath (Join-Path $sunbirdHome 'version.txt') -Value $app.version -NoNewline -Encoding Ascii
        }
    }

    $phoenixExe = Join-Path $env:LOCALAPPDATA 'DiscordPhoenix\app\Discord.exe'
    $icon = if (Test-Path -LiteralPath $phoenixExe -PathType Leaf) { "$phoenixExe,0" } else { "$launcher,0" }
    $programs = [Environment]::GetFolderPath('Programs')
    $desktop = [Environment]::GetFolderPath('Desktop')
    New-Shortcut (Join-Path $programs 'Sunbird.lnk') $launcher '' 'Discord with Sunbird' $icon
    New-Shortcut (Join-Path $desktop 'Sunbird.lnk') $launcher '' 'Discord with Sunbird' $icon
    New-Shortcut (Join-Path $programs 'Sunbird (access gate only).lnk') $launcher '--no-runtime' 'Discord past the access gate, without plugins' $icon
}

function Install-BlenderMcp($app, [string]$source) {
    $directory = Join-Path $portable "$($app.id)-$($app.version)"
    $null = New-Item -ItemType Directory -Path $directory -Force
    Expand-Archive -LiteralPath $source -DestinationPath $directory -Force
    $blender = Get-ChildItem -Path "$env:ProgramFiles\Blender Foundation\Blender *\blender.exe" -File |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    $python = Join-Path $env:ProgramFiles 'Python314\python.exe'
    if (-not $blender -or -not (Test-Path -LiteralPath $python -PathType Leaf)) {
        throw 'Blender and Python need to be installed first.'
    }
    $addon = Join-Path $directory 'blender-mcp-addon.zip'
    Run-Installer $blender.FullName "--command extension install-file --repo user_default --enable `"$addon`""
    $venv = Join-Path $directory 'venv'
    Run-Installer $python "-m venv `"$venv`""
    $venvPython = Join-Path $venv 'Scripts\python.exe'
    Run-Installer $venvPython '-m pip install --disable-pip-version-check docutils "mcp[cli]>=1.2.0,<2" pyyaml'
    Update-CodexWindowsConfig
    $codex = Join-Path $bin 'codex.exe'
    if (-not (Test-Path -LiteralPath $codex -PathType Leaf)) {
        $codex = Join-Path $bin 'codex.cmd'
    }
    $server = Join-Path $directory 'run-server.py'
    & $codex mcp remove blender *> $null
    & $codex mcp add blender -- $venvPython $server
    if ($LASTEXITCODE -ne 0) { throw 'Could not register the Blender MCP server with Codex.' }
}

function Install-Appx($app, [string]$source) {
    $installed = Get-AppxPackage -Name $app.packageName | Where-Object { $_.Version -ge [version]$app.version }
    if ($installed) { return }
    if ($app.kind -eq 'appx-zip') {
        $expanded = Join-Path $env:TEMP "rin-appx-$([guid]::NewGuid())"
        try {
            Expand-Archive -LiteralPath $source -DestinationPath $expanded
            Add-AppxPackage -Path (Join-Path $expanded $app.nested)
        } finally {
            Remove-Item -LiteralPath $expanded -Recurse -Force -ErrorAction SilentlyContinue
        }
    } else {
        Add-AppxPackage -Path $source
    }
}

function Install-AltSnap($app, [string]$source) {
    $desktopTools = Join-Path $env:ProgramFiles 'RinSetup\Desktop'
    $dir = Join-Path $desktopTools 'AltSnap'
    $null = New-Item -ItemType Directory -Path $dir -Force
    Expand-Archive -LiteralPath $source -DestinationPath $dir -Force
    $iniSource = Join-Path $desktopTools 'AltSnap.ini'
    if (Test-Path -LiteralPath $iniSource -PathType Leaf) {
        Copy-Item -LiteralPath $iniSource -Destination (Join-Path $dir 'AltSnap.ini') -Force
    }
    if (-not (Test-Path -LiteralPath (Join-Path $dir 'AltSnap.exe') -PathType Leaf)) {
        throw 'AltSnap extraction did not produce AltSnap.exe.'
    }
}

function Install-AutoHotkey($app, [string]$source) {
    $dir = Join-Path $env:ProgramFiles 'RinSetup\Desktop\AutoHotkey'
    $null = New-Item -ItemType Directory -Path $dir -Force
    Expand-Archive -LiteralPath $source -DestinationPath $dir -Force
    if (-not (Test-Path -LiteralPath (Join-Path $dir 'AutoHotkey64.exe') -PathType Leaf)) {
        throw 'AutoHotkey extraction did not produce AutoHotkey64.exe.'
    }
}

function Install-FlowLauncher($app, [string]$source) {
    Expand-Archive -LiteralPath $source -DestinationPath $portable -Force
    $flowRoot = Join-Path $portable 'FlowLauncher'
    $flowExe = Join-Path $flowRoot 'Flow.Launcher.exe'
    if (-not (Test-Path -LiteralPath $flowExe -PathType Leaf)) {
        throw 'Flow Launcher extraction did not produce FlowLauncher\Flow.Launcher.exe.'
    }
    # Pre-seed portable UserData settings so Flow Launcher skips onboarding, starts hidden,
    # and does not register a duplicate startup entry alongside \RinSetup\Flow Launcher.
    $settingsDir = Join-Path $flowRoot "app-$($app.version)\UserData\Settings"
    $settingsFile = Join-Path $settingsDir 'Settings.json'
    if (-not (Test-Path -LiteralPath $settingsFile -PathType Leaf)) {
        $null = New-Item -ItemType Directory -Path $settingsDir -Force
        $settings = [ordered]@{
            Hotkey = 'Alt + Space'
            FirstLaunch = $false
            HideOnStartup = $true
            StartFlowLauncherOnSystemStartup = $false
            AutoUpdates = $false
            ColorScheme = 'System'
        }
        [IO.File]::WriteAllText($settingsFile, ($settings | ConvertTo-Json -Depth 4), [Text.UTF8Encoding]::new($false))
    }
}

function Install-VirtualDisplayDriver($app, [string]$source) {
    $vddDir = 'C:\VirtualDisplayDriver'
    $null = New-Item -ItemType Directory -Path $vddDir -Force
    Expand-Archive -LiteralPath $source -DestinationPath $vddDir -Force
    $desktopTools = Join-Path $env:ProgramFiles 'RinSetup\Desktop'
    $xmlSource = Join-Path $desktopTools 'vdd_settings.xml'
    if (Test-Path -LiteralPath $xmlSource -PathType Leaf) {
        Copy-Item -LiteralPath $xmlSource -Destination (Join-Path $vddDir 'vdd_settings.xml') -Force
    }
    $infPath = Join-Path $vddDir 'MttVDD.inf'
    $catPath = Join-Path $vddDir 'MttVDD.cat'
    if (-not (Test-Path -LiteralPath $infPath -PathType Leaf) -or -not (Test-Path -LiteralPath $catPath -PathType Leaf)) {
        throw 'Virtual Display Driver archive is missing MttVDD.inf or MttVDD.cat.'
    }

    # Trust the commercial SignPath Foundation driver-signing certificate so installation is silent.
    $sig = Get-AuthenticodeSignature -LiteralPath $catPath
    if ($sig -and $sig.SignerCertificate) {
        $store = New-Object System.Security.Cryptography.X509Certificates.X509Store('TrustedPublisher', 'LocalMachine')
        $store.Open('ReadWrite')
        try {
            $store.Add($sig.SignerCertificate)
        } finally {
            $store.Close()
        }
    }

    $nefconZip = Join-Path $assets $app.nefconFile
    $nefconTmp = Join-Path $env:TEMP "rin-nefcon-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    $null = New-Item -ItemType Directory -Path $nefconTmp -Force
    try {
        Expand-Archive -LiteralPath $nefconZip -DestinationPath $nefconTmp -Force
        $nefconc = Join-Path $nefconTmp 'x64\nefconc.exe'
        if (-not (Test-Path -LiteralPath $nefconc -PathType Leaf)) {
            throw 'NefCon archive is missing x64\nefconc.exe.'
        }
        $existing = @(Get-PnpDevice -Class Display -ErrorAction SilentlyContinue | Where-Object {
            $_.HardwareID -contains 'Root\MttVDD' -or $_.InstanceId -like 'ROOT\DISPLAY\*'
        })
        $prevErrorAction = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            if (-not $existing.Count) {
                $createOut = & $nefconc --create-device-node --class-name Display --class-guid 4D36E968-E325-11CE-BFC1-08002BE10318 --hardware-id 'Root\MttVDD' 2>&1
                $createCode = $LASTEXITCODE
                if ($createOut) { $createOut | ForEach-Object { Write-Host "$_" } }
                if ($createCode -notin 0, 3010) {
                    throw "nefconc --create-device-node exited with code $createCode."
                }
            }
            $installOut = & $nefconc --install-driver --inf-path $infPath 2>&1
            $installCode = $LASTEXITCODE
            if ($installOut) { $installOut | ForEach-Object { Write-Host "$_" } }
            if ($installCode -notin 0, 3010) {
                throw "nefconc --install-driver exited with code $installCode."
            }
        } finally {
            $ErrorActionPreference = $prevErrorAction
        }
    } finally {
        Remove-Item -LiteralPath $nefconTmp -Recurse -Force -ErrorAction SilentlyContinue
    }

    Start-Sleep -Seconds 3
    $styleScript = Join-Path $desktopTools 'Set-DesktopStyle.ps1'
    if (Test-Path -LiteralPath $styleScript -PathType Leaf) {
        & $styleScript -DisplayOnly
    }
}

function Install-VisualStudio($app) {
    $archive = Join-Path $assets 'visual-studio-layout.tar'
    if ((Get-FileHash -LiteralPath $archive).Hash -ne $app.archiveSha256) { throw 'Visual Studio layout hash mismatch.' }
    $scratch = Join-Path $env:SystemDrive "RinVS-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    $layout = Join-Path $scratch 'layout'
    $empty = Join-Path $scratch 'empty'
    $null = New-Item -ItemType Directory -Path $layout, $empty
    try {
        & tar.exe -xf $archive -C $layout
        if ($LASTEXITCODE -ne 0) { throw "Extracting the Visual Studio layout failed with code $LASTEXITCODE." }
        $bootstrapper = Join-Path $layout 'vs_community.exe'
        if ((Get-FileHash -LiteralPath $bootstrapper).Hash -ne $app.sha256) { throw 'Visual Studio bootstrapper hash mismatch.' }
        Run-Installer $bootstrapper '--noWeb --add Microsoft.VisualStudio.Workload.NativeDesktop --includeRecommended --quiet --wait --norestart'
    } finally {
        & robocopy.exe $empty $layout /MIR /R:0 /W:0 /NFL /NDL /NJH /NJS | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "Could not clean the temporary Visual Studio layout in $scratch." }
        Remove-Item -LiteralPath $scratch -Recurse -Force
    }
}

$plan = Get-Content -LiteralPath "$assets\install.json" -Raw | ConvertFrom-Json
if ($RestorePrerequisitesOnly) {
    $plan = $plan | Where-Object { $_.id -in 'Git.Git', 'GnuPG.Gpg4win', 'Python.Python.3.14' }
}
$failures = @()
foreach ($app in $plan) {
    if ($app.kind -eq 'asset') { continue }
    $done = Join-Path $state "$($app.id)-$($app.version)"
    if (Test-Path -LiteralPath $done) { continue }
    Write-Host "Installing $($app.name)"
    try {
        if ($app.file) {
            $installer = Join-Path $assets $app.file
            if ((Get-FileHash -LiteralPath $installer).Hash -ne $app.sha256) { throw 'Installer hash mismatch.' }
        }
        switch ($app.kind) {
            'msi' { Run-Installer msiexec.exe "/i `"$installer`" /qn /norestart $($app.args)" }
            'exe' {
                if ($app.runAs) {
                    # Some installers read their own file name (rustup-init acts as a rustc/cargo
                    # proxy under any other name), so run a copy under the expected one.
                    $named = Join-Path $env:TEMP "rin-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
                    $null = New-Item -ItemType Directory -Path $named
                    try {
                        $copy = Join-Path $named $app.runAs
                        Copy-Item -LiteralPath $installer -Destination $copy
                        Run-Installer $copy $app.args
                    } finally {
                        Remove-Item -LiteralPath $named -Recurse -Force -ErrorAction SilentlyContinue
                    }
                } else {
                    Run-Installer $installer $app.args
                }
            }
            'zip' { Install-Portable $app $installer }
            'portable' { Install-Portable $app $installer }
            'pwsh' { Install-PowerShell7 $app $installer }
            'oh-my-posh' { Install-OhMyPosh $app $installer }
            'windows-terminal' { Install-WindowsTerminal $app $installer }
            'codex' { Install-Codex $app $installer }
            'roblox' { Install-Roblox $app $installer }
            'discord-phoenix' { Install-DiscordPhoenix $app $installer }
            'sunbird' { Install-Sunbird $app $installer }
            'vencord' { Install-Vencord $app $installer }
            'zen-browser' { Install-ZenBrowser $app $installer }
            'altsnap' { Install-AltSnap $app $installer }
            'autohotkey' { Install-AutoHotkey $app $installer }
            'flow-launcher' { Install-FlowLauncher $app $installer }
            'vdd' { Install-VirtualDisplayDriver $app $installer }
            { $_ -in 'appx', 'appx-zip' } { Install-Appx $app $installer }
            'blender-mcp' { Install-BlenderMcp $app $installer }
            'visualstudio' { Install-VisualStudio $app }
            default { throw "Unknown installer kind $($app.kind)." }
        }
        $null = New-Item -ItemType File -Path $done
    } catch {
        $failures += $app.name
        Write-Warning "$($app.name) : $($_.Exception.GetBaseException().Message)"
    }
}
if ($failures.Count) { throw ('Some app installs need another attempt. ' + ($failures -join ', ')) }
