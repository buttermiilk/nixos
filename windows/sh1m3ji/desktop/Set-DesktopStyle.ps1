#Requires -RunAsAdministrator
# Applies Brick Red (#D13438) accent color, left-aligned single-monitor taskbar, and configures
# the 1024x1080 Virtual Display Driver monitor to sit at (1920, 0) with matching 125% DPI scaling.
[CmdletBinding()]
param([switch]$DisplayOnly)

$ErrorActionPreference = 'Stop'

function Set-RegistryDWord([string]$fullPath, [string]$name, [int]$value) {
    if (-not (Test-Path -LiteralPath $fullPath)) {
        $null = New-Item -Path $fullPath -Force
    }
    New-ItemProperty -LiteralPath $fullPath -Name $name -Value $value -PropertyType DWord -Force | Out-Null
}

if (-not $DisplayOnly) {
    # Brick Red (#D13438): R=209 (0xD1), G=52 (0x34), B=56 (0x38)
    # Explorer/DWM AccentColor uses 0xAABBGGRR; DWM ColorizationColor uses 0xAARRGGBB.
    # PowerShell 5.1 parses 32-bit hex >= 0x80000000 as signed Int32, which DWord accepts directly.
    $abgr = [int]0xFF3834D1
    $argb = [int]0xC4D13438
    [byte[]]$palette = @(
        255, 152, 154, 0,
        244, 114, 117, 0,
        229,  82,  86, 0,
        209,  52,  56, 0,
        176,  40,  44, 0,
        140,  30,  33, 0,
        104,  21,  23, 0,
         25,  25,  25, 0
    )

    $accentKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Accent'
    Set-RegistryDWord $accentKey 'AccentColorMenu' $abgr
    Set-RegistryDWord $accentKey 'StartColorMenu' $abgr
    New-ItemProperty -Path $accentKey -Name 'AccentPalette' -Value $palette -PropertyType Binary -Force | Out-Null

    $dwmKey = 'HKCU:\Software\Microsoft\Windows\DWM'
    Set-RegistryDWord $dwmKey 'AccentColor' $abgr
    Set-RegistryDWord $dwmKey 'ColorizationColor' $argb
    Set-RegistryDWord $dwmKey 'ColorizationAfterglow' $argb
    Set-RegistryDWord $dwmKey 'ColorPrevalence' 0

    $desktopKey = 'HKCU:\Control Panel\Desktop'
    Set-RegistryDWord $desktopKey 'AutoColorization' 0

    $personalizeKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
    Set-RegistryDWord $personalizeKey 'ColorPrevalence' 0

    # Top, left-aligned taskbar on primary monitor only (not on the virtual display).
    $advancedKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
    Set-RegistryDWord $advancedKey 'TaskbarLocation' 1
    Set-RegistryDWord $advancedKey 'TaskbarAl' 0
    Set-RegistryDWord $advancedKey 'MMTaskbarEnabled' 0

    if (-not ('RinSetup.ThemeNotify' -as [type])) {
        Add-Type -Namespace RinSetup -Name ThemeNotify -MemberDefinition @'
[DllImport("user32.dll", CharSet = CharSet.Unicode)]
public static extern IntPtr SendNotifyMessage(IntPtr hWnd, uint Msg, UIntPtr wParam, string lParam);
public static void Broadcast() {
    SendNotifyMessage((IntPtr)0xFFFF, 0x001A, UIntPtr.Zero, "ImmersiveColorSet");
}
'@
    }
    [RinSetup.ThemeNotify]::Broadcast()
}

