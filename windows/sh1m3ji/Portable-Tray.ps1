# The sh1m3ji tray: portable backups (mirroring NixOS's backup-and-reboot) and notices from the
# declared-settings task. Runs unelevated at sign-in from the "\RinSetup\Portable backup tray" task.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing

$mutex = New-Object Threading.Mutex($false, 'Local\RinPortableBackupTray')
if (-not $mutex.WaitOne(0)) { exit }

Add-Type -Namespace RinSetup -Name Native -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string id);
[DllImport("uxtheme.dll", EntryPoint = "#135")] public static extern int SetPreferredAppMode(int mode);
[DllImport("uxtheme.dll", EntryPoint = "#136")] public static extern void FlushMenuThemes();
'@
# Crisp icons at the display's scale, and notifications named "sh1m3ji" (not PowerShell).
$null = [RinSetup.Native]::SetProcessDPIAware()
$appId = 'RinSetup.PortableBackup'
$null = [RinSetup.Native]::SetCurrentProcessExplicitAppUserModelID($appId)
# Menus follow the Windows app theme, like the built-in tray menus (undocumented; optional).
try { $null = [RinSetup.Native]::SetPreferredAppMode(1); [RinSetup.Native]::FlushMenuThemes() } catch { }

$taskPath = '\RinSetup\'
$taskName = 'Portable backup'
$log = Join-Path $env:LOCALAPPDATA 'RinSetup\portable-backup.log'
$statusFile = Join-Path $env:LOCALAPPDATA 'RinSetup\portable-backup-status.json'
$settingsTask = 'Apply settings'
$settingsLog = Join-Path $env:LOCALAPPDATA 'RinSetup\settings.log'
$settingsStatus = Join-Path $env:LOCALAPPDATA 'RinSetup\settings-status.json'
$script:settingsRequested = $false
$script:pending = $null
$script:startedAfter = [datetime]::MinValue
$script:state = 'idle'
$script:shownTheme = $null

# Monochrome Segoe glyphs like the built-in tray icons: History (idle), Sync (running), Warning (failed).
$families = (New-Object Drawing.Text.InstalledFontCollection).Families | ForEach-Object Name
$glyphFont = if ($families -contains 'Segoe Fluent Icons') { 'Segoe Fluent Icons' } else { 'Segoe MDL2 Assets' }
$glyphs = @{ idle = [char]0xE81C; running = [char]0xE895; failed = [char]0xE7BA }

function New-GlyphBitmap([char]$glyph, [int]$size, [Drawing.Color]$color) {
    $bitmap = New-Object Drawing.Bitmap $size, $size
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    $graphics.TextRenderingHint = [Drawing.Text.TextRenderingHint]::AntiAliasGridFit
    $font = New-Object Drawing.Font $glyphFont, $size, ([Drawing.FontStyle]::Regular), ([Drawing.GraphicsUnit]::Pixel)
    $brush = New-Object Drawing.SolidBrush $color
    $format = [Drawing.StringFormat]::GenericTypographic
    $box = $graphics.MeasureString([string]$glyph, $font, [Drawing.PointF]::Empty, $format)
    $graphics.DrawString([string]$glyph, $font, $brush, [float](($size - $box.Width) / 2), [float](($size - $box.Height) / 2), $format)
    $brush.Dispose(); $font.Dispose(); $graphics.Dispose()
    $bitmap
}

