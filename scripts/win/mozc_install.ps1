# Windows installation and management CLI for mozc-custom-win.
#
# Supports Windows PowerShell 5.1 and PowerShell 7 (pwsh) without external modules.
# Subcommands: doctor, install (local build / -FromCi / -Msi), verify, uninstall.

param(
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$CliArgs
)

Set-StrictMode -Version Latest

# --- Constants ---

$script:MIN_WINDOWS_BUILD = 17763 # Windows 10 1809 (matches installer_oss_64bit.wxs)
$script:MIN_PYTHON_MAJOR = 3
$script:MIN_PYTHON_MINOR = 12
$script:RECOMMENDED_PYTHON_MINOR = 14
$script:MIN_DOTNET_MAJOR = 6
$script:SUPPORTED_HOST_ARCHS = @('x64', 'arm64')

$script:CI_WORKFLOW_FILE = 'windows.yaml'
$script:MOZC_UPGRADE_CODE = '{DD94B570-B5E2-4100-9D42-61930C611D8A}'
$script:MOZC_TSF_CLSID = '{10A67BC8-22FA-4A59-90DC-2546652C56BF}'
$script:MOZC_TSF_PROFILE_GUID = '{186F700C-71CF-43FE-A00E-AACB1D9E6D3D}'
$script:MOZC_TSF_LANGID_KEY = '0x00000411'
$script:MOZC_CACHE_SERVICE_NAME = 'MozcCacheService'

$script:MOZC_PROCESS_NAMES = @(
    'mozc_server',
    'mozc_renderer',
    'mozc_broker',
    'mozc_tool',
    'mozc_cache_service'
)

$script:MOZC_REQUIRED_COMMON_BINARIES = @(
    'mozc_server.exe',
    'mozc_renderer.exe',
    'mozc_broker.exe',
    'mozc_tool.exe',
    'mozc_cache_service.exe',
    'mozc_tip32.dll'
)

$script:ANDROID_CLEAR_ENV_VARS = @(
    'ANDROID_HOME',
    'ANDROID_SDK_ROOT',
    'ANDROID_NDK_HOME'
)

$script:MOZC_SCRIPT_PATH = $PSCommandPath

# --- Helper utilities ---

function Join-PathParts {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$Parts
    )
    $result = $Parts[0]
    for ($i = 1; $i -lt $Parts.Length; $i++) {
        $result = Join-Path -Path $result -ChildPath $Parts[$i]
    }
    return $result
}

function Convert-GuidToMsiPackedGuid {
    param(
        [Parameter(Mandatory = $true)]
        [string]$GuidString
    )
    $clean = $GuidString.Trim('{}').ToUpperInvariant()
    $parts = $clean -split '-'
    if ($parts.Length -ne 5) {
        return ''
    }
    $rev = {
        param([string]$s)
        $chars = $s.ToCharArray()
        [Array]::Reverse($chars)
        return (-join $chars)
    }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append((& $rev $parts[0]))
    [void]$sb.Append((& $rev $parts[1]))
    [void]$sb.Append((& $rev $parts[2]))
    foreach ($seg in @($parts[3], $parts[4])) {
        for ($i = 0; $i -lt $seg.Length; $i += 2) {
            [void]$sb.Append($seg.Substring($i + 1, 1))
            [void]$sb.Append($seg.Substring($i, 1))
        }
    }
    return $sb.ToString()
}

function Convert-MsiPackedGuidToGuid {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Packed
    )
    $p = $Packed.Trim().ToUpperInvariant()
    if ($p.Length -ne 32 -or $p -notmatch '^[0-9A-F]{32}$') {
        return ''
    }
    $rev = {
        param([string]$s)
        $chars = $s.ToCharArray()
        [Array]::Reverse($chars)
        return (-join $chars)
    }
    $swapPairs = {
        param([string]$s)
        $sb = New-Object System.Text.StringBuilder
        for ($i = 0; $i -lt $s.Length; $i += 2) {
            [void]$sb.Append($s.Substring($i + 1, 1))
            [void]$sb.Append($s.Substring($i, 1))
        }
        return $sb.ToString()
    }
    $g1 = & $rev ($p.Substring(0, 8))
    $g2 = & $rev ($p.Substring(8, 4))
    $g3 = & $rev ($p.Substring(12, 4))
    $g4 = & $swapPairs ($p.Substring(16, 4))
    $g5 = & $swapPairs ($p.Substring(20, 12))
    return "{$g1-$g2-$g3-$g4-$g5}"
}

function Format-CliArg {
    param([AllowEmptyString()][string]$Arg)
    if ($null -eq $Arg -or $Arg.Length -eq 0) {
        return '""'
    }
    if ($Arg -match '^[A-Za-z0-9_@%+=:,./\\-]+$') {
        return $Arg
    }
    # Escape backslashes preceding a quote, double quotes, and trailing backslashes
    # per Windows CommandLineToArgvW rules.
    $escaped = [regex]::Replace($Arg, '(\\*)"', '$1$1\"')
    $escaped = [regex]::Replace($escaped, '(\\+)$', '$1$1')
    return ('"' + $escaped + '"')
}

function Format-CommandForDisplay {
    param(
        [string]$FilePath,
        [string[]]$ArgumentList = @(),
        [string]$WorkingDirectory = '',
        [hashtable]$EnvOverrides = $null
    )
    $tokens = New-Object System.Collections.Generic.List[string]
    $tokens.Add((Format-CliArg $FilePath))
    foreach ($a in @($ArgumentList)) {
        $tokens.Add((Format-CliArg $a))
    }
    $cmdText = ($tokens.ToArray() -join ' ')

    $prefixes = New-Object System.Collections.Generic.List[string]
    if ($null -ne $EnvOverrides -and $EnvOverrides.Count -gt 0) {
        $envPairs = New-Object System.Collections.Generic.List[string]
        foreach ($key in ($EnvOverrides.Keys | Sort-Object)) {
            $val = [string]$EnvOverrides[$key]
            $envPairs.Add("$key=$(Format-CliArg $val)")
        }
        $prefixes.Add('env ' + ($envPairs.ToArray() -join ' '))
    }
    if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) {
        $prefixes.Add('cd ' + (Format-CliArg $WorkingDirectory))
    }

    if ($prefixes.Count -gt 0) {
        return '(' + ($prefixes.ToArray() -join '; ') + ') ' + $cmdText
    }
    return $cmdText
}

function Parse-GitHubRepoFromRemoteUrl {
    param([string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url)) {
        return ''
    }
    $trimmed = $Url.Trim()
    if ($trimmed -match 'github\.com[:/](?<owner>[^/]+)/(?<repo>[^/]+?)(?:\.git)?/?$') {
        return ($Matches['owner'] + '/' + $Matches['repo'])
    }
    return ''
}

function Read-PeMachineArchFromFile {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return 'missing'
    }
    $fs = $null
    $br = $null
    try {
        $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        if ($fs.Length -lt 64) {
            return 'unknown'
        }
        $br = New-Object System.IO.BinaryReader($fs)
        $mz = $br.ReadUInt16()
        if ($mz -ne 0x5A4D) {
            return 'unknown'
        }
        [void]$fs.Seek(0x3C, [System.IO.SeekOrigin]::Begin)
        $peOffset = $br.ReadInt32()
        if ($peOffset -lt 0 -or ($peOffset + 6) -gt $fs.Length) {
            return 'unknown'
        }
        [void]$fs.Seek($peOffset, [System.IO.SeekOrigin]::Begin)
        $peSig = $br.ReadUInt32()
        if ($peSig -ne 0x00004550) {
            return 'unknown'
        }
        $machine = $br.ReadUInt16()
        switch ($machine) {
            0x8664 { return 'x64' }
            0xAA64 { return 'arm64' }
            0x014C { return 'x86' }
            default { return ('unknown(0x' + $machine.ToString('X4') + ')') }
        }
    } catch {
        return 'unknown'
    } finally {
        if ($null -ne $br) { $br.Dispose() }
        if ($null -ne $fs) { $fs.Dispose() }
    }
}

function Resolve-RealPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $Path
    }
    $current = $Path
    for ($depth = 0; $depth -lt 16; $depth++) {
        $probe = $current
        $tailParts = New-Object System.Collections.Generic.List[string]
        $resolvedThisPass = $false

        while (-not [string]::IsNullOrWhiteSpace($probe)) {
            $root = [System.IO.Path]::GetPathRoot($probe)
            if ($probe -eq $root) {
                break
            }
            $item = Get-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
            if ($null -ne $item) {
                $isReparse = (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
                if ($isReparse) {
                    $target = $null
                    if ($null -ne $item.PSObject.Properties['LinkTarget'] -and -not [string]::IsNullOrWhiteSpace([string]$item.LinkTarget)) {
                        $target = [string]$item.LinkTarget
                    } elseif ($null -ne $item.PSObject.Properties['Target'] -and $null -ne $item.Target) {
                        $rawTarget = @($item.Target)
                        if ($rawTarget.Length -gt 0 -and -not [string]::IsNullOrWhiteSpace([string]$rawTarget[0])) {
                            $target = [string]$rawTarget[0]
                        }
                    }
                    if (-not [string]::IsNullOrWhiteSpace($target)) {
                        if ($target.StartsWith('\\?\UNC\')) {
                            $target = '\\' + $target.Substring(8)
                        } elseif ($target.StartsWith('\\?\')) {
                            $target = $target.Substring(4)
                        }
                        if (-not [System.IO.Path]::IsPathRooted($target)) {
                            $parentDir = Split-Path -Parent $probe
                            $target = [System.IO.Path]::GetFullPath((Join-Path -Path $parentDir -ChildPath $target))
                        }
                        $rebuilt = $target
                        for ($i = $tailParts.Count - 1; $i -ge 0; $i--) {
                            $rebuilt = Join-Path -Path $rebuilt -ChildPath $tailParts[$i]
                        }
                        $current = [System.IO.Path]::GetFullPath($rebuilt)
                        $resolvedThisPass = $true
                        break
                    }
                }
            }
            $leaf = Split-Path -Leaf $probe
            $parent = Split-Path -Parent $probe
            if ([string]::IsNullOrWhiteSpace($parent) -or $parent -eq $probe) {
                break
            }
            $tailParts.Add($leaf)
            $probe = $parent
        }

        if (-not $resolvedThisPass) {
            break
        }
    }
    return $current
}

function Read-RegistryValueByView {
    param(
        [Parameter(Mandatory = $true)]
        [string]$SubKey,
        [AllowEmptyString()]
        [string]$ValueName = '',
        [ValidateSet('Registry64', 'Registry32')]
        [string]$View = 'Registry64'
    )
    $baseKey = $null
    $key = $null
    try {
        $regView = [Microsoft.Win32.RegistryView]::$View
        $baseKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, $regView)
        $key = $baseKey.OpenSubKey($SubKey, $false)
        if ($null -eq $key) {
            return $null
        }
        return $key.GetValue($ValueName, $null)
    } catch {
        return $null
    } finally {
        if ($null -ne $key) { $key.Dispose() }
        if ($null -ne $baseKey) { $baseKey.Dispose() }
    }
}

function Test-RegistryKeyByView {
    param(
        [Parameter(Mandatory = $true)]
        [string]$SubKey,
        [ValidateSet('Registry64', 'Registry32')]
        [string]$View = 'Registry64'
    )
    $baseKey = $null
    $key = $null
    try {
        $regView = [Microsoft.Win32.RegistryView]::$View
        $baseKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, $regView)
        $key = $baseKey.OpenSubKey($SubKey, $false)
        return ($null -ne $key)
    } catch {
        return $false
    } finally {
        if ($null -ne $key) { $key.Dispose() }
        if ($null -ne $baseKey) { $baseKey.Dispose() }
    }
}

# --- Runtime defaults & hooks (overridable in unit tests) ---

