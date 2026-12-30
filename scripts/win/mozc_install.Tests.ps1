# Unit tests for scripts/win/mozc_install.ps1
# Self-contained (no external Pester version dependency); runs on both
# Windows PowerShell 5.1 and PowerShell 7 (pwsh).

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:TestDir = Split-Path -Parent $PSCommandPath
$script:RepoRootReal = Split-Path -Parent (Split-Path -Parent $script:TestDir)
$script:TargetScript = Join-Path -Path $script:TestDir -ChildPath 'mozc_install.ps1'

. $script:TargetScript

$script:TestTmpBase = Join-Path -Path $script:RepoRootReal -ChildPath 'tmp'
if (-not (Test-Path -LiteralPath $script:TestTmpBase -PathType Container)) {
    [void](New-Item -ItemType Directory -Path $script:TestTmpBase -Force)
}
$script:TestSandbox = Join-Path -Path $script:TestTmpBase -ChildPath ('.mozc-win-install-test-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
[void](New-Item -ItemType Directory -Path $script:TestSandbox -Force)

$script:PassCount = 0
$script:FailCount = 0
$script:CurrentTest = ''
$script:TestFailed = $false

$script:CapturedOut = New-Object System.Collections.Generic.List[string]
$script:CapturedErr = New-Object System.Collections.Generic.List[string]
$script:CmdLog = New-Object System.Collections.Generic.List[hashtable]
$script:MsiLog = New-Object System.Collections.Generic.List[hashtable]

function Add-Failure {
    param([string]$Message)
    [Console]::Error.WriteLine("  FAIL [$($script:CurrentTest)]: $Message")
    $script:TestFailed = $true
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Label = '')
    if ($Expected -ne $Actual) {
        $prefix = if ($Label) { "$Label " } else { '' }
        Add-Failure "${prefix}(expected='$Expected', actual='$Actual')"
    }
}

function Assert-NotEqual {
    param($Unexpected, $Actual, [string]$Label = '')
    if ($Unexpected -eq $Actual) {
        $prefix = if ($Label) { "$Label " } else { '' }
        Add-Failure "${prefix}(did not expect '$Unexpected')"
    }
}

function Assert-Contains {
    param([string]$Needle, [string]$Haystack, [string]$Label = '')
    if ($null -eq $Haystack -or (-not $Haystack.Contains($Needle))) {
        $prefix = if ($Label) { "$Label " } else { "expected output to contain '$Needle' " }
        Add-Failure $prefix
    }
}

function Assert-NotContains {
    param([string]$Needle, [string]$Haystack, [string]$Label = '')
    if ($null -ne $Haystack -and $Haystack.Contains($Needle)) {
        $prefix = if ($Label) { "$Label " } else { "expected output NOT to contain '$Needle' " }
        Add-Failure $prefix
    }
}

function Assert-PathExists {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        Add-Failure "expected path to exist: $Path"
    }
}

function Assert-PathNotExists {
    param([string]$Path)
    if (Test-Path -LiteralPath $Path) {
        Add-Failure "expected path NOT to exist: $Path"
    }
}

function Reset-CapturedOutput {
    $script:CapturedOut.Clear()
    $script:CapturedErr.Clear()
}

function Get-CapturedOutText {
    return ($script:CapturedOut.ToArray() -join "`n")
}

function Get-CapturedErrText {
    return ($script:CapturedErr.ToArray() -join "`n")
}