# Bitmap.GetHicon() keeps only a 1-bit transparency mask, which makes the glyph's anti-aliased
# edges jagged. A 32-bit icon built in memory keeps per-pixel alpha like the built-in icons.
function ConvertTo-Icon([Drawing.Bitmap]$bitmap) {
    $size = $bitmap.Width
    $data = $bitmap.LockBits((New-Object Drawing.Rectangle 0, 0, $size, $size),
        [Drawing.Imaging.ImageLockMode]::ReadOnly, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $row = New-Object byte[] ($size * 4)
    $rows = New-Object 'System.Collections.Generic.List[byte[]]'
    for ($y = 0; $y -lt $size; $y++) {
        [Runtime.InteropServices.Marshal]::Copy([IntPtr]($data.Scan0.ToInt64() + $y * $data.Stride), $row, 0, $row.Length)
        $rows.Add([byte[]]$row.Clone())
    }
    $bitmap.UnlockBits($data)
    $maskBytes = [int]([Math]::Ceiling($size / 32) * 4) * $size
    $imageBytes = 40 + $size * $size * 4 + $maskBytes
    $stream = New-Object IO.MemoryStream
    $writer = New-Object IO.BinaryWriter $stream
    # ICONDIR, one ICONDIRENTRY, then a BITMAPINFOHEADER (height doubled for the mask).
    $writer.Write([uint16]0); $writer.Write([uint16]1); $writer.Write([uint16]1)
    $writer.Write([byte]($size % 256)); $writer.Write([byte]($size % 256)); $writer.Write([uint16]0)
    $writer.Write([uint16]1); $writer.Write([uint16]32); $writer.Write([uint32]$imageBytes); $writer.Write([uint32]22)
    $writer.Write([uint32]40); $writer.Write([int32]$size); $writer.Write([int32]($size * 2))
    $writer.Write([uint16]1); $writer.Write([uint16]32); $writer.Write([uint32]0)
    $writer.Write([uint32]($imageBytes - 40)); $writer.Write([int32]0); $writer.Write([int32]0)
    $writer.Write([uint32]0); $writer.Write([uint32]0)
    for ($y = $size - 1; $y -ge 0; $y--) { $writer.Write($rows[$y]) }  # bottom-up BGRA
    $writer.Write((New-Object byte[] $maskBytes))                         # empty AND mask: alpha decides
    $writer.Flush()
    $stream.Position = 0
    $icon = New-Object Drawing.Icon $stream, $size, $size
    $writer.Dispose()
    $icon
}

function Get-TaskbarTheme {
    $personalize = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
    $light = (Get-ItemProperty -Path $personalize -ErrorAction SilentlyContinue).SystemUsesLightTheme -eq 1
    "$light/$([Windows.Forms.SystemInformation]::SmallIconSize.Width)"
}

function Update-Icon {
    $theme = Get-TaskbarTheme
    $color = if ($theme -like 'True/*') { [Drawing.Color]::Black } else { [Drawing.Color]::White }
    $bitmap = New-GlyphBitmap $glyphs[$script:state] ([Windows.Forms.SystemInformation]::SmallIconSize.Width) $color
    $old = $tray.Icon
    $tray.Icon = ConvertTo-Icon $bitmap
    $bitmap.Dispose()
    if ($old) { $old.Dispose() }
    $script:shownTheme = $theme
}

# Written by Backup-Portable.ps1; the task's own result is hidden by its headless console.
function Get-LastBackup {
    try {
        $saved = Get-Content -LiteralPath $statusFile -Raw -ErrorAction Stop | ConvertFrom-Json
        [pscustomobject]@{ Finished = [datetime]$saved.finished; ExitCode = [int]$saved.exitCode }
    } catch { $null }
}

function Set-State([string]$state) {
    $script:state = $state
    $last = Get-LastBackup
    $tray.Text = switch ($state) {
        'running' { 'sh1m3ji: backing up' }
        'failed' { 'sh1m3ji: last backup failed' }
        default {
            if ($last -and $last.ExitCode -eq 0) {
                'sh1m3ji: last backed up ' + $last.Finished.ToString('d MMM HH:mm')
            } else { 'sh1m3ji' }
        }
    }
    foreach ($item in $backupItems) { $item.Enabled = $state -ne 'running' }
    Update-Icon
}

# Notifications: Windows toasts under the app's own name; balloons as a fallback. A result removes the
# progress toast and pops up on its own (an update to a toast still on screen would be silent).
$assets = Join-Path $env:LOCALAPPDATA 'RinSetup'
$logo = Join-Path $assets 'portable-backup.png'
$null = New-Item -ItemType Directory -Path $assets -Force
$logoBitmap = New-GlyphBitmap $glyphs.idle 64 ([Drawing.Color]::FromArgb(0, 103, 192))
$logoBitmap.Save($logo, [Drawing.Imaging.ImageFormat]::Png); $logoBitmap.Dispose()
$appKey = "HKCU:\Software\Classes\AppUserModelId\$appId"
$null = New-Item -Path $appKey -Force
Set-ItemProperty -Path $appKey -Name DisplayName -Value 'sh1m3ji'
Set-ItemProperty -Path $appKey -Name IconUri -Value $logo
$notifier = $null
try {
    $null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
    $null = [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]
    $notifier = [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($appId)
} catch { }

function Show-Note([string]$title, [string]$text, [switch]$Failure, [string]$Tag = 'result') {
    if ($notifier) {
        try {
            if ($Tag -ne 'progress') {
                [Windows.UI.Notifications.ToastNotificationManager]::History.Remove('progress', 'portable-backup', $appId)
            }
            $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
            $xml.LoadXml(('<toast><visual><binding template="ToastGeneric"><text>{0}</text><text>{1}</text></binding></visual></toast>' -f
                [Security.SecurityElement]::Escape($title), [Security.SecurityElement]::Escape($text)))
            $toast = New-Object Windows.UI.Notifications.ToastNotification $xml
            $toast.Tag = $Tag; $toast.Group = 'portable-backup'
            $notifier.Show($toast)
            return
        } catch { }
    }
    $tray.ShowBalloonTip(5000, $title, $text, $(if ($Failure) { 'Error' } else { 'Info' }))
}

$tray = New-Object Windows.Forms.NotifyIcon

$timer = New-Object Windows.Forms.Timer
$timer.Interval = 3000
$timer.Add_Tick({
    $task = Get-ScheduledTask -TaskPath $taskPath -TaskName $taskName
    $info = Get-ScheduledTaskInfo -TaskPath $taskPath -TaskName $taskName
    # Wait until this run has started and finished, not a previous one.
    if ($task.State -eq 'Running' -or $info.LastRunTime -lt $script:startedAfter) { return }
    $timer.Stop()
    $last = Get-LastBackup
    if (-not $last -or $last.Finished -lt $script:startedAfter -or $last.ExitCode -ne 0) {
        Set-State 'failed'
        $detail = if ($last -and $last.Finished -ge $script:startedAfter) { "Error code $($last.ExitCode)." } else { 'It stopped before finishing.' }
        Show-Note 'Backup failed' "$detail Open the log from the tray icon." -Failure
        return
    }
    Set-State 'idle'
    switch ($script:pending) {
        'restart' { Show-Note 'Backup complete' 'Restarting in 10 seconds.'; & shutdown.exe /r /t 10 }
        'shutdown' { Show-Note 'Backup complete' 'Shutting down in 10 seconds.'; & shutdown.exe /s /t 10 }
        default { Show-Note 'Backup complete' "Finished at $((Get-Date).ToString('HH:mm'))." }
    }
})

function Start-Backup([string]$after) {
    if ((Get-ScheduledTask -TaskPath $taskPath -TaskName $taskName).State -eq 'Running') {
        Show-Note 'Backup already running' 'It will notify you when it finishes.'
        return
    }
    $script:pending = $after
    $script:startedAfter = (Get-Date).AddSeconds(-2)
    Start-ScheduledTask -TaskPath $taskPath -TaskName $taskName
    Set-State 'running'
    Show-Note 'Backing up' 'Saving the items shared with NixOS.' -Tag 'progress'
    $timer.Start()
}

# Native Windows menu (rounded on Windows 11), opened by either mouse button.
$menu = New-Object Windows.Forms.ContextMenu
function Add-MenuItem([string]$text, [scriptblock]$action) {
    $item = New-Object Windows.Forms.MenuItem $text
    $item.add_Click($action)
    $null = $menu.MenuItems.Add($item)
    $item
}
$backupItems = @(
    (Add-MenuItem 'Back up now' { Start-Backup $null })
    (Add-MenuItem 'Back up and restart' { Start-Backup 'restart' })
    (Add-MenuItem 'Back up and shut down' { Start-Backup 'shutdown' })
)
$null = $menu.MenuItems.Add('-')
$null = Add-MenuItem 'Apply settings now' {
    try {
        Start-ScheduledTask -TaskPath $taskPath -TaskName $settingsTask -ErrorAction Stop
        $script:settingsRequested = $true
    } catch { Show-Note 'Settings are not set up' 'The settings task is registered at the end of first sign-in.' -Failure }
}
$null = $menu.MenuItems.Add('-')
$null = Add-MenuItem 'Open backup log' { if (Test-Path -LiteralPath $log) { Start-Process notepad.exe -ArgumentList "`"$log`"" } }
$null = Add-MenuItem 'Open settings log' {
    if (Test-Path -LiteralPath $settingsLog) { Start-Process notepad.exe -ArgumentList "`"$settingsLog`"" }
}
$null = Add-MenuItem 'Exit' { $tray.Visible = $false; [Windows.Forms.Application]::Exit() }
$tray.ContextMenu = $menu
$showMenu = [Windows.Forms.NotifyIcon].GetMethod('ShowContextMenu', [Reflection.BindingFlags]'Instance, NonPublic')
$tray.add_MouseUp({ param($source, $e) if ($e.Button -eq 'Left') { $null = $showMenu.Invoke($tray, $null) } })

# Written by apply_state.py after each run of the settings task.
function Get-SettingsResult {
    try { Get-Content -LiteralPath $settingsStatus -Raw -ErrorAction Stop | ConvertFrom-Json } catch { $null }
}

function Sync-Settings {
    $result = Get-SettingsResult
    if (-not $result -or $result.finished -eq $script:settingsSeen) { return }
    $script:settingsSeen = $result.finished
    $changed = @($result.changes).Count
    if (@($result.errors).Count) {
        Show-Note 'Some settings could not be applied' 'Open the settings log from the tray icon.' -Failure -Tag 'settings'
    } elseif ($changed) {
        $what = if ($changed -eq 1) { '1 setting was' } else { "$changed settings were" }
        Show-Note 'Settings restored' "$what changed back to the declared state." -Tag 'settings'
    } elseif ($script:settingsRequested) {
        Show-Note 'Settings already in place' 'Nothing had changed.' -Tag 'settings'
    }
    $script:settingsRequested = $false
}

# Follow backups started elsewhere (silently) and taskbar theme and scale changes.
function Sync-State {
    Sync-Settings
    if ($timer.Enabled) { return }  # a backup started from this menu is being followed
    $last = Get-LastBackup
    $wanted = if ((Get-ScheduledTask -TaskPath $taskPath -TaskName $taskName).State -eq 'Running') { 'running' }
        elseif ($last -and $last.ExitCode -ne 0) { 'failed' } else { 'idle' }
    $finished = if ($last) { $last.Finished } else { $null }
    if ($wanted -ne $script:state -or $finished -ne $script:shownFinished) {
        $script:shownFinished = $finished
        Set-State $wanted
    } elseif ((Get-TaskbarTheme) -ne $script:shownTheme) {
        Update-Icon
    }
}
$script:shownFinished = $null
$script:state = ''
# Results from before this sign-in were already seen.
$script:settingsSeen = (Get-SettingsResult).finished
Sync-State
$tray.Visible = $true
$watch = New-Object Windows.Forms.Timer
$watch.Interval = 5000
$watch.Add_Tick({ Sync-State })
$watch.Start()

[Windows.Forms.Application]::Run()
$tray.Dispose()