function Initialize-MozcRuntimeDefaults {
    $scriptDir = Split-Path -Parent $script:MOZC_SCRIPT_PATH
    $scriptsDir = Split-Path -Parent $scriptDir
    $script:RepoRoot = Split-Path -Parent $scriptsDir
    $script:UserHomeDir = [Environment]::GetFolderPath('UserProfile')
    if ([string]::IsNullOrWhiteSpace($script:UserHomeDir)) {
        $script:UserHomeDir = $env:USERPROFILE
    }

    $script:DryRun = $false
    $script:Yes = $false

    $script:Runtime = @{
        IsWindows = {
            if ($env:OS -eq 'Windows_NT') { return $true }
            return ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
        }
        GetOsBuildNumber = {
            $regBuild = Read-RegistryValueByView -SubKey 'SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ValueName 'CurrentBuildNumber' -View 'Registry64'
            $parsed = 0
            if ($null -ne $regBuild -and [int]::TryParse([string]$regBuild, [ref]$parsed)) {
                return $parsed
            }
            return [int][System.Environment]::OSVersion.Version.Build
        }
        GetOsDisplayName = {
            $productName = Read-RegistryValueByView -SubKey 'SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ValueName 'ProductName' -View 'Registry64'
            $displayVersion = Read-RegistryValueByView -SubKey 'SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ValueName 'DisplayVersion' -View 'Registry64'
            $build = & $script:Runtime.GetOsBuildNumber
            $label = if (-not [string]::IsNullOrWhiteSpace([string]$productName)) { [string]$productName } else { 'Windows' }
            if ($build -ge 22000 -and $label -like 'Windows 10*') {
                $label = $label -replace '^Windows 10', 'Windows 11'
            }
            if (-not [string]::IsNullOrWhiteSpace([string]$displayVersion)) {
                return "$label $displayVersion (Build $build)"
            }
            return "$label (Build $build)"
        }
        GetHostArch = {
            $raw = $env:PROCESSOR_ARCHITEW6432
            if ([string]::IsNullOrWhiteSpace($raw)) {
                $raw = $env:PROCESSOR_ARCHITECTURE
            }
            if ([string]::IsNullOrWhiteSpace($raw)) {
                try {
                    $raw = [string][System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture
                } catch {
                    $raw = ''
                }
            }
            switch ($raw.Trim().ToLowerInvariant()) {
                'amd64' { return 'x64' }
                'x64' { return 'x64' }
                'arm64' { return 'arm64' }
                'x86' { return 'x86' }
                default { return $raw.Trim().ToLowerInvariant() }
            }
        }
        IsAdministrator = {
            try {
                $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
                $principal = New-Object Security.Principal.WindowsPrincipal($identity)
                return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
            } catch {
                return $false
            }
        }
        GetDeveloperModeEnabled = {
            $val = Read-RegistryValueByView -SubKey 'SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock' -ValueName 'AllowDevelopmentWithoutDevLicense' -View 'Registry64'
            return ($null -ne $val -and ([int]$val -eq 1))
        }
        FindCommand = {
            param([string]$Name)
            $cmd = Get-Command -Name $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($null -ne $cmd) {
                return $cmd.Source
            }
            return ''
        }
        GetVsWherePath = {
            $pf86 = ${env:ProgramFiles(x86)}
            if ([string]::IsNullOrWhiteSpace($pf86)) {
                $pf86 = 'C:\Program Files (x86)'
            }
            return (Join-PathParts @($pf86, 'Microsoft Visual Studio', 'Installer', 'vswhere.exe'))
        }
        GetWindowsSdkVersions = {
            $roots = @()
            foreach ($view in @('Registry64', 'Registry32')) {
                $kitsRoot = Read-RegistryValueByView -SubKey 'SOFTWARE\Microsoft\Windows Kits\Installed Roots' -ValueName 'KitsRoot10' -View $view
                if (-not [string]::IsNullOrWhiteSpace([string]$kitsRoot)) {
                    $includeDir = Join-Path -Path ([string]$kitsRoot) -ChildPath 'Include'
                    if (Test-Path -LiteralPath $includeDir -PathType Container) {
                        $dirs = Get-ChildItem -LiteralPath $includeDir -Directory -ErrorAction SilentlyContinue |
                            Where-Object { $_.Name -match '^10\.\d+\.\d+\.\d+$' } |
                            Sort-Object -Property Name -Descending
                        foreach ($d in @($dirs)) {
                            if ($roots -notcontains $d.Name) {
                                $roots += $d.Name
                            }
                        }
                    }
                }
            }
            return $roots
        }
        GetAtlStatusForVcDir = {
            param([string]$VcDir)
            $result = @{
                Found = $false
                HasX64 = $false
                HasX86 = $false
                HasArm64 = $false
                Detail = 'atlmfc not found'
            }
            if ([string]::IsNullOrWhiteSpace($VcDir)) {
                return $result
            }
            $msvcDir = Join-PathParts @($VcDir, 'Tools', 'MSVC')
            if (-not (Test-Path -LiteralPath $msvcDir -PathType Container)) {
                return $result
            }
            $versions = Get-ChildItem -LiteralPath $msvcDir -Directory -ErrorAction SilentlyContinue | Sort-Object -Property Name -Descending
            foreach ($v in @($versions)) {
                $atlHeader = Join-PathParts @($v.FullName, 'atlmfc', 'include', 'atlbase.h')
                if (Test-Path -LiteralPath $atlHeader -PathType Leaf) {
                    $hasX64 = Test-Path -LiteralPath (Join-PathParts @($v.FullName, 'atlmfc', 'lib', 'x64')) -PathType Container
                    $hasX86 = Test-Path -LiteralPath (Join-PathParts @($v.FullName, 'atlmfc', 'lib', 'x86')) -PathType Container
                    $hasArm64 = Test-Path -LiteralPath (Join-PathParts @($v.FullName, 'atlmfc', 'lib', 'arm64')) -PathType Container
                    $archList = @()
                    if ($hasX64) { $archList += 'x64' }
                    if ($hasX86) { $archList += 'x86' }
                    if ($hasArm64) { $archList += 'arm64' }
                    $result.Found = $true
                    $result.HasX64 = $hasX64
                    $result.HasX86 = $hasX86
                    $result.HasArm64 = $hasArm64
                    $archSummary = if ($archList.Count -gt 0) { $archList -join ', ' } else { 'headers only' }
                    $result.Detail = "MSVC $($v.Name) ($archSummary)"
                    return $result
                }
            }
            return $result
        }
        GetPeMachineArch = {
            param([string]$Path)
            return (Read-PeMachineArchFromFile -Path $Path)
        }
        TestPathExists = {
            param([string]$Path)
            return (Test-Path -LiteralPath $Path)
        }
        TestFileExists = {
            param([string]$Path)
            return (Test-Path -LiteralPath $Path -PathType Leaf)
        }
        TestDirExists = {
            param([string]$Path)
            return (Test-Path -LiteralPath $Path -PathType Container)
        }
        ResolveRealPath = {
            param([string]$Path)
            return (Resolve-RealPath -Path $Path)
        }
        GetFileVersion = {
            param([string]$Path)
            try {
                $info = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($Path)
                if (-not [string]::IsNullOrWhiteSpace($info.FileVersion)) {
                    return $info.FileVersion.Trim()
                }
                if (-not [string]::IsNullOrWhiteSpace($info.ProductVersion)) {
                    return $info.ProductVersion.Trim()
                }
                return ''
            } catch {
                return ''
            }
        }
        GetChildFiles = {
            param([string]$RootDir, [string]$Filter)
            if (-not (Test-Path -LiteralPath $RootDir -PathType Container)) {
                return @()
            }
            $files = @(Get-ChildItem -LiteralPath $RootDir -Filter $Filter -File -Recurse -ErrorAction SilentlyContinue |
                Sort-Object -Property FullName |
                ForEach-Object { $_.FullName })
            return $files
        }
        GetRegistryValue = {
            param([string]$SubKey, [string]$ValueName, [string]$View)
            return (Read-RegistryValueByView -SubKey $SubKey -ValueName $ValueName -View $View)
        }
        TestRegistryKey = {
            param([string]$SubKey, [string]$View)
            return (Test-RegistryKeyByView -SubKey $SubKey -View $View)
        }
        GetInstalledMozcProducts = {
            $found = New-Object System.Collections.Generic.List[hashtable]
            $seenCodes = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)

            # 1. Check UpgradeCode registry key (most reliable for MSI upgrades)
            $packedUpgrade = Convert-GuidToMsiPackedGuid -GuidString $script:MOZC_UPGRADE_CODE
            if (-not [string]::IsNullOrWhiteSpace($packedUpgrade)) {
                $baseKey = $null
                $upKey = $null
                try {
                    $baseKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
                    $upKey = $baseKey.OpenSubKey("SOFTWARE\Classes\Installer\UpgradeCodes\$packedUpgrade", $false)
                    if ($null -ne $upKey) {
                        foreach ($valName in @($upKey.GetValueNames())) {
                            $productGuid = Convert-MsiPackedGuidToGuid -Packed $valName
                            if (-not [string]::IsNullOrWhiteSpace($productGuid) -and $seenCodes.Add($productGuid)) {
                                $found.Add(@{
                                    ProductCode = $productGuid
                                    DisplayName = 'Mozc'
                                    DisplayVersion = ''
                                    InstallLocation = ''
                                })
                            }
                        }
                    }
                } catch {
                    # Ignore and fall through to Uninstall keys
                } finally {
                    if ($null -ne $upKey) { $upKey.Dispose() }
                    if ($null -ne $baseKey) { $baseKey.Dispose() }
                }
            }

            # 2. Enrich or discover via Uninstall registry keys (64-bit & 32-bit views)
            foreach ($viewName in @('Registry64', 'Registry32')) {
                $baseKey = $null
                $uninstRoot = $null
                try {
                    $regView = [Microsoft.Win32.RegistryView]::$viewName
                    $baseKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, $regView)
                    $uninstRoot = $baseKey.OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', $false)
                    if ($null -eq $uninstRoot) { continue }
                    foreach ($subName in @($uninstRoot.GetSubKeyNames())) {
                        $sub = $null
                        try {
                            $sub = $uninstRoot.OpenSubKey($subName, $false)
                            if ($null -eq $sub) { continue }
                            $dispName = [string]$sub.GetValue('DisplayName', '')
                            $publisher = [string]$sub.GetValue('Publisher', '')
                            $dispVer = [string]$sub.GetValue('DisplayVersion', '')
                            $instLoc = [string]$sub.GetValue('InstallLocation', '')

                            $isMatchByCode = $seenCodes.Contains($subName)
                            $isMatchByName = ($dispName -ceq 'Mozc') -and (
                                [string]::IsNullOrWhiteSpace($publisher) -or $publisher -like 'Google*'
                            ) -and ($subName -match '^\{[0-9A-Fa-f-]{36}\}$')

                            if ($isMatchByCode) {
                                foreach ($entry in $found) {
                                    if ($entry.ProductCode -ieq $subName) {
                                        if (-not [string]::IsNullOrWhiteSpace($dispName)) { $entry.DisplayName = $dispName }
                                        if (-not [string]::IsNullOrWhiteSpace($dispVer)) { $entry.DisplayVersion = $dispVer }
                                        if (-not [string]::IsNullOrWhiteSpace($instLoc)) { $entry.InstallLocation = $instLoc }
                                    }
                                }
                            } elseif ($isMatchByName -and $seenCodes.Add($subName)) {
                                $found.Add(@{
                                    ProductCode = $subName
                                    DisplayName = $dispName
                                    DisplayVersion = $dispVer
                                    InstallLocation = $instLoc
                                })
                            }
                        } finally {
                            if ($null -ne $sub) { $sub.Dispose() }
                        }
                    }
                } catch {
                    # Ignore registry access errors
                } finally {
                    if ($null -ne $uninstRoot) { $uninstRoot.Dispose() }
                    if ($null -ne $baseKey) { $baseKey.Dispose() }
                }
            }

            return @($found.ToArray())
        }
        GetMozcServiceStatus = {
            $svc = Get-Service -Name $script:MOZC_CACHE_SERVICE_NAME -ErrorAction SilentlyContinue
            if ($null -eq $svc) {
                return $null
            }
            return @{
                Name = $svc.Name
                Status = [string]$svc.Status
            }
        }
        GetRunningMozcProcesses = {
            $procs = @(Get-Process -ErrorAction SilentlyContinue |
                Where-Object { $script:MOZC_PROCESS_NAMES -contains $_.ProcessName.ToLowerInvariant() } |
                Sort-Object -Property ProcessName, Id |
                ForEach-Object {
                    @{
                        Name = $_.ProcessName
                        Id = [int]$_.Id
                    }
                })
            return $procs
        }
        GetDefaultInstallDirs = {
            $dirs = New-Object System.Collections.Generic.List[string]
            $pf86 = ${env:ProgramFiles(x86)}
            if (-not [string]::IsNullOrWhiteSpace($pf86)) {
                $dirs.Add((Join-Path -Path $pf86 -ChildPath 'Mozc'))
            }
            $pf = $env:ProgramFiles
            if (-not [string]::IsNullOrWhiteSpace($pf)) {
                $candidate = Join-Path -Path $pf -ChildPath 'Mozc'
                if (-not $dirs.Contains($candidate)) {
                    $dirs.Add($candidate)
                }
            }
            return @($dirs.ToArray())
        }
        RemovePath = {
            param([string]$Path)
            if (Test-Path -LiteralPath $Path) {
                Remove-Item -LiteralPath $Path -Recurse -Force
            }
        }
        NewDirectory = {
            param([string]$Path)
            if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
                [void](New-Item -ItemType Directory -Path $Path -Force)
            }
        }
        GetEnv = {
            param([string]$Name)
            return [Environment]::GetEnvironmentVariable($Name)
        }
        RunCommand = {
            param(
                [string]$FilePath,
                [string[]]$ArgumentList = @(),
                [string]$WorkingDirectory = '',
                [bool]$CaptureOutput = $false,
                [hashtable]$EnvOverrides = $null
            )
            $savedEnv = @{}
            $pushed = $false
            try {
                if ($null -ne $EnvOverrides) {
                    foreach ($k in $EnvOverrides.Keys) {
                        $savedEnv[$k] = [Environment]::GetEnvironmentVariable($k, 'Process')
                        [Environment]::SetEnvironmentVariable($k, [string]$EnvOverrides[$k], 'Process')
                    }
                }
                if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) {
                    Push-Location -LiteralPath $WorkingDirectory
                    $pushed = $true
                }

                if (-not $CaptureOutput) {
                    $global:LASTEXITCODE = 0
                    & $FilePath @ArgumentList
                    $rc = if ($null -ne $LASTEXITCODE) { [int]$LASTEXITCODE } else { 0 }
                    return @{ ExitCode = $rc; StdOut = ''; StdErr = '' }
                }

                $resolvedExe = $FilePath
                if (-not (Test-Path -LiteralPath $resolvedExe -PathType Leaf)) {
                    $foundCmd = Get-Command -Name $FilePath -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
                    if ($null -ne $foundCmd) {
                        $resolvedExe = $foundCmd.Source
                    }
                }

                $psi = New-Object System.Diagnostics.ProcessStartInfo
                $ext = [System.IO.Path]::GetExtension($resolvedExe).ToLowerInvariant()
                $quotedArgs = (@($ArgumentList) | ForEach-Object { Format-CliArg $_ }) -join ' '
                if ($ext -eq '.cmd' -or $ext -eq '.bat') {
                    $psi.FileName = 'cmd.exe'
                    $psi.Arguments = '/c "' + (Format-CliArg $resolvedExe) + ' ' + $quotedArgs + '"'
                } else {
                    $psi.FileName = $resolvedExe
                    $psi.Arguments = $quotedArgs
                }
                if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) {
                    $psi.WorkingDirectory = $WorkingDirectory
                }
                $psi.UseShellExecute = $false
                $psi.RedirectStandardOutput = $true
                $psi.RedirectStandardError = $true
                $psi.CreateNoWindow = $true
                $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
                $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8

                $proc = New-Object System.Diagnostics.Process
                $proc.StartInfo = $psi
                [void]$proc.Start()
                $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
                $stderrTask = $proc.StandardError.ReadToEndAsync()
                $proc.WaitForExit()
                $stdoutText = $stdoutTask.GetAwaiter().GetResult()
                $stderrText = $stderrTask.GetAwaiter().GetResult()
                $rc = [int]$proc.ExitCode
                $proc.Dispose()
                return @{
                    ExitCode = $rc
                    StdOut = $stdoutText
                    StdErr = $stderrText
                }
            } catch {
                return @{
                    ExitCode = 1
                    StdOut = ''
                    StdErr = $_.Exception.Message
                }
            } finally {
                if ($pushed) {
                    Pop-Location
                }
                foreach ($k in $savedEnv.Keys) {
                    [Environment]::SetEnvironmentVariable($k, $savedEnv[$k], 'Process')
                }
            }
        }
        RunMsiExec = {
            param(
                [string[]]$ArgumentList,
                [bool]$RequireElevation = $true
            )
            $isAdmin = & $script:Runtime.IsAdministrator
            $argString = (@($ArgumentList) | ForEach-Object { Format-CliArg $_ }) -join ' '
            if ($isAdmin -or (-not $RequireElevation)) {
                $proc = Start-Process -FilePath 'msiexec.exe' -ArgumentList $argString -Wait -PassThru
                return @{ ExitCode = [int]$proc.ExitCode; StdOut = ''; StdErr = '' }
            }
            try {
                $proc = Start-Process -FilePath 'msiexec.exe' -ArgumentList $argString -Verb RunAs -Wait -PassThru
                return @{ ExitCode = [int]$proc.ExitCode; StdOut = ''; StdErr = '' }
            } catch {
                return @{ ExitCode = 1223; StdOut = ''; StdErr = $_.Exception.Message }
            }
        }
        Confirm = {
            param([string]$Prompt)
            $isInteractive = $true
            try {
                if ([Console]::IsInputRedirected) {
                    $isInteractive = $false
                }
            } catch {
                $isInteractive = $false
            }
            if (-not $isInteractive) {
                return 2
            }
            $answer = Read-Host -Prompt "$Prompt [y/N]"
            if ($null -eq $answer) {
                return 1
            }
            $norm = $answer.Trim().ToLowerInvariant()
            if ($norm -eq 'y' -or $norm -eq 'yes') {
                return 0
            }
            return 1
        }
        WriteOut = {
            param([string]$Text)
            [Console]::Out.WriteLine($Text)
        }
        WriteErr = {
            param([string]$Text)
            [Console]::Error.WriteLine($Text)
        }
    }
}

