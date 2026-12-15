> [!NOTE]
> This file was written by a model and has not been proofreaded. It only contains notes for models to check through and confirm details back to me session-by-session, so it is not useful for a normal reader.
>
> At the current state, this Windows build flow is still *extraordinarily* experimental and has not been tested. It is advised that you don't run anything in here yourself, rather do your part and audit what you actually need.
>
> Most content on this folder will be condensed down or sorts when it's more stable, but since it's actively in testing and I can only do so much back-and-forth when it comes to switching OS and such, don't expect it to be any time soon.

# Windows 11 on sh1m3ji

The install steps for a person are in [README.md](README.md); keep the two in
step when the flow changes.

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

## Prepare the installer and fonts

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
    -WinUtilScript '.\artifacts\windows\inputs\winutil-26.11.13.ps1' `
    -OoShutUpExe '.\artifacts\windows\inputs\OOSU10-3.7.1143.exe' `
    -OutputIso '.\artifacts\windows\sh1m3ji.iso'
```

### Build VM on NixOS

[`build-vm/build-vm.sh`](build-vm/build-vm.sh) runs the build above in a headless
QEMU guest. It keeps its disks and SSH key in `artifacts/windows/vm/build`, which
is excluded from the backup, so a NixOS reinstall loses them. The base image (Windows,
OpenSSH, ADK) is therefore kept as one compressed, read-only copy on UwU.
Builds run on a throwaway overlay, so that copy never goes stale.

```sh
B=windows/sh1m3ji/build-vm/build-vm.sh
$B restore-base /run/media/$USER/UwU/sh1m3ji-build-vm   # after a reinstall; or, from scratch (~40 min):
$B install artifacts/windows/inputs/windows11-en-us-x64.iso && $B save-base /run/media/$USER/UwU/sh1m3ji-build-vm
$B start
$B iso v7 /run/media/$USER/UwU    # builds the tracked files as they are on disk, ~15 min
$B stop
```

`iso` uses the inputs listed above from `artifacts/windows/inputs`, the app cache,
and `migration-private/`. It writes `sh1m3ji-vN.password.txt` and `.iso.sha256`
beside the other image records in `artifacts/windows/`.

The builder verifies the source ISO hash, bundles all `.ttf`/`.otf`/`.ttc` fonts
from `-FontsSource`, compiles `ooshutup10-tweaks.md` into `ooshutup10.cfg`, adds
the storage components to WinPE, and builds a UEFI ISO with Microsoft Oscdimg.
WinUtil 26.11.13 and O&O ShutUp10++ 3.7.1143 are hash-pinned.

Keep the ISO and its adjacent `.password.txt` file private. The ISO contains
the disk identifiers, the 6-character temporary account password, the account
photo, and the SOPS-encrypted `secrets.yaml` and `backup.yaml` (readable only
with the recovery key).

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

Connect the drive holding `Machine Backup Files\sh1m3ji-age-pq-recovery.txt.age`
(UwU) before first sign-in. Sign in as `Rin` with the 6-character temporary
password saved by the builder. The first sign-in script prompts for a
replacement password, applies scaling, wallpapers, and fonts, then installs
Git, Gpg4win, and Python and runs `Restore-Portable.ps1`:

- `sh1m3ji_portable.py windows-setup` finds the key on any drive, asks for its
  passphrase (`age`), and checks it against the SOPS recipients.
- It decrypts the restic password, Drive token, and the `portable` item list
  from the image's encrypted `secrets.yaml`/`backup.yaml` into
  `C:\ProgramData\RinSetup\Backup` (Administrators and SYSTEM only).
- Each portable item comes from the newest NixOS or Windows snapshot holding
  it. Names NTFS cannot store, symlinks, and Dev build outputs are skipped and
  listed; secret files are limited to `Rin` and SYSTEM; `desktop.ini` and
  `Thumbs.db` are never restored or deleted.
- GnuPG goes to `%APPDATA%\gnupg` with `common.conf`, so Gpg4win uses the same
  keyboxd database (`public-keys.d\pubring.db`) as NixOS. Lock files there are
  never copied in either direction.
- Antigravity (Gemini) settings, config, and skills move; its sign-in lives in
  the OS keyring (Credential Manager here), so sign in once after each install.
- It registers the `\RinSetup\Portable backup` task (elevated, as `Rin`) and
  `\RinSetup\Portable backup tray` (unelevated, at sign-in; a task rather
  than a Startup shortcut, so Windows does not announce PowerShell as a
  startup app). Both run through `conhost.exe --headless`, so no console window
  flashes; that hides exit codes, so the backup writes its result to
  `%LOCALAPPDATA%\RinSetup\portable-backup-status.json`.
- The tray uses a monochrome Segoe glyph that follows the taskbar theme
  (history: idle, sync: running, warning: last backup failed) and a native
  menu: back up now, back up and restart, back up and shut down, open log.
  Notifications are toasts under the registered app name "Portable backup".
- Backups use VSS, host `sh1m3ji-windows`, a `profile:` tag, and
  `%USERPROFILE%\.sh1m3ji\portable-index.json`; they refuse to run before the
  first restore. Log: `%LOCALAPPDATA%\RinSetup\portable-backup.log`.
- As a safety net, backups also carry the visible top-level profile entries no
  item covers (Desktop, Music, Saved Games, new folders; not AppData, dot-folders,
  junctions, or OneDrive). They are listed under `extras` in the snapshot's
  `.sh1m3ji\portable-index.json` and never restored automatically, on either OS.
  To get one back, in an elevated PowerShell:

  ```powershell
  $s = 'C:\ProgramData\RinSetup\Backup'
  $env:PATH = "$env:ProgramFiles\RinSetup\Backup\bin;$env:PATH"; $env:RCLONE_CONFIG = "$s\rclone.conf"
  $env:RESTIC_PASSWORD_FILE = "$s\restic-password"
  $env:RESTIC_REPOSITORY = (Get-Content "$s\settings.json" | ConvertFrom-Json).repository
  restic snapshots --host sh1m3ji-windows
  restic restore SNAPSHOT:/C/Users/Rin/Desktop --target "$env:USERPROFILE\Desktop"
  ```

The script then installs all staged apps, applies the checked WinUtil tweaks
and preferences, and the O&O ShutUp10++ preset. Restart when the tweaks finish.

### Declared settings

After that first pass, `\RinSetup\Apply settings` (elevated, as `Rin`) keeps
the declared settings in place at sign-in and daily at 12:30 (or when the
machine next starts): it re-applies the O&O preset, then puts back every value
in `state/desired-state.json`. The tray announces "Settings restored" when it
changed something; "Apply settings now" runs it on demand; the log is
`%LOCALAPPDATA%\RinSetup\settings.log`.

`desired-state.json` is generated from Nix (`state/default.nix`) and committed,
because the ISO is built on Windows. It holds the registry values and service
start types of the checked WinUtil tweaks and preferences, plus values taken
from the NixOS host: the time zone, the locale, the Vietnamese Telex keyboard
(from Fcitx5 + Unikey), dark mode (from the GTK theme), and the Windows
Terminal font (the first monospace font, in its Nerd Font Mono build). After
changing any of those, or `winutil-tweaks.md`/`winutil-preferences.json`, run
`nix run .#update-windows-state`; the `windows-desired-state` check fails while
the committed file is stale.

