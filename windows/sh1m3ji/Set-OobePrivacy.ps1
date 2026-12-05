$ErrorActionPreference = 'Stop'

function Set-RegistryValue([string]$Path, [string]$Name, $Value, [string]$Type = 'DWord') {
    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -Path $Path -Force | Out-Null
    }
    New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType $Type -Force | Out-Null
}

# Skip the OOBE privacy settings screen and default all privacy options to Off.
Set-RegistryValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\OOBE' 'DisablePrivacyExperience' 1
Set-RegistryValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\OOBE' 'DisablePrivacyExperience' 1

# Location: Off
Set-RegistryValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\LocationAndSensors' 'DisableLocation' 1
Set-RegistryValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\LocationAndSensors' 'DisableWindowsLocationProvider' 1
Set-RegistryValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\location' 'Value' 'Deny' 'String'

# Find My Device: Off
Set-RegistryValue 'HKLM:\SOFTWARE\Policies\Microsoft\FindMyDevice' 'AllowFindMyDevice' 0
Set-RegistryValue 'HKLM:\SOFTWARE\Microsoft\Settings\FindMyDevice' 'LocationSyncEnabled' 0

# Diagnostic data: Required/Off
Set-RegistryValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry' 0
Set-RegistryValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'MaxTelemetryAllowed' 1
Set-RegistryValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection' 'AllowTelemetry' 0
Set-RegistryValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection' 'MaxTelemetryAllowed' 1

# Inking & typing personalization: Off
Set-RegistryValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\TextInput' 'AllowLinguisticDataCollection' 0

# Tailored experiences with diagnostic data: Off
Set-RegistryValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableTailoredExperiencesWithDiagnosticData' 1

# Advertising ID: Off
Set-RegistryValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AdvertisingInfo' 'DisabledByGroupPolicy' 1
Set-RegistryValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled' 0

# Also prime Default User hive so new local accounts inherit all OOBE privacy switches Off and 125% (120 DPI) scaling.
$defaultUserHive = Join-Path $env:SystemDrive 'Users\Default\NTUSER.DAT'
if (Test-Path -LiteralPath $defaultUserHive -PathType Leaf) {
    & reg.exe load 'HKU\RinDefault' $defaultUserHive | Out-Null
    if ($LASTEXITCODE -eq 0) {
        try {
            Set-RegistryValue 'Registry::HKEY_USERS\RinDefault\SOFTWARE\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled' 0
            Set-RegistryValue 'Registry::HKEY_USERS\RinDefault\SOFTWARE\Microsoft\Windows\CurrentVersion\Privacy' 'TailoredExperiencesWithDiagnosticDataEnabled' 0
            Set-RegistryValue 'Registry::HKEY_USERS\RinDefault\SOFTWARE\Microsoft\InputPersonalization' 'RestrictImplicitInkCollection' 1
            Set-RegistryValue 'Registry::HKEY_USERS\RinDefault\SOFTWARE\Microsoft\InputPersonalization' 'RestrictImplicitTextCollection' 1
            Set-RegistryValue 'Registry::HKEY_USERS\RinDefault\SOFTWARE\Microsoft\InputPersonalization\TrainedDataStore' 'HarvestContacts' 0
            Set-RegistryValue 'Registry::HKEY_USERS\RinDefault\SOFTWARE\Microsoft\Personalization\Settings' 'AcceptedPrivacyPolicy' 0
            Set-RegistryValue 'Registry::HKEY_USERS\RinDefault\SOFTWARE\Microsoft\Speech_OneCore\Settings\OnlineSpeechPrivacy' 'HasAccepted' 0
            Set-RegistryValue 'Registry::HKEY_USERS\RinDefault\Control Panel\Desktop' 'LogPixels' 120
            Set-RegistryValue 'Registry::HKEY_USERS\RinDefault\Control Panel\Desktop' 'Win8DpiScaling' 1
        } finally {
            [GC]::Collect()
            [GC]::WaitForPendingFinalizers()
            & reg.exe unload 'HKU\RinDefault' | Out-Null
        }
    }
}