Initialize-MozcRuntimeDefaults

# --- Logging & execution helpers ---

function Write-MozcOut {
    param([AllowEmptyString()][string]$Message)
    & $script:Runtime.WriteOut $Message
}

function Write-MozcErr {
    param([AllowEmptyString()][string]$Message)
    & $script:Runtime.WriteErr $Message
}

function Write-StepFailure {
    param(
        [Parameter(Mandatory = $true)][string]$Step,
        [Parameter(Mandatory = $true)][string]$Message,
        [Nullable[int]]$ReturnCode = $null,
        [string]$Hint = ''
    )
    Write-MozcErr "[ERROR] Step '$Step' failed: $Message"
    if ($null -ne $ReturnCode) {
        Write-MozcErr "  Exit code: $ReturnCode"
    }
    if (-not [string]::IsNullOrWhiteSpace($Hint)) {
        Write-MozcErr "  Hint: $Hint"
    }
    if ($null -ne $ReturnCode -and $ReturnCode -gt 0) {
        return [int]$ReturnCode
    }
    return 1
}

function Invoke-StepCommand {
    param(
        [string]$Step = 'command',
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [string]$WorkingDirectory = '',
        [bool]$CaptureOutput = $false,
        [bool]$Check = $true,
        [bool]$Mutating = $true,
        [hashtable]$EnvOverrides = $null,
        [string]$Hint = ''
    )
    if ($script:DryRun -and $Mutating) {
        $display = Format-CommandForDisplay -FilePath $FilePath -ArgumentList $ArgumentList -WorkingDirectory $WorkingDirectory -EnvOverrides $EnvOverrides
        Write-MozcOut "[dry-run] $display"
        return @{
            Ok = $true
            ExitCode = 0
            StdOut = ''
            StdErr = ''
        }
    }

    $res = & $script:Runtime.RunCommand $FilePath $ArgumentList $WorkingDirectory $CaptureOutput $EnvOverrides
    $rc = [int]$res.ExitCode
    $stdout = if ($null -ne $res.StdOut) { [string]$res.StdOut } else { '' }
    $stderr = if ($null -ne $res.StdErr) { [string]$res.StdErr } else { '' }

    if ($Check -and $rc -ne 0) {
        $display = Format-CommandForDisplay -FilePath $FilePath -ArgumentList $ArgumentList -WorkingDirectory $WorkingDirectory -EnvOverrides $EnvOverrides
        $msg = "Command failed: $display"
        if (-not [string]::IsNullOrWhiteSpace($stderr)) {
            $msg = $msg + "`n  stderr: " + $stderr.Trim()
        } elseif (-not [string]::IsNullOrWhiteSpace($stdout)) {
            $msg = $msg + "`n  stdout: " + $stdout.Trim()
        }
        $failRc = Write-StepFailure -Step $Step -Message $msg -ReturnCode $rc -Hint $Hint
        return @{
            Ok = $false
            ExitCode = $failRc
            StdOut = $stdout
            StdErr = $stderr
        }
    }

    return @{
        Ok = $true
        ExitCode = $rc
        StdOut = $stdout
        StdErr = $stderr
    }
}

# --- Guards & resolution ---

function Test-CommonGuards {
    $isWin = & $script:Runtime.IsWindows
    if (-not $isWin) {
        $rc = Write-StepFailure -Step 'guard' `
            -Message 'Unsupported platform. Windows 10 (1809 / Build 17763) or later is required.' `
            -Hint 'Run this script on 64-bit Windows 10 or Windows 11.'
        return @{ Ok = $false; ExitCode = $rc }
    }

    $build = [int](& $script:Runtime.GetOsBuildNumber)
    if ($build -lt $script:MIN_WINDOWS_BUILD) {
        $rc = Write-StepFailure -Step 'guard' `
            -Message "Windows build $build is not supported (build $($script:MIN_WINDOWS_BUILD) / Windows 10 1809 or later is required)." `
            -Hint 'Upgrade Windows to 10 1809 or later.'
        return @{ Ok = $false; ExitCode = $rc }
    }

    $hostArch = [string](& $script:Runtime.GetHostArch)
    if ($script:SUPPORTED_HOST_ARCHS -notcontains $hostArch) {
        $rc = Write-StepFailure -Step 'guard' `
            -Message "Unsupported Windows CPU architecture: '$hostArch'." `
            -Hint ("Supported architectures: " + ($script:SUPPORTED_HOST_ARCHS -join ', ') + '.')
        return @{ Ok = $false; ExitCode = $rc }
    }

    $osName = [string](& $script:Runtime.GetOsDisplayName)
    return @{
        Ok = $true
        ExitCode = 0
        OsBuild = $build
        OsDisplayName = $osName
        HostArch = $hostArch
    }
}

function Resolve-TargetArch {
    param(
        [Parameter(Mandatory = $true)][string]$ArchArg,
        [Parameter(Mandatory = $true)][string]$HostArch
    )
    if ($script:SUPPORTED_HOST_ARCHS -notcontains $HostArch) {
        $rc = Write-StepFailure -Step 'arch' `
            -Message "Unsupported host architecture: '$HostArch'." `
            -Hint ("Supported architectures: " + ($script:SUPPORTED_HOST_ARCHS -join ', ') + '.')
        return @{ Ok = $false; ExitCode = $rc }
    }

    $norm = $ArchArg.Trim().ToLowerInvariant()
    $qtTargetArch = ''
    $qtExplicitFlag = $false
    $bazelExtraFlags = New-Object System.Collections.Generic.List[string]

    switch ($norm) {
        'host' {
            $qtTargetArch = $HostArch
            $qtExplicitFlag = $false
        }
        'x64' {
            $qtTargetArch = 'x64'
            $qtExplicitFlag = $true
            $bazelExtraFlags.Add('--platforms=//:windows-x86_64')
        }
        'arm64' {
            $qtTargetArch = 'arm64'
            $qtExplicitFlag = $true
            $bazelExtraFlags.Add('--platforms=//:windows-arm64')
        }
        'universal' {
            # Per docs/build_mozc_in_windows.md, universal installer builds Qt for x64
            # and passes --platforms=//:windows-x86_64 --config win_universal_installer.
            $qtTargetArch = 'x64'
            $qtExplicitFlag = $true
            $bazelExtraFlags.Add('--platforms=//:windows-x86_64')
            $bazelExtraFlags.Add('--config')
            $bazelExtraFlags.Add('win_universal_installer')
        }
        default {
            $rc = Write-StepFailure -Step 'arch' `
                -Message "Unknown -Arch value: '$ArchArg'." `
                -Hint 'Choose one of: host, x64, arm64, universal.'
            return @{ Ok = $false; ExitCode = $rc }
        }
    }

    if ($HostArch -eq 'arm64') {
        $bazelExtraFlags.Add('--@com_google_protobuf//bazel/toolchains:prefer_prebuilt_protoc=false')
    }

    return @{
        Ok = $true
        ExitCode = 0
        RequestedArch = $norm
        QtTargetArch = $qtTargetArch
        QtExplicitFlag = $qtExplicitFlag
        BazelExtraFlags = @($bazelExtraFlags.ToArray())
    }
}

function Select-CiArtifact {
    param(
        [Parameter(Mandatory = $true)][string]$HostArch,
        [AllowEmptyString()][string]$RequestedArtifact,
        [string[]]$AvailableArtifacts = @()
    )
    $availDisplay = if ($AvailableArtifacts.Count -gt 0) { $AvailableArtifacts -join ', ' } else { '(none)' }

    if (-not [string]::IsNullOrWhiteSpace($RequestedArtifact)) {
        foreach ($a in @($AvailableArtifacts)) {
            if ($a -ceq $RequestedArtifact) {
                return @{ Ok = $true; ExitCode = 0; Artifact = $a }
            }
        }
        $rc = Write-StepFailure -Step 'ci-artifact' `
            -Message "Requested artifact '$RequestedArtifact' was not found (or has expired). Available artifacts: $availDisplay" `
            -Hint 'Verify the artifact name with `gh run view <run-id>`.'
        return @{ Ok = $false; ExitCode = $rc }
    }

    $candidates = @()
    switch ($HostArch) {
        'x64' { $candidates = @('Mozc64_x64.msi', 'Mozc64_universal.msi') }
        'arm64' { $candidates = @('Mozc64_arm64.msi', 'Mozc64_universal.msi') }
        default {
            $rc = Write-StepFailure -Step 'ci-artifact' `
                -Message "No CI artifact mapping defined for host architecture '$HostArch'." `
                -Hint 'Specify an artifact explicitly with -Artifact <NAME>.'
            return @{ Ok = $false; ExitCode = $rc }
        }
    }

    foreach ($c in $candidates) {
        if ($AvailableArtifacts -contains $c) {
            return @{ Ok = $true; ExitCode = 0; Artifact = $c }
        }
    }

    $rc = Write-StepFailure -Step 'ci-artifact' `
        -Message ("No compatible .msi artifact found for architecture '$HostArch'. Expected one of " + ($candidates -join ', ') + "; available: $availDisplay") `
        -Hint 'Check the GitHub Actions run or specify -Artifact <NAME> / -RunId <ID>.'
    return @{ Ok = $false; ExitCode = $rc }
}

function Test-ShouldSkipQtBuild {
    param(
        [Parameter(Mandatory = $true)][string]$SrcDir,
        [Parameter(Mandatory = $true)][bool]$RebuildQt,
        [Parameter(Mandatory = $true)][string]$RequiredQtArch
    )
    $mozcQtPathEnv = [string](& $script:Runtime.GetEnv 'MOZC_QT_PATH')
    if (-not [string]::IsNullOrWhiteSpace($mozcQtPathEnv)) {
        $mozcQtPathEnv = $mozcQtPathEnv.Trim()
        if ($RebuildQt) {
            $rc = Write-StepFailure -Step 'qt-check' `
                -Message '-RebuildQt cannot be used while MOZC_QT_PATH is set.' `
                -Hint 'Unset MOZC_QT_PATH to rebuild src/third_party/qt, or omit -RebuildQt.'
            return @{ Ok = $false; ExitCode = $rc }
        }
        $qtDir = $mozcQtPathEnv
        if (-not [System.IO.Path]::IsPathRooted($qtDir)) {
            $qtDir = Join-Path -Path $SrcDir -ChildPath $qtDir
        }
        if ((-not $script:DryRun) -and (-not (& $script:Runtime.TestDirExists $qtDir))) {
            $rc = Write-StepFailure -Step 'qt-check' `
                -Message "MOZC_QT_PATH points to a non-existent directory: $qtDir" `
                -Hint 'Fix or unset MOZC_QT_PATH.'
            return @{ Ok = $false; ExitCode = $rc }
        }
        return @{
            Ok = $true
            ExitCode = 0
            Skip = $true
            Reason = "Using external Qt from MOZC_QT_PATH=$qtDir"
        }
    }

    if ($RebuildQt) {
        return @{
            Ok = $true
            ExitCode = 0
            Skip = $false
            Reason = '-RebuildQt specified'
        }
    }

    $qtDir = Join-PathParts @($SrcDir, 'third_party', 'qt')
    $qtCoreDll = Join-PathParts @($qtDir, 'bin', 'Qt6Core.dll')
    if (-not (& $script:Runtime.TestFileExists $qtCoreDll)) {
        return @{
            Ok = $true
            ExitCode = 0
            Skip = $false
            Reason = "Prebuilt Qt not found under $qtDir"
        }
    }

    $dllArch = [string](& $script:Runtime.GetPeMachineArch $qtCoreDll)
    if ($dllArch -eq $RequiredQtArch) {
        return @{
            Ok = $true
            ExitCode = 0
            Skip = $true
            Reason = "Reusing existing Qt in $qtDir (arch: $dllArch)"
        }
    }

    return @{
        Ok = $true
        ExitCode = 0
        Skip = $false
        Reason = "Existing Qt in $qtDir has arch '$dllArch', required '$RequiredQtArch'"
    }
}