O&O and WinUtil must agree, or the task would undo O&O every day.
`state/overrides.json` settles the values where they differ, and the O&O
location entries (P056, P057, L005) are checked to match WinUtil's "Location
Tracking - Disable". One-time actions (removing Edge and OneDrive, WinUtil's
scripts) are not repeated.

### FLARE-VM lab

`C:\Program Files\RinSetup\Lab` creates a minimal FLARE-VM (Mandiant's malware
analysis toolkit) as a Hyper-V guest; nothing from it runs on the host. In an
elevated PowerShell:

```powershell
cd "$env:ProgramFiles\RinSetup\Lab"
.\New-LabVm.ps1 -IsoPath D:\path\to\windows11.iso   # first run enables Hyper-V; restart, run again
# In the VM window: turn off Tamper Protection when asked. FLARE-VM installs by itself
# (an hour or more, several reboots) and shuts the VM down when finished. Then:
.\New-LabVm.ps1 -Finish                               # result, isolated switch, 'clean' checkpoint
```

- `lab.json`: 4 vCPUs, 4 GB start / 2-8 GB dynamic memory, an 80 GB growing disk,
  virtual TPM and Secure Boot; installs on the Default Switch (internet), then
  lives on the private `Lab (isolated)` switch. `-Online`/`-Isolated` move it
  between them; restore the `clean` checkpoint before each detonation.
