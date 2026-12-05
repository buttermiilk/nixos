> [!NOTE]
> This file was written by a model and has not been proofreaded. It only contains notes for models to check through and confirm details back to me session-by-session, so it is not useful for a normal reader.
>
> At the current state, this Windows build flow is still *extraordinarily* experimental and has not been tested. It is advised that you don't run anything in here yourself, rather do your part and audit what you actually need.
>
> Most content on this folder will be condensed down or sorts when it's more stable, but since it's actively in testing and I can only do so much back-and-forth when it comes to switching OS and such, don't expect it to be any time soon.

# Windows 11 on sh1m3ji

The build uses the official English (US) x64 Windows 11 ISO. Setup selects
Windows 11 Pro, uses a US keyboard and Bangkok time, requests the computer name
`sh1m3ji`, sets desktop scaling to 125% (120 DPI), skips the OOBE privacy screen
with all telemetry/privacy toggles turned off, and creates the local
administrator `Rin` with a 6-character temporary password. Checked preferences
include an explicit on/off state. [WinUtil selections](winutil-tweaks.md) ·
[O&O ShutUp10++ selections](ooshutup10-tweaks.md)

The checked entries in the [app checklist](apps.md) drive the
[installer catalog](apps.json). The catalog carries both the regular Discord
Electron client (with Vencord) and the native Discord Phoenix client (with
Sunbird and its pre-staged `phoenix.dll` loader), plus standalone installers
for Codex CLI and Roblox. The Visual Studio Community layout includes Desktop
development with C++ and its recommended components. Keep the cached layout to
reproduce that Visual Studio release. To recover it from a mounted custom ISO,
extract `sources\$OEM$\$$\Setup\Scripts\RinSetup\Apps\visual-studio-layout.tar`
into `artifacts\windows\apps\visual-studio-layout`.

Windows Terminal opens a new 80×27 window with PowerShell 7, FantasqueSansM Nerd
Font Mono, and Oh My Posh's Powerlevel10k Classic theme.

## Prepare the installer, fonts, and encrypted state

On NixOS, save the controller serial and NVMe namespace identity (`nguid` and
byte size) for the internal drive named in the Disko profile. Review the
selected device before using the files to build the installer.

```sh
install -d -m700 migration-private
umask 077
lsblk -dn -o SERIAL /dev/nvme0n1 > migration-private/windows-nvme-serial.txt
python3 - <<'PY' > migration-private/windows-nvme-namespace.json
import json, subprocess
from pathlib import Path
serial = Path("migration-private/windows-nvme-serial.txt").read_text().strip()
nguid = Path("/sys/block/nvme0n1/nguid").read_text().strip().replace("-", "").lower()
size = int(subprocess.check_output(["blockdev", "--getsize64", "/dev/nvme0n1"]).strip())
print(json.dumps({"controllerSerial": serial, "nguid": nguid, "sizeBytes": size}, indent=2))
PY
install -m600 /home/rin/Downloads/png.jpg migration-private/windows-profile.jpg
```

The passphrase-encrypted export streams Documents, Downloads, and Videos along
with Codex, Claude Code, Fly.io, SSH and PGP keys, and Git identity into
`rin-identities.tar.age`. Run this in a terminal and enter the passphrase at the
`age` prompt. Choose an output volume with enough free space for the export.

```sh
python3 windows/sh1m3ji/identity_export.py migration-private/rin-identities.tar.age
```

`Build-Iso.ps1` embeds the archive when present. If you saved it on another
volume, pass its Windows path with `-IdentityPayload`.

To also export the five large personal folders (`Documents`, `Desktop`,
`Pictures`, `Music`, `Videos`) from Restic onto a Windows-readable drive:

```sh
nix shell --inputs-from . nixpkgs#restic nixpkgs#age -c python3 \
  windows/sh1m3ji/export-restore.py /run/media/rin/RESTORE \
  --snapshot SNAPSHOT_ID --scratch /path/to/linux/scratch
```

`First-Logon.ps1` detects `RinRestore` either at the root of the drive or under
`Machine Backup Files\Some States\backs\RinRestore` (as well as state folders
under `Machine Backup Files\Some States`).

## Build on Windows

Package the fonts from `~/Documents/Media/fonts` and keep the cached Blender MCP
archive in `artifacts/windows/`:

