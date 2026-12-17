#!/usr/bin/env bash
set -euo pipefail

chosen=$(printf 'Lock\nLogout\nSuspend\nBackup and reboot\nReboot\nShutdown' | rofi -dmenu -p 'power') || exit 0

case "$chosen" in
  Lock) /run/wrappers/bin/physlock ;;
  Logout) pkill -x vxwm ;;
  Suspend) systemctl suspend ;;
  "Backup and reboot") systemctl --user start backup-and-reboot.service ;;
  Reboot) systemctl reboot ;;
  Shutdown) systemctl poweroff ;;
esac