# --- Prerequisite checks ---

function New-CheckEntry {
    param(
        [string]$Name,
        [ValidateSet('OK', 'INFO', 'NG')][string]$Status,
        [string]$Detail,
        [string]$Hint = ''
    )
    return @{
        Name = $Name
        Status = $Status
        Detail = $Detail
        Hint = $Hint
    }
}

function Get-VisualStudioCheckResults {
    param([string]$TargetArch = 'x64')
    $results = New-Object System.Collections.Generic.List[hashtable]

    $vswherePath = [string](& $script:Runtime.GetVsWherePath)
    if (-not (& $script:Runtime.TestFileExists $vswherePath)) {
        $results.Add((New-CheckEntry -Name 'Visual Studio' -Status 'NG' `
            -Detail "vswhere.exe not found at $vswherePath" `
            -Hint 'Install Visual Studio 2022 or Visual Studio Build Tools 2026 with C++ build tools.'))
        $results.Add((New-CheckEntry -Name 'C++ ATL' -Status 'NG' `
            -Detail 'skipped because Visual Studio was not found' `
            -Hint 'Install Microsoft.VisualStudio.Component.VC.ATL via Visual Studio Installer.'))
        return @($results.ToArray())
    }

    $baseArgs = @(
        '-products',
        'Microsoft.VisualStudio.Product.Enterprise',
        'Microsoft.VisualStudio.Product.Professional',
        'Microsoft.VisualStudio.Product.Community',
        'Microsoft.VisualStudio.Product.BuildTools',
        '-latest',
        '-utf8',
        '-requires', 'Microsoft.VisualStudio.Component.VC.Redist.14.Latest'
    )
    if ($TargetArch -eq 'arm64' -or $TargetArch -eq 'universal') {
        $baseArgs += 'Microsoft.VisualStudio.Component.VC.Tools.ARM64'
    }
    $baseArgs += @('-format', 'json')

    $detected = $null
    foreach ($verRange in @('[17,18)', '[18,19)')) {
        $argsWithVer = @($baseArgs) + @('-version', $verRange)
        $res = Invoke-StepCommand -Step 'doctor' -FilePath $vswherePath -ArgumentList $argsWithVer -CaptureOutput $true -Check $false -Mutating $false
        if ($res.ExitCode -eq 0 -and (-not [string]::IsNullOrWhiteSpace($res.StdOut))) {
            try {
                $parsed = ConvertFrom-Json -InputObject $res.StdOut
                $first = $null
                if ($null -ne $parsed) {
                    $first = @($parsed) | Where-Object {
                        $null -ne $_ -and $_.PSObject.Properties['installationPath'] -and (-not [string]::IsNullOrWhiteSpace([string]$_.installationPath))
                    } | Select-Object -First 1
                }
                if ($null -ne $first) {
                    $detected = $first
                    break
                }
            } catch {
                # Ignore malformed JSON and try next version range
            }
        }
    }

    if ($null -eq $detected) {
        $bazelVc = [string](& $script:Runtime.GetEnv 'BAZEL_VC')
        if (-not [string]::IsNullOrWhiteSpace($bazelVc)) {
            $vcDirFromEnv = $bazelVc.Trim().TrimEnd('\')
            $vcvarsFromEnv = Join-PathParts @($vcDirFromEnv, 'Auxiliary', 'Build', 'vcvarsall.bat')
            if (& $script:Runtime.TestFileExists $vcvarsFromEnv) {
                $results.Add((New-CheckEntry -Name 'Visual Studio' -Status 'OK' -Detail "BAZEL_VC=$vcDirFromEnv"))
                $atlEnv = & $script:Runtime.GetAtlStatusForVcDir $vcDirFromEnv
                if ($atlEnv.Found -and $atlEnv.HasX64 -and $atlEnv.HasX86) {
                    if (($TargetArch -eq 'arm64' -or $TargetArch -eq 'universal') -and (-not $atlEnv.HasArm64)) {
                        $results.Add((New-CheckEntry -Name 'C++ ATL' -Status 'NG' `
                            -Detail "$($atlEnv.Detail); ARM64 ATL library is missing" `
                            -Hint 'Install C++ ATL for ARM64/ARM64EC via Visual Studio Installer.'))
                    } else {
                        $results.Add((New-CheckEntry -Name 'C++ ATL' -Status 'OK' -Detail $atlEnv.Detail))
                    }
                } else {
                    $results.Add((New-CheckEntry -Name 'C++ ATL' -Status 'NG' `
                        -Detail "$($atlEnv.Detail) (x86 and x64 ATL libraries required)" `
                        -Hint 'Add Microsoft.VisualStudio.Component.VC.ATL via Visual Studio Installer.'))
                }
                return @($results.ToArray())
            }
        }

        $hint = 'Install Visual Studio 2022 or Visual Studio Build Tools 2026 with MSVC C++ x64/x86 build tools.'
        if ($TargetArch -eq 'arm64' -or $TargetArch -eq 'universal') {
            $hint = 'Install MSVC C++ ARM64 build tools (Microsoft.VisualStudio.Component.VC.Tools.ARM64) via Visual Studio Installer.'
        }
        $results.Add((New-CheckEntry -Name 'Visual Studio' -Status 'NG' `
            -Detail 'No compatible Visual Studio 2022/2026 installation found' `
            -Hint $hint))
        $results.Add((New-CheckEntry -Name 'C++ ATL' -Status 'NG' `
            -Detail 'skipped because Visual Studio was not found' `
            -Hint 'Install Microsoft.VisualStudio.Component.VC.ATL via Visual Studio Installer.'))
        return @($results.ToArray())
    }

    $installPath = [string]$detected.installationPath
    $displayName = if ($detected.PSObject.Properties['displayName']) { [string]$detected.displayName } else { 'Visual Studio' }
    $installVer = if ($detected.PSObject.Properties['installationVersion']) { [string]$detected.installationVersion } else { '' }
    $vcDir = Join-Path -Path $installPath -ChildPath 'VC'
    $vcvars = Join-PathParts @($vcDir, 'Auxiliary', 'Build', 'vcvarsall.bat')

    if (& $script:Runtime.TestFileExists $vcvars) {
        $verSuffix = if (-not [string]::IsNullOrWhiteSpace($installVer)) { " $installVer" } else { '' }
        $results.Add((New-CheckEntry -Name 'Visual Studio' -Status 'OK' -Detail "$displayName$verSuffix ($installPath)"))
    } else {
        $results.Add((New-CheckEntry -Name 'Visual Studio' -Status 'NG' `
            -Detail "vcvarsall.bat missing under $installPath" `
            -Hint 'Install the MSVC C++ x64/x86 build tools component via Visual Studio Installer.'))
    }

    $atl = & $script:Runtime.GetAtlStatusForVcDir $vcDir
    if ($atl.Found -and $atl.HasX64 -and $atl.HasX86) {
        if (($TargetArch -eq 'arm64' -or $TargetArch -eq 'universal') -and (-not $atl.HasArm64)) {
            $results.Add((New-CheckEntry -Name 'C++ ATL' -Status 'NG' `
                -Detail "$($atl.Detail); ARM64 ATL library is missing" `
                -Hint 'Install C++ ATL for ARM64/ARM64EC via Visual Studio Installer.'))
        } else {
            $results.Add((New-CheckEntry -Name 'C++ ATL' -Status 'OK' -Detail $atl.Detail))
        }
    } else {
        $results.Add((New-CheckEntry -Name 'C++ ATL' -Status 'NG' `
            -Detail "$($atl.Detail) (x86 and x64 ATL libraries required)" `
            -Hint 'Add Microsoft.VisualStudio.Component.VC.ATL via Visual Studio Installer.'))
    }

    return @($results.ToArray())
}

function Get-BuildPrerequisiteChecks {
    param(
        [string]$SrcDir,
        [string]$TargetArch = 'x64'
    )
    $checks = New-Object System.Collections.Generic.List[hashtable]

    # Developer Mode (required for Bazel --windows_enable_symlinks without elevation)
    $devMode = & $script:Runtime.GetDeveloperModeEnabled
    if ($devMode) {
        $checks.Add((New-CheckEntry -Name 'Developer Mode' -Status 'OK' -Detail 'enabled'))
    } else {
        $checks.Add((New-CheckEntry -Name 'Developer Mode' -Status 'NG' `
            -Detail 'disabled (required for Bazel --windows_enable_symlinks in non-elevated shells)' `
            -Hint 'Enable Windows Developer Mode in Settings -> System -> For developers.'))
    }

    # Visual Studio & C++ ATL
    foreach ($vsCheck in @(Get-VisualStudioCheckResults -TargetArch $TargetArch)) {
        $checks.Add($vsCheck)
    }

    # Windows SDK
    $sdkVersions = @(& $script:Runtime.GetWindowsSdkVersions)
    if ($sdkVersions.Count -gt 0) {
        $checks.Add((New-CheckEntry -Name 'Windows SDK' -Status 'OK' -Detail ("installed (" + $sdkVersions[0] + ")")))
    } else {
        $checks.Add((New-CheckEntry -Name 'Windows SDK' -Status 'NG' `
            -Detail 'Windows 10/11 SDK not found' `
            -Hint 'Install Windows 11 SDK via Visual Studio Installer.'))
    }

    # Python
    $pythonPath = [string](& $script:Runtime.FindCommand 'python')
    if ([string]::IsNullOrWhiteSpace($pythonPath)) {
        $checks.Add((New-CheckEntry -Name 'python' -Status 'NG' `
            -Detail 'not found in PATH' `
            -Hint 'Install Python 3.12+ (3.14+ recommended) and ensure `python` is in PATH.'))
    } else {
        $pyRes = Invoke-StepCommand -Step 'doctor' -FilePath $pythonPath -ArgumentList @('--version') -CaptureOutput $true -Check $false -Mutating $false
        $verText = ($pyRes.StdOut + ' ' + $pyRes.StdErr).Trim()
        if ($pyRes.ExitCode -eq 0 -and $verText -match 'Python\s+(\d+)\.(\d+)\.(\d+)') {
            $pyMaj = [int]$Matches[1]
            $pyMin = [int]$Matches[2]
            $pyPat = [int]$Matches[3]
            if ($pyMaj -gt $script:MIN_PYTHON_MAJOR -or ($pyMaj -eq $script:MIN_PYTHON_MAJOR -and $pyMin -ge $script:MIN_PYTHON_MINOR)) {
                $note = if ($pyMaj -eq $script:MIN_PYTHON_MAJOR -and $pyMin -lt $script:RECOMMENDED_PYTHON_MINOR) {
                    " (3.$($script:RECOMMENDED_PYTHON_MINOR)+ recommended for faster zstd LLVM archives)"
                } else {
                    ''
                }
                $checks.Add((New-CheckEntry -Name 'python' -Status 'OK' -Detail "Python $pyMaj.$pyMin.$pyPat ($pythonPath)$note"))
            } else {
                $checks.Add((New-CheckEntry -Name 'python' -Status 'NG' `
                    -Detail "Python $pyMaj.$pyMin.$pyPat is too old (3.$($script:MIN_PYTHON_MINOR)+ required)" `
                    -Hint 'Upgrade Python to 3.12 or later (3.14+ recommended).'))
            }
        } else {
            $checks.Add((New-CheckEntry -Name 'python' -Status 'NG' `
                -Detail "Failed to query python version ($pythonPath): $verText" `
                -Hint 'Verify that `python --version` runs cleanly (disable Windows Store App Execution Alias if needed).'))
        }
    }

    # dotnet
    $dotnetPath = [string](& $script:Runtime.FindCommand 'dotnet')
    if ([string]::IsNullOrWhiteSpace($dotnetPath)) {
        $checks.Add((New-CheckEntry -Name 'dotnet' -Status 'NG' `
            -Detail 'not found in PATH' `
            -Hint 'Install .NET 6+ SDK (`winget install Microsoft.DotNet.SDK.8` or later).'))
    } else {
        $dnRes = Invoke-StepCommand -Step 'doctor' -FilePath $dotnetPath -ArgumentList @('--version') -CaptureOutput $true -Check $false -Mutating $false
        $dnText = ($dnRes.StdOut + ' ' + $dnRes.StdErr).Trim()
        $dnFirst = ($dnText -split "`r?`n")[0].Trim()
        if ($dnRes.ExitCode -eq 0 -and $dnFirst -match '^(\d+)\.') {
            $dnMaj = [int]$Matches[1]
            if ($dnMaj -ge $script:MIN_DOTNET_MAJOR) {
                $checks.Add((New-CheckEntry -Name 'dotnet' -Status 'OK' -Detail "$dnFirst ($dotnetPath)"))
            } else {
                $checks.Add((New-CheckEntry -Name 'dotnet' -Status 'NG' `
                    -Detail ".NET $dnFirst is too old (.NET $($script:MIN_DOTNET_MAJOR)+ required)" `
                    -Hint 'Install .NET 6 or later.'))
            }
        } else {
            $checks.Add((New-CheckEntry -Name 'dotnet' -Status 'NG' `
                -Detail "Failed to query dotnet version: $dnFirst" `
                -Hint 'Verify that `dotnet --version` runs cleanly.'))
        }
    }

    # bazelisk
    $bazeliskPath = [string](& $script:Runtime.FindCommand 'bazelisk')
    if ([string]::IsNullOrWhiteSpace($bazeliskPath)) {
        $checks.Add((New-CheckEntry -Name 'bazelisk' -Status 'NG' `
            -Detail 'not found in PATH' `
            -Hint 'Install Bazelisk (`winget install --id Bazel.Bazelisk`).'))
    } else {
        $checks.Add((New-CheckEntry -Name 'bazelisk' -Status 'OK' -Detail $bazeliskPath))
    }

    # Existing Qt (informational)
    $mozcQtPathEnv = [string](& $script:Runtime.GetEnv 'MOZC_QT_PATH')
    if (-not [string]::IsNullOrWhiteSpace($mozcQtPathEnv)) {
        $checks.Add((New-CheckEntry -Name 'Qt (existing)' -Status 'INFO' -Detail "MOZC_QT_PATH=$($mozcQtPathEnv.Trim())"))
    } else {
        $qtCoreDll = Join-PathParts @($SrcDir, 'third_party', 'qt', 'bin', 'Qt6Core.dll')
        if (& $script:Runtime.TestFileExists $qtCoreDll) {
            $qtArch = [string](& $script:Runtime.GetPeMachineArch $qtCoreDll)
            $checks.Add((New-CheckEntry -Name 'Qt (existing)' -Status 'OK' -Detail "Found src/third_party/qt (arch=$qtArch)"))
        } else {
            $checks.Add((New-CheckEntry -Name 'Qt (existing)' -Status 'INFO' -Detail 'Not built yet (install will build src/third_party/qt automatically)'))
        }
    }

    return @($checks.ToArray())
}

function Get-CiPrerequisiteChecks {
    $checks = New-Object System.Collections.Generic.List[hashtable]

    $ghPath = [string](& $script:Runtime.FindCommand 'gh')
    if ([string]::IsNullOrWhiteSpace($ghPath)) {
        $checks.Add((New-CheckEntry -Name 'gh' -Status 'NG' `
            -Detail 'not found in PATH' `
            -Hint 'Install GitHub CLI (`winget install --id GitHub.cli`).'))
        $checks.Add((New-CheckEntry -Name 'gh auth' -Status 'NG' `
            -Detail 'skipped because gh is not installed' `
            -Hint 'Install gh and run: gh auth login'))
        return @($checks.ToArray())
    }

    $checks.Add((New-CheckEntry -Name 'gh' -Status 'OK' -Detail $ghPath))

    $authRes = Invoke-StepCommand -Step 'doctor' -FilePath $ghPath -ArgumentList @('auth', 'status') -CaptureOutput $true -Check $false -Mutating $false
    if ($authRes.ExitCode -eq 0) {
        $checks.Add((New-CheckEntry -Name 'gh auth' -Status 'OK' -Detail 'authenticated'))
    } else {
        $detail = $authRes.StdErr.Trim()
        if ([string]::IsNullOrWhiteSpace($detail)) { $detail = $authRes.StdOut.Trim() }
        if ([string]::IsNullOrWhiteSpace($detail)) { $detail = 'not authenticated' }
        $firstLine = ($detail -split "`r?`n")[0].Trim()
        $checks.Add((New-CheckEntry -Name 'gh auth' -Status 'NG' -Detail $firstLine -Hint 'gh auth login'))
    }

    return @($checks.ToArray())
}

function Assert-PrerequisitesMet {
    param(
        [Parameter(Mandatory = $true)][string]$Step,
        [hashtable[]]$Checks
    )
    $missing = New-Object System.Collections.Generic.List[string]
    $hints = New-Object System.Collections.Generic.List[string]
    foreach ($c in @($Checks)) {
        if ($c.Status -eq 'NG') {
            $missing.Add("  - $($c.Name): $($c.Detail)")
            if (-not [string]::IsNullOrWhiteSpace($c.Hint) -and (-not $hints.Contains($c.Hint))) {
                $hints.Add($c.Hint)
            }
        }
    }
    if ($missing.Count -eq 0) {
        return @{ Ok = $true; ExitCode = 0 }
    }
    $msg = "Missing or invalid prerequisites:`n" + ($missing.ToArray() -join "`n")
    $rc = Write-StepFailure -Step $Step -Message $msg -Hint ($hints.ToArray() -join ' ; ')
    return @{ Ok = $false; ExitCode = $rc }
}

# --- Git helpers ---

function Resolve-GitBranch {
    $res = Invoke-StepCommand -Step 'git-branch' -FilePath 'git' `
        -ArgumentList @('rev-parse', '--abbrev-ref', 'HEAD') `
        -WorkingDirectory $script:RepoRoot `
        -CaptureOutput $true -Check $true -Mutating $false `
        -Hint 'Specify the target branch explicitly with -Branch <BRANCH> or -RunId <ID>.'
    if (-not $res.Ok) {
        return @{ Ok = $false; ExitCode = $res.ExitCode }
    }
    $branch = $res.StdOut.Trim()
    if ([string]::IsNullOrWhiteSpace($branch) -or $branch -eq 'HEAD') {
        $rc = Write-StepFailure -Step 'git-branch' `
            -Message 'Repository is in detached HEAD state; cannot auto-detect branch.' `
            -Hint 'Specify -Branch <BRANCH> or -RunId <ID>.'
        return @{ Ok = $false; ExitCode = $rc }
    }
    return @{ Ok = $true; ExitCode = 0; Branch = $branch }
}

function Resolve-OriginGitHubRepo {
    $res = Invoke-StepCommand -Step 'git-remote' -FilePath 'git' `
        -ArgumentList @('remote', 'get-url', 'origin') `
        -WorkingDirectory $script:RepoRoot `
        -CaptureOutput $true -Check $false -Mutating $false
    if ($res.ExitCode -ne 0) {
        return ''
    }
    return (Parse-GitHubRepoFromRemoteUrl -Url $res.StdOut)
}

# --- Package acquisition ---

function Acquire-MsiLocalBuild {
    param(
        [string]$ArchArg,
        [bool]$RebuildQt,
        [string]$HostArch
    )
    $srcDir = Join-Path -Path $script:RepoRoot -ChildPath 'src'
    if ((-not $script:DryRun) -and (-not (& $script:Runtime.TestDirExists $srcDir))) {
        $rc = Write-StepFailure -Step 'local-build' `
            -Message "Mozc source directory not found: $srcDir" `
            -Hint 'Run this script from inside the mozc-custom-win repository.'
        return @{ Ok = $false; ExitCode = $rc }
    }

    $archInfo = Resolve-TargetArch -ArchArg $ArchArg -HostArch $HostArch
    if (-not $archInfo.Ok) {
        return @{ Ok = $false; ExitCode = $archInfo.ExitCode }
    }

    if ($script:DryRun) {
        Write-MozcOut '[dry-run] Verify build prerequisites: Developer Mode, Visual Studio, C++ ATL, Windows SDK, python, dotnet, bazelisk'
    } else {
        $checks = Get-BuildPrerequisiteChecks -SrcDir $srcDir -TargetArch $archInfo.RequestedArch
        $preCheck = Assert-PrerequisitesMet -Step 'build-prerequisites' -Checks $checks
        if (-not $preCheck.Ok) {
            return @{ Ok = $false; ExitCode = $preCheck.ExitCode }
        }
    }

    # 1. update_deps.py
    $resDeps = Invoke-StepCommand -Step 'update-deps' -FilePath 'python' `
        -ArgumentList @('build_tools/update_deps.py') `
        -WorkingDirectory $srcDir `
        -CaptureOutput $false -Check $true -Mutating $true `
        -Hint 'Check network connectivity, Python version (3.12+), and dotnet installation.'
    if (-not $resDeps.Ok) {
        return @{ Ok = $false; ExitCode = $resDeps.ExitCode }
    }

    # 2. build_qt.py (reuse existing src/third_party/qt when matching)
    $qtDecision = Test-ShouldSkipQtBuild -SrcDir $srcDir -RebuildQt $RebuildQt -RequiredQtArch $archInfo.QtTargetArch
    if (-not $qtDecision.Ok) {
        return @{ Ok = $false; ExitCode = $qtDecision.ExitCode }
    }
    if ($qtDecision.Skip) {
        Write-MozcOut "[skip] Qt build: $($qtDecision.Reason)"
    } else {
        Write-MozcOut "[build] Qt build required: $($qtDecision.Reason)"
        $qtArgs = @('build_tools/build_qt.py', '--release', '--confirm_license')
        if ($archInfo.QtExplicitFlag) {
            $qtArgs += "--target_arch=$($archInfo.QtTargetArch)"
        }
        $resQt = Invoke-StepCommand -Step 'build-qt' -FilePath 'python' `
            -ArgumentList $qtArgs `
            -WorkingDirectory $srcDir `
            -CaptureOutput $false -Check $true -Mutating $true `
            -Hint 'Verify Visual Studio C++ tools, CMake, and available disk space.'
        if (-not $resQt.Ok) {
            return @{ Ok = $false; ExitCode = $resQt.ExitCode }
        }
    }

    # 3. bazelisk build package --config release_build (with ANDROID_* cleared)
    $bazelArgs = @('build', 'package', '--config', 'release_build') + @($archInfo.BazelExtraFlags)
    $envOverrides = @{}
    foreach ($v in $script:ANDROID_CLEAR_ENV_VARS) {
        $envOverrides[$v] = ''
    }
    $resBazel = Invoke-StepCommand -Step 'bazel-build' -FilePath 'bazelisk' `
        -ArgumentList $bazelArgs `
        -WorkingDirectory $srcDir `
        -CaptureOutput $false -Check $true -Mutating $true `
        -EnvOverrides $envOverrides `
        -Hint 'Check Bazel output above for Visual Studio / ATL / symlink errors.'
    if (-not $resBazel.Ok) {
        return @{ Ok = $false; ExitCode = $resBazel.ExitCode }
    }

    $msiPath = Join-PathParts @($srcDir, 'bazel-bin', 'win32', 'installer', 'Mozc64.msi')
    if ((-not $script:DryRun) -and (-not (& $script:Runtime.TestFileExists $msiPath))) {
        $rc = Write-StepFailure -Step 'bazel-build' `
            -Message "Expected installer was not generated: $msiPath" `
            -Hint 'Inspect the bazelisk build output above.'
        return @{ Ok = $false; ExitCode = $rc }
    }
    if (-not $script:DryRun) {
        # Windows Installer rejects MSI paths traversed through NTFS junctions/symlinks
        # such as Bazel's src/bazel-bin junction. Resolve to the real target path.
        $msiPath = & $script:Runtime.ResolveRealPath $msiPath
    }

    return @{
        Ok = $true
        ExitCode = 0
        MsiPath = $msiPath
        CleanupDir = ''
    }
}

function Acquire-MsiFromCi {
    param(
        [AllowEmptyString()][string]$Branch,
        [AllowEmptyString()][string]$RunId,
        [AllowEmptyString()][string]$Artifact,
        [Parameter(Mandatory = $true)][string]$HostArch
    )
    $autoHint = if ($HostArch -eq 'arm64') {
        'Mozc64_arm64.msi/Mozc64_universal.msi'
    } else {
        'Mozc64_x64.msi/Mozc64_universal.msi'
    }
    $repoSlug = Resolve-OriginGitHubRepo
    $repoFlags = if (-not [string]::IsNullOrWhiteSpace($repoSlug)) { @('-R', $repoSlug) } else { @() }
    $apiRepoPath = if (-not [string]::IsNullOrWhiteSpace($repoSlug)) { $repoSlug } else { '{owner}/{repo}' }

    if ($script:DryRun) {
        [void](Invoke-StepCommand -Step 'ci-prerequisites' -FilePath 'gh' -ArgumentList @('auth', 'status') -Mutating $true)
        $resolvedRunId = if (-not [string]::IsNullOrWhiteSpace($RunId)) { $RunId } else { '<run_id>' }
        if ([string]::IsNullOrWhiteSpace($RunId)) {
            $resolvedBranch = $Branch
            if ([string]::IsNullOrWhiteSpace($resolvedBranch)) {
                $branchRes = Resolve-GitBranch
                if (-not $branchRes.Ok) {
                    return @{ Ok = $false; ExitCode = $branchRes.ExitCode }
                }
                $resolvedBranch = $branchRes.Branch
            }
            $listArgs = @('run', 'list') + $repoFlags + @(
                '--workflow', $script:CI_WORKFLOW_FILE,
                '--branch', $resolvedBranch,
                '--status', 'success',
                '--limit', '1',
                '--json', 'databaseId,headSha,headBranch,displayTitle,createdAt'
            )
            [void](Invoke-StepCommand -Step 'ci-run-list' -FilePath 'gh' -ArgumentList $listArgs -WorkingDirectory $script:RepoRoot -Mutating $true)
        }
        [void](Invoke-StepCommand -Step 'ci-artifacts' -FilePath 'gh' `
            -ArgumentList @('api', "repos/$apiRepoPath/actions/runs/$resolvedRunId/artifacts?per_page=100") `
            -WorkingDirectory $script:RepoRoot -Mutating $true)
        $artifactPlaceholder = if (-not [string]::IsNullOrWhiteSpace($Artifact)) { $Artifact } else { "<auto:$autoHint>" }
        $downloadDir = Join-PathParts @($script:RepoRoot, 'tmp', "win-install-$resolvedRunId")
        $dlArgs = @('run', 'download', $resolvedRunId) + $repoFlags + @('-n', $artifactPlaceholder, '-D', $downloadDir)
        [void](Invoke-StepCommand -Step 'ci-download' -FilePath 'gh' -ArgumentList $dlArgs -WorkingDirectory $script:RepoRoot -Mutating $true)
        return @{
            Ok = $true
            ExitCode = 0
            MsiPath = (Join-Path -Path $downloadDir -ChildPath 'Mozc64.msi')
            CleanupDir = $downloadDir
        }
    }

    $ciChecks = Get-CiPrerequisiteChecks
    $preCheck = Assert-PrerequisitesMet -Step 'ci-prerequisites' -Checks $ciChecks
    if (-not $preCheck.Ok) {
        return @{ Ok = $false; ExitCode = $preCheck.ExitCode }
    }

    $resolvedRunId = $RunId
    if ([string]::IsNullOrWhiteSpace($resolvedRunId)) {
        $resolvedBranch = $Branch
        if ([string]::IsNullOrWhiteSpace($resolvedBranch)) {
            $branchRes = Resolve-GitBranch
            if (-not $branchRes.Ok) {
                return @{ Ok = $false; ExitCode = $branchRes.ExitCode }
            }
            $resolvedBranch = $branchRes.Branch
        }
        $listArgs = @('run', 'list') + $repoFlags + @(
            '--workflow', $script:CI_WORKFLOW_FILE,
            '--branch', $resolvedBranch,
            '--status', 'success',
            '--limit', '1',
            '--json', 'databaseId,headSha,headBranch,displayTitle,createdAt'
        )
        $listRes = Invoke-StepCommand -Step 'ci-run-list' -FilePath 'gh' `
            -ArgumentList $listArgs -WorkingDirectory $script:RepoRoot `
            -CaptureOutput $true -Check $true -Mutating $false `
            -Hint "Ensure GitHub Actions has a successful $($script:CI_WORKFLOW_FILE) run on branch '$resolvedBranch'."
        if (-not $listRes.Ok) {
            return @{ Ok = $false; ExitCode = $listRes.ExitCode }
        }

        $runs = New-Object System.Collections.Generic.List[object]
        if (-not [string]::IsNullOrWhiteSpace($listRes.StdOut)) {
            try {
                $parsedRuns = ConvertFrom-Json -InputObject $listRes.StdOut
                if ($null -ne $parsedRuns) {
                    foreach ($rItem in @($parsedRuns)) {
                        if ($null -ne $rItem -and $rItem.PSObject.Properties['databaseId'] -and $null -ne $rItem.databaseId) {
                            $runs.Add($rItem)
                        }
                    }
                }
            } catch {
                $rc = Write-StepFailure -Step 'ci-run-list' -Message "Failed to parse gh run list JSON output: $($_.Exception.Message)"
                return @{ Ok = $false; ExitCode = $rc }
            }
        }
        if ($runs.Count -eq 0) {
            $workflowHint = "Start a run with: gh workflow run $($script:CI_WORKFLOW_FILE) --ref $resolvedBranch (then retry after it succeeds), or specify -Branch <BRANCH> / -RunId <ID>."
            $rc = Write-StepFailure -Step 'ci-run-list' `
                -Message "No successful '$($script:CI_WORKFLOW_FILE)' run found on branch '$resolvedBranch'." `
                -Hint $workflowHint
            return @{ Ok = $false; ExitCode = $rc }
        }
        $selectedRun = $runs[0]
        $resolvedRunId = [string]$selectedRun.databaseId
        $headBranchVal = if ($selectedRun.PSObject.Properties['headBranch']) { [string]$selectedRun.headBranch } else { '' }
        $displayTitleVal = if ($selectedRun.PSObject.Properties['displayTitle']) { [string]$selectedRun.displayTitle } else { '' }
        $shaShort = if ($selectedRun.PSObject.Properties['headSha'] -and $selectedRun.headSha) {
            $s = [string]$selectedRun.headSha
            if ($s.Length -gt 10) { $s.Substring(0, 10) } else { $s }
        } else { '' }
        Write-MozcOut "[ci] Selected run $resolvedRunId (branch=$headBranchVal, sha=$shaShort, title=$displayTitleVal)"
    }

    $artRes = Invoke-StepCommand -Step 'ci-artifacts' -FilePath 'gh' `
        -ArgumentList @('api', "repos/$apiRepoPath/actions/runs/$resolvedRunId/artifacts?per_page=100") `
        -WorkingDirectory $script:RepoRoot `
        -CaptureOutput $true -Check $true -Mutating $false `
        -Hint "Verify that run ID $resolvedRunId exists and you have read access."
    if (-not $artRes.Ok) {
        return @{ Ok = $false; ExitCode = $artRes.ExitCode }
    }

    $availableArtifacts = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($artRes.StdOut)) {
        try {
            $artObj = ConvertFrom-Json -InputObject $artRes.StdOut
            if ($null -ne $artObj -and $artObj.PSObject.Properties['artifacts'] -and $null -ne $artObj.artifacts) {
                foreach ($item in @($artObj.artifacts)) {
                    if ($null -ne $item -and $item.PSObject.Properties['name']) {
                        $isExpired = if ($item.PSObject.Properties['expired']) { [bool]$item.expired } else { $false }
                        $artName = [string]$item.name
                        if ((-not $isExpired) -and (-not [string]::IsNullOrWhiteSpace($artName))) {
                            $availableArtifacts.Add($artName)
                        }
                    }
                }
            }
        } catch {
            $rc = Write-StepFailure -Step 'ci-artifacts' -Message "Failed to parse GitHub artifacts JSON: $($_.Exception.Message)"
            return @{ Ok = $false; ExitCode = $rc }
        }
    }

    $selection = Select-CiArtifact -HostArch $HostArch -RequestedArtifact $Artifact -AvailableArtifacts @($availableArtifacts.ToArray())
    if (-not $selection.Ok) {
        return @{ Ok = $false; ExitCode = $selection.ExitCode }
    }
    $selectedArtifact = $selection.Artifact
    Write-MozcOut "[ci] Selected artifact: $selectedArtifact"

    $downloadDir = Join-PathParts @($script:RepoRoot, 'tmp', "win-install-$resolvedRunId")
    if (& $script:Runtime.TestPathExists $downloadDir) {
        & $script:Runtime.RemovePath $downloadDir
    }
    try {
        & $script:Runtime.NewDirectory $downloadDir
    } catch {
        $rc = Write-StepFailure -Step 'ci-download' -Message "Failed to create temporary directory '$downloadDir': $($_.Exception.Message)"
        return @{ Ok = $false; ExitCode = $rc }
    }

    $downloadOk = $false
    try {
        $dlArgs = @('run', 'download', $resolvedRunId) + $repoFlags + @('-n', $selectedArtifact, '-D', $downloadDir)
        $dlRes = Invoke-StepCommand -Step 'ci-download' -FilePath 'gh' `
            -ArgumentList $dlArgs -WorkingDirectory $script:RepoRoot `
            -CaptureOutput $true -Check $true -Mutating $true `
            -Hint 'Verify network connectivity and artifact availability.'
        if (-not $dlRes.Ok) {
            return @{ Ok = $false; ExitCode = $dlRes.ExitCode }
        }

        $msiFiles = @(& $script:Runtime.GetChildFiles $downloadDir '*.msi')
        if ($msiFiles.Count -ne 1) {
            $rc = Write-StepFailure -Step 'ci-download' `
                -Message "Expected exactly 1 .msi file in artifact '$selectedArtifact', found $($msiFiles.Count) under $downloadDir." `
                -Hint 'Inspect the CI artifact contents.'
            return @{ Ok = $false; ExitCode = $rc }
        }

        $downloadOk = $true
        return @{
            Ok = $true
            ExitCode = 0
            MsiPath = $msiFiles[0]
            CleanupDir = $downloadDir
        }
    } finally {
        if ((-not $downloadOk) -and (& $script:Runtime.TestPathExists $downloadDir)) {
            & $script:Runtime.RemovePath $downloadDir
        }
    }
}

function Acquire-MsiLocalFile {
    param([Parameter(Mandatory = $true)][string]$MsiArg)
    $expanded = $MsiArg
    if ($expanded -eq '~') {
        $expanded = $script:UserHomeDir
    } elseif ($expanded.StartsWith('~\') -or $expanded.StartsWith('~/')) {
        $expanded = Join-Path -Path $script:UserHomeDir -ChildPath $expanded.Substring(2)
    }
    if ([System.IO.Path]::IsPathRooted($expanded)) {
        $fullPath = [System.IO.Path]::GetFullPath($expanded)
    } else {
        $currentDir = (Get-Location -PSProvider FileSystem).ProviderPath
        $fullPath = [System.IO.Path]::GetFullPath((Join-Path -Path $currentDir -ChildPath $expanded))
    }
    if (-not $fullPath.ToLowerInvariant().EndsWith('.msi')) {
        $rc = Write-StepFailure -Step 'msi-validate' `
            -Message "Expected a .msi file, got: $fullPath" `
            -Hint 'Provide a path to a Windows Installer .msi file.'
        return @{ Ok = $false; ExitCode = $rc }
    }
    if (-not (& $script:Runtime.TestFileExists $fullPath)) {
        $rc = Write-StepFailure -Step 'msi-validate' `
            -Message "Installer file does not exist: $fullPath" `
            -Hint 'Verify the path passed to -Msi.'
        return @{ Ok = $false; ExitCode = $rc }
    }
    # Windows Installer rejects MSI paths traversed through NTFS junctions/symlinks
    # (e.g. Bazel's src/bazel-bin junction). Resolve to the real target path.
    $resolvedPath = & $script:Runtime.ResolveRealPath $fullPath
    return @{
        Ok = $true
        ExitCode = 0
        MsiPath = $resolvedPath
        CleanupDir = ''
    }
}

# --- MSI execution & uninstall ---

function Invoke-MsiExecStep {
    param(
        [Parameter(Mandatory = $true)][string]$Step,
        [Parameter(Mandatory = $true)][string[]]$ArgumentList,
        [string]$Hint = 'Approve the UAC prompt or run from an elevated Administrator PowerShell.'
    )
    if ($script:DryRun) {
        $display = Format-CommandForDisplay -FilePath 'msiexec.exe' -ArgumentList $ArgumentList
        $isAdmin = & $script:Runtime.IsAdministrator
        $elevNote = if (-not $isAdmin) { ' (elevated via UAC)' } else { '' }
        Write-MozcOut "[dry-run] $display$elevNote"
        return @{ Ok = $true; ExitCode = 0; RebootRecommended = $false }
    }

    $res = & $script:Runtime.RunMsiExec $ArgumentList $true
    $rc = [int]$res.ExitCode
    if ($rc -eq 0) {
        return @{ Ok = $true; ExitCode = 0; RebootRecommended = $false }
    }
    if ($rc -eq 3010 -or $rc -eq 1641) {
        Write-MozcOut "[warn] MSI operation succeeded; a Windows reboot is recommended to finish pending file operations (exit code $rc)."
        return @{ Ok = $true; ExitCode = 0; RebootRecommended = $true }
    }
    if ($rc -eq 1602 -or $rc -eq 1223) {
        $failRc = Write-StepFailure -Step $Step `
            -Message 'Operation was cancelled by the user (or UAC prompt was declined).' `
            -ReturnCode $rc -Hint $Hint
        return @{ Ok = $false; ExitCode = $failRc; RebootRecommended = $false }
    }

    $detail = if (-not [string]::IsNullOrWhiteSpace([string]$res.StdErr)) { " ($($res.StdErr.Trim()))" } else { '' }
    $display = Format-CommandForDisplay -FilePath 'msiexec.exe' -ArgumentList $ArgumentList
    $failRc = Write-StepFailure -Step $Step `
        -Message "msiexec failed for: $display$detail" `
        -ReturnCode $rc -Hint $Hint
    return @{ Ok = $false; ExitCode = $failRc; RebootRecommended = $false }
}

function Invoke-UninstallInstalledMsi {
    $products = @(& $script:Runtime.GetInstalledMozcProducts)
    if ($products.Count -eq 0) {
        if ($script:DryRun) {
            Write-MozcOut '[dry-run] No installed Mozc MSI detected; skipping msiexec /x'
        } else {
            Write-MozcOut '[skip] No installed Mozc MSI found.'
        }
        return @{ Ok = $true; ExitCode = 0; RebootRecommended = $false }
    }

    $anyReboot = $false
    foreach ($p in $products) {
        $code = [string]$p.ProductCode
        $verInfo = if (-not [string]::IsNullOrWhiteSpace([string]$p.DisplayVersion)) { " ($($p.DisplayVersion))" } else { '' }
        Write-MozcOut "[uninstall] Removing Mozc MSI product $code$verInfo"
        $msiArgs = @('/x', $code, '/qb', '/norestart')
        $res = Invoke-MsiExecStep -Step 'msi-uninstall' -ArgumentList $msiArgs `
            -Hint 'Close running apps using Mozc, approve the UAC prompt, and retry.'
        if (-not $res.Ok) {
            return $res
        }
        if ($res.RebootRecommended) {
            $anyReboot = $true
        }
    }
    return @{ Ok = $true; ExitCode = 0; RebootRecommended = $anyReboot }
}

function Get-MozcUserDataPaths {
    param([string]$HomeDir)
    $existing = New-Object System.Collections.Generic.List[string]
    $primary = Join-PathParts @($HomeDir, 'AppData', 'LocalLow', 'Mozc')
    $fallback = Join-PathParts @($HomeDir, 'AppData', 'Local', 'Mozc')
    foreach ($candidate in @($primary, $fallback)) {
        if (& $script:Runtime.TestPathExists $candidate) {
            $existing.Add($candidate)
        }
    }
    return @{
        Primary = $primary
        Existing = @($existing.ToArray())
    }
}

# --- Verification ---

function Resolve-MozcInstallDir {
    param([hashtable[]]$InstalledProducts = @())

    $clsidKey = "SOFTWARE\Classes\CLSID\$($script:MOZC_TSF_CLSID)\InProcServer32"
    $tip64Path = [string](& $script:Runtime.GetRegistryValue $clsidKey '' 'Registry64')
    if (-not [string]::IsNullOrWhiteSpace($tip64Path)) {
        $dirFromReg = Split-Path -Parent $tip64Path.Trim('"')
        if (-not [string]::IsNullOrWhiteSpace($dirFromReg) -and (& $script:Runtime.TestDirExists $dirFromReg)) {
            return $dirFromReg
        }
    }

    foreach ($p in @($InstalledProducts)) {
        $loc = [string]$p.InstallLocation
        if (-not [string]::IsNullOrWhiteSpace($loc)) {
            $trimmed = $loc.TrimEnd('\')
            if (& $script:Runtime.TestDirExists $trimmed) {
                return $trimmed
            }
        }
    }

    foreach ($defaultDir in @(& $script:Runtime.GetDefaultInstallDirs)) {
        if (& $script:Runtime.TestDirExists $defaultDir) {
            return $defaultDir
        }
    }
    return ''
}

function Invoke-VerifyInstallation {
    param(
        [Parameter(Mandatory = $true)][string]$HostArch,
        [bool]$AfterInstall = $false
    )
    if ($script:DryRun) {
        Write-MozcOut '[dry-run] Verify MSI registration (UpgradeCode / Uninstall registry keys)'
        Write-MozcOut '[dry-run] Verify installed binaries under Mozc install directory (mozc_server.exe, mozc_renderer.exe, mozc_broker.exe, mozc_tool.exe, mozc_cache_service.exe, mozc_tip32.dll, mozc_tip64*.dll)'
        Write-MozcOut '[dry-run] Verify file version of mozc_server.exe'
        Write-MozcOut "[dry-run] Verify TSF COM server and profile registration ($($script:MOZC_TSF_CLSID) / $($script:MOZC_TSF_PROFILE_GUID))"
        Write-MozcOut "[dry-run] Verify $($script:MOZC_CACHE_SERVICE_NAME) service and inspect running Mozc processes"
        return 0
    }

    $failures = New-Object System.Collections.Generic.List[string]

    # 1. MSI product registration
    $products = @(& $script:Runtime.GetInstalledMozcProducts)
    $msiVersion = ''
    if ($products.Count -gt 0) {
        foreach ($p in $products) {
            $ver = if (-not [string]::IsNullOrWhiteSpace([string]$p.DisplayVersion)) { [string]$p.DisplayVersion } else { 'unknown' }
            if ([string]::IsNullOrWhiteSpace($msiVersion) -and $ver -ne 'unknown') {
                $msiVersion = $ver
            }
            Write-MozcOut "[ok] MSI registered: $($p.DisplayName) (ProductCode=$($p.ProductCode), Version=$ver)"
        }
    } else {
        $failures.Add('Mozc MSI installation entry not found in Windows Installer registry')
    }

    # 2. Install directory and binaries
    $installDir = Resolve-MozcInstallDir -InstalledProducts $products
    $serverFileVersion = ''
    if ([string]::IsNullOrWhiteSpace($installDir)) {
        $failures.Add('Mozc installation directory not found')
    } else {
        Write-MozcOut "[ok] Install directory: $installDir"
        foreach ($binName in $script:MOZC_REQUIRED_COMMON_BINARIES) {
            $binPath = Join-Path -Path $installDir -ChildPath $binName
            if (& $script:Runtime.TestFileExists $binPath) {
                Write-MozcOut "[ok] Exists: $binPath"
            } else {
                $failures.Add("Missing required binary: $binPath")
            }
        }

        # 64-bit TIP DLL check (x64 uses mozc_tip64.dll; arm64 universal may use mozc_tip64x.dll/mozc_tip64arm.dll)
        $tip64Candidates = if ($HostArch -eq 'arm64') {
            @('mozc_tip64x.dll', 'mozc_tip64.dll', 'mozc_tip64arm.dll')
        } else {
            @('mozc_tip64.dll')
        }
        $foundTip64 = ''
        foreach ($c in $tip64Candidates) {
            $p = Join-Path -Path $installDir -ChildPath $c
            if (& $script:Runtime.TestFileExists $p) {
                $foundTip64 = $p
                break
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($foundTip64)) {
            Write-MozcOut "[ok] Exists: $foundTip64"
        } else {
            $failures.Add(("Missing required 64-bit TIP DLL under $installDir (expected one of: " + ($tip64Candidates -join ', ') + ')'))
        }

        # File version of mozc_server.exe
        $serverPath = Join-Path -Path $installDir -ChildPath 'mozc_server.exe'
        if (& $script:Runtime.TestFileExists $serverPath) {
            $serverFileVersion = [string](& $script:Runtime.GetFileVersion $serverPath)
        }
    }

    if ([string]::IsNullOrWhiteSpace($serverFileVersion) -and [string]::IsNullOrWhiteSpace($msiVersion)) {
        $failures.Add('Could not determine Mozc version from mozc_server.exe or MSI registry')
    } else {
        $fvDisp = if ([string]::IsNullOrWhiteSpace($serverFileVersion)) { 'N/A' } else { $serverFileVersion }
        $mvDisp = if ([string]::IsNullOrWhiteSpace($msiVersion)) { 'N/A' } else { $msiVersion }
        Write-MozcOut "[ok] Mozc version: FileVersion=$fvDisp, MsiVersion=$mvDisp"
    }

    # 3. TSF COM server & LanguageProfile registration
    $clsidSubKey = "SOFTWARE\Classes\CLSID\$($script:MOZC_TSF_CLSID)\InProcServer32"
    $com64 = [string](& $script:Runtime.GetRegistryValue $clsidSubKey '' 'Registry64')
    if (-not [string]::IsNullOrWhiteSpace($com64) -and (& $script:Runtime.TestFileExists $com64.Trim('"'))) {
        Write-MozcOut "[ok] TSF COM server (64-bit): $com64"
    } else {
        $detail = if ([string]::IsNullOrWhiteSpace($com64)) { 'not registered' } else { "target missing ($com64)" }
        $failures.Add("TSF 64-bit COM server registration invalid ($clsidSubKey): $detail")
    }

    $com32 = [string](& $script:Runtime.GetRegistryValue $clsidSubKey '' 'Registry32')
    if (-not [string]::IsNullOrWhiteSpace($com32) -and (& $script:Runtime.TestFileExists $com32.Trim('"'))) {
        Write-MozcOut "[ok] TSF COM server (32-bit): $com32"
    } else {
        $detail = if ([string]::IsNullOrWhiteSpace($com32)) { 'not registered' } else { "target missing ($com32)" }
        $failures.Add("TSF 32-bit COM server registration invalid (WOW6432Node\$clsidSubKey): $detail")
    }

    $profileSubKey = "SOFTWARE\Microsoft\CTF\TIP\$($script:MOZC_TSF_CLSID)\LanguageProfile\$($script:MOZC_TSF_LANGID_KEY)\$($script:MOZC_TSF_PROFILE_GUID)"
    if (& $script:Runtime.TestRegistryKey $profileSubKey 'Registry64') {
        Write-MozcOut "[ok] TSF LanguageProfile registered: $profileSubKey"
    } else {
        $failures.Add("TSF LanguageProfile key missing: HKLM\$profileSubKey")
    }

    # 4. Cache service & process status
    $svc = & $script:Runtime.GetMozcServiceStatus
    if ($null -ne $svc) {
        Write-MozcOut "[ok] Service $($svc.Name): $($svc.Status)"
    } else {
        $failures.Add("Windows service '$($script:MOZC_CACHE_SERVICE_NAME)' is not registered")
    }

    $procs = @(& $script:Runtime.GetRunningMozcProcesses)
    if ($procs.Count -gt 0) {
        $procSummary = ($procs | ForEach-Object { "$($_.Name)(pid=$($_.Id))" }) -join ', '
        Write-MozcOut "[ok] Running Mozc processes: $procSummary"
    } else {
        Write-MozcOut '[info] Running Mozc processes: none (server/renderer start on demand when Mozc is selected)'
    }

    if ($failures.Count -gt 0) {
        $bullets = ($failures.ToArray() | ForEach-Object { "  - $_" }) -join "`n"
        return (Write-StepFailure -Step 'verify' `
            -Message "Installation verification failed:`n$bullets" `
            -Hint 'Re-run `install -Clean` or inspect the failing items above.')
    }

    Write-MozcOut '[ok] All Mozc installation checks passed.'
    if ($AfterInstall) {
        Write-MozcOut '[info] Note: If Mozc does not appear in the taskbar IME list immediately, sign out of Windows and sign back in (or restart target applications).'
    }
    return 0
}

# --- Subcommands ---

function Invoke-CmdDoctor {
    param([hashtable]$Opts)
    $guard = Test-CommonGuards
    if (-not $guard.Ok) {
        return $guard.ExitCode
    }

    $checks = New-Object System.Collections.Generic.List[hashtable]
    $checks.Add((New-CheckEntry -Name 'Windows' -Status 'OK' -Detail "$($guard.OsDisplayName) ($($guard.HostArch))"))
    $isAdmin = & $script:Runtime.IsAdministrator
    $roleLabel = if ($isAdmin) { 'Administrator (elevated)' } else { 'Standard user (non-elevated)' }
    $checks.Add((New-CheckEntry -Name 'Privilege' -Status 'OK' -Detail $roleLabel))

    $srcDir = Join-Path -Path $script:RepoRoot -ChildPath 'src'
    if ($Opts.Mode -eq 'all' -or $Opts.Mode -eq 'build') {
        foreach ($c in @(Get-BuildPrerequisiteChecks -SrcDir $srcDir -TargetArch $guard.HostArch)) {
            $checks.Add($c)
        }
    }
    if ($Opts.Mode -eq 'all' -or $Opts.Mode -eq 'ci') {
        foreach ($c in @(Get-CiPrerequisiteChecks)) {
            $checks.Add($c)
        }
    }

    $hasFailure = $false
    $hints = New-Object System.Collections.Generic.List[string]
    foreach ($c in $checks) {
        Write-MozcOut "[$($c.Status)] $($c.Name): $($c.Detail)"
        if ($c.Status -eq 'NG') {
            $hasFailure = $true
            if (-not [string]::IsNullOrWhiteSpace($c.Hint)) {
                $hints.Add("  - $($c.Name): $($c.Hint)")
            }
        }
    }

    if ($hasFailure) {
        Write-MozcOut ''
        Write-MozcOut 'Remediation:'
        foreach ($h in $hints) {
            Write-MozcOut $h
        }
        return 1
    }

    Write-MozcOut ''
    Write-MozcOut 'All diagnostic checks passed.'
    return 0
}

function Invoke-CmdVerify {
    $guard = Test-CommonGuards
    if (-not $guard.Ok) {
        return $guard.ExitCode
    }
    return (Invoke-VerifyInstallation -HostArch $guard.HostArch -AfterInstall $false)
}

function Invoke-CmdUninstall {
    param([hashtable]$Opts)
    $guard = Test-CommonGuards
    if (-not $guard.Ok) {
        return $guard.ExitCode
    }

    $script:DryRun = [bool]$Opts.DryRun
    $script:Yes = [bool]$Opts.Yes

    $msiRes = Invoke-UninstallInstalledMsi
    if (-not $msiRes.Ok) {
        return $msiRes.ExitCode
    }

    $userData = Get-MozcUserDataPaths -HomeDir $script:UserHomeDir
    if (-not $Opts.PurgeUserData) {
        Write-MozcOut '[info] User data was preserved (pass -PurgeUserData to remove):'
        if ($userData.Existing.Count -gt 0) {
            foreach ($p in $userData.Existing) {
                Write-MozcOut "  - $p"
            }
        } else {
            Write-MozcOut "  - $($userData.Primary) (not present)"
        }
        return 0
    }

    if ($userData.Existing.Count -eq 0) {
        Write-MozcOut '[skip] No Mozc user data found to purge.'
        return 0
    }

    Write-MozcOut '[info] User data targeted for deletion:'
    foreach ($p in $userData.Existing) {
        Write-MozcOut "  - $p"
    }

    if ($script:DryRun) {
        foreach ($p in $userData.Existing) {
            Write-MozcOut "[dry-run] Remove-Item -LiteralPath $(Format-CliArg $p) -Recurse -Force"
        }
        return 0
    }

    if (-not $script:Yes) {
        $confirmRc = [int](& $script:Runtime.Confirm 'Permanently delete the Mozc user data listed above?')
        if ($confirmRc -eq 2) {
            return (Write-StepFailure -Step 'confirm' `
                -Message 'Interactive confirmation required, but stdin is not interactive.' `
                -Hint 'Re-run with -Yes (-y) to skip interactive confirmation.')
        }
        if ($confirmRc -ne 0) {
            Write-MozcOut '[info] User data deletion cancelled; user data was preserved.'
            return 0
        }
    }

    foreach ($p in $userData.Existing) {
        try {
            & $script:Runtime.RemovePath $p
            Write-MozcOut "[ok] Removed user data: $p"
        } catch {
            return (Write-StepFailure -Step 'purge-user-data' `
                -Message "Failed to remove user data '$p': $($_.Exception.Message)" `
                -Hint 'Close any Mozc processes or dialogs and retry.')
        }
    }

    return 0
}

function Invoke-CmdInstall {
    param([hashtable]$Opts)
    $guard = Test-CommonGuards
    if (-not $guard.Ok) {
        return $guard.ExitCode
    }

    $script:DryRun = [bool]$Opts.DryRun
    $script:Yes = [bool]$Opts.Yes

    $cleanupDir = ''
    try {
        $acq = $null
        if ($Opts.FromCi) {
            $acq = Acquire-MsiFromCi -Branch $Opts.Branch -RunId $Opts.RunId -Artifact $Opts.Artifact -HostArch $guard.HostArch
        } elseif (-not [string]::IsNullOrWhiteSpace($Opts.Msi)) {
            $acq = Acquire-MsiLocalFile -MsiArg $Opts.Msi
        } else {
            $archArg = if ([string]::IsNullOrWhiteSpace($Opts.Arch)) { 'host' } else { $Opts.Arch }
            $acq = Acquire-MsiLocalBuild -ArchArg $archArg -RebuildQt ([bool]$Opts.RebuildQt) -HostArch $guard.HostArch
        }

        if ($null -ne $acq -and $acq.ContainsKey('CleanupDir')) {
            $cleanupDir = [string]$acq.CleanupDir
        }
        if (-not $acq.Ok) {
            return [int]$acq.ExitCode
        }

        $msiPath = [string]$acq.MsiPath

        if ($Opts.Clean) {
            $cleanRes = Invoke-UninstallInstalledMsi
            if (-not $cleanRes.Ok) {
                return [int]$cleanRes.ExitCode
            }
        }

        $instRes = Invoke-MsiExecStep -Step 'msi-install' `
            -ArgumentList @('/i', $msiPath, '/qb', '/norestart') `
            -Hint 'Approve the UAC prompt or run from an elevated Administrator PowerShell.'
        if (-not $instRes.Ok) {
            return [int]$instRes.ExitCode
        }

        return (Invoke-VerifyInstallation -HostArch $guard.HostArch -AfterInstall $true)
    } finally {
        if (-not [string]::IsNullOrWhiteSpace($cleanupDir)) {
            if ($script:DryRun) {
                Write-MozcOut "[dry-run] Remove-Item -LiteralPath $(Format-CliArg $cleanupDir) -Recurse -Force"
            } elseif (& $script:Runtime.TestPathExists $cleanupDir) {
                & $script:Runtime.RemovePath $cleanupDir
                Write-MozcOut "[ok] Cleaned up temporary directory: $cleanupDir"
            }
        }
    }
}

# --- Usage & CLI argument parsing ---

function Show-MozcUsage {
    param([AllowEmptyString()][string]$Subcommand = '')
    switch ($Subcommand) {
        'install' {
            Write-MozcOut @'
Usage: mozc_install.ps1 install [OPTIONS]

Acquire Mozc64.msi (local build, CI, or local file) and install it.

Options:
  -Arch host|x64|arm64|universal  Target architecture for local build (default: host)
  -RebuildQt                      Force rebuilding Qt instead of reusing src/third_party/qt
  -FromCi                         Download the latest successful .msi artifact from GitHub Actions
  -Branch <BRANCH>                Git branch for -FromCi (default: current Git branch)
  -RunId <ID>                     Specific GitHub Actions Run ID for -FromCi
  -Artifact <NAME>                Explicit GitHub Actions artifact name for -FromCi
  -Msi <PATH>                     Install an existing local .msi file
  -Clean                          Uninstall existing Mozc MSI before installing (preserves user data)
  -DryRun                         Print planned commands and steps without modifying the system
  -Yes, -y                        Skip confirmation prompts
  -Help, -h                       Show this help message
'@
        }
        'uninstall' {
            Write-MozcOut @'
Usage: mozc_install.ps1 uninstall [OPTIONS]

Uninstall Mozc MSI (user dictionary and settings are preserved by default).

Options:
  -PurgeUserData  Also delete Mozc user data (%USERPROFILE%\AppData\LocalLow\Mozc)
  -DryRun         Print planned commands and steps without modifying the system
  -Yes, -y        Skip confirmation prompts
  -Help, -h       Show this help message
'@
        }
        'verify' {
            Write-MozcOut @'
Usage: mozc_install.ps1 verify

Verify installed Mozc binaries, file/MSI version, TSF registration, service, and process status.
'@
        }
        'doctor' {
            Write-MozcOut @'
Usage: mozc_install.ps1 doctor [-Mode all|build|ci]

Diagnose Windows prerequisites for local builds or fetching GitHub Actions artifacts.

Options:
  -Mode all|build|ci  Diagnostic scope (default: all)
  -Help, -h           Show this help message
'@
        }
        default {
            Write-MozcOut @'
Usage: mozc_install.ps1 <install|uninstall|verify|doctor> [OPTIONS]

Build, fetch from CI, install, verify, diagnose, and uninstall Mozc on Windows.

Subcommands:
  install    Acquire Mozc64.msi (local build, CI, or local file) and install it.
  uninstall  Uninstall Mozc MSI (optionally purging user data).
  verify     Verify installed Mozc binaries, version, TSF registration, service, and processes.
  doctor     Diagnose Windows prerequisites for building or fetching CI artifacts.

Run `.\scripts\win\mozc_install.ps1 <subcommand> -Help` for subcommand options.
'@
        }
    }
}

function Write-CliError {
    param([Parameter(Mandatory = $true)][string]$Message)
    Write-MozcErr "mozc_install.ps1: error: $Message"
    return @{ Ok = $false; ExitCode = 2 }
}

function Normalize-OptionToken {
    param([string]$Token)
    if ($null -eq $Token) { return '' }
    $t = $Token.Trim()
    # Normalize --foo-bar / -FooBar -> -foobar for case-insensitive matching
    if ($t.StartsWith('--')) {
        $core = $t.Substring(2) -replace '-', ''
        return ('-' + $core.ToLowerInvariant())
    }
    if ($t.StartsWith('-')) {
        $core = $t.Substring(1) -replace '-', ''
        return ('-' + $core.ToLowerInvariant())
    }
    return $t
}

function Parse-MozcInstallArgs {
    param([string[]]$Arguments = @())

    $opts = @{
        Ok = $true
        ExitCode = 0
        Subcommand = ''
        ShowHelp = $false
        FromCi = $false
        Msi = ''
        Arch = ''
        RebuildQt = $false
        Branch = ''
        RunId = ''
        Artifact = ''
        Clean = $false
        DryRun = $false
        Yes = $false
        PurgeUserData = $false
        Mode = 'all'
    }

    $argList = @($Arguments | Where-Object { $null -ne $_ })
    if ($argList.Count -eq 0) {
        return (Write-CliError 'a subcommand is required (install, uninstall, verify, doctor).')
    }

    $first = $argList[0]
    $firstNorm = Normalize-OptionToken $first
    if ($firstNorm -eq '-h' -or $firstNorm -eq '-help' -or $firstNorm -eq '-?') {
        $opts.ShowHelp = $true
        return $opts
    }

    $subLower = $first.ToLowerInvariant()
    if (@('install', 'uninstall', 'verify', 'doctor') -notcontains $subLower) {
        return (Write-CliError "unknown subcommand '$first' (choose from: install, uninstall, verify, doctor).")
    }
    $opts.Subcommand = $subLower

    # Expand -Option:Value or --option=value forms into separate tokens
    $rest = New-Object System.Collections.Generic.List[string]
    for ($i = 1; $i -lt $argList.Count; $i++) {
        $tok = $argList[$i]
        if ($tok -match '^(--?[A-Za-z][A-Za-z0-9-]*)[:=](.*)$') {
            $rest.Add($Matches[1])
            $rest.Add($Matches[2])
        } else {
            $rest.Add($tok)
        }
    }

    $idx = 0
    $count = $rest.Count

    switch ($opts.Subcommand) {
        'install' {
            while ($idx -lt $count) {
                $raw = $rest[$idx]
                $norm = Normalize-OptionToken $raw
                switch ($norm) {
                    '-h' { $opts.ShowHelp = $true; return $opts }
                    '-help' { $opts.ShowHelp = $true; return $opts }
                    '-?' { $opts.ShowHelp = $true; return $opts }
                    '-fromci' { $opts.FromCi = $true; $idx++ }
                    '-rebuildqt' { $opts.RebuildQt = $true; $idx++ }
                    '-clean' { $opts.Clean = $true; $idx++ }
                    '-dryrun' { $opts.DryRun = $true; $idx++ }
                    '-y' { $opts.Yes = $true; $idx++ }
                    '-yes' { $opts.Yes = $true; $idx++ }
                    '-msi' {
                        if (($idx + 1) -ge $count -or [string]::IsNullOrWhiteSpace($rest[$idx + 1])) {
                            return (Write-CliError '-Msi requires a value.')
                        }
                        $opts.Msi = $rest[$idx + 1]
                        $idx += 2
                    }
                    '-arch' {
                        if (($idx + 1) -ge $count -or [string]::IsNullOrWhiteSpace($rest[$idx + 1])) {
                            return (Write-CliError '-Arch requires a value.')
                        }
                        $opts.Arch = $rest[$idx + 1].ToLowerInvariant()
                        $idx += 2
                    }
                    '-branch' {
                        if (($idx + 1) -ge $count -or [string]::IsNullOrWhiteSpace($rest[$idx + 1])) {
                            return (Write-CliError '-Branch requires a value.')
                        }
                        $opts.Branch = $rest[$idx + 1]
                        $idx += 2
                    }
                    '-runid' {
                        if (($idx + 1) -ge $count -or [string]::IsNullOrWhiteSpace($rest[$idx + 1])) {
                            return (Write-CliError '-RunId requires a value.')
                        }
                        $opts.RunId = $rest[$idx + 1]
                        $idx += 2
                    }
                    '-artifact' {
                        if (($idx + 1) -ge $count -or [string]::IsNullOrWhiteSpace($rest[$idx + 1])) {
                            return (Write-CliError '-Artifact requires a value.')
                        }
                        $opts.Artifact = $rest[$idx + 1]
                        $idx += 2
                    }
                    default {
                        return (Write-CliError "unrecognized argument for install: $raw")
                    }
                }
            }

            if ($opts.FromCi -and (-not [string]::IsNullOrWhiteSpace($opts.Msi))) {
                return (Write-CliError '-FromCi cannot be combined with -Msi.')
            }

            if (-not [string]::IsNullOrWhiteSpace($opts.Arch)) {
                if (@('host', 'x64', 'arm64', 'universal') -notcontains $opts.Arch) {
                    return (Write-CliError "invalid -Arch value '$($opts.Arch)' (choose from: host, x64, arm64, universal).")
                }
            }

            $isLocalBuild = (-not $opts.FromCi) -and ([string]::IsNullOrWhiteSpace($opts.Msi))
            if (-not $isLocalBuild) {
                if (-not [string]::IsNullOrWhiteSpace($opts.Arch)) {
                    return (Write-CliError '-Arch can only be used with local build (without -FromCi or -Msi).')
                }
                if ($opts.RebuildQt) {
                    return (Write-CliError '-RebuildQt can only be used with local build (without -FromCi or -Msi).')
                }
            }

            if (-not $opts.FromCi) {
                if (-not [string]::IsNullOrWhiteSpace($opts.Branch)) {
                    return (Write-CliError '-Branch requires -FromCi.')
                }
                if (-not [string]::IsNullOrWhiteSpace($opts.RunId)) {
                    return (Write-CliError '-RunId requires -FromCi.')
                }
                if (-not [string]::IsNullOrWhiteSpace($opts.Artifact)) {
                    return (Write-CliError '-Artifact requires -FromCi.')
                }
            }

            if ($opts.FromCi -and (-not [string]::IsNullOrWhiteSpace($opts.Branch)) -and (-not [string]::IsNullOrWhiteSpace($opts.RunId))) {
                return (Write-CliError '-Branch cannot be combined with -RunId.')
            }

            if ((-not [string]::IsNullOrWhiteSpace($opts.RunId)) -and ($opts.RunId -notmatch '^[0-9]+$')) {
                return (Write-CliError '-RunId must be a numeric GitHub Actions run ID.')
            }
        }

        'uninstall' {
            while ($idx -lt $count) {
                $raw = $rest[$idx]
                $norm = Normalize-OptionToken $raw
                switch ($norm) {
                    '-h' { $opts.ShowHelp = $true; return $opts }
                    '-help' { $opts.ShowHelp = $true; return $opts }
                    '-?' { $opts.ShowHelp = $true; return $opts }
                    '-purgeuserdata' { $opts.PurgeUserData = $true; $idx++ }
                    '-dryrun' { $opts.DryRun = $true; $idx++ }
                    '-y' { $opts.Yes = $true; $idx++ }
                    '-yes' { $opts.Yes = $true; $idx++ }
                    default {
                        return (Write-CliError "unrecognized argument for uninstall: $raw")
                    }
                }
            }
        }

        'verify' {
            while ($idx -lt $count) {
                $raw = $rest[$idx]
                $norm = Normalize-OptionToken $raw
                switch ($norm) {
                    '-h' { $opts.ShowHelp = $true; return $opts }
                    '-help' { $opts.ShowHelp = $true; return $opts }
                    '-?' { $opts.ShowHelp = $true; return $opts }
                    default {
                        return (Write-CliError "unrecognized argument for verify: $raw")
                    }
                }
            }
        }

        'doctor' {
            while ($idx -lt $count) {
                $raw = $rest[$idx]
                $norm = Normalize-OptionToken $raw
                switch ($norm) {
                    '-h' { $opts.ShowHelp = $true; return $opts }
                    '-help' { $opts.ShowHelp = $true; return $opts }
                    '-?' { $opts.ShowHelp = $true; return $opts }
                    '-mode' {
                        if (($idx + 1) -ge $count -or [string]::IsNullOrWhiteSpace($rest[$idx + 1])) {
                            return (Write-CliError '-Mode requires a value.')
                        }
                        $opts.Mode = $rest[$idx + 1].ToLowerInvariant()
                        $idx += 2
                    }
                    default {
                        return (Write-CliError "unrecognized argument for doctor: $raw")
                    }
                }
            }
            if (@('all', 'build', 'ci') -notcontains $opts.Mode) {
                return (Write-CliError "invalid -Mode value '$($opts.Mode)' (choose from: all, build, ci).")
            }
        }
    }

    return $opts
}

function Invoke-MozcInstallMain {
    param([string[]]$Arguments = @())
    $parsed = Parse-MozcInstallArgs -Arguments $Arguments
    if (-not $parsed.Ok) {
        return [int]$parsed.ExitCode
    }
    if ($parsed.ShowHelp) {
        Show-MozcUsage -Subcommand $parsed.Subcommand
        return 0
    }

    switch ($parsed.Subcommand) {
        'doctor' { return (Invoke-CmdDoctor -Opts $parsed) }
        'verify' { return (Invoke-CmdVerify) }
        'uninstall' { return (Invoke-CmdUninstall -Opts $parsed) }
        'install' { return (Invoke-CmdInstall -Opts $parsed) }
        default {
            return (Write-StepFailure -Step 'cli' -Message "Unknown subcommand: $($parsed.Subcommand)")
        }
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    $exitCode = Invoke-MozcInstallMain -Arguments $CliArgs
    exit $exitCode
}
