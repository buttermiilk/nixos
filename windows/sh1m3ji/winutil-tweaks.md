# WinUtil tweaks for sh1m3ji

Check the settings you use by changing `[ ]` to `[x]`. Leave the other boxes empty.
Checked preferences use `on` or `off` as written.

Catalog from [WinUtil 26.11.13](https://github.com/ChrisTitusTech/winutil/releases/tag/26.11.13).

## Essential Tweaks

- [x] Activity History - Disable (`WPFTweaksActivity`)
- [x] BitLocker - Disable (`WPFTweaksDisableBitLocker`)
- [x] ConsumerFeatures - Disable (`WPFTweaksConsumerFeatures`)
- [ ] Delivery Optimization - Disable (`WPFTweaksDeliveryOptimization`)
- [ ] Disk Cleanup - Run (`WPFTweaksDiskCleanup`)
- [x] End Task With Right Click - Enable (`WPFTweaksEndTaskOnTaskbar`)
- [ ] File Explorer Automatic Folder Discovery - Disable (`WPFTweaksDisableExplorerAutoDiscovery`)
- [ ] Hibernation - Disable (`WPFTweaksHiber`)
- [x] Location Tracking - Disable (`WPFTweaksLocation`)
- [x] Microsoft Store Recommended Search Results - Disable (`WPFTweaksDisableStoreSearch`)
- [x] Prevent Device Companion Apps (`WPFTweaksPreventDeviceMetadataFromNetwork`)
- [ ] Restore Point - Create (`WPFTweaksRestorePoint`)
- [ ] Services - Set to Manual (`WPFTweaksServices`)
- [ ] Start Menu Previous Layout - Enable (`WPFTweaksRevertStartMenu`)
- [x] Telemetry - Disable (`WPFTweaksTelemetry`)
- [ ] Temporary Files - Remove (`WPFTweaksDeleteTempFiles`)
- [x] Widgets - Remove (`WPFTweaksWidget`)
- [ ] Windows Platform Binary Table (WPBT) - Disable (`WPFTweaksWPBT`)

## Advanced Tweaks

- [x] Adobe URL Block List - Enable (`WPFTweaksBlockAdobeNet`)
- [ ] Background Apps - Disable (`WPFTweaksDisableBGapps`)
- [ ] Brave Browser - Debloat (`WPFTweaksBraveDebloat`)
- [ ] Date & Time - Set Time to UTC (`WPFTweaksUTC`)
- [ ] Disable Reserved Storage (`WPFTweaksReservedStorage`)
- [x] File Explorer Home and Gallery - Disable (`WPFTweaksRemoveHomeAndGallery`)
- [ ] IPv6 - Disable (`WPFTweaksDisableIPv6`)
- [ ] IPv6 - Set IPv4 as Preferred (`WPFTweaksIPv46`)
- [x] Logitech Download Assistant Auto-Install - Disable (`WPFTweaksLogiBlock`)
- [ ] Microsoft Edge - Debloat (`WPFTweaksEdgeDebloat`)
- [x] Microsoft Edge - Remove (`WPFTweaksRemoveEdge`)
- [x] Microsoft OneDrive - Remove (`WPFTweaksRemoveOneDrive`)
- [x] Razer Software Auto-Install - Disable (`WPFTweaksRazerBlock`)
- [ ] RDP Unsigned File Warnings - Disable (`WPFTweaksDisableWarningForUnsignedRdp`)
- [ ] Right-Click Menu Previous Layout - Enable (`WPFTweaksRightClickMenu`)
- [ ] Storage Sense - Disable (`WPFTweaksStorage`)
- [ ] svchost.exe Splitting - Disable (`WPFTweaksSvcHostSplitting`)
- [ ] System Tray Notifications & Calendar - Disable (`WPFTweaksDisableNotifications`)
- [ ] Teredo - Disable (`WPFTweaksTeredo`)
- [ ] Visual Effects - Set to Best Performance (`WPFTweaksDisplay`)
- [x] Windows AI - Disable And Remove (`WPFTweaksWindowsAI`)
- [x] Windows Search Indexing - Disable (`WPFTweaksDisableSearchIndexing`)

## Preferences

These switches need an explicit state. WinUtil's headless config takes checkbox tweaks.

- [ ] BSoD Verbose Mode (`WPFToggleDetailedBSoD`)
- [x] Dark Theme for Windows (`WPFToggleDarkMode`) on
- [x] Enable Long Paths (`WPFToggleLongPaths`) on
- [x] File Explorer File Extensions (`WPFToggleShowExt`) on
- [x] File Explorer Hidden Files (`WPFToggleHiddenFiles`) on
- [x] Game Mode (`WPFToggleGameMode`) on
- [ ] Lock Screen - Disable (`WPFToggleDisableLockscreen`)
- [x] Logon Screen Acrylic Blur (`WPFToggleLoginBlur`) on
- [ ] Logon Verbose Mode (`WPFToggleVerboseLogon`)
- [ ] Microsoft Outlook New Version (`WPFToggleNewOutlook`)
- [ ] Mouse Acceleration (`WPFToggleMouseAcceleration`)
- [ ] Multiplane Overlay (`WPFMultiplaneOverlay`)
- [ ] Num Lock on Startup (`WPFToggleNumLock`)
- [x] S0 Sleep Network Connectivity (`WPFToggleStandbyFix`) on
- [x] S3 Sleep (`WPFToggleS3Sleep`) on
- [ ] Scrollbars Always Visible (`WPFToggleScrollbars`)
- [ ] Settings Home Page (`WPFToggleHideSettingsHome`)
- [ ] Start Menu Bing Search (`WPFToggleBingSearch`)
- [ ] Start Menu Recommendations (`WPFToggleStartMenuRecommendations`)
- [ ] Sticky Keys (`WPFToggleStickyKeys`)
- [ ] System Tray Battery Percentage (`WPFToggleBatteryPercentage`)
- [ ] Taskbar Centered Icons (`WPFToggleTaskbarAlignment`)
- [ ] Taskbar Search Icon (`WPFToggleTaskbarSearch`)
- [ ] Taskbar Task View Icon (`WPFToggleTaskView`)
- [ ] Window Snapping (`WPFToggleWindowSnapping`)

## Interactive controls

For DNS, write the provider you use next to the selection.

- [ ] DNS - Set to: (`WPFchangedns`)
- [x] O&O ShutUp10++ - Run (`WPFOOSUbutton`)
