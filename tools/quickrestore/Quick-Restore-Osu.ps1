# sh1m3ji quick restore: restore ~/Documents/osu from the latest restic backup
# into this Windows machine's Downloads\osu folder.
#
# Usage (no Administrator required):
#   irm https://nixos.mewo.eu.org/quickrestore | iex
#
# Designed for temporary/shared Windows machines (e.g. netcafes):
# - Downloads pinned age, sops, rclone, and restic binaries with SHA-256 checks
# - Finds 'Machine Backup Files\sh1m3ji-age-pq-recovery.txt[.age]' on connected drives
# - Unlocks credentials ephemerally, shreds the age key before downloading osu!
# - Applies NTFS/Windows-safe exclusions (symlinks, invalid chars, case collisions)
# - Removes all temporary tools, caches, and credentials on exit
& {
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'

    # Rendered configuration from flake inputs (do not edit rendered copies by hand).
    $Repository = '@REPOSITORY@'
    $LinuxHost = '@LINUX_HOST@'
    $WindowsHost = '@WINDOWS_HOST@'
    $LinuxSourcePath = '@LINUX_SOURCE_PATH@'
    $SecretsYamlBase64 = @'
@SECRETS_YAML_BASE64@
'@
    $ToolPins = [ordered]@{
        age = @{
            version = '@AGE_VERSION@'
            url     = '@AGE_URL@'
            sha256  = '@AGE_SHA256@'
            extract = @{ 'age.exe' = 'age.exe'; 'age-keygen.exe' = 'age-keygen.exe' }
        }
        sops = @{
            version = '@SOPS_VERSION@'
            url     = '@SOPS_URL@'
            sha256  = '@SOPS_SHA256@'
            extract = @{ '*' = 'sops.exe' }
        }
        rclone = @{
            version = '@RCLONE_VERSION@'
            url     = '@RCLONE_URL@'
            sha256  = '@RCLONE_SHA256@'
            extract = @{ 'rclone.exe' = 'rclone.exe' }
        }
        restic = @{
            version = '@RESTIC_VERSION@'
            url     = '@RESTIC_URL@'
            sha256  = '@RESTIC_SHA256@'
            extract = @{ 'restic_*_windows_amd64.exe' = 'restic.exe' }
        }
    }

    # Ensure TLS 1.2+ on Windows PowerShell 5.1.
    try {
        [Net.ServicePointManager]::SecurityProtocol = `
            [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        if ([Enum]::IsDefined([Net.SecurityProtocolType], 12288)) {
            [Net.ServicePointManager]::SecurityProtocol = `
                [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]12288
        }
    } catch { }

    $utf8NoBom = [Text.UTF8Encoding]::new($false)
    $prevConsoleOutEncoding = $null
    $prevProgressPreference = $ProgressPreference
    $hasPowerHelper = $false
    $hasNtfsHelper = $false

    try {
        if (-not ('QuickRestore.Power' -as [type])) {
            Add-Type -Namespace QuickRestore -Name Power -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint esFlags);
public static void KeepAwake() { SetThreadExecutionState(0x80000003u); }
public static void AllowSleep() { SetThreadExecutionState(0x80000000u); }
'@
        }
        $hasPowerHelper = $true
    } catch { }

    try {
        if (-not ('QuickRestore.NtfsFilter' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

namespace QuickRestore {
    public static class NtfsFilter {
        private static readonly HashSet<string> Reserved = new HashSet<string>(StringComparer.Ordinal) {
            "CON", "PRN", "AUX", "NUL",
            "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
            "COM\u00B9", "COM\u00B2", "COM\u00B3",
            "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
            "LPT\u00B9", "LPT\u00B2", "LPT\u00B3"
        };

        private static string SimpleUpper(string name) {
            var chars = new char[name.Length];
            for (int i = 0; i < name.Length; i++) {
                chars[i] = char.ToUpperInvariant(name[i]);
            }
            return new string(chars);
        }

        private static string WindowsNameProblem(string name) {
            if (string.IsNullOrEmpty(name)) return "empty name";
            for (int i = 0; i < name.Length; i++) {
                char c = name[i];
                if (c == '\uFFFD') return "name is not valid UTF-8";
                if (c < 32 || c == '<' || c == '>' || c == ':' || c == '"' || c == '|' || c == '?' || c == '*' || c == '\\') {
                    return "character not allowed on Windows";
                }
            }
            char last = name[name.Length - 1];
            if (last == '.' || last == ' ') return "trailing dot or space";
            int dot = name.IndexOf('.');
            string stem = (dot >= 0 ? name.Substring(0, dot) : name).TrimEnd(' ');
            if (Reserved.Contains(SimpleUpper(stem))) return "reserved device name";
            return null;
        }

        private static string ExcludePattern(string[] parts) {
            var sb = new StringBuilder();
            for (int p = 0; p < parts.Length; p++) {
                sb.Append('\\');
                string part = parts[p];
                for (int i = 0; i < part.Length; i++) {
                    char c = part[i];
                    if (c == '*' || c == '?' || c == '[' || c == ']' || c == '\\' || c == '$' || c < 32) {
                        sb.Append('?');
                    } else if (i == part.Length - 1 && c == ' ') {
                        sb.Append('?');
                    } else {
                        sb.Append(c);
                    }
                }
            }
            return sb.ToString();
        }

        private static string ReadJsonString(string s, ref int pos) {
            if (pos >= s.Length || s[pos] != '"') return null;
            pos++;
            var sb = new StringBuilder();
            while (pos < s.Length) {
                char c = s[pos++];
                if (c == '"') return sb.ToString();
                if (c != '\\') { sb.Append(c); continue; }
                if (pos >= s.Length) return null;
                char esc = s[pos++];
                switch (esc) {
                    case '"': sb.Append('"'); break;
                    case '\\': sb.Append('\\'); break;
                    case '/': sb.Append('/'); break;
                    case 'b': sb.Append('\b'); break;
                    case 'f': sb.Append('\f'); break;
                    case 'n': sb.Append('\n'); break;
                    case 'r': sb.Append('\r'); break;
                    case 't': sb.Append('\t'); break;
                    case 'u':
                        if (pos + 4 > s.Length) return null;
                        int code = Convert.ToInt32(s.Substring(pos, 4), 16);
                        sb.Append((char)code);
                        pos += 4;
                        break;
                    default: sb.Append(esc); break;
                }
            }
            return null;
        }

        private static void SkipWs(string s, ref int pos) {
            while (pos < s.Length && (s[pos] == ' ' || s[pos] == '\t' || s[pos] == '\r' || s[pos] == '\n')) pos++;
        }

        private static void SkipJsonValue(string s, ref int pos) {
            SkipWs(s, ref pos);
            if (pos >= s.Length) return;
            char c = s[pos];
            if (c == '"') { ReadJsonString(s, ref pos); return; }
            if (c == '{' || c == '[') {
                int depth = 0;
                while (pos < s.Length) {
                    char ch = s[pos];
                    if (ch == '"') { ReadJsonString(s, ref pos); continue; }
                    if (ch == '{' || ch == '[') depth++;
                    else if (ch == '}' || ch == ']') { depth--; pos++; if (depth <= 0) return; continue; }
                    pos++;
                }
                return;
            }
            while (pos < s.Length && s[pos] != ',' && s[pos] != '}' && s[pos] != ']') pos++;
        }

        private static bool ParseNodeLine(string line, out string structType, out string nodeType, out string path) {
            structType = null; nodeType = null; path = null;
            int pos = 0;
            SkipWs(line, ref pos);
            if (pos >= line.Length || line[pos] != '{') return false;
            pos++;
            while (pos < line.Length) {
                SkipWs(line, ref pos);
                if (pos >= line.Length || line[pos] == '}') break;
                if (line[pos] == ',') { pos++; continue; }
                string key = ReadJsonString(line, ref pos);
                if (key == null) break;
                SkipWs(line, ref pos);
                if (pos >= line.Length || line[pos] != ':') break;
                pos++;
                SkipWs(line, ref pos);
                if (pos < line.Length && line[pos] == '"' &&
                    (key == "struct_type" || key == "type" || key == "path")) {
                    string val = ReadJsonString(line, ref pos);
                    if (key == "struct_type") structType = val;
                    else if (key == "type") nodeType = val;
                    else path = val;
                } else {
                    SkipJsonValue(line, ref pos);
                }
            }
            return structType == "node" && path != null;
        }

        public static string[] ComputeExclusions(string root, string lsJsonPath, List<string> messages) {
            string prefix = root.TrimEnd('/') + "/";
            var rejected = new Dictionary<string, string>(StringComparer.Ordinal);
            var byDir = new Dictionary<string, Dictionary<string, List<string>>>(StringComparer.Ordinal);

            using (var reader = new StreamReader(lsJsonPath, new UTF8Encoding(false))) {
                string line;
                while ((line = reader.ReadLine()) != null) {
                    if (line.Length == 0 || line[0] != '{') continue;
                    string structType, nodeType, path;
                    if (!ParseNodeLine(line, out structType, out nodeType, out path)) continue;
                    if (!path.StartsWith(prefix, StringComparison.Ordinal)) continue;
                    string rel = path.Substring(prefix.Length);
                    if (rel.Length == 0) continue;

                    int lastSlash = rel.LastIndexOf('/');
                    string parent = lastSlash >= 0 ? rel.Substring(0, lastSlash) : "";
                    string leaf = lastSlash >= 0 ? rel.Substring(lastSlash + 1) : rel;

                    string problem = (nodeType == "symlink") ? "symbolic link" : WindowsNameProblem(leaf);
                    if (problem != null) {
                        rejected[rel] = problem;
                    }

                    Dictionary<string, List<string>> siblings;
                    if (!byDir.TryGetValue(parent, out siblings)) {
                        siblings = new Dictionary<string, List<string>>(StringComparer.Ordinal);
                        byDir[parent] = siblings;
                    }
                    string upper = SimpleUpper(leaf);
                    List<string> group;
                    if (!siblings.TryGetValue(upper, out group)) {
                        group = new List<string>();
                        siblings[upper] = group;
                    }
                    group.Add(rel);
                }
            }

            foreach (var siblings in byDir.Values) {
                foreach (var group in siblings.Values) {
                    if (group.Count > 1) {
                        foreach (var rel in group) {
                            if (!rejected.ContainsKey(rel)) {
                                rejected[rel] = "differs from a sibling only by letter case";
                            }
                        }
                    }
                }
            }

            var keys = new List<string>(rejected.Keys);
            keys.Sort(StringComparer.Ordinal);
            var patterns = new List<string>();
            foreach (var rel in keys) {
                bool covered = false;
                int slash = rel.IndexOf('/');
                while (slash >= 0) {
                    if (rejected.ContainsKey(rel.Substring(0, slash))) {
                        covered = true;
                        break;
                    }
                    slash = rel.IndexOf('/', slash + 1);
                }
                if (covered) continue;
                messages.Add("  not restoring " + rel + ": " + rejected[rel]);
                patterns.Add(ExcludePattern(rel.Split('/')));
            }
            return patterns.ToArray();
        }
    }
}
'@
        }
        $hasNtfsHelper = $true
    } catch { }

    function Format-WinArg([string]$Value) {
        if ($null -eq $Value -or $Value.Length -eq 0) { return '""' }
        if ($Value -notmatch '[\s"]') { return $Value }
        $sb = [Text.StringBuilder]::new('"')
        $backslashes = 0
        for ($i = 0; $i -lt $Value.Length; $i++) {
            $ch = $Value[$i]
            if ($ch -eq '\') {
                $backslashes++
            } elseif ($ch -eq '"') {
                if ($backslashes -gt 0) {
                    [void]$sb.Append('\', $backslashes * 2)
                    $backslashes = 0
                }
                [void]$sb.Append('\"')
            } else {
                if ($backslashes -gt 0) {
                    [void]$sb.Append('\', $backslashes)
                    $backslashes = 0
                }
                [void]$sb.Append($ch)
            }
        }
        if ($backslashes -gt 0) {
            [void]$sb.Append('\', $backslashes * 2)
        }
        [void]$sb.Append('"')
        return $sb.ToString()
    }

    function Join-WinArgs([string[]]$Arguments) {
        return (($Arguments | ForEach-Object { Format-WinArg $_ }) -join ' ')
    }

    function Invoke-ExternalUtf8 {
        param(
            [Parameter(Mandatory)][string]$FilePath,
            [string[]]$Arguments = @(),
            [hashtable]$Environment = @{},
            [string]$StdoutFile
        )
        $psi = [Diagnostics.ProcessStartInfo]::new()
        $psi.FileName = $FilePath
        $psi.Arguments = Join-WinArgs $Arguments
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = $utf8NoBom
        $psi.StandardErrorEncoding = $utf8NoBom
        foreach ($key in $Environment.Keys) {
            $psi.EnvironmentVariables[$key] = [string]$Environment[$key]
        }
        $proc = [Diagnostics.Process]::new()
        $proc.StartInfo = $psi
        try {
            if (-not $proc.Start()) { throw "Failed to start $FilePath." }
            $stderrTask = $proc.StandardError.ReadToEndAsync()
            $stdout = ''
            if ($StdoutFile) {
                $fs = [IO.File]::Create($StdoutFile)
                try {
                    $proc.StandardOutput.BaseStream.CopyTo($fs)
                } finally {
                    $fs.Dispose()
                }
            } else {
                $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
                $proc.WaitForExit()
                $stdout = $stdoutTask.GetAwaiter().GetResult()
            }
            $proc.WaitForExit()
            $stderr = $stderrTask.GetAwaiter().GetResult()
            return [pscustomobject]@{
                ExitCode = $proc.ExitCode
                Stdout   = $stdout
                Stderr   = $stderr
            }
        } finally {
            $proc.Dispose()
        }
    }

    function Read-YesNo([string]$Prompt) {
        try {
            while ([Console]::KeyAvailable) { $null = [Console]::ReadKey($true) }
        } catch { }
        Write-Host -NoNewline "$Prompt [Y/N]: "
        try {
            while ($true) {
                $key = [Console]::ReadKey($true)
                if ($key.KeyChar -eq 'y' -or $key.KeyChar -eq 'Y') { Write-Host 'Y'; return $true }
                if ($key.KeyChar -eq 'n' -or $key.KeyChar -eq 'N') { Write-Host 'N'; return $false }
            }
        } catch {
            while ($true) {
                $line = Read-Host
                if ($line -match '^[yY]$') { return $true }
                if ($line -match '^[nN]$') { return $false }
                Write-Host -NoNewline 'Please answer Y or N: '
            }
        }
    }

    function Get-DownloadsPath {
        # Prefer the Windows Known Folder Registry path (no P/Invoke required).
        try {
            $keyPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders'
            $val = (Get-ItemProperty -LiteralPath $keyPath -Name '{374DE290-123F-4565-9164-39C4925E467B}' -ErrorAction Stop).'{374DE290-123F-4565-9164-39C4925E467B}'
            if ($val) {
                $expanded = [Environment]::ExpandEnvironmentVariables($val)
                if ($expanded) { return $expanded }
            }
        } catch { }
        return (Join-Path $env:USERPROFILE 'Downloads')
    }

    function Find-KeyCandidates {
        $found = [Collections.Generic.List[string]]::new()
        foreach ($drive in [IO.DriveInfo]::GetDrives()) {
            if (-not $drive.IsReady) { continue }
            $base = Join-Path $drive.RootDirectory.FullName 'Machine Backup Files\sh1m3ji-age-pq-recovery.txt'
            $wrapped = "$base.age"
            if (Test-Path -LiteralPath $wrapped -PathType Leaf) {
                $found.Add($wrapped)
            } elseif (Test-Path -LiteralPath $base -PathType Leaf) {
                $found.Add($base)
            }
        }
        return $found.ToArray()
    }

    function Select-RecoveryKeySource {
        while ($true) {
            $candidates = @(Find-KeyCandidates)
            if ($candidates.Count -eq 1) {
                Write-Host "Found recovery key: $($candidates[0])" -ForegroundColor Green
                return $candidates[0]
            }
            if ($candidates.Count -gt 1) {
                Write-Host 'Multiple recovery keys found:' -ForegroundColor Yellow
                for ($i = 0; $i -lt $candidates.Count; $i++) {
                    Write-Host "  [$($i + 1)] $($candidates[$i])"
                }
                $choice = (Read-Host "Pick a number (1-$($candidates.Count)) or Q to quit").Trim()
                if ($choice -match '^[qQ]$') { return $null }
                $idx = 0
                if ([int]::TryParse($choice, [ref]$idx) -and $idx -ge 1 -and $idx -le $candidates.Count) {
                    return $candidates[$idx - 1]
                }
                Write-Host 'Invalid selection.' -ForegroundColor Yellow
                continue
            }
            Write-Host "Recovery key not found ('Machine Backup Files\sh1m3ji-age-pq-recovery.txt[.age]')." -ForegroundColor Yellow
            $inputPath = (Read-Host 'Plug in your USB drive and press Enter to rescan, enter a key path, or type Q to quit').Trim().Trim('"')
            if ($inputPath -match '^[qQ]$') { return $null }
            if ($inputPath.Length -gt 0) {
                if (Test-Path -LiteralPath $inputPath -PathType Leaf) {
                    return (Resolve-Path -LiteralPath $inputPath).Path
                }
                Write-Host "File not found: $inputPath" -ForegroundColor Yellow
            }
        }
    }

    function Clear-SensitiveFile([string]$Path) {
        if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
        try {
            $len = (Get-Item -LiteralPath $Path).Length
            if ($len -gt 0) {
                $zeros = New-Object byte[] ([Math]::Min($len, 65536))
                $fs = [IO.File]::Open($Path, 'Open', 'Write', 'None')
                try {
                    $remaining = $len
                    while ($remaining -gt 0) {
                        $chunk = [int][Math]::Min($remaining, $zeros.Length)
                        $fs.Write($zeros, 0, $chunk)
                        $remaining -= $chunk
                    }
                    $fs.Flush()
                } finally {
                    $fs.Dispose()
                }
            }
        } catch { }
        try { Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue } catch { }
    }

    function Get-RandomHex([int]$ByteCount) {
        $bytes = New-Object byte[] $ByteCount
        $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
        try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
        return ([BitConverter]::ToString($bytes) -replace '-', '').ToLowerInvariant()
    }

    function Get-FreeTcpPort {
        $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
        $listener.Start()
        try {
            return $listener.LocalEndpoint.Port
        } finally {
            $listener.Stop()
        }
    }

    function Compute-NtfsExclusionsFallback([string]$Root, [string]$LsJsonPath) {
        $reserved = @(
            'CON','PRN','AUX','NUL',
            'COM1','COM2','COM3','COM4','COM5','COM6','COM7','COM8','COM9',
            "COM$([char]0x00B9)","COM$([char]0x00B2)","COM$([char]0x00B3)",
            'LPT1','LPT2','LPT3','LPT4','LPT5','LPT6','LPT7','LPT8','LPT9',
            "LPT$([char]0x00B9)","LPT$([char]0x00B2)","LPT$([char]0x00B3)"
        )
        $prefix = $Root.TrimEnd('/') + '/'
        $rejected = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
        $byDir = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
        $reader = [IO.StreamReader]::new($LsJsonPath, $utf8NoBom)
        try {
            while ($null -ne ($line = $reader.ReadLine())) {
                if (-not $line.StartsWith('{')) { continue }
                $entry = ConvertFrom-Json -InputObject $line
                if (-not $entry.PSObject.Properties['struct_type'] -or $entry.struct_type -ne 'node') { continue }
                if (-not $entry.PSObject.Properties['path']) { continue }
                $p = [string]$entry.path
                if (-not $p.StartsWith($prefix, [StringComparison]::Ordinal)) { continue }
                $rel = $p.Substring($prefix.Length)
                if ($rel.Length -eq 0) { continue }
                $lastSlash = $rel.LastIndexOf('/')
                $parent = if ($lastSlash -ge 0) { $rel.Substring(0, $lastSlash) } else { '' }
                $leaf = if ($lastSlash -ge 0) { $rel.Substring($lastSlash + 1) } else { $rel }
                $problem = $null
                if ($entry.PSObject.Properties['type'] -and $entry.type -eq 'symlink') {
                    $problem = 'symbolic link'
                } elseif ($leaf.IndexOf([char]0xFFFD) -ge 0) {
                    $problem = 'name is not valid UTF-8'
                } elseif ($leaf -match '[<>:"|?*\\\x00-\x1F]') {
                    $problem = 'character not allowed on Windows'
                } elseif ($leaf.EndsWith('.') -or $leaf.EndsWith(' ')) {
                    $problem = 'trailing dot or space'
                } else {
                    $stem = ($leaf.Split('.')[0]).TrimEnd(' ').ToUpperInvariant()
                    if ($reserved -contains $stem) { $problem = 'reserved device name' }
                }
                if ($problem) { $rejected[$rel] = $problem }
                if (-not $byDir.ContainsKey($parent)) {
                    $byDir[$parent] = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
                }
                $upper = $leaf.ToUpperInvariant()
                if (-not $byDir[$parent].ContainsKey($upper)) {
                    $byDir[$parent][$upper] = [Collections.Generic.List[string]]::new()
                }
                $byDir[$parent][$upper].Add($rel)
            }
        } finally {
            $reader.Dispose()
        }
        foreach ($siblings in $byDir.Values) {
            foreach ($group in $siblings.Values) {
                if ($group.Count -gt 1) {
                    foreach ($rel in $group) {
                        if (-not $rejected.ContainsKey($rel)) {
                            $rejected[$rel] = 'differs from a sibling only by letter case'
                        }
                    }
                }
            }
        }
        $patterns = [Collections.Generic.List[string]]::new()
        $sortedKeys = [Collections.Generic.List[string]]::new($rejected.Keys)
        $sortedKeys.Sort([StringComparer]::Ordinal)
        foreach ($rel in $sortedKeys) {
            $parts = $rel.Split('/')
            $covered = $false
            for ($i = 1; $i -lt $parts.Length; $i++) {
                if ($rejected.ContainsKey(($parts[0..($i - 1)] -join '/'))) { $covered = $true; break }
            }
            if ($covered) { continue }
            Write-Host "  not restoring ${rel}: $($rejected[$rel])" -ForegroundColor DarkYellow
            $escaped = foreach ($part in $parts) {
                $e = [regex]::Replace($part, '[\*\?\[\]\\$\x00-\x1F]', '?')
                if ($e.EndsWith(' ')) { $e = $e.Substring(0, $e.Length - 1) + '?' }
                $e
            }
            $patterns.Add('\' + ($escaped -join '\'))
        }
        return $patterns.ToArray()
    }

    $work = Join-Path ([IO.Path]::GetTempPath()) ("quickrestore-" + [Guid]::NewGuid().ToString('N'))
    $binDir = Join-Path $work 'bin'
    $dlDir = Join-Path $work 'dl'
    $secretsDir = Join-Path $work 'secrets'
    $cacheDir = Join-Path $work 'cache'
    $recoveryKey = Join-Path $secretsDir 'recovery.key'
    $resticPassFile = Join-Path $secretsDir 'restic-password'
    $rcloneConf = Join-Path $secretsDir 'rclone.conf'
    $secretsYaml = Join-Path $secretsDir 'secrets.yaml'
    $rcloneProc = $null
    $savedEnv = @{}
    $managedEnvVars = @(
        'SOPS_AGE_KEY_FILE', 'RESTIC_REPOSITORY', 'RESTIC_PASSWORD_FILE', 'RESTIC_CACHE_DIR',
        'RCLONE_CONFIG', 'RCLONE_CACHE_DIR', 'RCLONE_TPSLIMIT', 'RCLONE_TPSLIMIT_BURST',
        'RCLONE_DRIVE_CHUNK_SIZE', 'RCLONE_BUFFER_SIZE', 'RCLONE_FAST_LIST', 'RCLONE_DRIVE_PACER_MIN_SLEEP'
    )
    foreach ($varName in $managedEnvVars) {
        $savedEnv[$varName] = [Environment]::GetEnvironmentVariable($varName, 'Process')
    }

    try {
        Write-Host ''
        Write-Host '=== sh1m3ji Quick Restore (~/Documents/osu -> Downloads\osu) ===' -ForegroundColor Cyan
        Write-Host ''

        # 1. Fail fast: find the recovery key before downloading tools.
        $keySource = Select-RecoveryKeySource
        if (-not $keySource) {
            Write-Host 'Cancelled.' -ForegroundColor Yellow
            return
        }

        # 2. Check destination folder.
        $downloadsDir = Get-DownloadsPath
        $destDir = Join-Path $downloadsDir 'osu'
        if (Test-Path -LiteralPath $destDir -PathType Container) {
            $existing = @(Get-ChildItem -LiteralPath $destDir -Force -ErrorAction SilentlyContinue | Select-Object -First 1)
            if ($existing.Count -gt 0) {
                Write-Host "Destination already exists and is not empty: $destDir" -ForegroundColor Yellow
                if (-not (Read-YesNo 'Overwrite/merge restored files into it?')) {
                    Write-Host 'Cancelled.' -ForegroundColor Yellow
                    return
                }
            }
        }

        # 3. Create ephemeral workspace and restrict secrets directory ACL.
        $null = New-Item -ItemType Directory -Path $binDir, $dlDir, $secretsDir, $cacheDir -Force
        try {
            $userSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
            & icacls.exe $secretsDir /inheritance:r /grant:r "*${userSid}:(OI)(CI)F" '*S-1-5-18:(OI)(CI)F' /Q 2>$null | Out-Null
        } catch { }

        # Write embedded SOPS-encrypted secrets.yaml.
        $secretsBytes = [Convert]::FromBase64String(($SecretsYamlBase64 -replace '\s+', ''))
        [IO.File]::WriteAllBytes($secretsYaml, $secretsBytes)
        $secretsText = $utf8NoBom.GetString($secretsBytes)
        $recipientMatches = [regex]::Matches($secretsText, 'recipient:\s*(age1[0-9a-z]+)')
        $recipients = @($recipientMatches | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
        if ($recipients.Count -eq 0) {
            throw 'No age recipients found in embedded secrets.yaml.'
        }

        # 4. Download & verify pinned tools.
        Write-Host 'Downloading pinned backup tools (age, sops, rclone, restic)...' -ForegroundColor Cyan
        $ProgressPreference = 'SilentlyContinue'
        foreach ($name in $ToolPins.Keys) {
            $pin = $ToolPins[$name]
            $fileName = [IO.Path]::GetFileName(([Uri]$pin.url).AbsolutePath)
            $dlPath = Join-Path $dlDir $fileName
            Write-Host "  $name $($pin.version)..."
            Invoke-WebRequest -UseBasicParsing -Uri $pin.url -OutFile $dlPath
            $actualHash = (Get-FileHash -LiteralPath $dlPath -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($actualHash -ne $pin.sha256.ToLowerInvariant()) {
                throw "$name SHA-256 mismatch (expected $($pin.sha256), got $actualHash)."
            }
            if ($dlPath.EndsWith('.zip', [StringComparison]::OrdinalIgnoreCase)) {
                $extractDir = Join-Path $dlDir "$name-extracted"
                Expand-Archive -LiteralPath $dlPath -DestinationPath $extractDir -Force
                foreach ($pattern in $pin.extract.Keys) {
                    $matched = @(Get-ChildItem -LiteralPath $extractDir -Recurse -Filter $pattern -File)
                    if ($matched.Count -ne 1) {
                        throw "Expected one $pattern in $name archive, found $($matched.Count)."
                    }
                    Copy-Item -LiteralPath $matched[0].FullName -Destination (Join-Path $binDir $pin.extract[$pattern]) -Force
                }
            } else {
                Copy-Item -LiteralPath $dlPath -Destination (Join-Path $binDir $pin.extract['*']) -Force
            }
        }
        $ProgressPreference = $prevProgressPreference

        $ageExe = Join-Path $binDir 'age.exe'
        $ageKeygenExe = Join-Path $binDir 'age-keygen.exe'
        $sopsExe = Join-Path $binDir 'sops.exe'
        $rcloneExe = Join-Path $binDir 'rclone.exe'
        $resticExe = Join-Path $binDir 'restic.exe'

        # 5. Unlock the recovery key (matching sh1m3ji_portable.py).
        $headerBytes = New-Object byte[] 21
        $fs = [IO.File]::OpenRead($keySource)
        try {
            $readCount = $fs.Read($headerBytes, 0, $headerBytes.Length)
        } finally {
            $fs.Dispose()
        }
        $headerText = [Text.Encoding]::ASCII.GetString($headerBytes, 0, $readCount)
        $isEncrypted = $headerText.StartsWith('age-encryption.org/v1', [StringComparison]::Ordinal) -or
            $headerText.StartsWith('-----BEGIN AGE', [StringComparison]::Ordinal)

        if ($isEncrypted) {
            while ($true) {
                Write-Host ''
                Write-Host "Unlocking $keySource" -ForegroundColor Cyan
                Write-Host 'Enter your recovery key passphrase when asked.'
                Clear-SensitiveFile $recoveryKey
                $prevEap = $ErrorActionPreference
                $ErrorActionPreference = 'Continue'
                try {
                    & $ageExe --decrypt --output $recoveryKey $keySource
                    $ageCode = $LASTEXITCODE
                } finally {
                    $ErrorActionPreference = $prevEap
                }
                if ($ageCode -eq 0 -and (Test-Path -LiteralPath $recoveryKey -PathType Leaf)) {
                    break
                }
                Clear-SensitiveFile $recoveryKey
                Write-Host "Failed to unlock recovery key (exit code $ageCode)." -ForegroundColor Yellow
                if (-not (Read-YesNo 'Retry passphrase?')) {
                    Write-Host 'Cancelled.' -ForegroundColor Yellow
                    return
                }
            }
        } else {
            Write-Host "Warning: $keySource is not passphrase-protected; wrap it with 'age -p'." -ForegroundColor Yellow
            Copy-Item -LiteralPath $keySource -Destination $recoveryKey -Force
        }

        $pubRes = Invoke-ExternalUtf8 -FilePath $ageKeygenExe -Arguments @('-y', $recoveryKey)
        if ($pubRes.ExitCode -ne 0) {
            throw "age-keygen failed: $($pubRes.Stderr.Trim())"
        }
        $pubKeys = @($pubRes.Stdout -split '\s+' | Where-Object { $_ })
        $matchedRecipient = $false
        foreach ($pk in $pubKeys) {
            if ($recipients -contains $pk) { $matchedRecipient = $true; break }
        }
        if (-not $matchedRecipient) {
            throw "$keySource is not a recipient of secrets.yaml."
        }

        # 6. Decrypt backup credentials, then immediately shred the unlocked age key.
        Write-Host 'Decrypting backup credentials...' -ForegroundColor Cyan
        $sopsEnv = @{ SOPS_AGE_KEY_FILE = $recoveryKey }
        $extractSecret = {
            param([string]$Expr)
            $res = Invoke-ExternalUtf8 -FilePath $sopsExe -Arguments @('decrypt', '--extract', $Expr, $secretsYaml) -Environment $sopsEnv
            if ($res.ExitCode -ne 0) {
                throw "sops decrypt failed for ${Expr}: $($res.Stderr.Trim())"
            }
            return $res.Stdout
        }
        try {
            $resticPassword = & $extractSecret '["rin"]["restic-password"]'
            $gdToken = (& $extractSecret '["rin"]["google-drive-token"]').Trim()
            $gdClientId = (& $extractSecret '["rin"]["google-drive-client-id"]').Trim()
            $gdClientSecret = (& $extractSecret '["rin"]["google-drive-client-secret"]').Trim()
        } finally {
            Clear-SensitiveFile $recoveryKey
        }

        if (-not $resticPassword -or -not $gdClientId -or -not $gdClientSecret -or -not $gdToken) {
            throw 'One or more decrypted backup credentials are empty.'
        }
        if ($gdToken -eq 'AUTHORIZATION_REQUIRED') {
            throw 'Google Drive authorization is pending in secrets.yaml.'
        }

        [IO.File]::WriteAllText($resticPassFile, $resticPassword, $utf8NoBom)
        $rcloneConfText = @(
            '[gdrive]'
            'type = drive'
            'scope = drive'
            "client_id = $gdClientId"
            "client_secret = $gdClientSecret"
            "token = $gdToken"
            ''
        ) -join "`n"
        [IO.File]::WriteAllText($rcloneConf, $rcloneConfText, $utf8NoBom)

        $env:RESTIC_PASSWORD_FILE = $resticPassFile
        $env:RESTIC_CACHE_DIR = Join-Path $cacheDir 'restic'
        $env:RCLONE_CONFIG = $rcloneConf
        $env:RCLONE_CACHE_DIR = Join-Path $cacheDir 'rclone'

        # 7. Start local read-only rclone serve restic daemon (hot Drive cache + fast localhost HTTP).
        $resticBaseArgs = @('--no-lock')
        if ($Repository.StartsWith('rclone:', [StringComparison]::Ordinal)) {
            $rcloneRemote = $Repository.Substring('rclone:'.Length)
            $port = Get-FreeTcpPort
            $rcloneUser = Get-RandomHex 8
            $rclonePass = Get-RandomHex 16
            $rcloneOut = Join-Path $work 'rclone.out'
            $rcloneErr = Join-Path $work 'rclone.err'
            $rcloneArgStr = Join-WinArgs @(
                'serve', 'restic', $rcloneRemote,
                '--addr', "127.0.0.1:$port",
                '--user', $rcloneUser,
                '--pass', $rclonePass,
                '--fast-list',
                '--drive-chunk-size', '64M',
                '--buffer-size', '32M',
                '--tpslimit', '20',
                '--tpslimit-burst', '32',
                '--drive-pacer-min-sleep', '10ms',
                '--append-only'
            )
            Write-Host 'Connecting to Google Drive backup repository...' -ForegroundColor Cyan
            $rcloneProc = Start-Process -FilePath $rcloneExe -ArgumentList $rcloneArgStr `
                -NoNewWindow -PassThru -RedirectStandardOutput $rcloneOut -RedirectStandardError $rcloneErr
            $deadline = (Get-Date).AddSeconds(25)
            $ready = $false
            while ((Get-Date) -lt $deadline) {
                if ($rcloneProc.HasExited) {
                    $errText = if (Test-Path -LiteralPath $rcloneErr) { (Get-Content -LiteralPath $rcloneErr -Raw).Trim() } else { '' }
                    throw "rclone serve restic exited early ($($rcloneProc.ExitCode)): $errText"
                }
                $tcp = [Net.Sockets.TcpClient]::new()
                try {
                    $iar = $tcp.BeginConnect('127.0.0.1', $port, $null, $null)
                    if ($iar.AsyncWaitHandle.WaitOne(300, $false)) {
                        $tcp.EndConnect($iar)
                        $ready = $true
                        break
                    }
                } catch {
                    Start-Sleep -Milliseconds 150
                } finally {
                    $tcp.Dispose()
                }
            }
            if (-not $ready) {
                throw 'rclone serve restic did not start listening in time.'
            }
            $env:RESTIC_REPOSITORY = "rest:http://${rcloneUser}:${rclonePass}@127.0.0.1:${port}/"
            $resticBaseArgs += @('--option', 'rest.connections=16')
        } else {
            $env:RESTIC_REPOSITORY = $Repository
        }

        # 8. Find the newest snapshot containing Documents/osu (NixOS or Windows).
        Write-Host 'Looking up latest snapshot containing Documents/osu...' -ForegroundColor Cyan
        $snapsRes = Invoke-ExternalUtf8 -FilePath $resticExe -Arguments (
            $resticBaseArgs + @('snapshots', '--json', '--host', $LinuxHost, '--host', $WindowsHost)
        )
        if ($snapsRes.ExitCode -ne 0) {
            throw "restic snapshots failed: $($snapsRes.Stderr.Trim())"
        }
        $snapsJson = $snapsRes.Stdout.Trim()
        $snapshots = if (-not $snapsJson -or $snapsJson -eq 'null') {
            @()
        } else {
            @(ConvertFrom-Json -InputObject $snapsJson)
        }
        $snapshots = @($snapshots | Sort-Object -Property @{ Expression = { [DateTimeOffset]::Parse($_.time) } } -Descending)
        if ($snapshots.Count -eq 0) {
            throw "No restic snapshots found for hosts '$LinuxHost' or '$WindowsHost'."
        }

        $chosenSnap = $null
        $chosenPath = $null
        foreach ($snap in $snapshots) {
            $candidatePaths = [Collections.Generic.List[string]]::new()
            if ($snap.hostname -eq $LinuxHost) {
                $candidatePaths.Add($LinuxSourcePath)
            } elseif ($snap.hostname -eq $WindowsHost) {
                $tags = if ($snap.PSObject.Properties['tags'] -and $snap.tags) { @($snap.tags) } else { @() }
                $profiles = @($tags | Where-Object { $_ -like 'profile:*' } | ForEach-Object { $_.Substring('profile:'.Length) })
                if ($profiles.Count -eq 1) {
                    $indexPath = "$($profiles[0])/.sh1m3ji/portable-index.json"
                    $dumpRes = Invoke-ExternalUtf8 -FilePath $resticExe -Arguments (
                        $resticBaseArgs + @('dump', $snap.id, $indexPath)
                    )
                    if ($dumpRes.ExitCode -eq 0 -and $dumpRes.Stdout.Trim()) {
                        try {
                            $idx = ConvertFrom-Json -InputObject $dumpRes.Stdout
                            if ($idx.PSObject.Properties['version'] -and $idx.version -eq 1 -and
                                $idx.PSObject.Properties['items'] -and $idx.items) {
                                foreach ($prop in $idx.items.PSObject.Properties) {
                                    $val = [string]$prop.Value
                                    if ($prop.Name -ieq 'documents' -or $val -match '/Documents$') {
                                        $candidatePaths.Add(($val.TrimEnd('/')) + '/osu')
                                    }
                                }
                            }
                        } catch { }
                    }
                    $fallbackDocs = ($profiles[0].TrimEnd('/')) + '/Documents/osu'
                    if (-not ($candidatePaths -contains $fallbackDocs)) {
                        $candidatePaths.Add($fallbackDocs)
                    }
                }
            }

            foreach ($candidate in $candidatePaths) {
                $lsRes = Invoke-ExternalUtf8 -FilePath $resticExe -Arguments (
                    $resticBaseArgs + @('ls', '--json', $snap.id, $candidate)
                )
                if ($lsRes.ExitCode -ne 0) { continue }
                foreach ($line in ($lsRes.Stdout -split "`r?`n")) {
                    if (-not $line.StartsWith('{')) { continue }
                    $node = ConvertFrom-Json -InputObject $line
                    if ($node.PSObject.Properties['struct_type'] -and $node.struct_type -eq 'node' -and
                        $node.PSObject.Properties['path'] -and $node.path -eq $candidate -and
                        $node.PSObject.Properties['type'] -and $node.type -eq 'dir') {
                        $chosenSnap = $snap
                        $chosenPath = $candidate
                        break
                    }
                }
                if ($chosenSnap) { break }
            }
            if ($chosenSnap) { break }
        }

        if (-not $chosenSnap) {
            throw "Could not find Documents/osu in any snapshot for '$LinuxHost' or '$WindowsHost'."
        }

        $shortId = if ($chosenSnap.PSObject.Properties['short_id'] -and $chosenSnap.short_id) {
            $chosenSnap.short_id
        } else {
            $chosenSnap.id.Substring(0, 8)
        }
        Write-Host ''
        Write-Host "  Snapshot : $shortId ($($chosenSnap.hostname), $($chosenSnap.time))" -ForegroundColor Green
        Write-Host "  Source   : $chosenPath"
        Write-Host "  Target   : $destDir"
        Write-Host ''

        # 9. Inspect tree for NTFS-incompatible entries (symlinks, invalid chars, case collisions).
        Write-Host 'Scanning snapshot tree for Windows/NTFS-incompatible names...' -ForegroundColor Cyan
        $treeJsonPath = Join-Path $work 'tree.jsonl'
        $treeRes = Invoke-ExternalUtf8 -FilePath $resticExe -Arguments (
            $resticBaseArgs + @('ls', '--json', '--recursive', $chosenSnap.id, $chosenPath)
        ) -StdoutFile $treeJsonPath
        if ($treeRes.ExitCode -ne 0) {
            throw "restic ls --recursive failed: $($treeRes.Stderr.Trim())"
        }

        $excludePatterns = [Collections.Generic.List[string]]::new()
        $excludePatterns.Add('desktop.ini')
        $excludePatterns.Add('Thumbs.db')

        if ($hasNtfsHelper) {
            $messages = [Collections.Generic.List[string]]::new()
            $extra = [QuickRestore.NtfsFilter]::ComputeExclusions($chosenPath, $treeJsonPath, $messages)
            foreach ($msg in $messages) {
                Write-Host $msg -ForegroundColor DarkYellow
            }
            foreach ($pat in $extra) {
                $excludePatterns.Add($pat)
            }
        } else {
            $extra = @(Compute-NtfsExclusionsFallback -Root $chosenPath -LsJsonPath $treeJsonPath)
            foreach ($pat in $extra) {
                $excludePatterns.Add($pat)
            }
        }
        Remove-Item -LiteralPath $treeJsonPath -Force -ErrorAction SilentlyContinue

        $excludeFile = Join-Path $work 'excludes.txt'
        [IO.File]::WriteAllText($excludeFile, (($excludePatterns -join "`n") + "`n"), $utf8NoBom)

        # 10. Restore to Downloads\osu (keeping machine awake, UTF-8 console output).
        $null = New-Item -ItemType Directory -Path $destDir -Force
        if ($hasPowerHelper) {
            try { [QuickRestore.Power]::KeepAwake() } catch { }
        }
        try {
            $prevConsoleOutEncoding = [Console]::OutputEncoding
            [Console]::OutputEncoding = $utf8NoBom
        } catch { }

        Write-Host "Restoring osu! to $destDir ..." -ForegroundColor Cyan
        $restoreArgs = $resticBaseArgs + @(
            'restore', "$($chosenSnap.id):$chosenPath",
            '--target', $destDir,
            '--overwrite', 'always',
            '--exclude-file', $excludeFile,
            '--verbose=1'
        )
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            & $resticExe @restoreArgs
            $restoreCode = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $prevEap
        }
        if ($restoreCode -ne 0) {
            throw "restic restore exited with code $restoreCode."
        }

        Write-Host ''
        Write-Host "Restore complete! Your osu! folder is at: $destDir" -ForegroundColor Green
        Write-Host 'You can safely unplug your USB drive.' -ForegroundColor Green
    } catch {
        Write-Host ''
        Write-Host "Quick restore failed: $($_.Exception.Message)" -ForegroundColor Red
    } finally {
        $ProgressPreference = $prevProgressPreference
        if ($null -ne $prevConsoleOutEncoding) {
            try { [Console]::OutputEncoding = $prevConsoleOutEncoding } catch { }
        }
        if ($hasPowerHelper) {
            try { [QuickRestore.Power]::AllowSleep() } catch { }
        }
        if ($null -ne $rcloneProc) {
            try {
                if (-not $rcloneProc.HasExited) {
                    $rcloneProc.Kill()
                    $null = $rcloneProc.WaitForExit(5000)
                }
            } catch { }
            try { $rcloneProc.Dispose() } catch { }
        }
        foreach ($varName in $managedEnvVars) {
            [Environment]::SetEnvironmentVariable($varName, $savedEnv[$varName], 'Process')
        }
        Clear-SensitiveFile $recoveryKey
        Clear-SensitiveFile $resticPassFile
        Clear-SensitiveFile $rcloneConf
        Clear-SensitiveFile $secretsYaml
        if (Test-Path -LiteralPath $work) {
            $cleaned = $false
            for ($attempt = 0; $attempt -lt 5; $attempt++) {
                try {
                    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Stop
                    $cleaned = $true
                    break
                } catch {
                    Start-Sleep -Milliseconds 300
                }
            }
            if ($cleaned) {
                Write-Host 'Cleaned up temporary tools, cache, and credentials.' -ForegroundColor DarkGray
            } else {
                Write-Host "Warning: could not remove all temporary files in $work -- please delete it manually." -ForegroundColor Yellow
            }
        }
    }
}