```sh
python3 windows/sh1m3ji/prepare-fonts.py \
  ~/Documents/Media/fonts \
  artifacts/windows/inputs/rin-fonts.zip

python3 windows/sh1m3ji/prepare-blender-mcp.py \
  "$(nix build .#blender-mcp --no-link --print-out-paths)" \
  "$(nix build .#blender-mcp-extension --no-link --print-out-paths)" \
  artifacts/windows/apps/blender-mcp-1.0.3.zip
```

Run Windows PowerShell as Administrator on Windows or in a Windows VM.
Install the Microsoft ADK **Deployment Tools** and the **Windows PE add-on**
compatible with the base ISO. This build used version `10.1.26100.9457` for
both. Use an NTFS build volume with room for the extracted media and new ISO.
Get the base ISO and its SHA-256 from Microsoft.
[Windows download](https://www.microsoft.com/en-us/software-download/windows11) ·
[Windows ADK](https://learn.microsoft.com/en-us/windows-hardware/get-started/adk-install)

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\windows\sh1m3ji\Build-Iso.ps1 `
    -SourceIso 'C:\build\Windows11-x64-en-US.iso' `
    -SourceSha256 'MICROSOFT_ISO_SHA256' `
    -DiskSerialFile '.\migration-private\windows-nvme-serial.txt' `
    -DiskNamespaceFile '.\migration-private\windows-nvme-namespace.json' `
    -FontsSource '.\artifacts\windows\inputs\rin-fonts.zip' `
    -IdentityPayload '.\migration-private\rin-identities.tar.age' `
    -WinUtilScript '.\artifacts\windows\inputs\winutil-26.11.13.ps1' `
    -OoShutUpExe '.\artifacts\windows\inputs\OOSU10-3.7.1143.exe' `
    -OutputIso '.\artifacts\windows\sh1m3ji.iso'
```

The builder verifies the source ISO hash, bundles all `.ttf`/`.otf`/`.ttc` fonts
from `-FontsSource`, compiles `ooshutup10-tweaks.md` into `ooshutup10.cfg`, adds
the storage components to WinPE, and builds a UEFI ISO with Microsoft Oscdimg.
WinUtil 26.11.13 and O&O ShutUp10++ 3.7.1143 are hash-pinned.

Keep the ISO and its adjacent `.password.txt` file private. The ISO contains
the disk identifiers, the 6-character temporary account password, the account
photo, and (when provided) the passphrase-encrypted `rin-identities.tar.age`
bundle.

## Boot and restore

Test the media on a disposable UEFI VM before using it on the laptop. On the
laptop, select the installation media from the one-time UEFI boot menu. WinPE
checks for exactly one writable NVMe matching the configured NGUID and size (or
controller serial) before handing its disk number to Windows Setup. **Setup
erases that entire disk without a confirmation screen.** At the first restart,
boot Windows Boot Manager. If the same ISO sees its previous installation, it
stops at the WinPE prompt. To deliberately erase that installation again, run:

```cmd
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SystemDrive%\RinSetup\Start-Install.ps1" -Reinstall
```

During setup (`specialize` pass), Windows disables the OOBE privacy prompts,
turns all privacy toggles off, sets 125% scaling, and installs all bundled
fonts into `C:\Windows\Fonts`.

Keep the installation media attached through first sign-in so the restore can
read the encrypted archive from it. Sign in as `Rin` with the 6-character
temporary password saved by the builder.
The first sign-in script prompts for a replacement password, applies 125%
display scaling and wallpapers, restores any connected `RinRestore` folders,
prompts once for your passphrase and restores the archive into
`C:\Users\Rin`, installs all staged apps (running Roblox de-elevated as `Rin`
with Desktop/Start Menu shortcuts and configuring `CODEX_HOME` with
Windows-adapted `.codex\config.toml`), applies the checked WinUtil tweaks and
preferences, and silently applies the checked O&O ShutUp10++ preset
(`OOSU10.exe ooshutup10.cfg /quiet`). Restart when the tweaks finish.

If the restore drive was unavailable at first sign-in, connect it and run this
in an elevated PowerShell session as `Rin`:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:WINDIR\Setup\Scripts\RinSetup\First-Logon.ps1" -RestoreOnly
```

Omit `-RestoreOnly` to resume an interrupted first sign-in. The script logs to
`%LOCALAPPDATA%\RinSetup\setup.log`.