function Setup-MockRuntime {
    param([string]$CaseDir)

    Initialize-MozcRuntimeDefaults
    $script:RepoRoot = Join-Path -Path $CaseDir -ChildPath 'repo'
    $script:UserHomeDir = Join-Path -Path $CaseDir -ChildPath 'home'
    [void](New-Item -ItemType Directory -Path (Join-Path -Path $script:RepoRoot -ChildPath 'src') -Force)
    [void](New-Item -ItemType Directory -Path $script:UserHomeDir -Force)

    Reset-CapturedOutput
    $script:CmdLog.Clear()
    $script:MsiLog.Clear()

    $script:MockEnv = @{}
    $script:MockCommands = @{
        python = 'C:\Python314\python.exe'
        dotnet = 'C:\Program Files\dotnet\dotnet.exe'
        bazelisk = 'C:\Tools\bazelisk.exe'
        gh = 'C:\Program Files\GitHub CLI\gh.exe'
    }
    $script:MockInstalledProducts = @()
    $script:MockConfirmRc = 0
    $script:MockMsiRc = 0
    $script:MockIsAdmin = $false
    $script:MockDevMode = $true
    $script:MockOsBuild = 26100
    $script:MockHostArch = 'x64'
    $script:MockIsWindows = $true
    $script:MockSdkVersions = @('10.0.26100.0')
    $script:MockVsWherePath = Join-Path -Path $CaseDir -ChildPath 'vswhere.exe'
    [System.IO.File]::WriteAllText($script:MockVsWherePath, 'stub')
    $script:MockVsInstallDir = Join-Path -Path $CaseDir -ChildPath 'VS2026'
    $vcvarsMock = Join-PathParts @($script:MockVsInstallDir, 'VC', 'Auxiliary', 'Build', 'vcvarsall.bat')
    [void](New-Item -ItemType Directory -Path (Split-Path -Parent $vcvarsMock) -Force)
    [System.IO.File]::WriteAllText($vcvarsMock, '@echo off')
    $script:MockAtl = @{
        Found = $true
        HasX64 = $true
        HasX86 = $true
        HasArm64 = $false
        Detail = 'MSVC 14.51.36231 (x64, x86)'
    }
    $script:MockPeArch = 'x64'
    $script:MockRegValues = @{}
    $script:MockRegKeys = @{}
    $script:MockService = $null
    $script:MockProcesses = @()
    $script:MockDefaultInstallDirs = @()

    $script:Runtime.IsWindows = { return $script:MockIsWindows }
    $script:Runtime.GetOsBuildNumber = { return $script:MockOsBuild }
    $script:Runtime.GetOsDisplayName = { return "Windows 11 (Build $($script:MockOsBuild))" }
    $script:Runtime.GetHostArch = { return $script:MockHostArch }
    $script:Runtime.IsAdministrator = { return $script:MockIsAdmin }
    $script:Runtime.GetDeveloperModeEnabled = { return $script:MockDevMode }
    $script:Runtime.FindCommand = {
        param([string]$Name)
        if ($script:MockCommands.ContainsKey($Name)) {
            return [string]$script:MockCommands[$Name]
        }
        return ''
    }
    $script:Runtime.GetVsWherePath = { return $script:MockVsWherePath }
    $script:Runtime.GetWindowsSdkVersions = { return @($script:MockSdkVersions) }
    $script:Runtime.GetAtlStatusForVcDir = { param([string]$VcDir) return $script:MockAtl }
    $script:Runtime.GetPeMachineArch = { param([string]$Path) return $script:MockPeArch }
    $script:Runtime.GetInstalledMozcProducts = { return @($script:MockInstalledProducts) }
    $script:Runtime.GetMozcServiceStatus = { return $script:MockService }
    $script:Runtime.GetRunningMozcProcesses = { return @($script:MockProcesses) }
    $script:Runtime.GetDefaultInstallDirs = { return @($script:MockDefaultInstallDirs) }
    $script:Runtime.GetRegistryValue = {
        param([string]$SubKey, [string]$ValueName, [string]$View)
        $k = "$View|$SubKey|$ValueName"
        if ($script:MockRegValues.ContainsKey($k)) {
            return $script:MockRegValues[$k]
        }
        return $null
    }
    $script:Runtime.TestRegistryKey = {
        param([string]$SubKey, [string]$View)
        $k = "$View|$SubKey"
        return ($script:MockRegKeys.ContainsKey($k) -and [bool]$script:MockRegKeys[$k])
    }
    $script:Runtime.GetEnv = {
        param([string]$Name)
        if ($script:MockEnv.ContainsKey($Name)) {
            return [string]$script:MockEnv[$Name]
        }
        return ''
    }
    $script:Runtime.Confirm = { param([string]$Prompt) return $script:MockConfirmRc }
    $script:Runtime.WriteOut = { param([string]$Text) $script:CapturedOut.Add($Text) }
    $script:Runtime.WriteErr = { param([string]$Text) $script:CapturedErr.Add($Text) }
    $script:Runtime.RunMsiExec = {
        param([string[]]$ArgumentList, [bool]$RequireElevation)
        $script:MsiLog.Add(@{
            Args = @($ArgumentList)
            RequireElevation = $RequireElevation
        })
        return @{ ExitCode = $script:MockMsiRc; StdOut = ''; StdErr = '' }
    }
    $script:Runtime.RunCommand = {
        param(
            [string]$FilePath,
            [string[]]$ArgumentList = @(),
            [string]$WorkingDirectory = '',
            [bool]$CaptureOutput = $false,
            [hashtable]$EnvOverrides = $null
        )
        $script:CmdLog.Add(@{
            FilePath = $FilePath
            Args = @($ArgumentList)
            WorkingDirectory = $WorkingDirectory
            EnvOverrides = $EnvOverrides
        })
        $joined = (@($FilePath) + @($ArgumentList)) -join ' '
        if ($FilePath -eq 'git' -and $ArgumentList.Length -ge 2 -and $ArgumentList[0] -eq 'rev-parse') {
            return @{ ExitCode = 0; StdOut = "feat/test`n"; StdErr = '' }
        }
        if ($FilePath -eq 'git' -and $ArgumentList.Length -ge 3 -and $ArgumentList[0] -eq 'remote' -and $ArgumentList[1] -eq 'get-url') {
            return @{ ExitCode = 0; StdOut = "https://github.com/llongmane584/mozc-custom-win.git`n"; StdErr = '' }
        }
        if ($FilePath -eq $script:MockVsWherePath) {
            if ($ArgumentList -contains '[18,19)') {
                $json = '[{"displayName":"Visual Studio Build Tools 2026","installationVersion":"18.9.2","installationPath":"' + ($script:MockVsInstallDir -replace '\\', '\\') + '"}]'
                return @{ ExitCode = 0; StdOut = $json; StdErr = '' }
            }
            return @{ ExitCode = 0; StdOut = '[]'; StdErr = '' }
        }
        if ($joined -like '*python*--version*') {
            return @{ ExitCode = 0; StdOut = 'Python 3.14.0'; StdErr = '' }
        }
        if ($joined -like '*dotnet*--version*') {
            return @{ ExitCode = 0; StdOut = '10.0.400'; StdErr = '' }
        }
        if ($joined -like '*gh*auth status*') {
            return @{ ExitCode = 0; StdOut = 'Logged in'; StdErr = '' }
        }
        return @{ ExitCode = 0; StdOut = ''; StdErr = '' }
    }
}

