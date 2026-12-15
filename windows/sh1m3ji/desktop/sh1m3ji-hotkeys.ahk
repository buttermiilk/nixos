#Requires AutoHotkey v2.0
#SingleInstance Force
A_MaxHotkeysPerInterval := 200

; sh1m3ji desktop keybinds (i3-inspired, floating-first) + primary-monitor cursor clamp for VDD.
; Runs elevated via "\RinSetup\Desktop hotkeys" so binds work over admin windows; apps launch de-elevated.

global gClampEnabled := false
global gClampManualOverride := false
global gPrimL := 0, gPrimT := 0, gPrimR := 1920, gPrimB := 1080
global gMouseHook := 0
global gMouseCb := 0
global gFullscreenState := Map()

ShowTip(text, ms := 900) {
    ToolTip(text)
    SetTimer(() => ToolTip(), -ms)
}

; Launch a program unelevated through Explorer's shell COM interface (IShellDispatch2).
ShellRun(target, args := "", workDir := "") {
    try {
        shellWindows := ComObject("Shell.Application").Windows
        desktop := shellWindows.FindWindowSW(0, 0, 8, 0, 1) ; SWC_DESKTOP = 8, SWFO_NEEDDISPATCH = 1
        shell := desktop.Document.Application
        shell.ShellExecute(target, args, workDir, "", 1)
        return true
    } catch {
        Run(args ? '"' target '" ' args : target, workDir)
        return false
    }
}

; Detect whether our 1024x1080 virtual display is attached and refresh primary monitor bounds.
RefreshMonitorClamp(*) {
    global gClampEnabled, gClampManualOverride, gPrimL, gPrimT, gPrimR, gPrimB
    prim := MonitorGetPrimary()
    MonitorGet(prim, &gPrimL, &gPrimT, &gPrimR, &gPrimB)
    if gClampManualOverride {
        return
    }
    count := MonitorGetCount()
    hasVdd := false
    if count > 1 {
        loop count {
            if A_Index = prim {
                continue
            }
            MonitorGet(A_Index, &mL, &mT, &mR, &mB)
            w := mR - mL
            h := mB - mT
            ; Match our 1024x1080 (or 800..1280px narrow) virtual display at the right edge.
            if (w <= 1280 && mL >= gPrimR - 2) {
                hasVdd := true
                break
            }
        }
    }
    gClampEnabled := hasVdd
}

MouseClampProc(nCode, wParam, lParam) {
    global gClampEnabled, gPrimL, gPrimT, gPrimR, gPrimB
    if (nCode >= 0 && wParam = 0x0200 && gClampEnabled) { ; WM_MOUSEMOVE
        x := NumGet(lParam, 0, "Int")
        y := NumGet(lParam, 4, "Int")
        if (x < gPrimL || x >= gPrimR || y < gPrimT || y >= gPrimB) {
            nx := Max(gPrimL, Min(gPrimR - 1, x))
            ny := Max(gPrimT, Min(gPrimB - 1, y))
            DllCall("user32.dll\SetCursorPos", "Int", nx, "Int", ny)
            return 1
        }
    }
    return DllCall("user32.dll\CallNextHookEx", "Ptr", 0, "Int", nCode, "UPtr", wParam, "Ptr", lParam, "Ptr")
}

StartMouseClamp() {
    global gMouseHook, gMouseCb
    RefreshMonitorClamp()
    gMouseCb := CallbackCreate(MouseClampProc, "Fast", 3)
    gMouseHook := DllCall("user32.dll\SetWindowsHookExW", "Int", 14, "Ptr", gMouseCb, "Ptr", 0, "UInt", 0, "Ptr")
    OnMessage(0x007E, RefreshMonitorClamp) ; WM_DISPLAYCHANGE
    SetTimer(RefreshMonitorClamp, 5000)
}

Cleanup(*) {
    global gMouseHook, gMouseCb
    if gMouseHook {
        DllCall("user32.dll\UnhookWindowsHookEx", "Ptr", gMouseHook)
        gMouseHook := 0
    }
    if gMouseCb {
        CallbackFree(gMouseCb)
        gMouseCb := 0
    }
}
OnExit(Cleanup)
StartMouseClamp()

; --- Keybinds ---

; Super + Q: close active window (never close desktop/taskbar shells)
#q:: {
    hwnd := WinExist("A")
    if !hwnd {
        return
    }
    cls := WinGetClass(hwnd)
    if (cls = "Progman" || cls = "WorkerW" || cls = "Shell_TrayWnd" || cls = "Shell_SecondaryTrayWnd") {
        return
    }
    WinClose(hwnd)
}

; Super + F: toggle Always-on-Top for the active window
#f:: {
    hwnd := WinExist("A")
    if !hwnd {
        return
    }
    cls := WinGetClass(hwnd)
    if (cls = "Progman" || cls = "WorkerW" || cls = "Shell_TrayWnd" || cls = "Shell_SecondaryTrayWnd") {
        return
    }
    WinSetAlwaysOnTop(-1, hwnd)
    exStyle := WinGetExStyle(hwnd)
    ShowTip((exStyle & 0x8) ? "Always on top: ON" : "Always on top: OFF")
}

; Super + Return: open Windows Terminal (de-elevated)
#Enter:: {
    ShellRun("wt.exe")
}

; Super + Shift + Return: toggle borderless fullscreen on active window
#+Enter:: {
    global gFullscreenState
    hwnd := WinExist("A")
    if !hwnd {
        return
    }
    cls := WinGetClass(hwnd)
    if (cls = "Progman" || cls = "WorkerW" || cls = "Shell_TrayWnd" || cls = "Shell_SecondaryTrayWnd") {
        return
    }
    if gFullscreenState.Has(hwnd) {
        saved := gFullscreenState.Delete(hwnd)
        WinSetStyle(saved.style, hwnd)
        WinMove(saved.x, saved.y, saved.w, saved.h, hwnd)
    } else {
        WinGetPos(&x, &y, &w, &h, hwnd)
        style := WinGetStyle(hwnd)
        gFullscreenState[hwnd] := { style: style, x: x, y: y, w: w, h: h }
        MonitorGet(MonitorGetPrimary(), &mL, &mT, &mR, &mB)
        WinSetStyle("-0xC40000", hwnd) ; remove WS_CAPTION | WS_THICKFRAME
        WinMove(mL, mT, mR - mL, mB - mT, hwnd)
    }
}

; Super + D: toggle Flow Launcher (overrides Windows Show Desktop)
#d:: {
    if ProcessExist("Flow.Launcher.exe") {
        Send("!{Space}")
    } else {
        flowExe := EnvGet("LOCALAPPDATA") "\Programs\RinSetup\FlowLauncher\Flow.Launcher.exe"
        if FileExist(flowExe) {
            ShellRun(flowExe)
        }
    }
}

; Super + Alt + M: manually toggle primary-monitor cursor clamp on/off
#!m:: {
    global gClampEnabled, gClampManualOverride
    gClampManualOverride := true
    gClampEnabled := !gClampEnabled
    ShowTip(gClampEnabled ? "Cursor clamp: ON (primary monitor)" : "Cursor clamp: OFF")
}