- `config.xml`: 18 FLARE packages (Ghidra, x64dbg + ScyllaHide, dnSpyEx, DIE,
  PE-bear, CFF Explorer, capa, FLOSS, YARA, UPX, HxD, System Informer,
  pe-sieve, FakeNet-NG, Wireshark, 7-Zip, Notepad++), plus ProcMon and CyberChef
  as small downloads; sysinternals.vm and cyberchef.vm are left out because they
  pull in Visual Studio 2017 Build Tools. FLARE's `install.ps1` is pinned to a
  commit and hash; its packages still come from the feed at their latest.
- Wipe guard: the guest's answer file has no disk configuration. `guard.cmd`
  partitions disk 0 only when the firmware reports a Hyper-V virtual machine
  and the disk is a Hyper-V virtual disk; otherwise it powers off, and Setup
  has nothing to install to. Booting the lab media on the laptop changes nothing.
- In the guest, Defender's real-time scanning and sample submission are off,
  Smart App Control is off, and the lab password is removed from the guest when
  FLARE-VM finishes; the host keeps it in the VM folder (Administrators only).

Tested 2026-12-06 in QEMU: the guard powers off on non-Hyper-V firmware and on a
non-Hyper-V disk without writing a partition table, and partitions disk 0 when
both match; the answer ISO built by `New-LabVm.ps1 -StageOnly` (IMAPI) is read
by Windows Setup. Not yet tested: creating the Hyper-V VM and the FLARE-VM
install itself (needs Hyper-V on real hardware).