function Invoke-TestCase {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][scriptblock]$Body
    )
    $script:CurrentTest = $Name
    $script:TestFailed = $false
    $caseDir = Join-Path -Path $script:TestSandbox -ChildPath ('case-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    [void](New-Item -ItemType Directory -Path $caseDir -Force)
    try {
        Setup-MockRuntime -CaseDir $caseDir
        & $Body $caseDir
    } catch {
        Add-Failure "Unhandled exception: $($_.Exception.Message)"
    } finally {
        if (Test-Path -LiteralPath $caseDir) {
            Remove-Item -LiteralPath $caseDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    if (-not $script:TestFailed) {
        $script:PassCount++
        [Console]::Out.WriteLine("[PASS] $Name")
    } else {
        $script:FailCount++
        [Console]::Out.WriteLine("[FAIL] $Name")
    }
}

function Write-FakePeFile {
    param(
        [string]$Path,
        [UInt16]$Machine
    )
    $bytes = New-Object byte[] 128
    # 'MZ'
    $bytes[0] = 0x4D
    $bytes[1] = 0x5A
    # e_lfanew = 0x40
    $bytes[0x3C] = 0x40
    # 'PE\0\0'
    $bytes[0x40] = 0x50
    $bytes[0x41] = 0x45
    $bytes[0x42] = 0x00
    $bytes[0x43] = 0x00
    # Machine (little endian)
    $bytes[0x44] = [byte]($Machine -band 0xFF)
    $bytes[0x45] = [byte](($Machine -shr 8) -band 0xFF)
    [System.IO.File]::WriteAllBytes($Path, $bytes)
}

try {
    # --- 1. Argument parsing tests ---

    Invoke-TestCase 'test_install_defaults_to_local_build' {
        $r = Parse-MozcInstallArgs -Arguments @('install')
        Assert-Equal $true $r.Ok
        Assert-Equal 'install' $r.Subcommand
        Assert-Equal $false $r.FromCi
        Assert-Equal '' $r.Msi
        Assert-Equal '' $r.Arch
        Assert-Equal $false $r.RebuildQt
        Assert-Equal $false $r.Clean
        Assert-Equal $false $r.DryRun
        Assert-Equal $false $r.Yes
    }

    Invoke-TestCase 'test_mutually_exclusive_sources' {
        $r = Parse-MozcInstallArgs -Arguments @('install', '-FromCi', '-Msi', 'Mozc64.msi')
        Assert-Equal $false $r.Ok
        Assert-Equal 2 $r.ExitCode
        Assert-Contains '-FromCi cannot be combined with -Msi' (Get-CapturedErrText)
    }

    Invoke-TestCase 'test_local_build_options_rejected_with_from_ci_and_msi' {
        $r1 = Parse-MozcInstallArgs -Arguments @('install', '-FromCi', '-Arch', 'x64')
        Assert-Equal $false $r1.Ok
        $r2 = Parse-MozcInstallArgs -Arguments @('install', '-FromCi', '-RebuildQt')
        Assert-Equal $false $r2.Ok
        $r3 = Parse-MozcInstallArgs -Arguments @('install', '-Msi', 'Mozc64.msi', '-Arch', 'x64')
        Assert-Equal $false $r3.Ok
        $r4 = Parse-MozcInstallArgs -Arguments @('install', '-Msi', 'Mozc64.msi', '-RebuildQt')
        Assert-Equal $false $r4.Ok
    }

    Invoke-TestCase 'test_ci_options_rejected_without_from_ci' {
        $r1 = Parse-MozcInstallArgs -Arguments @('install', '-Branch', 'main')
        Assert-Equal $false $r1.Ok
        $r2 = Parse-MozcInstallArgs -Arguments @('install', '-RunId', '12345')
        Assert-Equal $false $r2.Ok
        $r3 = Parse-MozcInstallArgs -Arguments @('install', '-Artifact', 'Mozc64_x64.msi')
        Assert-Equal $false $r3.Ok
    }

    Invoke-TestCase 'test_branch_and_run_id_rejected_together' {
        $r = Parse-MozcInstallArgs -Arguments @('install', '-FromCi', '-Branch', 'main', '-RunId', '12345')
        Assert-Equal $false $r.Ok
    }

    Invoke-TestCase 'test_non_numeric_run_id_rejected' {
        $r = Parse-MozcInstallArgs -Arguments @('install', '-FromCi', '-RunId', 'abc123')
        Assert-Equal $false $r.Ok
    }

    Invoke-TestCase 'test_invalid_subcommand_and_options_rejected' {
        Assert-Equal $false (Parse-MozcInstallArgs -Arguments @()).Ok
        Assert-Equal $false (Parse-MozcInstallArgs -Arguments @('bogus')).Ok
        Assert-Equal $false (Parse-MozcInstallArgs -Arguments @('install', '-Arch', 'mips')).Ok
        Assert-Equal $false (Parse-MozcInstallArgs -Arguments @('doctor', '-Mode', 'invalid')).Ok
        Assert-Equal $false (Parse-MozcInstallArgs -Arguments @('verify', '-Unknown')).Ok
        Assert-Equal $false (Parse-MozcInstallArgs -Arguments @('uninstall', '-Unknown')).Ok
    }

    Invoke-TestCase 'test_option_aliases_and_colon_syntax' {
        $r1 = Parse-MozcInstallArgs -Arguments @('doctor', '-Mode:ci')
        Assert-Equal $true $r1.Ok
        Assert-Equal 'ci' $r1.Mode

        $r2 = Parse-MozcInstallArgs -Arguments @('install', '--from-ci', '--run-id=98765', '--dry-run', '-y')
        Assert-Equal $true $r2.Ok
        Assert-Equal $true $r2.FromCi
        Assert-Equal '98765' $r2.RunId
        Assert-Equal $true $r2.DryRun
        Assert-Equal $true $r2.Yes

        $rc = Invoke-MozcInstallMain -Arguments @('install', '-Help')
        Assert-Equal 0 $rc
        Assert-Contains 'Usage: mozc_install.ps1 install' (Get-CapturedOutText)
    }

    # --- 2. Architecture resolution tests ---

    Invoke-TestCase 'test_arch_resolution' {
        $rHostX64 = Resolve-TargetArch -ArchArg 'host' -HostArch 'x64'
        Assert-Equal $true $rHostX64.Ok
        Assert-Equal 'x64' $rHostX64.QtTargetArch
        Assert-Equal $false $rHostX64.QtExplicitFlag
        Assert-Equal 0 $rHostX64.BazelExtraFlags.Count

        $rHostArm = Resolve-TargetArch -ArchArg 'host' -HostArch 'arm64'
        Assert-Equal $true $rHostArm.Ok
        Assert-Equal 'arm64' $rHostArm.QtTargetArch
        Assert-Contains 'prefer_prebuilt_protoc=false' ($rHostArm.BazelExtraFlags -join ' ')

        $rX64 = Resolve-TargetArch -ArchArg 'x64' -HostArch 'x64'
        Assert-Equal $true $rX64.Ok
        Assert-Equal $true $rX64.QtExplicitFlag
        Assert-Contains '--platforms=//:windows-x86_64' ($rX64.BazelExtraFlags -join ' ')

        $rArm = Resolve-TargetArch -ArchArg 'arm64' -HostArch 'x64'
        Assert-Equal $true $rArm.Ok
        Assert-Equal 'arm64' $rArm.QtTargetArch
        Assert-Contains '--platforms=//:windows-arm64' ($rArm.BazelExtraFlags -join ' ')

        $rUniv = Resolve-TargetArch -ArchArg 'universal' -HostArch 'x64'
        Assert-Equal $true $rUniv.Ok
        Assert-Equal 'x64' $rUniv.QtTargetArch
        Assert-Contains '--platforms=//:windows-x86_64' ($rUniv.BazelExtraFlags -join ' ')
        Assert-Contains 'win_universal_installer' ($rUniv.BazelExtraFlags -join ' ')
    }

    # --- 3. CI artifact selection tests ---

    Invoke-TestCase 'test_ci_artifact_selection' {
        $s1 = Select-CiArtifact -HostArch 'x64' -RequestedArtifact '' -AvailableArtifacts @('Mozc64_universal.msi', 'Mozc64_x64.msi', 'Mozc64_arm64.msi')
        Assert-Equal $true $s1.Ok
        Assert-Equal 'Mozc64_x64.msi' $s1.Artifact

        $s2 = Select-CiArtifact -HostArch 'arm64' -RequestedArtifact '' -AvailableArtifacts @('Mozc64_universal.msi', 'Mozc64_arm64.msi')
        Assert-Equal $true $s2.Ok
        Assert-Equal 'Mozc64_arm64.msi' $s2.Artifact

        $s3 = Select-CiArtifact -HostArch 'x64' -RequestedArtifact '' -AvailableArtifacts @('Mozc64_universal.msi', 'test-logs-Windows-X64')
        Assert-Equal $true $s3.Ok
        Assert-Equal 'Mozc64_universal.msi' $s3.Artifact

        $s4 = Select-CiArtifact -HostArch 'x64' -RequestedArtifact 'Custom.msi' -AvailableArtifacts @('Custom.msi')
        Assert-Equal $true $s4.Ok
        Assert-Equal 'Custom.msi' $s4.Artifact

        $s5 = Select-CiArtifact -HostArch 'x64' -RequestedArtifact '' -AvailableArtifacts @('test-logs-Windows-X64')
        Assert-Equal $false $s5.Ok
        Assert-Contains "Step 'ci-artifact' failed" (Get-CapturedErrText)

        Reset-CapturedOutput
        $s6 = Select-CiArtifact -HostArch 'x64' -RequestedArtifact 'Missing.msi' -AvailableArtifacts @('Mozc64_x64.msi')
        Assert-Equal $false $s6.Ok
        Assert-Contains 'Missing.msi' (Get-CapturedErrText)
    }

    # --- 4. Helper & PE header tests ---

    Invoke-TestCase 'test_msi_guid_packing_roundtrip_and_remote_url_parse' {
        $packed = Convert-GuidToMsiPackedGuid -GuidString $script:MOZC_UPGRADE_CODE
        Assert-Equal 32 $packed.Length
        $unpacked = Convert-MsiPackedGuidToGuid -Packed $packed
        Assert-Equal $script:MOZC_UPGRADE_CODE $unpacked

        Assert-Equal 'llongmane584/mozc-custom-win' (Parse-GitHubRepoFromRemoteUrl 'https://github.com/llongmane584/mozc-custom-win.git')
        Assert-Equal 'llongmane584/mozc-custom-win' (Parse-GitHubRepoFromRemoteUrl 'git@github.com:llongmane584/mozc-custom-win.git')
        Assert-Equal '' (Parse-GitHubRepoFromRemoteUrl 'C:\local\repo')
    }

    Invoke-TestCase 'test_pe_machine_arch_reader' {
        param([string]$CaseDir)
        $fX64 = Join-Path -Path $CaseDir -ChildPath 'x64.dll'
        $fArm64 = Join-Path -Path $CaseDir -ChildPath 'arm64.dll'
        $fX86 = Join-Path -Path $CaseDir -ChildPath 'x86.dll'
        $fBad = Join-Path -Path $CaseDir -ChildPath 'bad.dll'

        Write-FakePeFile -Path $fX64 -Machine 0x8664
        Write-FakePeFile -Path $fArm64 -Machine 0xAA64
        Write-FakePeFile -Path $fX86 -Machine 0x014C
        [System.IO.File]::WriteAllText($fBad, 'not a pe file')

        Assert-Equal 'x64' (Read-PeMachineArchFromFile -Path $fX64)
        Assert-Equal 'arm64' (Read-PeMachineArchFromFile -Path $fArm64)
        Assert-Equal 'x86' (Read-PeMachineArchFromFile -Path $fX86)
        Assert-Equal 'unknown' (Read-PeMachineArchFromFile -Path $fBad)
        Assert-Equal 'missing' (Read-PeMachineArchFromFile -Path (Join-Path -Path $CaseDir -ChildPath 'nope.dll'))
    }

    # --- 5. Qt reuse tests ---

    Invoke-TestCase 'test_qt_reuse_and_rebuild_logic' {
        param([string]$CaseDir)
        $srcDir = Join-Path -Path $script:RepoRoot -ChildPath 'src'
        $extQt = Join-Path -Path $CaseDir -ChildPath 'external_qt'
        [void](New-Item -ItemType Directory -Path $extQt -Force)

        # MOZC_QT_PATH skips build
        $script:MockEnv['MOZC_QT_PATH'] = $extQt
        $d1 = Test-ShouldSkipQtBuild -SrcDir $srcDir -RebuildQt $false -RequiredQtArch 'x64'
        Assert-Equal $true $d1.Ok
        Assert-Equal $true $d1.Skip
        Assert-Contains 'MOZC_QT_PATH' $d1.Reason

        # MOZC_QT_PATH + -RebuildQt fails
        $d2 = Test-ShouldSkipQtBuild -SrcDir $srcDir -RebuildQt $true -RequiredQtArch 'x64'
        Assert-Equal $false $d2.Ok
        Assert-Contains '-RebuildQt' (Get-CapturedErrText)
        $script:MockEnv.Remove('MOZC_QT_PATH')

        # Existing Qt matching arch skips
        $qtCore = Join-PathParts @($srcDir, 'third_party', 'qt', 'bin', 'Qt6Core.dll')
        [void](New-Item -ItemType Directory -Path (Split-Path -Parent $qtCore) -Force)
        [System.IO.File]::WriteAllText($qtCore, 'stub')
        $script:MockPeArch = 'x64'
        $d3 = Test-ShouldSkipQtBuild -SrcDir $srcDir -RebuildQt $false -RequiredQtArch 'x64'
        Assert-Equal $true $d3.Ok
        Assert-Equal $true $d3.Skip

        # Existing Qt mismatched arch rebuilds
        $d4 = Test-ShouldSkipQtBuild -SrcDir $srcDir -RebuildQt $false -RequiredQtArch 'arm64'
        Assert-Equal $true $d4.Ok
        Assert-Equal $false $d4.Skip
        Assert-Contains 'arm64' $d4.Reason

        # -RebuildQt forces build
        $d5 = Test-ShouldSkipQtBuild -SrcDir $srcDir -RebuildQt $true -RequiredQtArch 'x64'
        Assert-Equal $true $d5.Ok
        Assert-Equal $false $d5.Skip
    }

    # --- 6. Guard & fail-fast tests ---

    Invoke-TestCase 'test_platform_and_os_version_guards' {
        $script:MockIsWindows = $false
        $rc1 = Invoke-MozcInstallMain -Arguments @('doctor')
        Assert-NotEqual 0 $rc1
        Assert-Contains 'Unsupported platform' (Get-CapturedErrText)

        Reset-CapturedOutput
        $script:MockIsWindows = $true
        $script:MockOsBuild = 17134
        $rc2 = Invoke-MozcInstallMain -Arguments @('doctor')
        Assert-NotEqual 0 $rc2
        Assert-Contains '17134' (Get-CapturedErrText)

        Reset-CapturedOutput
        $script:MockOsBuild = 26100
        $script:MockHostArch = 'x86'
        $rc3 = Invoke-MozcInstallMain -Arguments @('doctor')
        Assert-NotEqual 0 $rc3
        Assert-Contains 'x86' (Get-CapturedErrText)
    }

    Invoke-TestCase 'test_command_failure_exits_early' {
        $baseRun = $script:Runtime.RunCommand
        $script:Runtime.RunCommand = {
            param($FilePath, $ArgumentList, $WorkingDirectory, $CaptureOutput, $EnvOverrides)
            if (($ArgumentList -join ' ') -like '*update_deps.py*') {
                $script:CmdLog.Add(@{ FilePath = $FilePath; Args = @($ArgumentList); WorkingDirectory = $WorkingDirectory; EnvOverrides = $EnvOverrides })
                return @{ ExitCode = 42; StdOut = ''; StdErr = 'network unreachable' }
            }
            return (& $baseRun $FilePath $ArgumentList $WorkingDirectory $CaptureOutput $EnvOverrides)
        }

        $rc = Invoke-MozcInstallMain -Arguments @('install')
        Assert-Equal 42 $rc
        Assert-Contains 'update-deps' (Get-CapturedErrText)
        Assert-Contains 'network unreachable' (Get-CapturedErrText)
        $allLogged = ($script:CmdLog | ForEach-Object { ($_.FilePath + ' ' + ($_.Args -join ' ')) }) -join "`n"
        Assert-NotContains 'build_qt.py' $allLogged
        Assert-NotContains 'bazelisk' $allLogged
    }

    # --- 7. Local build env clearing & DryRun tests ---

    Invoke-TestCase 'test_local_build_clears_android_env_vars' {
        $baseRun = $script:Runtime.RunCommand
        $script:Runtime.RunCommand = {
            param($FilePath, $ArgumentList, $WorkingDirectory, $CaptureOutput, $EnvOverrides)
            $res = & $baseRun $FilePath $ArgumentList $WorkingDirectory $CaptureOutput $EnvOverrides
            if ($FilePath -eq 'bazelisk' -and $ArgumentList[0] -eq 'build') {
                $msiOut = Join-PathParts @($script:RepoRoot, 'src', 'bazel-bin', 'win32', 'installer', 'Mozc64.msi')
                [void](New-Item -ItemType Directory -Path (Split-Path -Parent $msiOut) -Force)
                [System.IO.File]::WriteAllText($msiOut, 'msi')
            }
            return $res
        }

        $acq = Acquire-MsiLocalBuild -ArchArg 'host' -RebuildQt $false -HostArch 'x64'
        Assert-Equal $true $acq.Ok

        $bazelCalls = @($script:CmdLog | Where-Object { $_.FilePath -eq 'bazelisk' })
        Assert-Equal 1 $bazelCalls.Count
        $envMap = $bazelCalls[0].EnvOverrides
        Assert-Equal '' $envMap['ANDROID_HOME']
        Assert-Equal '' $envMap['ANDROID_SDK_ROOT']
        Assert-Equal '' $envMap['ANDROID_NDK_HOME']
    }

    Invoke-TestCase 'test_install_local_build_dry_run_commands' {
        $script:MockInstalledProducts = @(
            @{ ProductCode = '{11111111-1111-1111-1111-111111111111}'; DisplayName = 'Mozc'; DisplayVersion = '2.31.0'; InstallLocation = '' }
        )

        $rc = Invoke-MozcInstallMain -Arguments @('install', '-Clean', '-DryRun')
        Assert-Equal 0 $rc "dry-run failed: $(Get-CapturedErrText)"
        $out = Get-CapturedOutText

        Assert-Contains 'python build_tools/update_deps.py' $out
        Assert-Contains 'python build_tools/build_qt.py --release --confirm_license' $out
        Assert-Contains 'ANDROID_HOME=""' $out
        Assert-Contains 'ANDROID_SDK_ROOT=""' $out
        Assert-Contains 'ANDROID_NDK_HOME=""' $out
        Assert-Contains 'bazelisk build package --config release_build' $out
        Assert-Contains 'msiexec.exe /x "{11111111-1111-1111-1111-111111111111}" /qb /norestart' $out
        Assert-Contains 'msiexec.exe /i' $out
        Assert-Contains 'Mozc64.msi /qb /norestart' $out
        Assert-Contains 'Verify TSF COM server' $out
    }

    # --- 8. CI acquisition & cleanup tests ---

    Invoke-TestCase 'test_install_from_ci_dry_run_commands' {
        $rc = Invoke-MozcInstallMain -Arguments @('install', '-FromCi', '-DryRun')
        Assert-Equal 0 $rc "ci dry-run failed: $(Get-CapturedErrText)"
        $out = Get-CapturedOutText

        Assert-Contains 'gh auth status' $out
        Assert-Contains 'gh run list -R llongmane584/mozc-custom-win --workflow windows.yaml --branch feat/test --status success --limit 1' $out
        Assert-Contains 'gh run download "<run_id>"' $out
        Assert-Contains 'tmp\win-install-<run_id>' $out
        Assert-Contains 'msiexec.exe /i' $out
        Assert-Contains 'Remove-Item -LiteralPath' $out
    }

    Invoke-TestCase 'test_ci_no_successful_run_suggests_manual_dispatch' {
        $baseRun = $script:Runtime.RunCommand
        $script:Runtime.RunCommand = {
            param($FilePath, $ArgumentList, $WorkingDirectory, $CaptureOutput, $EnvOverrides)
            if ($FilePath -eq 'gh' -and $ArgumentList.Length -ge 2 -and $ArgumentList[0] -eq 'run' -and $ArgumentList[1] -eq 'list') {
                return @{ ExitCode = 0; StdOut = '[]'; StdErr = '' }
            }
            return (& $baseRun $FilePath $ArgumentList $WorkingDirectory $CaptureOutput $EnvOverrides)
        }

        $rc = Invoke-MozcInstallMain -Arguments @('install', '-FromCi', '-Branch', 'feat/test')
        Assert-Equal 1 $rc
        Assert-Contains 'gh workflow run windows.yaml --ref feat/test' (Get-CapturedErrText)
    }

    Invoke-TestCase 'test_ci_tmp_dir_cleaned_up_on_install_failure' {
        $expectedDir = Join-PathParts @($script:RepoRoot, 'tmp', 'win-install-99999')
        $baseRun = $script:Runtime.RunCommand
        $script:Runtime.RunCommand = {
            param($FilePath, $ArgumentList, $WorkingDirectory, $CaptureOutput, $EnvOverrides)
            if ($FilePath -eq 'gh' -and $ArgumentList.Length -ge 1 -and $ArgumentList[0] -eq 'api') {
                return @{ ExitCode = 0; StdOut = '{"artifacts":[{"name":"Mozc64_x64.msi","expired":false}]}'; StdErr = '' }
            }
            if ($FilePath -eq 'gh' -and $ArgumentList.Length -ge 2 -and $ArgumentList[0] -eq 'run' -and $ArgumentList[1] -eq 'download') {
                $dest = ''
                for ($i = 0; $i -lt $ArgumentList.Length; $i++) {
                    if ($ArgumentList[$i] -eq '-D' -and ($i + 1) -lt $ArgumentList.Length) {
                        $dest = $ArgumentList[$i + 1]
                        break
                    }
                }
                [void](New-Item -ItemType Directory -Path $dest -Force)
                [System.IO.File]::WriteAllText((Join-Path -Path $dest -ChildPath 'Mozc64.msi'), 'msi')
                return @{ ExitCode = 0; StdOut = ''; StdErr = '' }
            }
            return (& $baseRun $FilePath $ArgumentList $WorkingDirectory $CaptureOutput $EnvOverrides)
        }
        $script:MockMsiRc = 1603

        $rc = Invoke-MozcInstallMain -Arguments @('install', '-FromCi', '-RunId', '99999')
        Assert-Equal 1603 $rc
        Assert-Contains 'msi-install' (Get-CapturedErrText)
        Assert-PathNotExists $expectedDir
    }

    # --- 9. Local MSI validation & reboot code 3010 ---

    Invoke-TestCase 'test_msi_validation_and_reboot_required_success' {
        param([string]$CaseDir)
        $badExt = Join-Path -Path $CaseDir -ChildPath 'Mozc64.exe'
        [System.IO.File]::WriteAllText($badExt, 'exe')
        $r1 = Acquire-MsiLocalFile -MsiArg $badExt
        Assert-Equal $false $r1.Ok
        Assert-Contains "Step 'msi-validate' failed" (Get-CapturedErrText)

        Reset-CapturedOutput
        $missing = Join-Path -Path $CaseDir -ChildPath 'missing.msi'
        $r2 = Acquire-MsiLocalFile -MsiArg $missing
        Assert-Equal $false $r2.Ok

        Reset-CapturedOutput
        $good = Join-Path -Path $CaseDir -ChildPath 'Mozc64.msi'
        [System.IO.File]::WriteAllText($good, 'msi')
        $script:MockMsiRc = 3010
        $stepRes = Invoke-MsiExecStep -Step 'msi-install' -ArgumentList @('/i', $good, '/qb', '/norestart')
        Assert-Equal $true $stepRes.Ok
        Assert-Equal $true $stepRes.RebootRecommended
        Assert-Contains '3010' (Get-CapturedOutText)

        # Relative -Msi path must resolve against PowerShell's current location ($PWD),
        # even when [System.Environment]::CurrentDirectory differs (e.g. after Set-Location).
        Reset-CapturedOutput
        $subDir = Join-Path -Path $CaseDir -ChildPath 'sub'
        [void](New-Item -ItemType Directory -Path $subDir -Force)
        $relTarget = Join-Path -Path $subDir -ChildPath 'Mozc64.msi'
        [System.IO.File]::WriteAllText($relTarget, 'msi')
        Push-Location -LiteralPath $CaseDir
        try {
            $rRel = Acquire-MsiLocalFile -MsiArg '.\sub\Mozc64.msi'
            Assert-Equal $true $rRel.Ok "relative path failed: $(Get-CapturedErrText)"
            Assert-Equal $relTarget $rRel.MsiPath
        } finally {
            Pop-Location
        }

        # MSI path traversed through an NTFS junction (like Bazel's src/bazel-bin)
        # must resolve to the underlying real path so msiexec.exe can open it.
        Reset-CapturedOutput
        $realBinDir = Join-Path -Path $CaseDir -ChildPath 'real-bin'
        $realInstallerDir = Join-PathParts @($realBinDir, 'win32', 'installer')
        [void](New-Item -ItemType Directory -Path $realInstallerDir -Force)
        $realMsi = Join-Path -Path $realInstallerDir -ChildPath 'Mozc64.msi'
        [System.IO.File]::WriteAllText($realMsi, 'msi')
        $junctionDir = Join-Path -Path $CaseDir -ChildPath 'bazel-bin-junction'
        $junctionCreated = $false
        try {
            $null = New-Item -ItemType Junction -Path $junctionDir -Target $realBinDir -ErrorAction Stop
            $junctionCreated = $true
        } catch {
            $junctionCreated = $false
        }
        if ($junctionCreated -and (Test-Path -LiteralPath $junctionDir -PathType Container)) {
            try {
                $viaJunction = Join-PathParts @($junctionDir, 'win32', 'installer', 'Mozc64.msi')
                $rJunc = Acquire-MsiLocalFile -MsiArg $viaJunction
                Assert-Equal $true $rJunc.Ok "junction path failed: $(Get-CapturedErrText)"
                Assert-Equal $realMsi $rJunc.MsiPath
            } finally {
                # Remove the junction itself (without recursing) for Windows PowerShell 5.1 compatibility.
                [System.IO.Directory]::Delete($junctionDir)
            }
        }
    }

    # --- 10. Verify tests ---

    Invoke-TestCase 'test_verify_success_and_failure' {
        param([string]$CaseDir)
        $installDir = Join-Path -Path $CaseDir -ChildPath 'MozcInstalled'
        [void](New-Item -ItemType Directory -Path $installDir -Force)
        foreach ($bin in @('mozc_server.exe', 'mozc_renderer.exe', 'mozc_broker.exe', 'mozc_tool.exe', 'mozc_cache_service.exe', 'mozc_tip32.dll', 'mozc_tip64.dll')) {
            [System.IO.File]::WriteAllText((Join-Path -Path $installDir -ChildPath $bin), 'bin')
        }

        $clsidKey = "SOFTWARE\Classes\CLSID\$($script:MOZC_TSF_CLSID)\InProcServer32"
        $profileKey = "SOFTWARE\Microsoft\CTF\TIP\$($script:MOZC_TSF_CLSID)\LanguageProfile\$($script:MOZC_TSF_LANGID_KEY)\$($script:MOZC_TSF_PROFILE_GUID)"
        $script:MockInstalledProducts = @(
            @{ ProductCode = '{22222222-2222-2222-2222-222222222222}'; DisplayName = 'Mozc'; DisplayVersion = '2.31.5900.100'; InstallLocation = $installDir }
        )
        $script:MockRegValues["Registry64|$clsidKey|"] = (Join-Path -Path $installDir -ChildPath 'mozc_tip64.dll')
        $script:MockRegValues["Registry32|$clsidKey|"] = (Join-Path -Path $installDir -ChildPath 'mozc_tip32.dll')
        $script:MockRegKeys["Registry64|$profileKey"] = $true
        $script:MockService = @{ Name = 'MozcCacheService'; Status = 'Running' }
        $script:Runtime.GetFileVersion = { param([string]$Path) return '2.31.5900.100' }

        $rcOk = Invoke-MozcInstallMain -Arguments @('verify')
        Assert-Equal 0 $rcOk "verify failed: $(Get-CapturedErrText)"
        Assert-Contains 'All Mozc installation checks passed' (Get-CapturedOutText)

        # Remove TSF profile & service -> verify should fail
        Reset-CapturedOutput
        $script:MockRegKeys.Clear()
        $script:MockService = $null
        $rcFail = Invoke-MozcInstallMain -Arguments @('verify')
        Assert-NotEqual 0 $rcFail
        Assert-Contains 'TSF LanguageProfile key missing' (Get-CapturedErrText)
        Assert-Contains 'MozcCacheService' (Get-CapturedErrText)
    }

    # --- 11. Uninstall tests ---

    Invoke-TestCase 'test_uninstall_dry_run_preserves_user_data' {
        $userDataDir = Join-PathParts @($script:UserHomeDir, 'AppData', 'LocalLow', 'Mozc')
        [void](New-Item -ItemType Directory -Path $userDataDir -Force)
        $script:MockInstalledProducts = @(
            @{ ProductCode = '{33333333-3333-3333-3333-333333333333}'; DisplayName = 'Mozc'; DisplayVersion = '2.31.0'; InstallLocation = '' }
        )

        $rc = Invoke-MozcInstallMain -Arguments @('uninstall', '-DryRun')
        Assert-Equal 0 $rc
        $out = Get-CapturedOutText
        Assert-Contains 'msiexec.exe /x "{33333333-3333-3333-3333-333333333333}" /qb /norestart' $out
        Assert-Contains 'User data was preserved' $out
        Assert-PathExists $userDataDir
    }

    Invoke-TestCase 'test_uninstall_purge_user_data_dry_run_confirm_and_yes' {
        $userDataDir = Join-PathParts @($script:UserHomeDir, 'AppData', 'LocalLow', 'Mozc')
        [void](New-Item -ItemType Directory -Path $userDataDir -Force)

        # DryRun keeps directory
        $rcDry = Invoke-MozcInstallMain -Arguments @('uninstall', '-PurgeUserData', '-DryRun')
        Assert-Equal 0 $rcDry
        Assert-Contains 'Remove-Item -LiteralPath' (Get-CapturedOutText)
        Assert-PathExists $userDataDir

        # Non-interactive confirmation returns error
        Reset-CapturedOutput
        $script:MockConfirmRc = 2
        $rcNoTty = Invoke-MozcInstallMain -Arguments @('uninstall', '-PurgeUserData')
        Assert-NotEqual 0 $rcNoTty
        Assert-Contains '-Yes' (Get-CapturedErrText)
        Assert-PathExists $userDataDir

        # Declined confirmation keeps directory
        Reset-CapturedOutput
        $script:MockConfirmRc = 1
        $rcDecline = Invoke-MozcInstallMain -Arguments @('uninstall', '-PurgeUserData')
        Assert-Equal 0 $rcDecline
        Assert-PathExists $userDataDir

        # -Yes removes directory without prompt
        Reset-CapturedOutput
        $script:MockConfirmRc = 2
        $rcYes = Invoke-MozcInstallMain -Arguments @('uninstall', '-PurgeUserData', '-Yes')
        Assert-Equal 0 $rcYes
        Assert-PathNotExists $userDataDir
    }

    # --- 12. Doctor tests ---

    Invoke-TestCase 'test_doctor_build_and_ci_modes' {
        # Build mode passes when all build tools exist (even without gh)
        $script:MockCommands['gh'] = ''
        $rcBuild = Invoke-MozcInstallMain -Arguments @('doctor', '-Mode', 'build')
        Assert-Equal 0 $rcBuild "doctor build failed: $(Get-CapturedOutText) $(Get-CapturedErrText)"
        $outBuild = Get-CapturedOutText
        Assert-Contains '[OK] Developer Mode: enabled' $outBuild
        Assert-Contains '[OK] Visual Studio:' $outBuild
        Assert-Contains '[OK] C++ ATL:' $outBuild
        Assert-Contains '[OK] Windows SDK:' $outBuild
        Assert-Contains '[OK] python: Python 3.14.0' $outBuild
        Assert-Contains '[OK] dotnet: 10.0.400' $outBuild
        Assert-Contains '[OK] bazelisk:' $outBuild
        Assert-NotContains 'gh auth' $outBuild

        # CI mode fails when gh is missing
        Reset-CapturedOutput
        $rcCiFail = Invoke-MozcInstallMain -Arguments @('doctor', '-Mode', 'ci')
        Assert-Equal 1 $rcCiFail
        Assert-Contains '[NG] gh:' (Get-CapturedOutText)

        # CI mode passes when gh is present and authenticated
        Reset-CapturedOutput
        $script:MockCommands['gh'] = 'C:\Program Files\GitHub CLI\gh.exe'
        $rcCiOk = Invoke-MozcInstallMain -Arguments @('doctor', '-Mode', 'ci')
        Assert-Equal 0 $rcCiOk
        Assert-Contains '[OK] gh:' (Get-CapturedOutText)
        Assert-Contains '[OK] gh auth: authenticated' (Get-CapturedOutText)

        # Build mode reports missing Developer Mode / ATL / bazelisk
        Reset-CapturedOutput
        $script:MockDevMode = $false
        $script:MockAtl = @{ Found = $false; HasX64 = $false; HasX86 = $false; HasArm64 = $false; Detail = 'atlmfc not found' }
        $script:MockCommands['bazelisk'] = ''
        $rcBuildFail = Invoke-MozcInstallMain -Arguments @('doctor', '-Mode', 'build')
        Assert-Equal 1 $rcBuildFail
        $outFail = Get-CapturedOutText
        Assert-Contains '[NG] Developer Mode:' $outFail
        Assert-Contains '[NG] C++ ATL:' $outFail
        Assert-Contains '[NG] bazelisk:' $outFail
        Assert-Contains 'Remediation:' $outFail
    }
} finally {
    if (Test-Path -LiteralPath $script:TestSandbox) {
        Remove-Item -LiteralPath $script:TestSandbox -Recurse -Force -ErrorAction SilentlyContinue
    }
}

[Console]::Out.WriteLine('')
[Console]::Out.WriteLine("Test summary: $($script:PassCount) passed, $($script:FailCount) failed.")
if ($script:FailCount -gt 0) {
    exit 1
}
exit 0
