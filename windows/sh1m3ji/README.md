# Windows

This is the install runbook.

For models, how the pieces work and how the ISO is built is in [NOTES.md](NOTES.md). You should refer to there instead for proper building information.

> [!WARNING]
> The installer erases the whole internal NVMe **without asking**, as soon as it has matched the disk. Booting the ISO means wiping everything there.

## What you need

- The Ventoy drive with:
  - the image;
  - `Machine Backup Files/sh1m3ji-age-pq-recovery.txt.age` (and its passphrase);
  - `Machine Backup Files/sh1m3ji-sbctl-keys.tar.age`, for coming back to NixOS.
- **The temporary password** in `artifacts/windows`. Write it down somewhere off the laptop.
- **A recent backup on Drive.** Each portable item comes back from whichever OS backed it up last. On NixOS: `systemctl --user start backup-and-reboot.service`.
- **Internet at the first sign-in**, since the restore comes from Google Drive, and some apps require it to be installed.

## Expected flow

The installer checks the disk and prints `Matched disk N: ...`, then `Starting Windows Setup. Disk N will be erased.` It starts erasing at this point, **without asking**. If it prints an error instead, nothing has been touched.

Setup runs on its own and restarts a few times. **Leave the disk plugged in, but don't boot from it again.** Windows Boot Manager should already be first in the boot order after Setup, but if not, just manually select it.

A PowerShell window will take over:
   1. It asks for a new password (typed twice).
   2. It sets scaling, wallpapers and fonts, then installs Git, Gpg4win and Python.
   3. It finds the recovery key on UwU and asks for its passphrase.
   4. It restores the portable items from Drive. This is the long part.
   5. It installs the bundled apps, applies some tweaks and registers the backup, tray and settings tasks. This takes around an hour, most of it Visual Studio.

Every step that finished is remembered, so running the command below without `-RestoreOnly` picks up where it stopped.

If the key drive wasn't connected, or the restore was skipped or interrupted, plug it in and run this in an elevated PowerShell. Without `-RestoreOnly`, it resumes the whole first sign-in instead:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:WINDIR\Setup\Scripts\RinSetup\First-Logon.ps1" -RestoreOnly
```

The log is `%LOCALAPPDATA%\RinSetup\setup.log`.

To reinstall Windows over an install made by the same ISO, boot the ISO. When it stops at the prompt, run:

```cmd
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SystemDrive%\RinSetup\Start-Install.ps1" -Reinstall
```

## After the first restart

- There should be a backup helper in the tray.
- **Declared settings** are checked at every sign-in and daily at 12:30. A notification only appears when something had drifted and was put back.
- **BitLocker** is turned on automatically at first sign-in (`manage-bde -status C:` should show `Fully Encrypted` with protection `On`). Its recovery key is shown once and saved encrypted.
- **The clock** can be 7 hours off until Windows syncs it online. NixOS keeps the hardware clock in UTC, while Windows reads it as local time.
- **Desktop feel** starts automatically at sign-in (`AltSnap` for `Super+LeftDrag`/`Super+RightDrag`, `AutoHotkey v2` for `Super+Q`/`Super+F`/`Super+Return`/`Super+Shift+Return`/`Super+D`, `Flow Launcher`, Brick Red `#D13438` accent, top left-aligned single-monitor taskbar, and a `1024×1080` Virtual Display Driver at `(1920, 0)` with cursor clamped to the primary monitor; toggle clamp with `Super+Alt+M`).
- This comes with a FLARE-VM lab. `C:\Program Files\RinSetup\Lab\New-LabVm.ps1`, see [NOTES.md](NOTES.md#flare-vm-lab) if you're interested.

## Going back

In Windows, use the tray's **Back up now** and wait for it to finish, so anything you changed on Windows comes back. Boot the NixOS ISO and follow the [Quickstart](../../README.md#quickstart). 

Before `nixos-install`, restore the Secure Boot keys. The firmware still trusts them, so Secure Boot stays on. After the first boot, re-enrol TPM unlock (see [TPM unlock](../../README.md#tpm-unlock)), because the new LUKS volume has no TPM slot yet.