If the key drive was unavailable at first sign-in, connect it and run this in
an elevated PowerShell session as `Rin`:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:WINDIR\Setup\Scripts\RinSetup\First-Logon.ps1" -RestoreOnly
```

Tested 2026-12-05 in a disposable QEMU VM (Windows 11 26100.9818) against a
local REST repository with synthetic data: key discovery and passphrase,
restore of all items, skipped names, ACLs, the task from an unelevated session,
VSS backup, the tray, and NixOS picking up the Windows snapshot. On
2026-12-06, with Gpg4win 5 (GnuPG 2.5.24): a keyboxd key from NixOS signed on
Windows, and a key made on Windows signed on NixOS after the round trip; the
tray's icons, toasts (including failure), sign-in start without a window or
notice, and backups started outside the tray. Not yet tested: a Build-Iso.ps1
image with these files and the restart and shut-down menu items.
Also on 2026-12-06, against a throwaway Google Drive repository through rclone:
restore on Windows (from NixOS and from Windows snapshots), the backup task,
and the NixOS restore of that Windows snapshot; files stay readable from an
unelevated session, and the tray follows a dark taskbar.

On 2026-12-06 a Build-Iso image (v3) was installed end to end in QEMU (vTPM, Secure
Boot-capable firmware, an emulated NVMe carrying the laptop's serial, NGUID and size):
WinPE matched the disk and ran Setup unattended; the first sign-in changed the password,
installed fonts and wallpapers, offered to retry when no key drive was found, installed
the apps, and ran WinUtil and O&O. Four fixes came out of it, all in v4 and each
re-checked in that VM:
- Discord Phoenix's installer opens the app; `Start-Process -Wait` waits for the whole
  process tree, so setup hung until Discord closed (`Run-Installer -InstallerOnly`).
- WinUtil's DisableStoreSearch fails on a new profile without the Store's `store.db`,
  WinUtil exits 1 and the settings task is never registered (an empty `store.db` first).
- rustup-init picks its mode from its file name and acted as a proxy under
  `Rustlang.Rustup-1.29.3.exe` (catalog `runAs`).
- Windows PowerShell 5.1 refused the Oh My Posh profile under the Restricted policy
  (user policy RemoteSigned, as PowerShell 7).

The first sign-in window now waits for Enter, so an error stays readable. Offline, Visual
Studio (5003), Vencord, Blender MCP (pip), Roblox and WinUtil's BlockAdobeNet fail; all
of them installed once the VM was online. WinUtil's DisableBitLocker left C: fully
decrypted; since v5 that tweak is off and `Enable-DeviceEncryption.ps1` turns BitLocker on
instead (below). Not covered there: the restore from Drive and the tray (no key drive in the VM).

Omit `-RestoreOnly` to resume an interrupted first sign-in. The script logs to
`%LOCALAPPDATA%\RinSetup\setup.log`.

## BitLocker (v6)

With Secure Boot on, Windows 11 starts device encryption by itself after Setup, with a
clear key and protection off. After the restore, `Enable-DeviceEncryption.ps1` adds a TPM
protector and a recovery password (or encrypts used space only if the drive is decrypted).
Protection cannot be resumed until encryption has finished, so First-Logon calls it again
with `-Finish` at its end: it waits for encryption, resumes protection, and fails unless the
drive reads FullyEncrypted with protection On. The BitLocker cmdlets report failures as
non-terminating errors, so they run with `-ErrorAction Stop`. A local account cannot escrow the recovery password, so it is shown
once and saved next to the backup recovery key as
`Machine Backup Files\sh1m3ji-bitlocker-recovery.txt.age`, encrypted to the SOPS recipients
in `secrets.yaml` (no passphrase needed to write it).

WinPE cannot read the install-id on an encrypted C:, so `Start-Install.ps1` refuses a disk
with an unreadable Windows data partition (GPT basic data) unless `-Reinstall` is given.
NixOS's LUKS volume is a Linux-type partition and is still erased without asking.

v5/v6 also move Discord Phoenix to build 0.1.0.2383 (`gef01fa9`, the newest installer the
Sunbird site lists; development builds expire about two weeks after they are built) and
Sunbird to v0.7.0. Sunbird's Updater tab can move Phoenix to the build it is verified
against (0.1.0.2498, Discord's own package).

Tested in QEMU (2026-12-06) with OVMF's Microsoft-key Secure Boot images: device encryption
started on its own, the TPM and recovery protectors were added, and the age copy was written
to a stand-in key drive. With Secure Boot off, adding the TPM protector fails with
0xC0310102, and a mounted bootable CD blocks BitLocker (0x80310030); neither applies to the
laptop. The VM disk could not hold a full encryption pass, so "protection On" after `-Finish`
was not observed. In WinPE, a disk whose Windows partition is unreadable stops the install,
and a Linux-type partition is still erased without asking.

## Hardware v7 findings and v10 fixes

`sh1m3ji-v7` was tested on the laptop (log on `UwU`, 2026-12-07). BitLocker protection
enabled cleanly (`BitLocker protection is on.`), along with fonts and all apps except
Vencord. Fixes applied and VM-verified for v10:

- **Faster restore (Windows and NixOS):** `sh1m3ji_portable.py` now starts one shared,
  authenticated local `rclone serve restic --append-only` daemon per `rclone:` restore run
  (`--fast-list`, `--drive-chunk-size 64M`, `--buffer-size 32M`, `--tpslimit 20`,
  `--tpslimit-burst 32`, `--drive-pacer-min-sleep 10ms`, `rest.connections=16`) instead of
  spawning a cold `rclone` process per item over Windows stdio pipes, and streams
  `restic restore --verbose=1` progress live. NixOS's `restore-sh1m3ji.sh` and
  `home/rin/modules/backup.nix` use the same tuned rclone/restic settings.
  `Restore-Portable.ps1` temporarily excludes `%USERPROFILE%` from Defender real-time
  scanning (`ExclusionPath`) and stops `WSearch` during restore (restoring both in
  `finally`), which cut real Google Drive restore time on `Documents/Dev/open-vt` (6,551
  files, 1 GiB) from 75.8s cold / 45.6s warm down to 15.1–22.6s (45–68 MB/s).
- **Wake lock & strict retry prompt:** `First-Logon.ps1` and `Restore-Portable.ps1` hold a
  `SetThreadExecutionState` display+system wake lock (`0x80000003u` via C# helpers to avoid
  PowerShell 5.1 signed `Int32` overflow). `Restore-Portable.ps1` captures stderr into
  `setup.log`, flushes buffered keys, and prompts strictly `[Y/N]` (suppressing Enter and
  all other keys) so waking the screen cannot accidentally restart a restore.
- **Tray & settings registration:** `First-Logon.ps1` now registers `\RinSetup\Portable backup`
  and `\RinSetup\Portable backup tray` unconditionally (even if restore was skipped), and
  registers `\RinSetup\Apply settings` even if WinUtil exited non-zero on a one-time script.
- **Vencord & WinUtil fixes:** `Install-Vencord` waits for Discord's `app.asar`, stops
  running Discord processes, and logs CLI output. `First-Logon.ps1` stops `WinStore.App`
  before creating the `store.db` placeholder and stops `OneDrive*` (including
  `OneDrive.Sync.Service`, which held `adal.dll` open) and `FileCoAuth` before
  `WPFTweaksRemoveOneDrive`.
- **Sunbird Defender exclusion:** `Install-Sunbird` adds Defender path exclusions for
  `%LOCALAPPDATA%\Sunbird` and the staged `SunbirdSetup.exe` before copying binaries.
- **Zen Browser (Beta) portability:** Added `Zen Browser (Beta)` (`1.25.1b`) to `apps.json`
  with mirrored `distribution\policies.json` extensions. `Install-ZenBrowser` lets Zen
  generate its exact Windows install hash in `installs.ini`, then rewrites `installs.ini`
  and `profiles.ini` (`Locked=1`) to point to `Profiles/default` and removes any empty dummy
  profile so first launch uses the restored profile and skips onboarding when
  `zen.welcome-screen.seen` is set. `sh1m3ji_portable.py` supports the `AppData` Windows
  base and strips OS-bound `compatibility.ini`/`pkcs11.txt`/lock files on cross-OS restore;
  `Backup-Portable.ps1` closes `zen` cleanly before backing up.

## Desktop feel and Virtual Display Driver (v11)

`windows/sh1m3ji/desktop/` adds a floating-first, i3-inspired desktop layer without
Windhawk or a tiling WM, staged to `C:\Program Files\RinSetup\Desktop`:

- **AltSnap 1.68** (`\RinSetup\AltSnap`, elevated): `Super + LeftDrag` moves and
  `Super + RightDrag` resizes any window (`Hotkeys=5B 5C`, `AutoFocus=1`, `Aero=0` so
  dragging windows off-screen never triggers Aero snap).
- **AutoHotkey v2 2.0.34** (`\RinSetup\Desktop hotkeys`, elevated, launching apps
  de-elevated via Explorer COM `IShellDispatch2`): `Super+Q` close active window,
  `Super+F` toggle Always-on-Top, `Super+Return` Windows Terminal, `Super+Shift+Return`
  borderless fullscreen toggle, `Super+D` Flow Launcher (overrides Show Desktop),
  `Super+Alt+M` manual toggle for the primary-monitor cursor clamp.
- **Flow Launcher 2.1.4** (`\RinSetup\Flow Launcher`, limited): portable install under
  `%LOCALAPPDATA%\Programs\RinSetup\FlowLauncher` with pre-seeded `Settings.json`
  (`FirstLaunch=false`, `HideOnStartup=true`, `StartFlowLauncherOnSystemStartup=false`).
- **Theme and taskbar** (`Set-DesktopStyle.ps1` + `state/overrides.json`): Brick Red
  `#D13438` accent color and 32-byte `AccentPalette`, top taskbar
  (`TaskbarLocation=1`, native on Windows 11 26H2 Build 26300), left-aligned taskbar
  icons (`TaskbarAl=0`), and single-monitor taskbar (`MMTaskbarEnabled=0`).
- **Virtual Display Driver 26.12.3** (`C:\VirtualDisplayDriver`, installed silently with
  `NefCon 1.21.1` after trusting `MttVDD.cat`'s SignPath Foundation signing certificate):
  creates a single `1024×1080 @ 60 Hz` virtual monitor aligned at `(primaryWidth, 0)` with
  DPI matched to the primary display (125%) so dragging windows like `osu!` off the right
  edge keeps DWM rendering live for streaming without a DPI resize jump. `sh1m3ji-hotkeys.ahk`
  runs a `WH_MOUSE_LL` hook clamping the cursor to the primary display whenever that narrow
  right-edge virtual display is active.