# Position the 1024x1080 Virtual Display at (primaryWidth, 0) and match the primary display's DPI scale (125%)
# so dragging windows like osu! across the right edge never triggers a DPI resize jump.
if (-not ('RinSetup.DisplayHelper' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace RinSetup {
    public static class DisplayHelper {
        [StructLayout(LayoutKind.Sequential)] public struct LUID { public uint LowPart; public int HighPart; }
        [StructLayout(LayoutKind.Sequential)] public struct POINTL { public int x; public int y; }
        [StructLayout(LayoutKind.Sequential)] public struct DISPLAYCONFIG_RATIONAL { public uint Numerator; public uint Denominator; }
        [StructLayout(LayoutKind.Sequential)] public struct DISPLAYCONFIG_2DREGION { public uint cx; public uint cy; }

        [StructLayout(LayoutKind.Sequential)]
        public struct DISPLAYCONFIG_PATH_SOURCE_INFO {
            public LUID adapterId;
            public uint id;
            public uint modeInfoIdx;
            public uint statusFlags;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct DISPLAYCONFIG_PATH_TARGET_INFO {
            public LUID adapterId;
            public uint id;
            public uint modeInfoIdx;
            public uint outputTechnology;
            public uint rotation;
            public uint scaling;
            public DISPLAYCONFIG_RATIONAL refreshRate;
            public uint scanLineOrdering;
            [MarshalAs(UnmanagedType.Bool)] public bool targetAvailable;
            public uint statusFlags;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct DISPLAYCONFIG_PATH_INFO {
            public DISPLAYCONFIG_PATH_SOURCE_INFO sourceInfo;
            public DISPLAYCONFIG_PATH_TARGET_INFO targetInfo;
            public uint flags;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct DISPLAYCONFIG_SOURCE_MODE {
            public uint width;
            public uint height;
            public uint pixelFormat;
            public POINTL position;
        }

        [StructLayout(LayoutKind.Explicit, Size = 64)]
        public struct DISPLAYCONFIG_MODE_INFO {
            [FieldOffset(0)] public uint infoType;
            [FieldOffset(4)] public uint id;
            [FieldOffset(8)] public LUID adapterId;
            [FieldOffset(16)] public DISPLAYCONFIG_SOURCE_MODE sourceMode;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct DISPLAYCONFIG_DEVICE_INFO_HEADER {
            public int type;
            public uint size;
            public LUID adapterId;
            public uint id;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct DISPLAYCONFIG_GET_DPI_SCALE {
            public DISPLAYCONFIG_DEVICE_INFO_HEADER header;
            public int minScaleRel;
            public int curScaleRel;
            public int maxScaleRel;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct DISPLAYCONFIG_SET_DPI_SCALE {
            public DISPLAYCONFIG_DEVICE_INFO_HEADER header;
            public int scaleRel;
        }

        [DllImport("user32.dll")] static extern int GetDisplayConfigBufferSizes(uint flags, out uint numPaths, out uint numModes);
        [DllImport("user32.dll")] static extern int QueryDisplayConfig(uint flags, ref uint numPaths, [Out] DISPLAYCONFIG_PATH_INFO[] paths, ref uint numModes, [Out] DISPLAYCONFIG_MODE_INFO[] modes, IntPtr topology);
        [DllImport("user32.dll")] static extern int SetDisplayConfig(uint numPaths, DISPLAYCONFIG_PATH_INFO[] paths, uint numModes, DISPLAYCONFIG_MODE_INFO[] modes, uint flags);
        [DllImport("user32.dll")] static extern int DisplayConfigGetDeviceInfo(ref DISPLAYCONFIG_GET_DPI_SCALE req);
        [DllImport("user32.dll")] static extern int DisplayConfigSetDeviceInfo(ref DISPLAYCONFIG_SET_DPI_SCALE req);

        public static string AlignVddRightOfPrimary() {
            const uint QDC_ONLY_ACTIVE_PATHS = 2;
            const uint DISPLAYCONFIG_MODE_INFO_TYPE_SOURCE = 1;
            const uint SDC_APPLY = 0x80;
            const uint SDC_USE_SUPPLIED_DISPLAY_CONFIG = 0x20;
            const uint SDC_SAVE_TO_DATABASE = 0x200;
            const uint SDC_ALLOW_CHANGES = 0x400;

            uint numPaths, numModes;
            int err = GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, out numPaths, out numModes);
            if (err != 0 || numPaths < 2) return "Single active display (" + numPaths + "); nothing to align.";

            var paths = new DISPLAYCONFIG_PATH_INFO[numPaths];
            var modes = new DISPLAYCONFIG_MODE_INFO[numModes];
            err = QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, ref numPaths, paths, ref numModes, modes, IntPtr.Zero);
            if (err != 0) return "QueryDisplayConfig failed: " + err;

            int primaryModeIdx = -1;
            int vddModeIdx = -1;
            for (int i = 0; i < numPaths; i++) {
                uint sIdx = paths[i].sourceInfo.modeInfoIdx;
                if (sIdx >= numModes || modes[sIdx].infoType != DISPLAYCONFIG_MODE_INFO_TYPE_SOURCE) continue;
                var sm = modes[sIdx].sourceMode;
                if (sm.position.x == 0 && sm.position.y == 0) {
                    primaryModeIdx = (int)sIdx;
                } else if (sm.width == 1024 && sm.height == 1080) {
                    vddModeIdx = (int)sIdx;
                }
            }
            if (primaryModeIdx < 0 || vddModeIdx < 0) return "No 1024x1080 virtual display found to align.";

            int targetX = (int)modes[primaryModeIdx].sourceMode.width;
            bool moved = false;
            if (modes[vddModeIdx].sourceMode.position.x != targetX || modes[vddModeIdx].sourceMode.position.y != 0) {
                modes[vddModeIdx].sourceMode.position.x = targetX;
                modes[vddModeIdx].sourceMode.position.y = 0;
                err = SetDisplayConfig(numPaths, paths, numModes, modes,
                    SDC_APPLY | SDC_USE_SUPPLIED_DISPLAY_CONFIG | SDC_SAVE_TO_DATABASE | SDC_ALLOW_CHANGES);
                if (err != 0) return "SetDisplayConfig failed: " + err;
                moved = true;
            }

            // Match the virtual display's DPI step to the primary display (125% = +1 step above 100%).
            var getPrim = new DISPLAYCONFIG_GET_DPI_SCALE();
            getPrim.header.type = -3; // DISPLAYCONFIG_DEVICE_INFO_GET_DPI_SCALE
            getPrim.header.size = (uint)Marshal.SizeOf(typeof(DISPLAYCONFIG_GET_DPI_SCALE));
            getPrim.header.adapterId = modes[primaryModeIdx].adapterId;
            getPrim.header.id = modes[primaryModeIdx].id;

            var getVdd = new DISPLAYCONFIG_GET_DPI_SCALE();
            getVdd.header.type = -3;
            getVdd.header.size = (uint)Marshal.SizeOf(typeof(DISPLAYCONFIG_GET_DPI_SCALE));
            getVdd.header.adapterId = modes[vddModeIdx].adapterId;
            getVdd.header.id = modes[vddModeIdx].id;

            int dpiErr = -1;
            if (DisplayConfigGetDeviceInfo(ref getPrim) == 0 && DisplayConfigGetDeviceInfo(ref getVdd) == 0) {
                // Convert primary's absolute step from minScaleRel (100%) to VDD's relative scale offset.
                int primStepFrom100 = getPrim.curScaleRel - getPrim.minScaleRel;
                int desiredVddRel = getVdd.minScaleRel + primStepFrom100;
                if (desiredVddRel > getVdd.maxScaleRel) desiredVddRel = getVdd.maxScaleRel;
                if (desiredVddRel < getVdd.minScaleRel) desiredVddRel = getVdd.minScaleRel;
                var setVdd = new DISPLAYCONFIG_SET_DPI_SCALE();
                setVdd.header.type = -4; // DISPLAYCONFIG_DEVICE_INFO_SET_DPI_SCALE
                setVdd.header.size = (uint)Marshal.SizeOf(typeof(DISPLAYCONFIG_SET_DPI_SCALE));
                setVdd.header.adapterId = modes[vddModeIdx].adapterId;
                setVdd.header.id = modes[vddModeIdx].id;
                setVdd.scaleRel = desiredVddRel;
                dpiErr = DisplayConfigSetDeviceInfo(ref setVdd);
            }
            return string.Format("Aligned VDD at ({0}, 0) [moved={1}, dpiSyncErr={2}]", targetX, moved, dpiErr);
        }
    }
}
'@
}

try {
    $msg = [RinSetup.DisplayHelper]::AlignVddRightOfPrimary()
    Write-Host $msg
} catch {
    Write-Warning "Could not align virtual display: $($_.Exception.Message)"
}
