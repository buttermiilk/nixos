@echo off
rem FLARE-VM lab guest guard, run by Windows Setup before anything touches a disk.
rem The answer file has no disk configuration: only this script partitions disk 0, and only
rem inside a Hyper-V virtual machine whose disks are Hyper-V virtual disks. If it refuses (or
rem never runs), Setup finds no target partition and stops, so real hardware is never wiped.
rem WinPE in Windows Setup has find, reg, diskpart and wpeutil, but no findstr.
set ok=1
reg query HKLM\HARDWARE\DESCRIPTION\System\BIOS /v SystemManufacturer | find "Microsoft Corporation" >nul || set ok=0
reg query HKLM\HARDWARE\DESCRIPTION\System\BIOS /v SystemProductName | find "Virtual Machine" >nul || set ok=0
reg query HKLM\SYSTEM\CurrentControlSet\Enum\SCSI | find /i "Prod_Virtual_Disk" >nul || set ok=0
if "%ok%"=="1" (
  diskpart /s "%~dp0partition.txt"
  exit /b 0
)
echo This media installs the FLARE-VM lab guest and only runs inside Hyper-V. Nothing was changed.
wpeutil shutdown
ping -n 86400 127.0.0.1 >nul
