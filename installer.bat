@echo off
setlocal EnableExtensions DisableDelayedExpansion
title AI Town Installer
set "AITOWN_FORGE_SELF=%~f0"
set "AITOWN_TEMP=%PUBLIC%\AITownForge\Temp"
if not defined PUBLIC set "AITOWN_TEMP=%SystemDrive%\Users\Public\AITownForge\Temp"
echo "%AITOWN_TEMP%" | findstr /I /C:"\OneDrive" >nul && set "AITOWN_TEMP=%SystemDrive%\AITownForge\Temp"
if not exist "%AITOWN_TEMP%" mkdir "%AITOWN_TEMP%" >nul 2>&1
if not exist "%AITOWN_TEMP%" (
    set "AITOWN_TEMP=%TEMP%"
    echo "%AITOWN_TEMP%" | findstr /I /C:"\OneDrive" >nul && set "AITOWN_TEMP="
)
if not defined AITOWN_TEMP (
    echo No writable temporary folder outside OneDrive was found.
    pause
    exit /b 1
)
set "TEMP=%AITOWN_TEMP%"
set "TMP=%AITOWN_TEMP%"
set "PSModuleAnalysisCachePath=%AITOWN_TEMP%\ModuleAnalysisCache"
if not exist "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" (
    echo Windows PowerShell 5.1 was not found. AI Town needs it to run the wizard.
    pause
    exit /b 1
)
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -ExecutionPolicy Bypass -STA -Command "$ErrorActionPreference='Stop'; $raw=[IO.File]::ReadAllText($env:AITOWN_FORGE_SELF); $marker='#___AITOWN_INSTALLER_PS_BELOW___'; $i=$raw.LastIndexOf($marker); if($i -lt 0){throw 'The installer payload is missing or corrupted.'}; $code=$raw.Substring($i+$marker.Length); $dir=Join-Path $env:AITOWN_TEMP ('Bootstrap-' + [guid]::NewGuid().ToString('N')); [IO.Directory]::CreateDirectory($dir) | Out-Null; $ps=Join-Path $dir 'installer.ps1'; [IO.File]::WriteAllText($ps,$code,(New-Object System.Text.UTF8Encoding($false))); $ec=1; try { & $ps; if(Get-Variable -Name ATF_EXIT_CODE -Scope Global -ErrorAction SilentlyContinue){ $ec=[int]$global:ATF_EXIT_CODE } else { $ec=0 } } catch { try { Add-Type -AssemblyName System.Windows.Forms | Out-Null; [System.Windows.Forms.MessageBox]::Show($_.Exception.Message,'AI Town Installer','OK','Error') | Out-Null } catch { Write-Host $_.Exception.Message }; $ec=1 } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }; exit $ec"
set "AITOWN_EXIT=%ERRORLEVEL%"
if not "%AITOWN_EXIT%"=="0" (
    echo.
    echo The installer exited with code %AITOWN_EXIT%.
    pause
)
endlocal & exit /b %AITOWN_EXIT%
#___AITOWN_INSTALLER_PS_BELOW___
param(
    [switch]$WorkerMode,
    [string]$JobFile,
    [ValidateSet('Install', 'Repair', 'Uninstall')]
    [string]$Action,
    [string]$InstanceDir,
    [switch]$Unattended,
    [switch]$Yes,
    [switch]$Purge,
    [switch]$SelfTest,
    [switch]$UiTest,
    [switch]$Diagnose,
    [string]$InstallDir,
    [string]$AppHome,
    [string]$AppData,
    [int]$Port = 0,
    [string]$ForkUrl,
    [string]$UpstreamUrl,
    [string]$ImportedSource,
    [string]$Branch,
    [switch]$NoBrowserProfile
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Set-StrictMode -Version 2.0

$script:AppName = 'AI Town'
$script:AppShortName = 'AITown'
$script:InstallerVersion = '1.0.0'
$script:SchemaVersion = 1
$script:DefaultForkUrl = 'https://github.com/AonzOG/ai-town.git'
$script:DefaultUpstreamUrl = 'https://github.com/a16z-infra/ai-town.git'
$script:DefaultPort = 5173
$script:MinNodeMajor = 18
$script:MinFreeDiskBytes = 3GB
$script:RecommendedFreeDiskBytes = 6GB
$script:MaxInstallPathLength = 100
$script:RegistryRoot = 'HKCU:\Software\AITownForge\Instances'
$script:InstanceMarker = 'instance.json'
$script:HomeMarker = '.aitown-home'
$script:AppDataMarker = '.aitown-appdata'
$script:MarkerMagic = 'AITownForge'
$script:NodeMajor = 22

$script:LogPath = $null
$script:LogWriter = $null
$script:ConsoleLog = $false
$script:CurrentStep = 0

function Get-InstallerVersion {
    return $script:InstallerVersion
}


# ---------------------------------------------------------------------------
# Common helpers: logging, paths, OneDrive guard, registry, ports, downloads.
# ---------------------------------------------------------------------------

function Initialize-Log {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [switch]$Console,
        [string]$Header
    )
    Close-Log
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $script:LogPath = $Path
    $script:ConsoleLog = [bool]$Console
    $stream = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
    $writer = New-Object System.IO.StreamWriter($stream, (New-Object System.Text.UTF8Encoding($false)))
    $writer.AutoFlush = $true
    $script:LogWriter = $writer
    if ($Header) {
        Write-Log $Header
    }
    Write-Log ("Installer version: " + $script:InstallerVersion)
    Write-Log ("Started: " + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss zzz'))
    Write-Log ("Computer: " + $env:COMPUTERNAME + "   User: " + $env:USERNAME)
    Write-Log ("Windows PowerShell: " + $PSVersionTable.PSVersion.ToString())
}

function Close-Log {
    if ($script:LogWriter) {
        try { $script:LogWriter.Flush() } catch { }
        try { $script:LogWriter.Dispose() } catch { }
        $script:LogWriter = $null
    }
}

function Hide-SecretText {
    param([string]$Text)
    if (-not $Text) { return '' }
    $safe = $Text
    $safe = [regex]::Replace($safe, '(?i)(://[^/\s:@]+:)[^@\s]+@', '$1***@')
    $safe = [regex]::Replace($safe, '(?i)(authorization:\s*basic\s+)[A-Za-z0-9+/=]+', '$1***')
    return $safe
}

function Clean-LogLine {
    param([string]$Text)
    if ($null -eq $Text) { return '' }
    $line = [string]$Text
    $line = [regex]::Replace($line, '\x1B\[[0-9;?]*[A-Za-z]', '')
    $line = $line.Replace("`r", '').Replace("`n", ' ')
    if ($line.Length -gt 4000) { $line = $line.Substring(0, 4000) + ' ...' }
    return $line.TrimEnd()
}

function Write-Log {
    param(
        [string]$Message = '',
        [string]$Level = 'INFO'
    )
    $stamp = (Get-Date).ToString('HH:mm:ss')
    $line = Clean-LogLine $Message
    if ($Level -eq 'INFO') {
        $formatted = "[$stamp] $line"
    } else {
        $formatted = "[$stamp] [$Level] $line"
    }
    if ($script:LogWriter) {
        try { $script:LogWriter.WriteLine((Hide-SecretText $formatted)) } catch { }
    }
    if ($script:ConsoleLog) {
        try { Write-Host (Hide-SecretText $formatted) } catch { }
    }
}

function Write-ProgressLine {
    param(
        [int]$Percent,
        [string]$Message
    )
    if ($Percent -lt 0) { $Percent = 0 }
    if ($Percent -gt 100) { $Percent = 100 }
    $script:CurrentStep = $Percent
    if ($script:LogWriter) {
        try { $script:LogWriter.WriteLine("##PROGRESS $Percent $(Clean-LogLine $Message)") } catch { }
    }
    Write-Log ("STEP $Percent% - $Message")
}

function New-ValidationList {
    return ,(New-Object System.Collections.Generic.List[string])
}

function Add-ValidationError {
    param(
        [System.Collections.Generic.List[string]]$List,
        [string]$Message
    )
    if (-not $List.Contains($Message)) { $List.Add($Message) | Out-Null }
}

function Get-NormalizedPath {
    param([string]$Path)
    if (-not $Path) { return '' }
    $value = $Path.Trim().Trim('"')
    $value = [Environment]::ExpandEnvironmentVariables($value)
    try {
        $full = [System.IO.Path]::GetFullPath($value)
    } catch {
        return $value.TrimEnd('\')
    }
    if ($full.Length -gt 3) { $full = $full.TrimEnd('\') }
    return $full
}

function Resolve-PathInput {
    param(
        [string]$Value,
        [string]$BasePath
    )
    if (-not $Value) { return '' }
    $v = $Value.Trim().Trim('"')
    $v = [Environment]::ExpandEnvironmentVariables($v)
    if (-not [System.IO.Path]::IsPathRooted($v)) {
        if (-not $BasePath) { $BasePath = (Get-Location).Path }
        $v = Join-Path $BasePath $v
    }
    return (Get-NormalizedPath $v)
}

function Get-PathKey {
    param([string]$Path)
    if (-not $Path) { return '' }
    return (Get-NormalizedPath $Path).ToLowerInvariant()
}

function Test-PathUnder {
    param(
        [string]$Child,
        [string]$Parent,
        [switch]$AllowEqual
    )
    if (-not $Child -or -not $Parent) { return $false }
    $c = (Get-NormalizedPath $Child).TrimEnd('\')
    $p = (Get-NormalizedPath $Parent).TrimEnd('\')
    if (-not $c -or -not $p) { return $false }
    if ($c.Equals($p, [System.StringComparison]::OrdinalIgnoreCase)) {
        return [bool]$AllowEqual
    }
    return $c.StartsWith($p + '\', [System.StringComparison]::OrdinalIgnoreCase)
}

function Get-OneDriveRoots {
    $roots = New-Object System.Collections.Generic.List[string]
    foreach ($name in @('OneDrive', 'OneDriveCommercial', 'OneDriveConsumer')) {
        $value = [Environment]::GetEnvironmentVariable($name)
        if ($value) { $roots.Add((Get-NormalizedPath $value)) | Out-Null }
    }
    try {
        $shellKeys = @(
            'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders',
            'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Shell Folders'
        )
        foreach ($key in $shellKeys) {
            if (Test-Path -LiteralPath $key) {
                $props = Get-ItemProperty -LiteralPath $key
                foreach ($prop in $props.PSObject.Properties) {
                    if ($prop.Name -like 'PS*') { continue }
                    $val = [string]$prop.Value
                    if ($val -and $val -match '(?i)onedrive') {
                        try { $val = [Environment]::ExpandEnvironmentVariables($val) } catch { }
                        $roots.Add((Get-NormalizedPath $val)) | Out-Null
                    }
                }
            }
        }
    } catch { }
    return $roots
}

function Test-OneDrivePath {
    param([string]$Path)
    if (-not $Path) { return $false }
    $full = Get-NormalizedPath $Path
    $segments = $full -split '[\\/]'
    foreach ($segment in $segments) {
        if ($segment -and $segment -like 'OneDrive*') { return $true }
    }
    foreach ($root in (Get-OneDriveRoots)) {
        if ($root -and (Test-PathUnder $full $root -AllowEqual)) { return $true }
    }
    return $false
}

function Get-SafeTempRoot {
    $candidates = New-Object System.Collections.Generic.List[string]
    if ($env:PUBLIC) { $candidates.Add((Join-Path $env:PUBLIC 'AITownForge\Temp')) | Out-Null }
    if ($env:ProgramData) { $candidates.Add((Join-Path $env:ProgramData 'AITownForge\Temp')) | Out-Null }
    if ($env:SystemDrive) { $candidates.Add((Join-Path $env:SystemDrive 'AITownForge\Temp')) | Out-Null }
    if ($env:TEMP) { $candidates.Add($env:TEMP) | Out-Null }
    foreach ($candidate in $candidates) {
        if (-not $candidate) { continue }
        if (Test-OneDrivePath $candidate) { continue }
        try {
            if (-not (Test-Path -LiteralPath $candidate)) {
                New-Item -ItemType Directory -Path $candidate -Force -ErrorAction Stop | Out-Null
            }
            $probe = Join-Path $candidate ('probe-' + [Guid]::NewGuid().ToString('N') + '.tmp')
            [System.IO.File]::WriteAllText($probe, 'ok')
            Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
            return (Get-NormalizedPath $candidate)
        } catch { }
    }
    throw 'No writable temporary folder outside OneDrive is available.'
}

function Test-IsFileSystemRoot {
    param([string]$Path)
    $full = (Get-NormalizedPath $Path).TrimEnd('\')
    if (-not $full) { return $false }
    $root = [System.IO.Path]::GetPathRoot($full).TrimEnd('\')
    return $full.Equals($root, [System.StringComparison]::OrdinalIgnoreCase)
}

function Test-IsProtectedSystemPath {
    param([string]$Path)
    $full = (Get-NormalizedPath $Path).TrimEnd('\')
    if (-not $full) { return $false }
    if (Test-IsFileSystemRoot $full) { return $true }
    $systemRoots = New-Object System.Collections.Generic.List[string]
    foreach ($p in @($env:SystemRoot, $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData)) {
        if ($p) { $systemRoots.Add((Get-NormalizedPath $p)) | Out-Null }
    }
    foreach ($p in $systemRoots) {
        if ($full.Equals($p, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
        if (Test-PathUnder $full $p) { return $true }
    }
    foreach ($p in @($env:USERPROFILE, $env:LOCALAPPDATA, $env:APPDATA)) {
        if ($p -and $full.Equals((Get-NormalizedPath $p), [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Test-DirectoryEmpty {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $true }
    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if (-not $item.PSIsContainer) { return $false }
        $children = @(Get-ChildItem -LiteralPath $Path -Force -ErrorAction Stop)
        return ($children.Count -eq 0)
    } catch {
        return $false
    }
}

function Get-ExistingAncestor {
    param([string]$Path)
    $current = Get-NormalizedPath $Path
    while ($current) {
        if (Test-Path -LiteralPath $current) { return $current }
        $parent = Split-Path -Parent $current
        if (-not $parent -or $parent -eq $current) { break }
        $current = $parent
    }
    return $null
}

function Get-FreeDiskBytes {
    param([string]$Path)
    try {
        $existing = Get-ExistingAncestor $Path
        if (-not $existing) { return [long]0 }
        $root = [System.IO.Path]::GetPathRoot($existing)
        $drive = New-Object System.IO.DriveInfo($root)
        return [long]$drive.AvailableFreeSpace
    } catch {
        return [long]0
    }
}

function Format-ByteSize {
    param([long]$Bytes)
    if ($Bytes -ge 1GB) { return ('{0:N1} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N1} KB' -f ($Bytes / 1KB)) }
    return "$Bytes bytes"
}

function New-DirectorySafe {
    param([string]$Path)
    if (Test-Path -LiteralPath $Path) { return }
    New-Item -ItemType Directory -Path $Path -Force -ErrorAction Stop | Out-Null
}

function Write-Utf8File {
    param(
        [string]$Path,
        [string]$Content,
        [switch]$Crlf
    )
    $dir = Split-Path -Parent $Path
    if ($dir) { New-DirectorySafe $dir }
    $text = $Content
    if ($Crlf) {
        $text = ($text -replace "`r`n", "`n") -replace "`n", "`r`n"
    }
    [System.IO.File]::WriteAllText($Path, $text, (New-Object System.Text.UTF8Encoding($false)))
}

function Read-TextFileRaw {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    return [System.IO.File]::ReadAllText($Path)
}

function Get-JsonValue {
    param(
        $Object,
        [string]$Name,
        $Default = $null
    )
    if ($null -eq $Object) { return $Default }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $Default }
    if ($null -eq $prop.Value) { return $Default }
    return $prop.Value
}

function Read-JsonFile {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try {
        return (Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json)
    } catch {
        return $null
    }
}

function Write-JsonFile {
    param(
        [string]$Path,
        $Object
    )
    $json = $Object | ConvertTo-Json -Depth 12
    Write-Utf8File -Path $Path -Content $json
}

function Get-InstanceMarkerPath {
    param([string]$InstallDir)
    return (Join-Path $InstallDir $script:InstanceMarker)
}

function Read-InstanceConfig {
    param([string]$InstallDir)
    if (-not $InstallDir) { return $null }
    $marker = Get-InstanceMarkerPath $InstallDir
    if (-not (Test-Path -LiteralPath $marker)) { return $null }
    $cfg = Read-JsonFile $marker
    if ($null -eq $cfg) { return $null }
    $product = [string](Get-JsonValue $cfg 'ProductName' '')
    if ($product -ne $script:MarkerMagic) { return $null }
    return $cfg
}

function New-InstanceConfigObject {
    param(
        [string]$InstanceId,
        [string]$InstallDir,
        [string]$AppHome,
        [string]$AppData,
        [int]$Port,
        [string]$ForkUrl,
        [string]$UpstreamUrl,
        [string]$ImportedSource,
        [string]$Branch,
        [string]$Status = 'installing',
        [string]$NodeExe = '',
        [string]$NpmCmd = '',
        [string]$GitExe = '',
        [bool]$BrowserProfile = $true,
        [string]$LogPath = ''
    )
    return [pscustomobject]@{
        SchemaVersion   = $script:SchemaVersion
        ProductName     = $script:MarkerMagic
        DisplayName     = $script:AppName
        InstallerVersion = $script:InstallerVersion
        InstanceId      = $InstanceId
        InstallDir      = $InstallDir
        RepoDir         = (Join-Path $InstallDir 'repo')
        AppHome         = $AppHome
        AppData         = $AppData
        Port            = $Port
        ForkUrl         = $ForkUrl
        UpstreamUrl     = $UpstreamUrl
        ImportedSource  = $ImportedSource
        Branch          = $Branch
        NodeExe         = $NodeExe
        NpmCmd          = $NpmCmd
        GitExe          = $GitExe
        BrowserProfile  = $BrowserProfile
        Status          = $Status
        CreatedAt       = (Get-Date).ToString('o')
        UpdatedAt       = (Get-Date).ToString('o')
        LogPath         = $LogPath
    }
}

function Get-InstanceRecords {
    $records = New-Object System.Collections.Generic.List[object]
    if (-not (Test-Path -LiteralPath $script:RegistryRoot)) { return $records }
    try {
        foreach ($key in @(Get-ChildItem -LiteralPath $script:RegistryRoot -ErrorAction Stop)) {
            try {
                $props = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction Stop
                $installDir = [string](Get-JsonValue $props 'InstallDir' '')
                if (-not $installDir) { continue }
                if (-not (Test-Path -LiteralPath $installDir)) {
                    Remove-Item -LiteralPath $key.PSPath -Recurse -Force -ErrorAction SilentlyContinue
                    continue
                }
                $markerPath = Join-Path $installDir $script:InstanceMarker
                if (-not (Test-Path -LiteralPath $markerPath)) { continue }
                $marker = Read-JsonFile $markerPath
                if ($null -eq $marker) { continue }
                $markerId = [string](Get-JsonValue $marker 'InstanceId' '')
                if ($markerId -and $markerId -ne $key.PSChildName) {
                    Remove-Item -LiteralPath $key.PSPath -Recurse -Force -ErrorAction SilentlyContinue
                    continue
                }
                $record = [pscustomobject]@{
                    InstanceId = [string](Get-JsonValue $props 'InstanceId' $key.PSChildName)
                    InstallDir = $installDir
                    AppHome    = [string](Get-JsonValue $props 'AppHome' '')
                    AppData    = [string](Get-JsonValue $props 'AppData' '')
                    Port       = [int](Get-JsonValue $props 'Port' 0)
                    ForkUrl    = [string](Get-JsonValue $props 'ForkUrl' '')
                    Status     = [string](Get-JsonValue $props 'Status' '')
                    UpdatedAt  = [string](Get-JsonValue $props 'UpdatedAt' '')
                }
                $records.Add($record) | Out-Null
            } catch { }
        }
    } catch { }
    return $records
}

function Get-InstanceRecord {
    param([string]$InstanceId)
    foreach ($record in (Get-InstanceRecords)) {
        if ($record.InstanceId -eq $InstanceId) { return $record }
    }
    return $null
}

function Save-InstanceRecord {
    param($Config)
    if (-not $Config) { throw 'Missing instance configuration.' }
    if (-not $Config.InstanceId -or $Config.InstanceId -notmatch '^[A-Za-z0-9-]+$') {
        throw 'The instance id is invalid.'
    }
    if (-not (Test-Path -LiteralPath $script:RegistryRoot)) {
        New-Item -Path $script:RegistryRoot -Force | Out-Null
    }
    $key = Join-Path $script:RegistryRoot $Config.InstanceId
    if (-not (Test-Path -LiteralPath $key)) {
        New-Item -Path $key -Force | Out-Null
    }
    $values = [ordered]@{
        InstanceId = [string]$Config.InstanceId
        InstallDir = [string]$Config.InstallDir
        AppHome    = [string]$Config.AppHome
        AppData    = [string]$Config.AppData
        Port       = [int]$Config.Port
        ForkUrl    = [string]$Config.ForkUrl
        Status     = [string]$Config.Status
        UpdatedAt  = (Get-Date).ToString('o')
    }
    foreach ($name in $values.Keys) {
        Set-ItemProperty -LiteralPath $key -Name $name -Value $values[$name] -ErrorAction Stop
    }
    Set-ItemProperty -LiteralPath $key -Name 'ProductName' -Value $script:MarkerMagic -ErrorAction Stop
}

function Remove-InstanceRecord {
    param([string]$InstanceId)
    if (-not $InstanceId) { return }
    if ($InstanceId -notmatch '^[A-Za-z0-9-]+$') { return }
    $key = Join-Path $script:RegistryRoot $InstanceId
    if (Test-Path -LiteralPath $key) {
        Remove-Item -LiteralPath $key -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Test-PortFree {
    param([int]$Port)
    if ($Port -lt 1 -or $Port -gt 65535) { return $false }
    try {
        $listeners = [System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners()
        foreach ($listener in $listeners) {
            if ($listener.Port -eq $Port) { return $false }
        }
    } catch { }
    $tcp = $null
    try {
        $tcp = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $Port)
        $tcp.Start()
        return $true
    } catch {
        return $false
    } finally {
        if ($tcp) {
            try { $tcp.Stop() } catch { }
        }
    }
}

function Get-ReservedPorts {
    param([string]$ExceptInstanceId = '')
    $ports = New-Object System.Collections.Generic.List[int]
    foreach ($record in (Get-InstanceRecords)) {
        if ($ExceptInstanceId -and $record.InstanceId -eq $ExceptInstanceId) { continue }
        if ($record.Port -gt 0) { $ports.Add([int]$record.Port) | Out-Null }
    }
    return $ports
}

function Get-NextFreePort {
    param(
        [int]$StartPort = 5173,
        [string]$ExceptInstanceId = '',
        [int]$ScanLimit = 20000
    )
    if ($StartPort -lt 1024) { $StartPort = 1024 }
    if ($StartPort -gt 65535) { $StartPort = 5173 }
    $reserved = @(Get-ReservedPorts $ExceptInstanceId)
    $port = $StartPort
    $end = [Math]::Min(65535, $StartPort + $ScanLimit)
    while ($port -le $end) {
        if (-not $reserved.Contains($port) -and (Test-PortFree $port)) { return $port }
        $port++
    }
    $probe = $null
    try {
        $probe = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
        $probe.Start()
        $assigned = ([System.Net.IPEndPoint]$probe.LocalEndpoint).Port
        return $assigned
    } finally {
        if ($probe) { try { $probe.Stop() } catch { } }
    }
}

function Resolve-RepositoryInput {
    param(
        [string]$Value,
        [string]$DefaultUrl,
        [string]$DefaultBranch = ''
    )
    $inputValue = ''
    if ($Value) { $inputValue = $Value.Trim().Trim('"') }
    if (-not $inputValue) {
        return [pscustomobject]@{
            Kind   = 'Git'
            Url    = $DefaultUrl
            Path   = ''
            Branch = $DefaultBranch
        }
    }
    if (Test-Path -LiteralPath $inputValue) {
        $item = Get-Item -LiteralPath $inputValue -Force
        if ($item.PSIsContainer) {
            return [pscustomobject]@{ Kind = 'Directory'; Url = ''; Path = $item.FullName; Branch = $DefaultBranch }
        }
        if ($item.Extension -ieq '.zip') {
            return [pscustomobject]@{ Kind = 'ZipFile'; Url = ''; Path = $item.FullName; Branch = $DefaultBranch }
        }
        throw "The imported path is neither a folder nor a .zip file: $inputValue"
    }
    if ($inputValue -match '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') {
        return [pscustomobject]@{ Kind = 'Git'; Url = "https://github.com/$inputValue.git"; Path = ''; Branch = $DefaultBranch }
    }
    if ($inputValue -match '^(?i)https?://github\.com/([^/]+)/([^/]+)/(?:tree|blob)/(.+)$') {
        $owner = $Matches[1]
        $repo = $Matches[2] -replace '\.git$', ''
        $branch = $Matches[3].TrimEnd('/')
        return [pscustomobject]@{ Kind = 'Git'; Url = "https://github.com/$owner/$repo.git"; Path = ''; Branch = $branch }
    }
    if ($inputValue -match '^(?i)https?://') {
        if ($inputValue -match '\.zip($|\?)') {
            return [pscustomobject]@{ Kind = 'ZipUrl'; Url = $inputValue; Path = ''; Branch = $DefaultBranch }
        }
        return [pscustomobject]@{ Kind = 'Git'; Url = $inputValue; Path = ''; Branch = $DefaultBranch }
    }
    if ($inputValue -match '^(?i)git@|^(?i)ssh://') {
        return [pscustomobject]@{ Kind = 'Git'; Url = $inputValue; Path = ''; Branch = $DefaultBranch }
    }
    throw "Enter a Git URL, owner/repo, local folder, or .zip file. This value is not understood: $inputValue"
}

function Get-RepositoryName {
    param([string]$Url)
    if (-not $Url) { return 'ai-town' }
    $clean = $Url.TrimEnd('/')
    if ($clean -match '[:/\\]([^/:\\]+?)(\.git)?$') {
        $name = $Matches[1] -replace '\.git$', ''
        if ($name) { return $name }
    }
    return 'ai-town'
}

function Get-Sha256 {
    param([string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Invoke-Download {
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][string]$Destination,
        [string]$Sha256 = '',
        [string]$Label = ''
    )
    if ($Label) { Write-Log "Downloading $Label" }
    Write-Log "  URL: $Url"
    $dir = Split-Path -Parent $Destination
    if ($dir) { New-DirectorySafe $dir }
    if (Test-Path -LiteralPath $Destination) {
        if ($Sha256) {
            $existingHash = Get-Sha256 $Destination
            if ($existingHash -eq $Sha256.ToLowerInvariant()) {
                Write-Log "  Using cached file with a valid checksum."
                return
            }
            Write-Log "  Cached file has the wrong checksum; downloading again." 'WARN'
            Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
        } else {
            Write-Log "  Using cached file."
            return
        }
    }
    Add-Type -AssemblyName System.Net.Http | Out-Null
    $handler = New-Object System.Net.Http.HttpClientHandler
    $handler.AllowAutoRedirect = $true
    $client = New-Object System.Net.Http.HttpClient($handler)
    $client.Timeout = [TimeSpan]::FromMinutes(45)
    $client.DefaultRequestHeaders.UserAgent.ParseAdd('AITownForge-Installer/1.0')
    $response = $null
    $inputStream = $null
    $outputStream = $null
    $downloadOk = $false
    try {
        $response = $client.GetAsync($Url, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
        if (-not $response.IsSuccessStatusCode) {
            throw ("HTTP " + [int]$response.StatusCode + " " + $response.ReasonPhrase + " for " + $Url)
        }
        $total = $null
        $contentLength = $response.Content.Headers.ContentLength
        if ($null -ne $contentLength) {
            try { $total = [long]$contentLength } catch { $total = $null }
        }
        $inputStream = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
        $outputStream = [System.IO.File]::Create($Destination)
        $buffer = New-Object byte[] 131072
        $readTotal = [long]0
        $lastReported = -10
        while ($true) {
            $read = $inputStream.Read($buffer, 0, $buffer.Length)
            if ($read -le 0) { break }
            $outputStream.Write($buffer, 0, $read)
            $readTotal += $read
            if ($total -and $total -gt 0) {
                $pct = [int]([Math]::Floor(($readTotal * 100) / $total))
                if ($pct -ge $lastReported + 10) {
                    Write-Log ("  Download progress: $pct% (" + (Format-ByteSize $readTotal) + " of " + (Format-ByteSize $total) + ")")
                    $lastReported = $pct
                }
            }
        }
        $outputStream.Flush()
        $downloadOk = $true
    } finally {
        if ($outputStream) { try { $outputStream.Dispose() } catch { } }
        if ($inputStream) { try { $inputStream.Dispose() } catch { } }
        if ($response) { try { $response.Dispose() } catch { } }
        if ($client) { try { $client.Dispose() } catch { } }
        if ($handler) { try { $handler.Dispose() } catch { } }
        if (-not $downloadOk -and (Test-Path -LiteralPath $Destination)) {
            Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
        }
    }
    if ($Sha256) {
        $actual = Get-Sha256 $Destination
        if ($actual -ne $Sha256.ToLowerInvariant()) {
            Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
            throw "Checksum mismatch for $Url. Expected $Sha256 but got $actual."
        }
        Write-Log "  SHA-256 verified: $actual"
    } else {
        Write-Log "  Downloaded successfully (no published checksum used)."
    }
}

function Expand-ZipArchive {
    param(
        [string]$ZipPath,
        [string]$Destination
    )
    Add-Type -AssemblyName System.IO.Compression.FileSystem | Out-Null
    New-DirectorySafe $Destination
    try {
        [System.IO.Compression.ZipFile]::ExtractToDirectory($ZipPath, $Destination)
    } catch {
        throw ("Could not extract " + $ZipPath + ": " + $_.Exception.Message)
    }
}

function Invoke-LoggedProcess {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$Arguments = @(),
        [string]$WorkingDirectory = '',
        [hashtable]$Environment = @{},
        [string]$DisplayName = '',
        [scriptblock]$OnOutput = $null
    )
    $cmdName = $FilePath
    if ($DisplayName) { $cmdName = $DisplayName }
    $displayArgs = @()
    foreach ($arg in $Arguments) { $displayArgs += $arg }
    Write-Log ("Running: " + $cmdName + " " + (Hide-SecretText ($displayArgs -join ' ')))
    $saved = @{}
    foreach ($key in $Environment.Keys) {
        $saved[$key] = [Environment]::GetEnvironmentVariable($key, 'Process')
        [Environment]::SetEnvironmentVariable($key, [string]$Environment[$key], 'Process')
    }
    $oldLocation = (Get-Location).Path
    $oldErrorAction = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        if ($WorkingDirectory) { Set-Location -LiteralPath $WorkingDirectory -ErrorAction Stop }
        & $FilePath @Arguments 2>&1 | ForEach-Object {
            $text = [string]$_
            if ($text) {
                Write-Log $text
                if ($OnOutput) {
                    try { & $OnOutput $text } catch { }
                }
            }
        }
        $code = $LASTEXITCODE
        if ($null -eq $code) { $code = 0 }
    } catch {
        Write-Log ($_.Exception.Message) 'ERROR'
        $code = 1
    } finally {
        if ($WorkingDirectory) { Set-Location -LiteralPath $oldLocation -ErrorAction SilentlyContinue }
        foreach ($key in $saved.Keys) {
            [Environment]::SetEnvironmentVariable($key, $saved[$key], 'Process')
        }
        $ErrorActionPreference = $oldErrorAction
    }
    Write-Log ("Exit code: $code")
    return $code
}

function Invoke-CapturedProcess {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$Arguments = @(),
        [string]$WorkingDirectory = ''
    )
    $oldLocation = (Get-Location).Path
    $oldErrorAction = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        if ($WorkingDirectory) { Set-Location -LiteralPath $WorkingDirectory -ErrorAction Stop }
        $output = & $FilePath @Arguments 2>&1
        $code = $LASTEXITCODE
        if ($null -eq $code) { $code = 0 }
        return [pscustomobject]@{
            ExitCode = $code
            Output   = (($output | ForEach-Object { [string]$_ }) -join "`n")
        }
    } catch {
        return [pscustomobject]@{
            ExitCode = 1
            Output   = $_.Exception.Message
        }
    } finally {
        if ($WorkingDirectory) { Set-Location -LiteralPath $oldLocation -ErrorAction SilentlyContinue }
        $ErrorActionPreference = $oldErrorAction
    }
}

function Remove-DirectoryWithRetry {
    param([string]$Path, [int]$Attempts = 4)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $true }
    for ($i = 1; $i -le $Attempts; $i++) {
        try {
            Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
            return $true
        } catch {
            if ($i -eq $Attempts) {
                Write-Log ("Could not remove " + $Path + ": " + $_.Exception.Message) 'WARN'
                return $false
            }
            Start-Sleep -Milliseconds (250 * $i)
        }
    }
    return $false
}

function Copy-DirectoryContents {
    param(
        [string]$Source,
        [string]$Destination,
        [string[]]$ExcludeDirs = @(),
        [string[]]$ExcludeFiles = @()
    )
    New-DirectorySafe $Destination
    $roboArgs = @($Source, $Destination, '/E', '/NFL', '/NDL', '/NJH', '/NJS', '/NP', '/R:2', '/W:2')
    if ($ExcludeDirs.Count -gt 0) {
        $roboArgs += '/XD'
        $roboArgs += $ExcludeDirs
    }
    if ($ExcludeFiles.Count -gt 0) {
        $roboArgs += '/XF'
        $roboArgs += $ExcludeFiles
    }
    $result = Invoke-CapturedProcess -FilePath (Join-Path $env:SystemRoot 'System32\robocopy.exe') -Arguments $roboArgs
    if ($result.ExitCode -ge 8) {
        throw ("Robocopy failed with exit code " + $result.ExitCode + ": " + $result.Output)
    }
}

function Get-ProcessesUsingPath {
    param([string]$Path)
    $matches = New-Object System.Collections.Generic.List[object]
    if (-not $Path) { return ,$matches }
    $root = (Get-NormalizedPath $Path).TrimEnd('\')
    $markers = @(
        (Join-Path $root 'repo\node_modules'),
        (Join-Path $root 'engine\launch.mjs')
    )
    $needles = @()
    foreach ($marker in $markers) { $needles += $marker.ToLowerInvariant() }
    try {
        $processes = Get-CimInstance Win32_Process -Filter "Name = 'node.exe'" -ErrorAction Stop
        foreach ($proc in $processes) {
            $cmd = [string]$proc.CommandLine
            if (-not $cmd) { continue }
            $lower = $cmd.ToLowerInvariant()
            if ($lower -match 'sandbox-windows-acl|subprocess-local') { continue }
            foreach ($needle in $needles) {
                if ($lower.Contains($needle)) {
                    $matches.Add($proc) | Out-Null
                    break
                }
            }
        }
    } catch { }
    return ,$matches
}

function Stop-ProcessesUsingPath {
    param(
        [string]$Path,
        [switch]$Force
    )
    $found = Get-ProcessesUsingPath $Path
    foreach ($proc in $found) {
        Write-Log ("Stopping process " + $proc.ProcessId + ": " + $proc.Name) 'WARN'
        try {
            if ($Force) {
                Stop-Process -Id $proc.ProcessId -Force -ErrorAction Stop
            } else {
                Stop-Process -Id $proc.ProcessId -ErrorAction Stop
            }
        } catch {
            Write-Log ("Could not stop process " + $proc.ProcessId + ": " + $_.Exception.Message) 'WARN'
        }
    }
    return $found.Count
}

function Get-EdgeExecutable {
    $candidates = New-Object System.Collections.Generic.List[string]
    if (${env:ProgramFiles(x86)}) { $candidates.Add((Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe')) | Out-Null }
    if ($env:ProgramFiles) { $candidates.Add((Join-Path $env:ProgramFiles 'Microsoft\Edge\Application\msedge.exe')) | Out-Null }
    if ($env:LOCALAPPDATA) { $candidates.Add((Join-Path $env:LOCALAPPDATA 'Microsoft\Edge\Application\msedge.exe')) | Out-Null }
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) { return $candidate }
    }
    return $null
}

function Test-IsAdministrator {
    try {
        $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

function New-RandomId {
    return [Guid]::NewGuid().ToString('N')
}

function Start-DeferredDelete {
    param([string]$Path)
    if (-not $Path) { return }
    if (Test-OneDrivePath $Path) {
        Write-Log "Refusing to schedule deletion of an OneDrive path." 'WARN'
        return
    }
    $cmd = 'timeout /t 2 /nobreak >nul & rmdir /s /q "' + $Path + '"'
    try {
        Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\cmd.exe') -ArgumentList @('/c', $cmd) -WindowStyle Hidden | Out-Null
    } catch {
        Write-Log ("Could not schedule deletion of " + $Path + ": " + $_.Exception.Message) 'WARN'
    }
}


# ---------------------------------------------------------------------------
# Configuration defaults and validation.
# ---------------------------------------------------------------------------

function New-DefaultConfigInput {
    $repoName = Get-RepositoryName $script:DefaultForkUrl
    $homePath = ''
    $dataPath = ''
    if ($env:USERPROFILE) { $homePath = Join-Path $env:USERPROFILE $repoName }
    if ($env:LOCALAPPDATA) { $dataPath = Join-Path $env:LOCALAPPDATA $repoName }
    $port = Get-NextFreePort $script:DefaultPort
    return [pscustomobject]@{
        InstallDir     = ('C:\' + $repoName)
        AppHome       = $homePath
        AppData       = $dataPath
        Port          = $port
        ForkUrl       = $script:DefaultForkUrl
        UpstreamUrl   = $script:DefaultUpstreamUrl
        ImportedSource = ''
        Branch        = ''
        BrowserProfile = $true
    }
}

function Get-NormalizedConfig {
    param($Config)
    if ($null -eq $Config) { $Config = New-DefaultConfigInput }
    $repoName = Get-RepositoryName ([string](Get-JsonValue $Config 'ForkUrl' $script:DefaultForkUrl))
    $install = Get-NormalizedPath ([string](Get-JsonValue $Config 'InstallDir' ('C:\' + $repoName)))
    $homeBase = ''
    if ($env:USERPROFILE) { $homeBase = $env:USERPROFILE }
    $dataBase = ''
    if ($env:LOCALAPPDATA) { $dataBase = $env:LOCALAPPDATA }
    $appHome = Resolve-PathInput ([string](Get-JsonValue $Config 'AppHome' (Join-Path $homeBase $repoName))) $homeBase
    $appData = Resolve-PathInput ([string](Get-JsonValue $Config 'AppData' (Join-Path $dataBase $repoName))) $dataBase
    $portValue = Get-JsonValue $Config 'Port' $script:DefaultPort
    $port = 0
    if (-not [int]::TryParse([string]$portValue, [ref]$port)) { $port = 0 }
    $browser = $true
    $browserValue = Get-JsonValue $Config 'BrowserProfile' $true
    if ($browserValue -is [bool]) { $browser = $browserValue }
    elseif ([string]$browserValue -match '^(?i)false|0$') { $browser = $false }
    $forkValue = [string](Get-JsonValue $Config 'ForkUrl' '')
    if (-not $forkValue) { $forkValue = $script:DefaultForkUrl }
    $upstreamValue = [string](Get-JsonValue $Config 'UpstreamUrl' '')
    if (-not $upstreamValue) { $upstreamValue = $script:DefaultUpstreamUrl }
    return [pscustomobject]@{
        InstanceId     = [string](Get-JsonValue $Config 'InstanceId' '')
        InstallDir     = $install
        RepoDir        = (Join-Path $install 'repo')
        AppHome       = $appHome
        AppData       = $appData
        Port          = $port
        ForkUrl       = $forkValue
        UpstreamUrl   = $upstreamValue
        ImportedSource = [string](Get-JsonValue $Config 'ImportedSource' '')
        Branch        = [string](Get-JsonValue $Config 'Branch' '')
        BrowserProfile = $browser
        NodeExe       = [string](Get-JsonValue $Config 'NodeExe' '')
        NpmCmd        = [string](Get-JsonValue $Config 'NpmCmd' '')
        GitExe        = [string](Get-JsonValue $Config 'GitExe' '')
        Status        = [string](Get-JsonValue $Config 'Status' '')
        LogPath       = [string](Get-JsonValue $Config 'LogPath' '')
    }
}

function Test-WritableLocation {
    param([string]$Path)
    $full = Get-NormalizedPath $Path
    if (-not $full) { return $false }

    if (Test-Path -LiteralPath $full) {
        if (-not (Test-Path -LiteralPath $full -PathType Container)) {
            Write-Log ('The write test target is a file, not a folder: ' + $full) 'WARN'
            return $false
        }
        $probe = Join-Path $full ('aitown-write-test-' + [Guid]::NewGuid().ToString('N') + '.tmp')
        try {
            [System.IO.File]::WriteAllText($probe, 'test')
            try {
                Remove-Item -LiteralPath $probe -Force -ErrorAction Stop
            } catch {
                Write-Log ('The write test file could not be removed, but the folder is writable: ' + $probe) 'WARN'
            }
            return $true
        } catch {
            Write-Log ('The write test failed for ' + $full + ': ' + $_.Exception.ToString()) 'WARN'
            return $false
        }
    }

    $existing = Get-ExistingAncestor $full
    if (-not $existing) {
        Write-Log ('The write test could not find an existing parent for ' + $full) 'WARN'
        return $false
    }
    if (-not (Test-Path -LiteralPath $existing -PathType Container)) {
        Write-Log ('The write test parent is not a folder: ' + $existing) 'WARN'
        return $false
    }
    if ($full.Length -le $existing.Length) { return $false }
    $relative = $full.Substring($existing.Length).TrimStart('\')
    $segments = @($relative -split '\\' | Where-Object { $_ })
    if ($segments.Count -eq 0) { return $false }

    $probeDir = $existing
    foreach ($segment in $segments) {
        $probeDir = Join-Path $probeDir $segment
        if (Test-Path -LiteralPath $probeDir) { continue }
        try {
            New-Item -ItemType Directory -Path $probeDir -ErrorAction Stop | Out-Null
            Write-Log ('The write test created a folder successfully: ' + $probeDir)
        } catch {
            Write-Log ('The write test could not create folder ' + $probeDir + ': ' + $_.Exception.Message) 'WARN'
            return $false
        }
        try {
            Remove-Item -LiteralPath $probeDir -Force -ErrorAction Stop
        } catch {
            Write-Log ('The folder was created successfully but cleanup was blocked: ' + $probeDir) 'WARN'
        }
        return $true
    }
    return $false
}

function Test-PathCharacters {
    param([string]$Path)
    if (-not $Path) { return 'Path is empty.' }
    if ($Path.IndexOfAny([char[]]@('<', '>', '"', '|', '?', '*', '%', [char]0)) -ge 0) {
        return 'Path contains a character that Windows or the launchers do not allow.'
    }
    if ($Path -match '\\\.\.(\\|$)') { return 'Path contains a ".." segment.' }
    if ($Path -match '[. ](\\|$)') { return 'A folder name ends with a dot or a space.' }
    return ''
}

function Test-SafeTargetPath {
    param(
        [string]$Path,
        [string]$Label,
        [int]$MaxLength = 0,
        [switch]$AllowMissing
    )
    $errors = New-ValidationList
    if (-not $Path) {
        Add-ValidationError $errors "$Label is required."
        return $errors
    }
    $full = Get-NormalizedPath $Path
    if (-not [System.IO.Path]::IsPathRooted($full)) {
        Add-ValidationError $errors "$Label must be an absolute path."
        return $errors
    }
    if ($full.StartsWith('\\')) {
        Add-ValidationError $errors "$Label must be on a local drive; network (UNC) paths are not supported."
        return $errors
    }
    if (Test-OneDrivePath $full) {
        Add-ValidationError $errors "$Label cannot be inside OneDrive. Choose a local folder outside OneDrive."
    }
    if (Test-IsProtectedSystemPath $full) {
        Add-ValidationError $errors "$Label cannot be a system folder, a drive root, or your user profile root."
    }
    if (Test-IsFileSystemRoot $full) {
        Add-ValidationError $errors "$Label cannot be a drive root."
    }
    $charError = Test-PathCharacters $full
    if ($charError) { Add-ValidationError $errors ($Label + ': ' + $charError) }
    if ($MaxLength -gt 0 -and $full.Length -gt $MaxLength) {
        Add-ValidationError $errors ("$Label is too long (" + $full.Length + ' characters). Keep it under ' + $MaxLength + ' characters so node_modules paths stay valid.')
    }
    if (-not $AllowMissing -and -not (Test-Path -LiteralPath $full)) {
        Add-ValidationError $errors "$Label does not exist."
    }
    return $errors
}

function Test-MarkerOwnership {
    param(
        [string]$Folder,
        [string]$MarkerName,
        [string]$InstanceId
    )
    if (-not $Folder) { return $true }
    $marker = Join-Path $Folder $MarkerName
    if (-not (Test-Path -LiteralPath $marker)) { return $true }
    $data = Read-JsonFile $marker
    if ($null -eq $data) { return $false }
    $magic = [string](Get-JsonValue $data 'Magic' '')
    $id = [string](Get-JsonValue $data 'InstanceId' '')
    if ($magic -ne $script:MarkerMagic) { return $false }
    if ($InstanceId -and $id -and $id -ne $InstanceId) { return $false }
    return $true
}

function Write-OwnershipMarker {
    param(
        [string]$Folder,
        [string]$MarkerName,
        [string]$InstanceId
    )
    if (-not $Folder) { return }
    New-DirectorySafe $Folder
    $data = [pscustomobject]@{
        Magic      = $script:MarkerMagic
        InstanceId = $InstanceId
        CreatedAt  = (Get-Date).ToString('o')
    }
    Write-JsonFile -Path (Join-Path $Folder $MarkerName) -Object $data
}

function Test-InstallConfiguration {
    param(
        $Config,
        [ValidateSet('Install', 'Repair', 'Uninstall')][string]$Action,
        [string]$ExistingInstanceId = ''
    )
    $errors = New-ValidationList
    $cfg = Get-NormalizedConfig $Config
    if (-not $cfg.InstanceId -and $Action -ne 'Install') {
        $cfg.InstanceId = $ExistingInstanceId
    }
    $existingId = $cfg.InstanceId
    if ($Action -eq 'Repair' -and -not $existingId) {
        Add-ValidationError $errors 'Repair needs an installed instance. Choose one from the list.'
    }

    $installErrors = Test-SafeTargetPath -Path $cfg.InstallDir -Label 'Install directory' -MaxLength $script:MaxInstallPathLength -AllowMissing
    foreach ($e in $installErrors) { Add-ValidationError $errors $e }
    if (-not (Test-OneDrivePath $cfg.InstallDir) -and -not (Test-IsProtectedSystemPath $cfg.InstallDir)) {
        $free = Get-FreeDiskBytes $cfg.InstallDir
        if ($free -gt 0 -and $free -lt $script:MinFreeDiskBytes) {
            Add-ValidationError $errors ("The install drive has only " + (Format-ByteSize $free) + ' free. At least ' + (Format-ByteSize $script:MinFreeDiskBytes) + ' is required.')
        }
        if (-not (Test-WritableLocation $cfg.InstallDir)) {
            Add-ValidationError $errors ('The install directory is not writable. Choose a folder you own, for example ' + (Join-Path $env:USERPROFILE 'ai-town') + '.')
        }
    }

    $installExists = Test-Path -LiteralPath $cfg.InstallDir
    $installMarker = if ($installExists) { Read-InstanceConfig $cfg.InstallDir } else { $null }
    if ($Action -eq 'Install') {
        if ($installExists) {
            if ($installMarker) {
                Add-ValidationError $errors 'This folder already contains an AI Town installation. Use Repair to rebuild it, or choose another folder.'
            } elseif (-not (Test-DirectoryEmpty $cfg.InstallDir)) {
                Add-ValidationError $errors 'The install directory already exists and is not empty. Choose an empty folder.'
            }
        }
    } else {
        if (-not $installExists) {
            Add-ValidationError $errors 'The install directory does not exist.'
        } elseif (-not $installMarker) {
            Add-ValidationError $errors 'This folder is not an AI Town installation (instance.json is missing).'
        } else {
            $markerId = [string](Get-JsonValue $installMarker 'InstanceId' '')
            if ($existingId -and $markerId -and $markerId -ne $existingId) {
                Add-ValidationError $errors 'The selected instance does not match the install folder.'
            }
            if (-not $existingId) { $existingId = $markerId }
        }
    }

    $homeErrors = Test-SafeTargetPath -Path $cfg.AppHome -Label 'App Home' -MaxLength 120 -AllowMissing
    foreach ($e in $homeErrors) { Add-ValidationError $errors $e }
    if ($cfg.AppHome -and (Get-PathKey $cfg.AppHome) -eq (Get-PathKey $cfg.InstallDir)) {
        Add-ValidationError $errors 'App Home must be different from the install directory.'
    }
    if ($env:USERPROFILE -and -not (Test-PathUnder $cfg.AppHome $env:USERPROFILE)) {
        Add-ValidationError $errors ('App Home must be inside your user profile: ' + $env:USERPROFILE)
    }
    if (Test-OneDrivePath $env:USERPROFILE) {
        Add-ValidationError $errors 'Your user profile is redirected into OneDrive. Move the profile off OneDrive before installing.'
    }
    if ($cfg.AppHome -and -not (Test-MarkerOwnership $cfg.AppHome $script:HomeMarker $existingId)) {
        Add-ValidationError $errors 'App Home belongs to a different AI Town instance. Choose a different App Home.'
    }
    if ($cfg.AppHome -and -not (Test-WritableLocation $cfg.AppHome)) {
        Add-ValidationError $errors 'App Home is not writable. Choose a folder under your user profile.'
    }

    $dataErrors = Test-SafeTargetPath -Path $cfg.AppData -Label 'AppData folder' -MaxLength 120 -AllowMissing
    foreach ($e in $dataErrors) { Add-ValidationError $errors $e }
    if ($cfg.AppData -and (Get-PathKey $cfg.AppData) -eq (Get-PathKey $cfg.InstallDir)) {
        Add-ValidationError $errors 'AppData must be different from the install directory.'
    }
    if ($cfg.AppData -and (Get-PathKey $cfg.AppData) -eq (Get-PathKey $cfg.AppHome)) {
        Add-ValidationError $errors 'AppData must be different from App Home.'
    }
    if ($env:LOCALAPPDATA -and -not (Test-OneDrivePath $env:LOCALAPPDATA)) {
        if ($cfg.AppData -and -not (Test-PathUnder $cfg.AppData $env:LOCALAPPDATA)) {
            Add-ValidationError $errors ('AppData must be inside ' + $env:LOCALAPPDATA + ' for this Windows account.')
        }
    } elseif ($env:LOCALAPPDATA) {
        Write-Log 'LocalAppData is redirected into OneDrive; AppData was validated outside OneDrive.' 'WARN'
    }
    if ($cfg.AppData -and -not (Test-MarkerOwnership $cfg.AppData $script:AppDataMarker $existingId)) {
        Add-ValidationError $errors 'AppData belongs to a different AI Town instance. Choose a different AppData folder.'
    }
    if ($cfg.AppData -and -not (Test-WritableLocation $cfg.AppData)) {
        Add-ValidationError $errors 'AppData is not writable. Choose a folder under AppData\Local.'
    }

    if ($Action -ne 'Uninstall') {
        if ($cfg.Port -lt 1024 -or $cfg.Port -gt 65535) {
            Add-ValidationError $errors 'Port must be between 1024 and 65535.'
        } else {
            $reserved = @(Get-ReservedPorts $existingId)
            if ($reserved.Contains([int]$cfg.Port)) {
                Add-ValidationError $errors ("Port " + $cfg.Port + ' is reserved by another AI Town instance.')
            }
            if (-not (Test-PortFree $cfg.Port)) {
                Add-ValidationError $errors ("Port " + $cfg.Port + ' is already in use. Use Auto-detect or choose another port.')
            }
        }
        try {
            $sourceValue = $cfg.ImportedSource
            if (-not $sourceValue) { $sourceValue = $cfg.ForkUrl }
            $source = Resolve-RepositoryInput -Value $sourceValue -DefaultUrl $cfg.ForkUrl
            if ($source.Kind -eq 'Directory' -and -not (Test-Path -LiteralPath $source.Path)) {
                Add-ValidationError $errors 'The imported repository folder does not exist.'
            }
        } catch {
            Add-ValidationError $errors $_.Exception.Message
        }
    }

    foreach ($record in (Get-InstanceRecords)) {
        if ($existingId -and $record.InstanceId -eq $existingId) { continue }
        if ((Get-PathKey $record.InstallDir) -eq (Get-PathKey $cfg.InstallDir)) {
            Add-ValidationError $errors ('Another AI Town instance already uses this install directory: ' + $record.InstallDir)
        }
        if ((Get-PathKey $record.AppHome) -eq (Get-PathKey $cfg.AppHome)) {
            Add-ValidationError $errors ('Another AI Town instance already uses this App Home: ' + $record.AppHome)
        }
        if ((Get-PathKey $record.AppData) -eq (Get-PathKey $cfg.AppData)) {
            Add-ValidationError $errors ('Another AI Town instance already uses this AppData folder: ' + $record.AppData)
        }
        if ($Action -ne 'Uninstall' -and $record.Port -eq $cfg.Port) {
            Add-ValidationError $errors ('Port ' + $cfg.Port + ' is already assigned to ' + $record.InstallDir + '.')
        }
    }
    return ,$errors
}

function Get-InstanceRecordForDir {
    param([string]$InstallDir)
    $key = Get-PathKey $InstallDir
    foreach ($record in (Get-InstanceRecords)) {
        if ((Get-PathKey $record.InstallDir) -eq $key) { return $record }
    }
    return $null
}

function Format-InstanceLabel {
    param($Record)
    if (-not $Record) { return '' }
    return (($Record.InstallDir) + '  [port ' + $Record.Port + ']')
}


# ---------------------------------------------------------------------------
# Dependency bootstrapping, repository import, npm install, launchers.
# ---------------------------------------------------------------------------

function Get-ToolVersion {
    param(
        [string]$Executable,
        [string]$Argument = '--version'
    )
    if (-not $Executable -or -not (Test-Path -LiteralPath $Executable)) { return '' }
    $result = Invoke-CapturedProcess -FilePath $Executable -Arguments @($Argument)
    if ($result.ExitCode -eq 0 -and $result.Output) {
        return (($result.Output -split "`n")[0]).Trim()
    }
    return ''
}

function Get-NodeRuntime {
    param([string]$InstallDir)
    $candidates = New-Object System.Collections.Generic.List[string]
    $portable = Join-Path $InstallDir 'tools\node\node.exe'
    if (Test-Path -LiteralPath $portable) { $candidates.Add($portable) | Out-Null }
    $system = Get-Command node.exe -ErrorAction SilentlyContinue
    if ($system -and $system.Source) { $candidates.Add($system.Source) | Out-Null }
    if ($env:ProgramFiles) {
        $pfNode = Join-Path $env:ProgramFiles 'nodejs\node.exe'
        if (Test-Path -LiteralPath $pfNode) { $candidates.Add($pfNode) | Out-Null }
    }
    $seen = @{}
    foreach ($exe in $candidates) {
        $key = (Get-PathKey $exe)
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        if (-not (Test-Path -LiteralPath $exe)) { continue }
        $versionText = Get-ToolVersion $exe '-v'
        if ($versionText -match 'v?(\d+)\.') {
            $major = [int]$Matches[1]
            if ($major -ge $script:MinNodeMajor) {
                $nodeDir = Split-Path -Parent $exe
                $npm = Join-Path $nodeDir 'npm.cmd'
                if (-not (Test-Path -LiteralPath $npm)) {
                    $npmCmd = Get-Command npm.cmd -ErrorAction SilentlyContinue
                    if ($npmCmd) { $npm = $npmCmd.Source }
                }
                if (-not (Test-Path -LiteralPath $npm)) {
                    Write-Log ("Node.js at $exe has no npm.cmd; looking for another Node.js installation.") 'WARN'
                    continue
                }
                Write-Log ("Using Node.js $versionText from $exe")
                return [pscustomobject]@{
                    Exe     = $exe
                    NpmCmd  = $npm
                    Version = $versionText
                    Source  = 'system'
                }
            } else {
                Write-Log ("Node.js $versionText is older than required v$($script:MinNodeMajor); a private runtime will be installed.") 'WARN'
            }
        }
    }
    return (Install-PortableNode $InstallDir)
}

function Install-PortableNode {
    param([string]$InstallDir)
    $tools = Join-Path $InstallDir 'tools'
    $nodeDir = Join-Path $tools 'node'
    $nodeExe = Join-Path $nodeDir 'node.exe'
    if (Test-Path -LiteralPath $nodeExe) {
        $versionText = Get-ToolVersion $nodeExe '-v'
        if ($versionText -match 'v?(\d+)\.' -and [int]$Matches[1] -ge $script:MinNodeMajor) {
            return [pscustomobject]@{
                Exe     = $nodeExe
                NpmCmd  = (Join-Path $nodeDir 'npm.cmd')
                Version = $versionText
                Source  = 'portable'
            }
        }
        Remove-DirectoryWithRetry $nodeDir | Out-Null
    }
    if (-not [Environment]::Is64BitOperatingSystem) {
        throw 'AI Town needs 64-bit Windows. This computer is running a 32-bit operating system.'
    }
    New-DirectorySafe $tools
    $cache = Join-Path $InstallDir 'cache\downloads'
    New-DirectorySafe $cache
    try { [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12 } catch { }
    $majors = @($script:NodeMajor, 20, 24)
    $chosen = $null
    foreach ($major in $majors) {
        try {
            $baseUrl = "https://nodejs.org/dist/latest-v$major.x"
            Write-Log "Looking up the latest Node.js v$major.x release."
            $shasums = (Invoke-WebRequest -Uri ($baseUrl + '/SHASUMS256.txt') -UseBasicParsing -TimeoutSec 60).Content
            foreach ($line in ($shasums -split "`n")) {
                if ($line -match '^([0-9a-fA-F]{64})\s+\*?(node-v([0-9.]+)-win-x64\.zip)\s*$') {
                    $chosen = [pscustomobject]@{
                        BaseUrl  = $baseUrl
                        FileName = $Matches[2]
                        Sha256   = $Matches[1].ToLowerInvariant()
                        Version  = $Matches[3]
                    }
                    break
                }
            }
            if ($chosen) { break }
        } catch {
            Write-Log ("Node.js v$major.x lookup failed: " + $_.Exception.Message) 'WARN'
        }
    }
    if (-not $chosen) {
        throw 'Could not find a portable Node.js download. Check the internet connection, or install Node.js 18 or newer and run the installer again.'
    }
    Write-Log ("Selected Node.js v" + $chosen.Version + " (" + $chosen.FileName + ").")
    $zipPath = Join-Path $cache $chosen.FileName
    Invoke-Download -Url ($chosen.BaseUrl + '/' + $chosen.FileName) -Destination $zipPath -Sha256 $chosen.Sha256 -Label 'portable Node.js'
    $extractRoot = Join-Path $tools ('node.extract-' + [Guid]::NewGuid().ToString('N'))
    try {
        Expand-ZipArchive -ZipPath $zipPath -Destination $extractRoot
        $entries = @(Get-ChildItem -LiteralPath $extractRoot -Force)
        $sourceRoot = $extractRoot
        if ($entries.Count -eq 1 -and $entries[0].PSIsContainer) { $sourceRoot = $entries[0].FullName }
        if (-not (Test-Path -LiteralPath (Join-Path $sourceRoot 'node.exe'))) {
            throw 'The Node.js archive did not contain node.exe.'
        }
        if (Test-Path -LiteralPath $nodeDir) { Remove-DirectoryWithRetry $nodeDir | Out-Null }
        Move-Item -LiteralPath $sourceRoot -Destination $nodeDir -Force
    } finally {
        if (Test-Path -LiteralPath $extractRoot) { Remove-DirectoryWithRetry $extractRoot | Out-Null }
    }
    $exe = Join-Path $nodeDir 'node.exe'
    $npm = Join-Path $nodeDir 'npm.cmd'
    if (-not (Test-Path -LiteralPath $exe) -or -not (Test-Path -LiteralPath $npm)) {
        throw 'The portable Node.js runtime was extracted but node.exe or npm.cmd is missing.'
    }
    $versionText = Get-ToolVersion $exe '-v'
    Write-Log ("Installed private Node.js $versionText in $nodeDir")
    return [pscustomobject]@{
        Exe     = $exe
        NpmCmd  = $npm
        Version = $versionText
        Source  = 'portable'
    }
}

function Install-MinGit {
    param([string]$InstallDir)
    Write-Log 'Git is not installed. Downloading a private MinGit runtime.'
    $tools = Join-Path $InstallDir 'tools'
    New-DirectorySafe $tools
    $cache = Join-Path $InstallDir 'cache\downloads'
    New-DirectorySafe $cache
    $headers = @{ 'User-Agent' = 'AITownForge-Installer/1.0'; 'Accept' = 'application/vnd.github+json' }
    $release = Invoke-RestMethod -Uri 'https://api.github.com/repos/git-for-windows/git/releases/latest' -Headers $headers -Method Get -TimeoutSec 60
    $asset = $null
    foreach ($candidate in @($release.assets)) {
        if ($candidate.name -match '^MinGit-.*-64-bit\.zip$' -and $candidate.name -notmatch '(?i)busybox') {
            $asset = $candidate
            break
        }
    }
    if (-not $asset) { throw 'Could not find the MinGit 64-bit download in the latest Git for Windows release.' }
    $zipPath = Join-Path $cache $asset.name
    Invoke-Download -Url $asset.browser_download_url -Destination $zipPath -Label 'MinGit'
    $gitDir = Join-Path $tools 'git'
    $extractRoot = Join-Path $tools ('git.extract-' + [Guid]::NewGuid().ToString('N'))
    try {
        Expand-ZipArchive -ZipPath $zipPath -Destination $extractRoot
        $sourceRoot = $extractRoot
        if (-not (Test-Path -LiteralPath (Join-Path $sourceRoot 'cmd\git.exe'))) {
            $dirs = @(Get-ChildItem -LiteralPath $extractRoot -Directory -Force)
            if ($dirs.Count -eq 1 -and (Test-Path -LiteralPath (Join-Path $dirs[0].FullName 'cmd\git.exe'))) {
                $sourceRoot = $dirs[0].FullName
            }
        }
        if (Test-Path -LiteralPath $gitDir) { Remove-DirectoryWithRetry $gitDir | Out-Null }
        Move-Item -LiteralPath $sourceRoot -Destination $gitDir -Force
    } finally {
        if (Test-Path -LiteralPath $extractRoot) { Remove-DirectoryWithRetry $extractRoot | Out-Null }
    }
    $gitExe = Join-Path $gitDir 'cmd\git.exe'
    if (-not (Test-Path -LiteralPath $gitExe)) { throw 'MinGit was extracted but cmd\git.exe is missing.' }
    Write-Log ("Installed private Git in $gitDir")
    return $gitExe
}

function Get-GitRuntime {
    param([string]$InstallDir)
    $candidates = New-Object System.Collections.Generic.List[string]
    $portable = Join-Path $InstallDir 'tools\git\cmd\git.exe'
    if (Test-Path -LiteralPath $portable) { $candidates.Add($portable) | Out-Null }
    $system = Get-Command git.exe -ErrorAction SilentlyContinue
    if ($system -and $system.Source) { $candidates.Add($system.Source) | Out-Null }
    foreach ($exe in $candidates) {
        if (-not (Test-Path -LiteralPath $exe)) { continue }
        $versionText = Get-ToolVersion $exe '--version'
        if ($versionText) {
            Write-Log ("Using $versionText from $exe")
            return [pscustomobject]@{ Exe = $exe; Version = $versionText; Source = 'git' }
        }
    }
    try {
        $gitExe = Install-MinGit $InstallDir
        $versionText = Get-ToolVersion $gitExe '--version'
        return [pscustomobject]@{ Exe = $gitExe; Version = $versionText; Source = 'portable' }
    } catch {
        Write-Log ('Git could not be installed: ' + $_.Exception.Message) 'WARN'
        return $null
    }
}

function Invoke-GitWithRetry {
    param(
        [string]$GitExe,
        [string[]]$Arguments,
        [string]$WorkingDirectory = '',
        [string]$CleanTarget = ''
    )
    if (-not $GitExe) { return 1 }
    $first = @('-c', 'core.longpaths=true') + $Arguments
    $code = Invoke-LoggedProcess -FilePath $GitExe -Arguments $first -WorkingDirectory $WorkingDirectory -DisplayName 'git'
    if ($code -eq 0) { return 0 }
    Write-Log 'Git failed. Retrying with the OpenSSL TLS backend (helps with some certificate setups).' 'WARN'
    if ($CleanTarget -and (Test-Path -LiteralPath $CleanTarget)) {
        Remove-DirectoryWithRetry $CleanTarget | Out-Null
    }
    $second = @('-c', 'core.longpaths=true', '-c', 'http.sslBackend=openssl') + $Arguments
    return (Invoke-LoggedProcess -FilePath $GitExe -Arguments $second -WorkingDirectory $WorkingDirectory -DisplayName 'git')
}

function Install-GitClone {
    param(
        [string]$GitExe,
        [string]$Url,
        [string]$Destination,
        [string]$Branch = ''
    )
    if (Test-Path -LiteralPath $Destination) {
        if (-not (Remove-DirectoryWithRetry $Destination)) {
            throw "Could not clear the old repository folder: $Destination"
        }
    }
    $parent = Split-Path -Parent $Destination
    if ($parent) { New-DirectorySafe $parent }
    $cloneArgs = @('clone', '--depth', '1', '--no-tags')
    if ($Branch) { $cloneArgs += @('--branch', $Branch) }
    $cloneArgs += @('--', $Url, $Destination)
    $code = Invoke-GitWithRetry -GitExe $GitExe -Arguments $cloneArgs -CleanTarget $Destination
    if ($code -ne 0) {
        throw ("git clone failed with exit code $code. Check the URL, branch, network, and GitHub access.")
    }
    if (-not (Test-Path -LiteralPath (Join-Path $Destination 'package.json'))) {
        throw 'The downloaded repository does not contain package.json. Is this the AI Town repository?'
    }
}

function Get-GitHubDefaultBranch {
    param([string]$Owner, [string]$Repo)
    try {
        $headers = @{ 'User-Agent' = 'AITownForge-Installer/1.0'; 'Accept' = 'application/vnd.github+json' }
        $info = Invoke-RestMethod -Uri ("https://api.github.com/repos/$Owner/$Repo") -Headers $headers -Method Get -TimeoutSec 30
        $branch = [string](Get-JsonValue $info 'default_branch' 'main')
        if ($branch) { return $branch }
    } catch { }
    return 'main'
}

function Import-RepoDirectory {
    param(
        [string]$Source,
        [string]$Destination
    )
    $sourceFull = (Get-NormalizedPath $Source).TrimEnd('\')
    $destFull = (Get-NormalizedPath $Destination).TrimEnd('\')
    if (-not $sourceFull -or -not (Test-Path -LiteralPath $sourceFull)) {
        throw "The imported folder does not exist: $Source"
    }
    if ($sourceFull.Equals($destFull, [System.StringComparison]::OrdinalIgnoreCase) -or (Test-PathUnder $destFull $sourceFull)) {
        throw 'The imported folder cannot be the install repository folder or a parent of it.'
    }
    if (Test-PathUnder $sourceFull $destFull) {
        throw 'The imported folder cannot be inside the folder that is about to be replaced.'
    }
    if (Test-Path -LiteralPath $Destination) { Remove-DirectoryWithRetry $Destination | Out-Null }
    New-DirectorySafe $Destination
    Copy-DirectoryContents -Source $sourceFull -Destination $Destination -ExcludeDirs @('node_modules', 'dist', '.vite', 'coverage', '.next', '.vercel') -ExcludeFiles @('*.log')
    if (-not (Test-Path -LiteralPath (Join-Path $Destination 'package.json'))) {
        throw 'The imported folder does not contain package.json. Is this the AI Town repository?'
    }
}

function Import-RepoZip {
    param(
        [string]$ZipPath,
        [string]$Destination,
        [string]$TempRoot
    )
    $extract = Join-Path $TempRoot ('zip-' + [Guid]::NewGuid().ToString('N'))
    try {
        Expand-ZipArchive -ZipPath $ZipPath -Destination $extract
        $entries = @(Get-ChildItem -LiteralPath $extract -Force)
        $sourceRoot = $extract
        if ($entries.Count -eq 1 -and $entries[0].PSIsContainer) { $sourceRoot = $entries[0].FullName }
        if (-not (Test-Path -LiteralPath (Join-Path $sourceRoot 'package.json'))) {
            $found = Get-ChildItem -LiteralPath $extract -Filter 'package.json' -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($found) { $sourceRoot = Split-Path -Parent $found.FullName }
        }
        Import-RepoDirectory -Source $sourceRoot -Destination $Destination
    } finally {
        if (Test-Path -LiteralPath $extract) { Remove-DirectoryWithRetry $extract | Out-Null }
    }
}

function Install-GitHubArchive {
    param(
        [string]$Url,
        [string]$Destination,
        [string]$Branch = '',
        [string]$CacheDir,
        [string]$TempRoot
    )
    if ($Url -notmatch '^(?i)https?://github\.com/([^/]+)/([^/]+?)(?:\.git)?/?$') {
        throw 'Git is needed for this repository URL. Install Git for Windows, then run Repair.'
    }
    $owner = $Matches[1]
    $repo = $Matches[2]
    $branches = New-Object System.Collections.Generic.List[string]
    if ($Branch) { $branches.Add($Branch) | Out-Null }
    else {
        $branches.Add((Get-GitHubDefaultBranch $owner $repo)) | Out-Null
        if (-not $branches.Contains('main')) { $branches.Add('main') | Out-Null }
        if (-not $branches.Contains('master')) { $branches.Add('master') | Out-Null }
    }
    $lastError = $null
    foreach ($candidate in $branches) {
        $archiveUrl = "https://codeload.github.com/$owner/$repo/zip/refs/heads/$candidate"
        $zipPath = Join-Path $CacheDir ("repo-$owner-$repo-" + ($candidate -replace '[^A-Za-z0-9_.-]', '_') + '.zip')
        try {
            Write-Log "Downloading source archive for branch $candidate."
            Invoke-Download -Url $archiveUrl -Destination $zipPath -Label 'repository archive'
            Import-RepoZip -ZipPath $zipPath -Destination $Destination -TempRoot $TempRoot
            return
        } catch {
            $lastError = $_
            Write-Log ("Archive download for branch $candidate failed: " + $_.Exception.Message) 'WARN'
            if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue }
        }
    }
    throw ("Could not download the repository archive. Last error: " + $lastError.Exception.Message)
}

function Set-UpstreamRemote {
    param(
        $Git,
        [string]$RepoDir,
        [string]$UpstreamUrl
    )
    if (-not $UpstreamUrl) { return }
    if (-not $Git) { Write-Log 'Git is unavailable; the upstream remote was not configured.' 'WARN'; return }
    if (-not (Test-Path -LiteralPath (Join-Path $RepoDir '.git'))) {
        Write-Log 'The source was imported without .git; the upstream remote was not configured.' 'WARN'
        return
    }
    $result = Invoke-CapturedProcess -FilePath $Git.Exe -Arguments @('-C', $RepoDir, 'remote')
    if ($result.ExitCode -ne 0) {
        Write-Log 'Could not read Git remotes; skipping upstream configuration.' 'WARN'
        return
    }
    $hasUpstream = ($result.Output -split "`n" | ForEach-Object { $_.Trim() }) -contains 'upstream'
    if ($hasUpstream) {
        $code = Invoke-GitWithRetry -GitExe $Git.Exe -Arguments @('-C', $RepoDir, 'remote', 'set-url', 'upstream', $UpstreamUrl)
    } else {
        $code = Invoke-GitWithRetry -GitExe $Git.Exe -Arguments @('-C', $RepoDir, 'remote', 'add', 'upstream', $UpstreamUrl)
    }
    if ($code -eq 0) {
        Write-Log "Upstream remote set to $UpstreamUrl"
    } else {
        Write-Log 'The upstream remote could not be configured. The install can still run.' 'WARN'
    }
}

function Install-RepositorySource {
    param(
        $Config,
        $Node,
        $Git
    )
    $repoDir = Join-Path $Config.InstallDir 'repo'
    $tempRoot = Join-Path $Config.InstallDir 'temp'
    $cacheDir = Join-Path $Config.InstallDir 'cache\downloads'
    New-DirectorySafe $tempRoot
    New-DirectorySafe $cacheDir
    $sourceInput = $Config.ImportedSource
    if (-not $sourceInput) { $sourceInput = $Config.ForkUrl }
    $source = Resolve-RepositoryInput -Value $sourceInput -DefaultUrl $Config.ForkUrl -DefaultBranch $Config.Branch
    $branch = $Config.Branch
    if (-not $branch -and $source.Branch) { $branch = $source.Branch }
    switch ($source.Kind) {
        'Git' {
            if ($Git) {
                Write-Log ("Cloning " + $source.Url)
                Install-GitClone -GitExe $Git.Exe -Url $source.Url -Destination $repoDir -Branch $branch
            } else {
                Write-Log 'Git is unavailable; using a source archive instead.' 'WARN'
                Install-GitHubArchive -Url $source.Url -Destination $repoDir -Branch $branch -CacheDir $cacheDir -TempRoot $tempRoot
            }
        }
        'Directory' {
            Write-Log ("Importing folder " + $source.Path)
            Import-RepoDirectory -Source $source.Path -Destination $repoDir
        }
        'ZipFile' {
            Write-Log ("Importing archive " + $source.Path)
            Import-RepoZip -ZipPath $source.Path -Destination $repoDir -TempRoot $tempRoot
        }
        'ZipUrl' {
            $zipPath = Join-Path $cacheDir ('import-' + [Guid]::NewGuid().ToString('N') + '.zip')
            Invoke-Download -Url $source.Url -Destination $zipPath -Label 'imported repository archive'
            Import-RepoZip -ZipPath $zipPath -Destination $repoDir -TempRoot $tempRoot
        }
        default {
            throw ('Unsupported repository source: ' + $source.Kind)
        }
    }
    if (-not (Test-Path -LiteralPath (Join-Path $repoDir 'package.json'))) {
        throw 'The repository was downloaded but package.json is missing.'
    }
    Set-UpstreamRemote -Git $Git -RepoDir $repoDir -UpstreamUrl $Config.UpstreamUrl
    $commit = Get-RepositoryCommit -RepoDir $repoDir -Git $Git
    if ($commit) { Write-Log ("Repository commit: $commit") }
}

function Get-RepositoryCommit {
    param(
        [string]$RepoDir,
        $Git
    )
    if (-not $Git) { return '' }
    if (-not (Test-Path -LiteralPath (Join-Path $RepoDir '.git'))) { return '' }
    $result = Invoke-CapturedProcess -FilePath $Git.Exe -Arguments @('-C', $RepoDir, 'rev-parse', '--short', 'HEAD')
    if ($result.ExitCode -eq 0) { return (($result.Output -split "`n")[0]).Trim() }
    return ''
}

function Get-UserRepoFiles {
    param(
        [string]$RepoDir,
        $Git
    )
    $files = New-Object System.Collections.Generic.List[string]
    $seen = @{}
    if ($Git -and (Test-Path -LiteralPath (Join-Path $RepoDir '.git'))) {
        $result = Invoke-CapturedProcess -FilePath $Git.Exe -Arguments @('-C', $RepoDir, '-c', 'core.quotepath=false', 'status', '--porcelain', '--untracked-files=all')
        if ($result.ExitCode -eq 0) {
            foreach ($line in ($result.Output -split "`n")) {
                if (-not $line -or $line.Length -lt 4) { continue }
                $rel = $line.Substring(3).Trim()
                if ($rel -match '^"(.*)"$') { $rel = $Matches[1] }
                if ($rel.Contains(' -> ')) {
                    $parts = $rel.Split(' -> ')
                    $rel = $parts[$parts.Length - 1].Trim('"')
                }
                $rel = $rel.TrimStart('\', '/')
                if (-not $rel) { continue }
                $skip = $false
                foreach ($prefix in @('.git/', 'node_modules/', 'dist/', '.vite/', 'coverage/', '.next/', '.vercel/')) {
                    if ($rel.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) { $skip = $true; break }
                }
                if ($rel -match '(?i)\.log$') { $skip = $true }
                if ($skip) { continue }
                $key = $rel.ToLowerInvariant()
                if (-not $seen.ContainsKey($key)) {
                    $seen[$key] = $true
                    $files.Add($rel) | Out-Null
                }
            }
        } else {
            Write-Log 'Could not read Git status for user-file preservation.' 'WARN'
        }
    }
    foreach ($envFile in @(Get-ChildItem -LiteralPath $RepoDir -File -Force -Filter '.env*' -ErrorAction SilentlyContinue)) {
        $rel = $envFile.Name
        $key = $rel.ToLowerInvariant()
        if (-not $seen.ContainsKey($key)) {
            $seen[$key] = $true
            $files.Add($rel) | Out-Null
        }
    }
    return $files
}

function Restore-RepairUserFiles {
    param(
        [string]$BackupDir,
        [string]$RepoDir,
        $RelativeFiles
    )
    $restored = 0
    foreach ($rel in $RelativeFiles) {
        if (-not $rel) { continue }
        $normalized = $rel.Replace('/', '\').TrimStart('\')
        if ($normalized.Split('\') -contains '..') { continue }
        $source = Join-Path $BackupDir $normalized
        if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { continue }
        $target = Join-Path $RepoDir $normalized
        $targetDir = Split-Path -Parent $target
        if ($targetDir) { New-DirectorySafe $targetDir }
        Copy-Item -LiteralPath $source -Destination $target -Force -ErrorAction Stop
        $restored++
    }
    if ($restored -gt 0) {
        Write-Log ("Restored $restored user file(s) from the previous repository.")
    } else {
        Write-Log 'No user-modified repository files needed restoration.'
    }
}

function Install-NodeModules {
    param(
        $Config,
        $Node,
        $Git
    )
    $repoDir = Join-Path $Config.InstallDir 'repo'
    $configDir = Join-Path $Config.InstallDir 'config'
    $cacheDir = Join-Path $Config.InstallDir 'cache\npm'
    $tempDir = Join-Path $Config.InstallDir 'temp\npm'
    New-DirectorySafe $configDir
    New-DirectorySafe $cacheDir
    New-DirectorySafe $tempDir
    $npmrcPath = Join-Path $configDir 'npmrc'
    $npmrc = @(
        'fund=false',
        'audit=false',
        'update-notifier=false',
        'progress=false',
        'loglevel=info'
    ) -join "`r`n"
    Write-Utf8File -Path $npmrcPath -Content $npmrc -Crlf
    $nodeDir = Split-Path -Parent $Node.Exe
    $gitPath = ''
    if ($Git) {
        $gitDir = Split-Path -Parent $Git.Exe
        $gitPath = $gitDir
        $mingw = Join-Path $Config.InstallDir 'tools\git\mingw64\bin'
        if (Test-Path -LiteralPath $mingw) { $gitPath = $gitPath + ';' + $mingw }
    }
    $pathValue = $nodeDir
    if ($gitPath) { $pathValue = $pathValue + ';' + $gitPath }
    $pathValue = $pathValue + ';' + $env:PATH
    $environment = @{
        'npm_config_cache'         = $cacheDir
        'npm_config_userconfig'    = $npmrcPath
        'npm_config_prefix'        = (Join-Path $Config.InstallDir 'tools\npm-global')
        'npm_config_fund'          = 'false'
        'npm_config_audit'         = 'false'
        'npm_config_update_notifier' = 'false'
        'npm_config_progress'      = 'false'
        'npm_config_loglevel'      = 'info'
        'TEMP'                     = $tempDir
        'TMP'                      = $tempDir
        'AI_TOWN_HOME'             = $Config.AppHome
        'AI_TOWN_APPDATA'          = $Config.AppData
        'PATH'                     = $pathValue
    }
    $npmVersion = Get-ToolVersion $Node.NpmCmd '--version'
    Write-Log ("Node.js: " + $Node.Version + " (" + $Node.Exe + ")")
    Write-Log ("npm: " + $npmVersion + " (" + $Node.NpmCmd + ")")
    Write-Log ("npm cache, config, temp, and global prefix all stay inside " + $Config.InstallDir)
    Write-Log 'Installing npm dependencies locally. This can take several minutes.'
    Write-ProgressLine 58 'Installing npm dependencies locally'
    $logCounter = 0
    $progress = 58
    $onOutput = {
        param($line)
        $script:NpmLogCounter = $script:NpmLogCounter + 1
        if (($script:NpmLogCounter % 25) -eq 0 -and $script:NpmProgress -lt 82) {
            $script:NpmProgress = $script:NpmProgress + 1
            Write-ProgressLine $script:NpmProgress 'Installing npm dependencies locally'
        }
    }
    $script:NpmLogCounter = 0
    $script:NpmProgress = 58
    $hasLock = Test-Path -LiteralPath (Join-Path $repoDir 'package-lock.json')
    $code = 1
    if ($hasLock) {
        Write-Log 'Using npm ci with the committed package-lock.json.'
        $code = Invoke-LoggedProcess -FilePath $Node.NpmCmd -Arguments @('ci', '--no-audit', '--no-fund') -WorkingDirectory $repoDir -Environment $environment -DisplayName 'npm' -OnOutput $onOutput
    } else {
        Write-Log 'package-lock.json was not found; using npm install.' 'WARN'
    }
    if ($code -ne 0) {
        Write-Log 'npm ci failed. Falling back to npm install.' 'WARN'
        $nodeModules = Join-Path $repoDir 'node_modules'
        if (Test-Path -LiteralPath $nodeModules) { Remove-DirectoryWithRetry $nodeModules | Out-Null }
        $script:NpmProgress = 58
        $code = Invoke-LoggedProcess -FilePath $Node.NpmCmd -Arguments @('install', '--no-audit', '--no-fund') -WorkingDirectory $repoDir -Environment $environment -DisplayName 'npm' -OnOutput $onOutput
    }
    if ($code -ne 0) {
        throw "npm dependency installation failed with exit code $code. The live log above contains the full npm error output."
    }
    $required = @(
        (Join-Path $repoDir 'node_modules\vite\bin\vite.js'),
        (Join-Path $repoDir 'node_modules\convex\bin\main.js'),
        (Join-Path $repoDir 'node_modules\.bin\concurrently.cmd')
    )
    foreach ($file in $required) {
        if (-not (Test-Path -LiteralPath $file)) {
            throw ("Dependency verification failed; missing " + $file)
        }
    }
    Write-Log 'Dependencies installed and verified.'
    Write-ProgressLine 84 'Dependencies installed'
}

function Save-InstanceConfig {
    param(
        $Config,
        [string]$Status
    )
    $existing = Read-InstanceConfig $Config.InstallDir
    $created = (Get-Date).ToString('o')
    if ($existing) {
        $existingCreated = [string](Get-JsonValue $existing 'CreatedAt' '')
        if ($existingCreated) { $created = $existingCreated }
    }
    $logPath = [string](Get-JsonValue $Config 'LogPath' '')
    $obj = New-InstanceConfigObject `
        -InstanceId $Config.InstanceId `
        -InstallDir $Config.InstallDir `
        -AppHome $Config.AppHome `
        -AppData $Config.AppData `
        -Port $Config.Port `
        -ForkUrl $Config.ForkUrl `
        -UpstreamUrl $Config.UpstreamUrl `
        -ImportedSource $Config.ImportedSource `
        -Branch $Config.Branch `
        -Status $Status `
        -NodeExe $Config.NodeExe `
        -NpmCmd $Config.NpmCmd `
        -GitExe $Config.GitExe `
        -BrowserProfile ([bool]$Config.BrowserProfile) `
        -LogPath $logPath
    $obj.CreatedAt = $created
    Write-JsonFile -Path (Join-Path $Config.InstallDir 'instance.json') -Object $obj
    Save-InstanceRecord $obj
    return $obj
}

function Copy-WorkerLog {
    param([string]$Destination)
    if (-not $script:LogPath -or -not (Test-Path -LiteralPath $script:LogPath)) { return '' }
    try {
        if ($script:LogWriter) { $script:LogWriter.Flush() }
        $dir = Split-Path -Parent $Destination
        if ($dir) { New-DirectorySafe $dir }
        Copy-Item -LiteralPath $script:LogPath -Destination $Destination -Force -ErrorAction Stop
        return $Destination
    } catch {
        try {
            $text = [System.IO.File]::ReadAllText($script:LogPath)
            Write-Utf8File -Path $Destination -Content $text
            return $Destination
        } catch {
            Write-Log ('Could not copy the log to ' + $Destination + ': ' + $_.Exception.Message) 'WARN'
            return ''
        }
    }
}

function New-LaunchMjsContent {
    return @'
import fs from 'node:fs';
import path from 'node:path';
import net from 'node:net';
import http from 'node:http';
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '..');
const configPath = path.join(root, 'instance.json');
if (!fs.existsSync(configPath)) {
  console.error('instance.json is missing. Run Repair.bat.');
  process.exit(1);
}
const cfg = JSON.parse(fs.readFileSync(configPath, 'utf8'));
const repo = cfg.RepoDir || path.join(root, 'repo');
const appHome = cfg.AppHome || path.join(root, 'home');
const appData = cfg.AppData || path.join(root, 'data');
const port = Number(cfg.Port) || 5173;
const basePath = '/ai-town/';
const url = `http://127.0.0.1:${port}${basePath}`;
const npmCmd = process.platform === 'win32' ? 'npm.cmd' : 'npm';

fs.mkdirSync(appHome, { recursive: true });
fs.mkdirSync(appData, { recursive: true });
const tempDir = path.join(appData, 'temp');
fs.mkdirSync(tempDir, { recursive: true });

const env = {
  ...process.env,
  AI_TOWN_HOME: appHome,
  AI_TOWN_APPDATA: appData,
  TEMP: tempDir,
  TMP: tempDir,
  npm_config_cache: path.join(root, 'cache', 'npm'),
  npm_config_userconfig: path.join(root, 'config', 'npmrc'),
  npm_config_update_notifier: 'false',
  PATH: path.dirname(process.execPath) + ';' + (process.env.PATH || ''),
};

function log(message) { console.log('[AI Town] ' + message); }

function fail(message) {
  console.error('[AI Town] ERROR: ' + message);
  process.exit(1);
}

const backendBin = path.join(repo, 'node_modules', 'convex', 'bin', 'main.js');
const frontendBin = path.join(repo, 'node_modules', 'vite', 'bin', 'vite.js');
if (!fs.existsSync(backendBin) || !fs.existsSync(frontendBin)) {
  fail('Dependencies are missing. Run Repair.bat to reinstall them.');
}

function portFree(value) {
  return new Promise((resolve) => {
    const server = net.createServer();
    server.once('error', () => resolve(false));
    server.once('listening', () => server.close(() => resolve(true)));
    server.listen(value, '127.0.0.1');
  });
}

function envHasConvex() {
  const envPath = path.join(repo, '.env.local');
  if (!fs.existsSync(envPath)) return false;
  const text = fs.readFileSync(envPath, 'utf8');
  return /^\s*CONVEX_DEPLOYMENT\s*=/m.test(text) && /^\s*VITE_CONVEX_URL\s*=/m.test(text);
}

function runConvexSetup() {
  log('First run: connecting this copy to a Convex deployment.');
  log('A browser window may open so you can sign in to Convex. This is a one-time step.');
  const result = spawnSync(npmCmd, ['run', 'predev'], { cwd: repo, env, stdio: 'inherit', shell: true });
  if (result.status !== 0) {
    fail('Convex setup did not complete. Run Launch.bat again after signing in, or run "npm run predev" in ' + repo + '.');
  }
  if (!envHasConvex()) {
    fail('Convex setup finished but .env.local has no VITE_CONVEX_URL. Open a terminal in ' + repo + ' and run "npx convex dev" once.');
  }
}

function waitForServer(timeoutMs) {
  return new Promise((resolve) => {
    const deadline = Date.now() + timeoutMs;
    const tick = () => {
      const request = http.get(url, (response) => {
        response.resume();
        resolve(true);
      });
      request.on('error', () => {
        if (Date.now() > deadline) { resolve(false); } else { setTimeout(tick, 500); }
      });
      request.setTimeout(2000, () => { request.destroy(); });
    };
    tick();
  });
}

function edgeExecutable() {
  const candidates = [];
  if (process.env['ProgramFiles(x86)']) candidates.push(path.join(process.env['ProgramFiles(x86)'], 'Microsoft', 'Edge', 'Application', 'msedge.exe'));
  if (process.env.ProgramFiles) candidates.push(path.join(process.env.ProgramFiles, 'Microsoft', 'Edge', 'Application', 'msedge.exe'));
  if (process.env.LOCALAPPDATA) candidates.push(path.join(process.env.LOCALAPPDATA, 'Microsoft', 'Edge', 'Application', 'msedge.exe'));
  for (const candidate of candidates) {
    if (fs.existsSync(candidate)) return candidate;
  }
  return '';
}

function openBrowser() {
  if (cfg.BrowserProfile !== false) {
    const edge = edgeExecutable();
    if (edge) {
      const profile = path.join(appHome, 'browser');
      fs.mkdirSync(profile, { recursive: true });
      try {
        const child = spawn(edge, ['--user-data-dir=' + profile, '--app=' + url, '--no-first-run', '--no-default-browser-check'], { detached: true, stdio: 'ignore' });
        child.on('error', () => {});
        child.unref();
        log('Opened the isolated AI Town browser window.');
        return;
      } catch (error) { }
    }
  }
  log('Opening ' + url + ' in the default browser.');
  try {
    const child = spawn('cmd.exe', ['/c', 'start', '', url], { detached: true, stdio: 'ignore' });
    child.on('error', () => {});
    child.unref();
  } catch (error) {
    log('Could not open a browser automatically. Open ' + url);
  }
}

let shuttingDown = false;
let backend = null;
let frontend = null;

function killTree(child) {
  if (!child || child.killed || !child.pid) return;
  if (process.platform === 'win32') {
    try { spawnSync('taskkill', ['/pid', String(child.pid), '/t', '/f'], { stdio: 'ignore' }); } catch (error) { }
  } else {
    try { child.kill('SIGTERM'); } catch (error) { }
  }
}

function shutdown(code) {
  if (shuttingDown) return;
  shuttingDown = true;
  killTree(backend);
  killTree(frontend);
  process.exit(code);
}

process.on('SIGINT', () => shutdown(0));
process.on('SIGTERM', () => shutdown(0));
process.on('uncaughtException', (error) => { console.error(error); shutdown(1); });

async function main() {
  if (!(await portFree(port))) {
    fail('Port ' + port + ' is already in use. Close the other AI Town instance or edit instance.json to use a different port.');
  }
  if (!envHasConvex()) {
    runConvexSetup();
  }
  log('Starting the Convex backend and the Vite web server on port ' + port + '.');
  backend = spawn(process.execPath, [backendBin, 'dev', '--tail-logs'], { cwd: repo, env, stdio: 'inherit' });
  frontend = spawn(process.execPath, [frontendBin, '--host', '127.0.0.1', '--port', String(port), '--strictPort'], { cwd: repo, env, stdio: 'inherit' });
  backend.on('error', (error) => { fail('Could not start Convex: ' + error.message); });
  frontend.on('error', (error) => { fail('Could not start Vite: ' + error.message); });
  backend.on('exit', (code) => {
    if (!shuttingDown) { log('The Convex backend stopped.'); shutdown(code || 1); }
  });
  frontend.on('exit', (code) => {
    if (!shuttingDown) { log('The web server stopped.'); shutdown(code || 0); }
  });
  const ready = await waitForServer(45000);
  if (ready) { log('AI Town is ready at ' + url); } else { log('The web server is still starting. Open ' + url + ' in a moment.'); }
  openBrowser();
  log('Keep this window open while you use AI Town. Close it or press Ctrl+C to stop.');
}

main().catch((error) => { console.error(error); shutdown(1); });
'@
}

function New-LaunchBatContent {
    param($Config)
    $nodeExe = [string]$Config.NodeExe
    if (-not $nodeExe -or $nodeExe -notmatch '^[\x00-\x7F]+$') { $nodeExe = 'node.exe' }
    $template = @'
@echo off
setlocal EnableExtensions DisableDelayedExpansion
title AI Town (port __PORT__)
set "INSTALL_ROOT=%~dp0"
if "%INSTALL_ROOT:~-1%"=="\" set "INSTALL_ROOT=%INSTALL_ROOT:~0,-1%"
set "PATH=%INSTALL_ROOT%\tools\node;%PATH%"
set "NODE_EXE=__NODE__"
if not exist "%NODE_EXE%" set "NODE_EXE=node.exe"
where node.exe >nul 2>&1
if errorlevel 1 (
    if not exist "%NODE_EXE%" (
        echo Node.js was not found. Run Repair.bat to restore the local runtime.
        pause
        exit /b 1
    )
)
if not exist "%INSTALL_ROOT%\engine\launch.mjs" (
    echo The AI Town launcher is missing. Run Repair.bat.
    pause
    exit /b 1
)
if not exist "%INSTALL_ROOT%\repo\node_modules\vite\bin\vite.js" (
    echo AI Town dependencies are missing. Run Repair.bat.
    pause
    exit /b 1
)
"%NODE_EXE%" "%INSTALL_ROOT%\engine\launch.mjs"
set "CODE=%ERRORLEVEL%"
if not "%CODE%"=="0" (
    echo.
    echo AI Town stopped with exit code %CODE%.
    pause
)
exit /b %CODE%
'@
    return $template.Replace('__PORT__', [string]$Config.Port).Replace('__NODE__', $nodeExe)
}

function New-RepairBatContent {
    return @'
@echo off
setlocal EnableExtensions DisableDelayedExpansion
title AI Town - Repair
set "INSTALL_ROOT=%~dp0"
if "%INSTALL_ROOT:~-1%"=="\" set "INSTALL_ROOT=%INSTALL_ROOT:~0,-1%"
set "ENGINE=%INSTALL_ROOT%\engine\installer.ps1"
if not exist "%ENGINE%" (
    echo The repair engine is missing. Run installer.bat and choose Repair.
    pause
    exit /b 1
)
set "ASSUME=0"
if /I "%~1"=="--yes" set "ASSUME=1"
if "%ASSUME%"=="1" goto :run
echo.
echo Repair rebuilds the repository and node_modules.
echo Your App Home, browser data, and modified/untracked repository files are preserved.
echo.
set /p "ANSWER=Continue? [y/N] "
if /I not "%ANSWER%"=="y" exit /b 0
:run
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%ENGINE%" -Unattended -Action Repair -InstanceDir "%INSTALL_ROOT%" -Yes
set "CODE=%ERRORLEVEL%"
echo.
if not "%CODE%"=="0" (
    echo Repair failed. Review the log above or in the AppData logs folder.
    pause
) else (
    echo Repair completed successfully.
)
exit /b %CODE%
'@
}

function New-UninstallBatContent {
    param($Config)
    $id = [string](Get-JsonValue $Config 'InstanceId' '')
    $template = @'
@echo off
setlocal EnableExtensions DisableDelayedExpansion
title AI Town - Uninstall
set "INSTALL_ROOT=%~dp0"
if "%INSTALL_ROOT:~-1%"=="\" set "INSTALL_ROOT=%INSTALL_ROOT:~0,-1%"
set "ENGINE=%INSTALL_ROOT%\engine\installer.ps1"
if not exist "%ENGINE%" (
    echo The uninstall engine is missing. Run installer.bat and choose Uninstall.
    pause
    exit /b 1
)
set "SAFE_TEMP=%PUBLIC%\AITownForge\Temp"
if not defined PUBLIC set "SAFE_TEMP=%SystemDrive%\Users\Public\AITownForge\Temp"
echo "%SAFE_TEMP%" | findstr /I /C:"\OneDrive" >nul && set "SAFE_TEMP=%SystemDrive%\AITownForge\Temp"
if not exist "%SAFE_TEMP%" mkdir "%SAFE_TEMP%" >nul 2>&1
set "TEMP_ENGINE=%SAFE_TEMP%\uninstall-__ID__.ps1"
copy /y "%ENGINE%" "%TEMP_ENGINE%" >nul
if errorlevel 1 (
    echo Could not stage the uninstall engine in %SAFE_TEMP%.
    pause
    exit /b 1
)
set "ASSUME=0"
set "PURGE="
if /I "%~1"=="--yes" set "ASSUME=1"
if /I "%~1"=="--purge" set "PURGE=-Purge"
if /I "%~2"=="--purge" set "PURGE=-Purge"
if "%ASSUME%"=="1" goto :run
echo.
echo This removes the repository, dependencies, tools, caches, and launchers.
echo Your App Home and AppData folder are kept unless you pass --purge.
echo.
set /p "ANSWER=Uninstall AI Town? [y/N] "
if /I not "%ANSWER%"=="y" exit /b 0
:run
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%TEMP_ENGINE%" -Unattended -Action Uninstall -InstanceDir "%INSTALL_ROOT%" -Yes %PURGE%
set "CODE=%ERRORLEVEL%"
del "%TEMP_ENGINE%" >nul 2>&1
echo.
if not "%CODE%"=="0" (
    echo Uninstall did not complete. Review the log above.
    pause
) else (
    echo Uninstall completed. The install folder is removed after this window closes.
)
exit /b %CODE%
'@
    return $template.Replace('__ID__', $id)
}

function New-ReadmeContent {
    param($Config)
    $lines = @(
        'AI Town - local installation',
        '============================',
        '',
        ('Install directory : ' + $Config.InstallDir),
        ('App Home          : ' + $Config.AppHome),
        ('AppData           : ' + $Config.AppData),
        ('Web port          : ' + $Config.Port),
        ('Fork / source     : ' + $Config.ForkUrl),
        ('Upstream          : ' + $Config.UpstreamUrl),
        '',
        'Launch.bat        Starts the app. The first launch asks you to sign in to',
        '                  Convex and creates the development deployment.',
        'Repair.bat        Rebuilds repo and node_modules. App Home and modified',
        '                  or untracked repository files are preserved.',
        'Uninstall.bat     Removes repo, dependencies, tools, and caches. App Home',
        '                  and AppData are kept unless --purge is passed.',
        '',
        'Coexistence notes',
        '-----------------',
        'Each AI Town instance must use its own install directory, App Home,',
        'AppData folder, and port. The installer refuses duplicates so different',
        'forks can run at the same time.',
        '',
        'First-run checklist',
        '-------------------',
        '1. Launch.bat signs in to Convex once and writes .env.local.',
        '2. The default LLM is Ollama. Install Ollama, run "ollama serve", then',
        '   "ollama pull llama3". Or configure OpenAI/Together with:',
        '   npx convex env set OPENAI_API_KEY <key>',
        '3. The app opens at http://127.0.0.1:<port>/ai-town/.',
        '',
        'Logs are stored in the AppData logs folder and in this folder under logs.',
        'OneDrive is never used for installed files; the installer rejects OneDrive',
        'paths and keeps caches, temp files, and dependencies inside these folders.',
        '',
        ('Generated by AI Town installer ' + $script:InstallerVersion + ' on ' + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))
    )
    return ($lines -join "`r`n")
}

function Write-EngineCopy {
    param([string]$InstallDir)
    $engineDir = Join-Path $InstallDir 'engine'
    New-DirectorySafe $engineDir
    $target = Join-Path $engineDir 'installer.ps1'
    if ($PSCommandPath -and (Test-Path -LiteralPath $PSCommandPath)) {
        $source = Get-NormalizedPath $PSCommandPath
        if ((Get-PathKey $source) -ne (Get-PathKey $target)) {
            Copy-Item -LiteralPath $source -Destination $target -Force -ErrorAction Stop
        }
    } elseif (-not (Test-Path -LiteralPath $target)) {
        Write-Log 'The installer engine copy is missing and the source script is unavailable.' 'WARN'
    }
}

function Write-RecoveryLaunchers {
    param($Config)
    Write-EngineCopy $Config.InstallDir
    Write-Utf8File -Path (Join-Path $Config.InstallDir 'Repair.bat') -Content (New-RepairBatContent) -Crlf
    Write-Utf8File -Path (Join-Path $Config.InstallDir 'Uninstall.bat') -Content (New-UninstallBatContent $Config) -Crlf
}

function Write-AllLaunchers {
    param($Config)
    Write-EngineCopy $Config.InstallDir
    $engineDir = Join-Path $Config.InstallDir 'engine'
    New-DirectorySafe $engineDir
    Write-Utf8File -Path (Join-Path $engineDir 'launch.mjs') -Content (New-LaunchMjsContent)
    Write-Utf8File -Path (Join-Path $Config.InstallDir 'Launch.bat') -Content (New-LaunchBatContent $Config) -Crlf
    Write-Utf8File -Path (Join-Path $Config.InstallDir 'Repair.bat') -Content (New-RepairBatContent) -Crlf
    Write-Utf8File -Path (Join-Path $Config.InstallDir 'Uninstall.bat') -Content (New-UninstallBatContent $Config) -Crlf
    Write-Utf8File -Path (Join-Path $Config.InstallDir 'README.txt') -Content (New-ReadmeContent $Config) -Crlf
}


# ---------------------------------------------------------------------------
# Install, repair, uninstall, worker entry point, reports, unattended mode.
# ---------------------------------------------------------------------------

$script:WorkerInfo = @{
    NodeVersion    = ''
    GitVersion     = ''
    RepoCommit     = ''
    InstallLogPath = ''
    WorkerLogPath  = ''
}

function New-WorkerReport {
    param(
        $Config,
        $Result,
        [string]$Action
    )
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('AI Town installer report') | Out-Null
    $lines.Add('=======================') | Out-Null
    $lines.Add('') | Out-Null
    $lines.Add('Action       : ' + $Action) | Out-Null
    $lines.Add('Result       : ' + $(if ($Result.Success) { 'SUCCESS' } else { 'FAILED' })) | Out-Null
    if ($Result.Message) { $lines.Add('Message      : ' + $Result.Message) | Out-Null }
    if ($Result.Error) { $lines.Add('Error        : ' + $Result.Error) | Out-Null }
    $lines.Add('') | Out-Null
    $lines.Add('Install dir  : ' + $Config.InstallDir) | Out-Null
    $lines.Add('App Home     : ' + $Config.AppHome) | Out-Null
    $lines.Add('AppData      : ' + $Config.AppData) | Out-Null
    $lines.Add('Port         : ' + $Config.Port) | Out-Null
    $lines.Add('Fork / import: ' + $Config.ForkUrl) | Out-Null
    if ($Config.ImportedSource) { $lines.Add('Imported     : ' + $Config.ImportedSource) | Out-Null }
    $lines.Add('Upstream     : ' + $Config.UpstreamUrl) | Out-Null
    $lines.Add('') | Out-Null
    $lines.Add('Node.js      : ' + $script:WorkerInfo.NodeVersion) | Out-Null
    $lines.Add('Git          : ' + $script:WorkerInfo.GitVersion) | Out-Null
    $lines.Add('Commit       : ' + $script:WorkerInfo.RepoCommit) | Out-Null
    $lines.Add('Log          : ' + $Result.LogPath) | Out-Null
    if ($Result.InstallLogPath) { $lines.Add('Install log  : ' + $Result.InstallLogPath) | Out-Null }
    $lines.Add('') | Out-Null
    if ($Action -eq 'Uninstall') {
        $lines.Add('The repository, dependencies, tools, and caches were removed.') | Out-Null
        $lines.Add('App Home and AppData are kept unless --purge was selected.') | Out-Null
        $lines.Add(('App Home kept at: ' + $Config.AppHome)) | Out-Null
    } else {
        $lines.Add('Next steps') | Out-Null
        $lines.Add('----------') | Out-Null
        $lines.Add('1. Open Launch.bat. On the first run it signs in to Convex once and') | Out-Null
        $lines.Add('   initializes the development deployment.') | Out-Null
        $lines.Add('2. The default LLM is Ollama. Install Ollama, run "ollama serve", and') | Out-Null
        $lines.Add('   "ollama pull llama3". For OpenAI or Together.ai, use:') | Out-Null
        $lines.Add('   npx convex env set OPENAI_API_KEY <key>') | Out-Null
        $lines.Add('3. The app runs at http://127.0.0.1:' + $Config.Port + '/ai-town/') | Out-Null
        $lines.Add('') | Out-Null
        $lines.Add('Use Repair.bat to rebuild while keeping App Home and user edits.') | Out-Null
        $lines.Add('Use Uninstall.bat to remove the repository and dependencies.') | Out-Null
    }
    $lines.Add('') | Out-Null
    $lines.Add('OneDrive guard: installed files, caches, logs, and temp files stay out') | Out-Null
    $lines.Add('of OneDrive. All chosen paths were validated before any write.') | Out-Null
    return ($lines -join "`r`n")
}

function New-WorkerResult {
    param([string]$Action, $Config)
    return [pscustomobject]@{
        Success        = $false
        Action         = $Action
        Message        = ''
        Error          = ''
        InstallDir     = $Config.InstallDir
        AppHome        = $Config.AppHome
        AppData        = $Config.AppData
        Port           = $Config.Port
        LogPath        = ''
        WorkerLogPath  = $script:LogPath
        InstallLogPath = ''
        Report         = ''
        NodeVersion    = $script:WorkerInfo.NodeVersion
        GitVersion     = $script:WorkerInfo.GitVersion
        RepoCommit     = $script:WorkerInfo.RepoCommit
    }
}

function Write-WorkerResultFile {
    param(
        [string]$ResultPath,
        $Result,
        [string]$Report
    )
    if (-not $ResultPath) { return }
    $Result.Report = $Report
    $dir = Split-Path -Parent $ResultPath
    if ($dir) { New-DirectorySafe $dir }
    Write-JsonFile -Path $ResultPath -Object $Result
}

function Initialize-WorkerEnvironment {
    param($Config)
    $tempDir = Join-Path $Config.InstallDir 'temp'
    if (-not (Test-Path -LiteralPath $Config.InstallDir)) {
        $tempDir = Get-SafeTempRoot
    }
    New-DirectorySafe $tempDir
    $script:WorkerTempDir = $tempDir
    $env:TEMP = $tempDir
    $env:TMP = $tempDir
    $env:AI_TOWN_HOME = $Config.AppHome
    $env:AI_TOWN_APPDATA = $Config.AppData
    $env:npm_config_cache = (Join-Path $Config.InstallDir 'cache\npm')
    $env:npm_config_userconfig = (Join-Path $Config.InstallDir 'config\npmrc')
    $env:npm_config_update_notifier = 'false'
    $env:npm_config_fund = 'false'
    $env:npm_config_audit = 'false'
    $env:GIT_TERMINAL_PROMPT = '0'
    try { [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12 } catch { }
    Write-Log ("Using temporary directory: " + $tempDir)
}

function Write-InstallManifest {
    param(
        $Config,
        $Node,
        $Git
    )
    $manifest = [pscustomobject]@{
        InstallerVersion = $script:InstallerVersion
        SchemaVersion    = $script:SchemaVersion
        InstanceId       = $Config.InstanceId
        InstallDir       = $Config.InstallDir
        AppHome          = $Config.AppHome
        AppData          = $Config.AppData
        Port             = $Config.Port
        ForkUrl          = $Config.ForkUrl
        UpstreamUrl      = $Config.UpstreamUrl
        NodeVersion      = $script:WorkerInfo.NodeVersion
        NodeExe          = $Config.NodeExe
        GitVersion       = $script:WorkerInfo.GitVersion
        GitExe           = $Config.GitExe
        RepoCommit       = $script:WorkerInfo.RepoCommit
        InstalledAt      = (Get-Date).ToString('o')
    }
    Write-JsonFile -Path (Join-Path $Config.InstallDir 'manifest.json') -Object $manifest
}

function Invoke-InstallAction {
    param($Config)
    $errors = Test-InstallConfiguration -Config $Config -Action 'Install'
    if ($errors.Count -gt 0) {
        throw (($errors | ForEach-Object { '- ' + $_ }) -join "`r`n")
    }
    Write-ProgressLine 2 'Creating installation folders'
    New-DirectorySafe $Config.InstallDir
    New-DirectorySafe $Config.AppHome
    New-DirectorySafe $Config.AppData
    if (-not $Config.InstanceId) { $Config.InstanceId = New-RandomId }
    Write-OwnershipMarker -Folder $Config.AppHome -MarkerName $script:HomeMarker -InstanceId $Config.InstanceId
    Write-OwnershipMarker -Folder $Config.AppData -MarkerName $script:AppDataMarker -InstanceId $Config.InstanceId
    $null = Save-InstanceConfig -Config $Config -Status 'installing'
    Write-RecoveryLaunchers $Config
    Write-Log 'Recovery launchers written (Repair.bat, Uninstall.bat).'

    Write-ProgressLine 10 'Preparing the Node.js runtime'
    $node = Get-NodeRuntime $Config.InstallDir
    $Config.NodeExe = $node.Exe
    $Config.NpmCmd = $node.NpmCmd
    $script:WorkerInfo.NodeVersion = $node.Version

    Write-ProgressLine 22 'Preparing Git'
    $git = Get-GitRuntime $Config.InstallDir
    if ($git) {
        $Config.GitExe = $git.Exe
        $script:WorkerInfo.GitVersion = $git.Version
    }

    Write-ProgressLine 30 'Downloading the repository'
    Install-RepositorySource -Config $Config -Node $node -Git $git
    $script:WorkerInfo.RepoCommit = Get-RepositoryCommit -RepoDir (Join-Path $Config.InstallDir 'repo') -Git $git

    Write-ProgressLine 55 'Installing dependencies'
    Install-NodeModules -Config $Config -Node $node -Git $git

    Write-ProgressLine 86 'Writing launchers and configuration'
    Write-AllLaunchers $Config
    Write-InstallManifest -Config $Config -Node $node -Git $git
    $logCopy = Copy-WorkerLog (Join-Path $Config.InstallDir ('logs\install-' + (Get-Date).ToString('yyyyMMdd-HHmmss') + '.log'))
    $script:WorkerInfo.InstallLogPath = $logCopy
    $Config.LogPath = $logCopy
    $null = Save-InstanceConfig -Config $Config -Status 'installed'
    Write-ProgressLine 100 'Installation complete'
    return 'AI Town was installed successfully.'
}

function Invoke-RepairAction {
    param($Config)
    $existing = Read-InstanceConfig $Config.InstallDir
    if (-not $existing) {
        throw 'This folder is not an AI Town installation. instance.json is missing.'
    }
    $Config.InstanceId = [string](Get-JsonValue $existing 'InstanceId' '')
    $Config.AppHome = [string](Get-JsonValue $existing 'AppHome' $Config.AppHome)
    $Config.AppData = [string](Get-JsonValue $existing 'AppData' $Config.AppData)
    if (-not $Config.NodeExe) { $Config.NodeExe = [string](Get-JsonValue $existing 'NodeExe' '') }
    if (-not $Config.GitExe) { $Config.GitExe = [string](Get-JsonValue $existing 'GitExe' '') }
    $errors = Test-InstallConfiguration -Config $Config -Action 'Repair' -ExistingInstanceId $Config.InstanceId
    if ($errors.Count -gt 0) {
        throw (($errors | ForEach-Object { '- ' + $_ }) -join "`r`n")
    }

    $null = Save-InstanceConfig -Config $Config -Status 'repairing'
    Write-RecoveryLaunchers $Config
    $stopped = Stop-ProcessesUsingPath -Path $Config.InstallDir -Force
    if ($stopped -gt 0) { Write-Log ("Stopped $stopped running AI Town process(es).") }

    Write-ProgressLine 8 'Preparing runtimes'
    $node = Get-NodeRuntime $Config.InstallDir
    $Config.NodeExe = $node.Exe
    $Config.NpmCmd = $node.NpmCmd
    $script:WorkerInfo.NodeVersion = $node.Version
    $git = Get-GitRuntime $Config.InstallDir
    if ($git) {
        $Config.GitExe = $git.Exe
        $script:WorkerInfo.GitVersion = $git.Version
    }

    $repoDir = Join-Path $Config.InstallDir 'repo'
    $backupDir = $null
    $userFiles = @()
    if (Test-Path -LiteralPath $repoDir) {
        Write-ProgressLine 16 'Saving your modified and untracked repository files'
        $userFiles = @(Get-UserRepoFiles -RepoDir $repoDir -Git $git)
        Write-Log ("Found " + $userFiles.Count + ' user-modified or untracked file(s) to preserve.')
        $backupDir = Join-Path $Config.InstallDir ('repo.backup-' + (Get-Date).ToString('yyyyMMdd-HHmmss'))
        try {
            Move-Item -LiteralPath $repoDir -Destination $backupDir -Force -ErrorAction Stop
        } catch {
            throw ('Could not move the old repository aside: ' + $_.Exception.Message + ' Close AI Town and try Repair again.')
        }
        Write-Log ("Previous repository moved to " + $backupDir)
    }

    try {
        Write-ProgressLine 30 'Downloading a fresh repository'
        Install-RepositorySource -Config $Config -Node $node -Git $git
        $script:WorkerInfo.RepoCommit = Get-RepositoryCommit -RepoDir $repoDir -Git $git
        if ($backupDir) {
            Write-ProgressLine 45 'Restoring your repository files'
            Restore-RepairUserFiles -BackupDir $backupDir -RepoDir $repoDir -RelativeFiles $userFiles
        }
        Write-ProgressLine 55 'Reinstalling dependencies'
        Install-NodeModules -Config $Config -Node $node -Git $git
        Write-ProgressLine 86 'Writing launchers and configuration'
        Write-AllLaunchers $Config
        Write-InstallManifest -Config $Config -Node $node -Git $git
        $logCopy = Copy-WorkerLog (Join-Path $Config.InstallDir ('logs\repair-' + (Get-Date).ToString('yyyyMMdd-HHmmss') + '.log'))
        $script:WorkerInfo.InstallLogPath = $logCopy
        $Config.LogPath = $logCopy
        $null = Save-InstanceConfig -Config $Config -Status 'installed'
        if ($backupDir -and (Test-Path -LiteralPath $backupDir)) {
            Remove-DirectoryWithRetry $backupDir | Out-Null
        }
        Write-ProgressLine 100 'Repair complete'
        return 'Repair completed successfully. Your App Home and user files were preserved.'
    } catch {
        $failure = $_
        Write-Log ('Repair failed: ' + $failure.Exception.Message) 'ERROR'
        if ($backupDir -and (Test-Path -LiteralPath $backupDir)) {
            Write-Log 'Rolling back to the previous repository.' 'WARN'
            if (Test-Path -LiteralPath $repoDir) { Remove-DirectoryWithRetry $repoDir | Out-Null }
            try {
                Move-Item -LiteralPath $backupDir -Destination $repoDir -Force -ErrorAction Stop
                Write-Log 'Rollback completed; the previous installation is still available.' 'WARN'
                $null = Save-InstanceConfig -Config $Config -Status 'installed'
            } catch {
                Write-Log ('Rollback failed: ' + $_.Exception.Message) 'ERROR'
            }
        } else {
            $null = Save-InstanceConfig -Config $Config -Status 'failed'
        }
        throw $failure
    }
}

function Invoke-UninstallAction {
    param(
        $Config,
        [switch]$Purge
    )
    $installRoot = Get-NormalizedPath $Config.InstallDir
    if (-not $installRoot) {
        throw 'The install directory is missing from the job configuration.'
    }
    if (Test-OneDrivePath $installRoot) {
        throw 'Uninstall refused: the install directory is inside OneDrive.'
    }
    if (Test-IsProtectedSystemPath $installRoot) {
        throw 'Uninstall refused: the install directory is a protected system location.'
    }
    $existing = Read-InstanceConfig $installRoot
    if (-not $existing) {
        throw 'This folder is not an AI Town installation. instance.json is missing.'
    }
    $markerInstall = [string](Get-JsonValue $existing 'InstallDir' '')
    if ($markerInstall -and (Get-PathKey $markerInstall) -ne (Get-PathKey $installRoot)) {
        throw 'instance.json points to a different install directory. Uninstall was refused for safety.'
    }
    $config = Get-NormalizedConfig $existing
    $config.InstallDir = $installRoot
    $config.RepoDir = (Join-Path $installRoot 'repo')
    $instanceId = [string]$config.InstanceId
    Write-Log ("Uninstalling instance " + $instanceId)
    $stopped = Stop-ProcessesUsingPath -Path $installRoot -Force
    if ($stopped -gt 0) { Write-Log ("Stopped $stopped running AI Town process(es).") }
    Write-ProgressLine 10 'Removing repository and dependencies'
    $allRemoved = $true
    foreach ($sub in @('repo', 'tools', 'cache', 'config', 'temp', 'logs')) {
        $target = Join-Path $installRoot $sub
        if (Test-Path -LiteralPath $target) {
            if (-not (Remove-DirectoryWithRetry $target)) { $allRemoved = $false }
        }
    }
    if (-not $allRemoved) {
        throw 'Some installed files are still in use. Close AI Town and every terminal in the install folder, then run Uninstall again.'
    }
    Write-ProgressLine 55 'Removing launchers and registration'
    foreach ($file in @('Launch.bat', 'Repair.bat', 'README.txt', 'manifest.json')) {
        $target = Join-Path $installRoot $file
        if (Test-Path -LiteralPath $target) {
            try { Remove-Item -LiteralPath $target -Force -ErrorAction Stop } catch { $allRemoved = $false }
        }
    }
    if (-not $allRemoved) {
        throw 'Some launcher files could not be removed. Close any open windows and run Uninstall again.'
    }
    $installedLogCopy = ''
    if (-not $Purge -and $config.AppData -and -not (Test-OneDrivePath $config.AppData) -and -not (Test-IsProtectedSystemPath $config.AppData)) {
        $installedLog = Join-Path $config.AppData ('logs\uninstall-' + (Get-Date).ToString('yyyyMMdd-HHmmss') + '.log')
        $installedLogCopy = Copy-WorkerLog $installedLog
        $script:WorkerInfo.InstallLogPath = $installedLogCopy
    }

    $purgeTargets = New-Object System.Collections.Generic.List[string]
    if ($Purge) {
        Write-ProgressLine 70 'Preparing App Home and AppData removal'
        if ($config.AppHome -and (Test-PathUnder $config.AppHome $env:USERPROFILE) -and (Test-MarkerOwnership $config.AppHome $script:HomeMarker $instanceId) -and -not (Test-OneDrivePath $config.AppHome) -and -not (Test-IsProtectedSystemPath $config.AppHome)) {
            $purgeTargets.Add($config.AppHome) | Out-Null
        } else {
            Write-Log ('Keeping App Home (no matching ownership marker or unsafe path): ' + $config.AppHome) 'WARN'
        }
        if ($config.AppData -and (Test-MarkerOwnership $config.AppData $script:AppDataMarker $instanceId) -and -not (Test-OneDrivePath $config.AppData) -and -not (Test-IsProtectedSystemPath $config.AppData)) {
            $purgeTargets.Add($config.AppData) | Out-Null
        } else {
            Write-Log ('Keeping AppData (no matching ownership marker or unsafe path): ' + $config.AppData) 'WARN'
        }
    } else {
        Write-Log ('Keeping App Home: ' + $config.AppHome)
        Write-Log ('Keeping AppData: ' + $config.AppData)
    }

    Write-ProgressLine 85 'Removing the instance marker'
    $markerPath = Join-Path $installRoot 'instance.json'
    if (Test-Path -LiteralPath $markerPath) {
        try { Remove-Item -LiteralPath $markerPath -Force -ErrorAction Stop } catch { $allRemoved = $false }
    }
    if (-not $allRemoved) {
        throw 'instance.json could not be removed. Close any program using the install folder and try again.'
    }
    Remove-InstanceRecord $instanceId
    Write-Log 'Registry entry removed.'

    $engineDir = Join-Path $installRoot 'engine'
    if (Test-Path -LiteralPath $engineDir) { Remove-DirectoryWithRetry $engineDir | Out-Null }

    foreach ($target in $purgeTargets) {
        Write-Log ("Scheduling removal of " + $target)
        Start-DeferredDelete $target
    }
    Write-Log ("Scheduling removal of the install folder: " + $installRoot)
    Start-DeferredDelete $installRoot
    Write-ProgressLine 100 'Uninstall complete'
    return 'AI Town was uninstalled. App Home and AppData were kept unless purge was selected.'
}

function Invoke-WorkerJob {
    param($Job)
    $action = [string](Get-JsonValue $Job 'Action' 'Install')
    $jobConfig = Get-JsonValue $Job 'Config' $null
    $config = Get-NormalizedConfig $jobConfig
    $logPath = [string](Get-JsonValue $Job 'LogPath' '')
    $resultPath = [string](Get-JsonValue $Job 'ResultPath' '')
    $console = [bool](Get-JsonValue $Job 'Console' $false)
    $purge = [bool](Get-JsonValue $Job 'Purge' $false)
    if (-not $logPath) { throw 'The installer job is missing its log path.' }
    Initialize-Log -Path $logPath -Console:$console -Header ($script:AppName + ' ' + $action)
    Write-Log ("Action: " + $action)
    Write-Log ("Install dir: " + $config.InstallDir)
    Write-Log ("App Home: " + $config.AppHome)
    Write-Log ("AppData: " + $config.AppData)
    Write-Log ("Port: " + $config.Port)
    Write-Log ("Fork/source: " + $config.ForkUrl)
    if ($config.ImportedSource) { Write-Log ("Imported source: " + $config.ImportedSource) }
    Write-Log ("Upstream: " + $config.UpstreamUrl)
    if (Test-OneDrivePath $config.InstallDir) {
        Write-Log 'The install directory is inside OneDrive. This is not allowed.' 'ERROR'
    }
    $result = New-WorkerResult -Action $action -Config $config
    try {
        Initialize-WorkerEnvironment $config
        $message = ''
        switch ($action) {
            'Install' {
                $message = Invoke-InstallAction $config
            }
            'Repair' {
                $message = Invoke-RepairAction $config
            }
            'Uninstall' {
                $message = Invoke-UninstallAction -Config $config -Purge:$purge
            }
            default {
                throw ('Unknown action: ' + $action)
            }
        }
        $result.Success = $true
        $result.Message = $message
        $result.LogPath = $script:WorkerInfo.InstallLogPath
        if (-not $result.LogPath) { $result.LogPath = $script:LogPath }
        $result.InstallLogPath = $script:WorkerInfo.InstallLogPath
        $result.NodeVersion = $script:WorkerInfo.NodeVersion
        $result.GitVersion = $script:WorkerInfo.GitVersion
        $result.RepoCommit = $script:WorkerInfo.RepoCommit
        $result.InstallDir = $config.InstallDir
        $result.AppHome = $config.AppHome
        $result.AppData = $config.AppData
        $result.Port = $config.Port
        $report = New-WorkerReport -Config $config -Result $result -Action $action
        Write-WorkerResultFile -ResultPath $resultPath -Result $result -Report $report
        Write-Log $message
        Write-Log ("Report written to " + $resultPath)
        Close-Log
        return 0
    } catch {
        $errorMessage = $_.Exception.Message
        Write-Log ($_.Exception.ToString()) 'ERROR'
        if ($_.ScriptStackTrace) { Write-Log $_.ScriptStackTrace 'ERROR' }
        $result.Success = $false
        $result.Message = 'The operation did not complete.'
        $result.Error = $errorMessage
        $result.LogPath = $script:LogPath
        $result.InstallLogPath = $script:WorkerInfo.InstallLogPath
        $result.NodeVersion = $script:WorkerInfo.NodeVersion
        $result.GitVersion = $script:WorkerInfo.GitVersion
        $result.RepoCommit = $script:WorkerInfo.RepoCommit
        $report = New-WorkerReport -Config $config -Result $result -Action $action
        Write-WorkerResultFile -ResultPath $resultPath -Result $result -Report $report
        Close-Log
        return 1
    }
}

function Invoke-Worker {
    param([string]$JobFile)
    $job = Read-JsonFile $JobFile
    if ($null -eq $job) {
        Write-Host ('The installer job file is missing or invalid: ' + $JobFile)
        exit 1
    }
    $code = Invoke-WorkerJob $job
    exit $code
}

function Invoke-Unattended {
    $action = $Action
    if (-not $action) { throw 'Use -Action Install, Repair, or Uninstall.' }
    $install = ''
    if ($InstanceDir) { $install = Get-NormalizedPath $InstanceDir }
    $config = $null
    if ($action -eq 'Install') {
        $base = New-DefaultConfigInput
        if ($InstallDir) { $base.InstallDir = $InstallDir }
        if ($AppHome) { $base.AppHome = $AppHome }
        if ($AppData) { $base.AppData = $AppData }
        if ($Port -gt 0) { $base.Port = $Port }
        if ($ForkUrl) { $base.ForkUrl = $ForkUrl }
        if ($UpstreamUrl) { $base.UpstreamUrl = $UpstreamUrl }
        if ($ImportedSource) { $base.ImportedSource = $ImportedSource }
        if ($Branch) { $base.Branch = $Branch }
        $base.BrowserProfile = -not $NoBrowserProfile
        $config = Get-NormalizedConfig $base
        $config.InstanceId = ''
    } else {
        if (-not $install) { throw '-InstanceDir is required for Repair and Uninstall.' }
        $marker = Read-InstanceConfig $install
        if (-not $marker) { throw ('No AI Town instance.json was found in ' + $install) }
        $config = Get-NormalizedConfig $marker
        if ($Port -gt 0) { $config.Port = $Port }
        if ($ForkUrl) { $config.ForkUrl = $ForkUrl }
        if ($UpstreamUrl) { $config.UpstreamUrl = $UpstreamUrl }
        if ($ImportedSource) { $config.ImportedSource = $ImportedSource }
        if ($Branch) { $config.Branch = $Branch }
        if ($NoBrowserProfile) { $config.BrowserProfile = $false }
    }
    $errors = Test-InstallConfiguration -Config $config -Action $action -ExistingInstanceId $config.InstanceId
    if ($errors.Count -gt 0) {
        Write-Host ''
        Write-Host 'Configuration problems:'
        foreach ($e in $errors) { Write-Host ('  - ' + $e) }
        return 1
    }
    if (-not $Yes) {
        Write-Host ''
        Write-Host ('Action : ' + $action)
        Write-Host ('Install: ' + $config.InstallDir)
        Write-Host ('AppHome: ' + $config.AppHome)
        Write-Host ('AppData: ' + $config.AppData)
        if ($action -ne 'Uninstall') { Write-Host ('Port   : ' + $config.Port) }
        if ($action -eq 'Uninstall' -and $Purge) { Write-Host 'Purge  : App Home and AppData will also be removed.' }
        $answer = Read-Host 'Continue? [y/N]'
        if ($answer -notmatch '^(?i)y') { Write-Host 'Cancelled.'; return 0 }
    }
    $jobRoot = Join-Path (Get-SafeTempRoot) ('jobs\' + (New-RandomId))
    New-DirectorySafe $jobRoot
    $logPath = Join-Path $jobRoot ($action.ToLowerInvariant() + '.log')
    $resultPath = Join-Path $jobRoot 'result.json'
    $job = [pscustomobject]@{
        Action     = $action
        Config     = $config
        LogPath    = $logPath
        ResultPath = $resultPath
        Console    = $true
        Purge      = [bool]$Purge
        Yes        = [bool]$Yes
    }
    $code = Invoke-WorkerJob $job
    Write-Host ''
    Write-Host ('Log: ' + $logPath)
    if ($action -eq 'Uninstall' -and $code -eq 0) {
        Write-Host 'The install folder will be removed a moment after this process exits.'
    }
    return $code
}

function Invoke-Diagnose {
    $install = Get-NormalizedPath $InstanceDir
    Write-Host ('InstanceDir       : ' + $install)
    Write-Host ('Exists            : ' + (Test-Path -LiteralPath $install))
    Write-Host ('OneDrive          : ' + (Test-OneDrivePath $install))
    Write-Host ('Protected system  : ' + (Test-IsProtectedSystemPath $install))
    Write-Host ('Existing ancestor : ' + (Get-ExistingAncestor $install))
    $probe = Join-Path (Get-ExistingAncestor $install) ('aitown-diag-' + (New-RandomId) + '.tmp')
    try {
        [System.IO.File]::WriteAllText($probe, 'test')
        Write-Host ('Probe write       : OK (' + $probe + ')')
        try { Remove-Item -LiteralPath $probe -Force -ErrorAction Stop; Write-Host 'Probe delete      : OK' } catch { Write-Host ('Probe delete      : FAILED - ' + $_.Exception.Message) }
    } catch {
        Write-Host ('Probe write       : FAILED - ' + $_.Exception.ToString())
    }
    Write-Host ('Test-WritableLocation: ' + (Test-WritableLocation $install))
    $marker = Read-InstanceConfig $install
    if ($marker) {
        $cfg = Get-NormalizedConfig $marker
        Write-Host ('Config InstallDir : ' + $cfg.InstallDir)
        Write-Host ('Config AppHome    : ' + $cfg.AppHome)
        Write-Host ('Config AppData    : ' + $cfg.AppData)
        Write-Host ('Config Port       : ' + $cfg.Port)
        $errors = Test-InstallConfiguration -Config $cfg -Action 'Repair' -ExistingInstanceId $cfg.InstanceId
        Write-Host ('Validation errors : ' + $errors.Count)
        foreach ($e in $errors) { Write-Host ('  - ' + $e) }
    } else {
        Write-Host 'No instance.json found.'
    }
    return 0
}

function Invoke-SelfTest {
    $failures = New-Object System.Collections.Generic.List[string]
    function Assert-True {
        param([bool]$Condition, [string]$Message)
        if (-not $Condition) { $failures.Add($Message) | Out-Null }
    }
    Write-Host 'AI Town installer self-test'
    Write-Host '---------------------------'
    $testRoot = Join-Path (Get-SafeTempRoot) ('selftest-' + (New-RandomId))
    try {
        New-DirectorySafe $testRoot
        Assert-True (Test-PathUnder 'C:\Users\A\AppData\Local\X' 'C:\Users\A\AppData\Local') 'Test-PathUnder should accept a child path.'
        Assert-True (-not (Test-PathUnder 'C:\Users\A\AppData\Local2' 'C:\Users\A\AppData\Local')) 'Test-PathUnder should reject a sibling path.'
        Assert-True (Test-OneDrivePath 'C:\Users\A\OneDrive\ai-town') 'OneDrive segment detection failed.'
        Assert-True (-not (Test-OneDrivePath 'C:\Users\A\Documents\ai-town')) 'Normal path was mistaken for OneDrive.'
        Assert-True (Test-IsProtectedSystemPath (Join-Path $env:SystemRoot 'Temp')) 'Windows subfolders should be protected.'
        Assert-True (Test-IsProtectedSystemPath (Join-Path $env:ProgramFiles 'AITown')) 'Program Files subfolders should be protected.'
        Assert-True (-not (Test-IsProtectedSystemPath (Join-Path $env:USERPROFILE 'ai-town-selftest'))) 'A normal user folder was marked protected.'
        $port = Get-NextFreePort 5173
        Assert-True ($port -ge 1024 -and $port -le 65535) 'Port auto-detection returned an invalid port.'
        Assert-True (Test-PortFree $port) 'The selected auto-detected port is not free.'
        $source = Resolve-RepositoryInput -Value 'AonzOG/ai-town' -DefaultUrl $script:DefaultForkUrl
        Assert-True ($source.Url -eq 'https://github.com/AonzOG/ai-town.git') 'owner/repo normalization failed.'
        $jsonPath = Join-Path $testRoot 'test.json'
        $jsonObj = [pscustomobject]@{ Name = 'AI Town'; Port = 5173; Nested = [pscustomobject]@{ Flag = $true } }
        Write-JsonFile -Path $jsonPath -Object $jsonObj
        $roundTrip = Read-JsonFile $jsonPath
        Assert-True ($roundTrip.Name -eq 'AI Town') 'JSON round-trip failed.'
        Assert-True ($roundTrip.Nested.Flag -eq $true) 'Nested JSON round-trip failed.'
        $fake = [pscustomobject]@{
            Port = $port
            InstallDir = (Join-Path $testRoot 'install')
            AppHome = (Join-Path $testRoot 'home')
            AppData = (Join-Path $testRoot 'data')
            ForkUrl = $script:DefaultForkUrl
            UpstreamUrl = $script:DefaultUpstreamUrl
            ImportedSource = ''
            Branch = ''
            BrowserProfile = $true
            NodeExe = 'node.exe'
        }
        $launchMjs = New-LaunchMjsContent
        Assert-True ($launchMjs.Contains('/ai-town/')) 'Launch helper is missing the base URL.'
        $launchBat = New-LaunchBatContent $fake
        Assert-True ($launchBat.Contains('launch.mjs')) 'Launch.bat does not call launch.mjs.'
        Assert-True ($launchBat.Contains('node.exe')) 'Launch.bat does not resolve the Node.js runtime.'
        Assert-True ($launchMjs.Contains('AI_TOWN_HOME')) 'Launch helper is missing the App Home environment variable.'
        $repairBat = New-RepairBatContent
        Assert-True ($repairBat.Contains('-Action Repair')) 'Repair.bat does not invoke the repair action.'
        $uninstallBat = New-UninstallBatContent $fake
        Assert-True ($uninstallBat.Contains('-Action Uninstall')) 'Uninstall.bat does not invoke the uninstall action.'
        Write-Host ('Temp root: ' + (Get-SafeTempRoot))
        Write-Host ('Next free port: ' + $port)
    } finally {
        if (Test-Path -LiteralPath $testRoot) { Remove-DirectoryWithRetry $testRoot | Out-Null }
    }
    if ($failures.Count -gt 0) {
        Write-Host ''
        foreach ($failure in $failures) { Write-Host ('FAIL: ' + $failure) }
        Write-Host ('Self-test failed with ' + $failures.Count + ' problem(s).')
        return 1
    }
    Write-Host 'Self-test passed.'
    return 0
}


# ---------------------------------------------------------------------------
# Five-page WinForms wizard.
# ---------------------------------------------------------------------------

if (-not $script:Action -or $script:Action -notin @('Install', 'Repair', 'Uninstall')) {
    $script:Action = 'Install'
}
$script:SelectedInstanceId = ''
$script:UiLoadedConfig = $null
$script:UiSuppressAction = $false
$script:UiSuppressCombo = $false
$script:UiWorker = $null
$script:UiTimer = $null
$script:UiJobStart = $null
$script:UiLogPath = ''
$script:UiResultPath = ''
$script:UiOutPath = ''
$script:UiErrPath = ''
$script:UiLogStream = $null
$script:UiLogReader = $null
$script:UiLogPartial = ''
$script:UiResult = $null
$script:UiCompleted = $true
$script:UiJobRoot = ''
$script:CurrentPage = 1
$script:Ui = @{}
$script:UiDefaultsLoaded = $false
$script:UiReady = $false

function Get-UiColor {
    param([string]$Html)
    return [System.Drawing.ColorTranslator]::FromHtml($Html)
}

function New-UiLabel {
    param(
        [string]$Text,
        [int]$X,
        [int]$Y,
        [int]$Width,
        [int]$Height,
        [double]$Size = 9,
        [bool]$Bold = $false,
        [string]$Color = '#111827',
        [string]$BackColor = 'Transparent'
    )
    $label = New-Object System.Windows.Forms.Label
    $label.Text = $Text
    $label.Location = New-Object System.Drawing.Point($X, $Y)
    $label.Size = New-Object System.Drawing.Size($Width, $Height)
    $style = [System.Drawing.FontStyle]::Regular
    if ($Bold) { $style = [System.Drawing.FontStyle]::Bold }
    $label.Font = New-Object System.Drawing.Font('Segoe UI', $Size, $style)
    $label.ForeColor = Get-UiColor $Color
    if ($BackColor -eq 'Transparent') {
        $label.BackColor = [System.Drawing.Color]::Transparent
    } else {
        $label.BackColor = Get-UiColor $BackColor
    }
    $label.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    return $label
}

function New-UiTextBox {
    param(
        [int]$X,
        [int]$Y,
        [int]$Width,
        [string]$Text = ''
    )
    $box = New-Object System.Windows.Forms.TextBox
    $box.Location = New-Object System.Drawing.Point($X, $Y)
    $box.Size = New-Object System.Drawing.Size($Width, 24)
    $box.Text = $Text
    $box.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
    $box.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    return $box
}

function New-UiButton {
    param(
        [string]$Text,
        [int]$X,
        [int]$Y,
        [int]$Width = 100,
        [int]$Height = 36,
        [bool]$Primary = $true
    )
    $button = New-Object System.Windows.Forms.Button
    $button.Text = $Text
    $button.Location = New-Object System.Drawing.Point($X, $Y)
    $button.Size = New-Object System.Drawing.Size($Width, $Height)
    $button.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $button.FlatAppearance.BorderSize = 0
    $button.Cursor = [System.Windows.Forms.Cursors]::Hand
    $button.Font = New-Object System.Drawing.Font('Segoe UI', 9.5, [System.Drawing.FontStyle]::Bold)
    if ($Primary) {
        $button.BackColor = Get-UiColor '#2563EB'
        $button.ForeColor = [System.Drawing.Color]::White
    } else {
        $button.BackColor = Get-UiColor '#E5E7EB'
        $button.ForeColor = Get-UiColor '#111827'
    }
    return $button
}

function New-UiGroup {
    param(
        [string]$Text,
        [int]$X,
        [int]$Y,
        [int]$Width,
        [int]$Height
    )
    $group = New-Object System.Windows.Forms.GroupBox
    $group.Text = $Text
    $group.Location = New-Object System.Drawing.Point($X, $Y)
    $group.Size = New-Object System.Drawing.Size($Width, $Height)
    $group.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $group.ForeColor = Get-UiColor '#374151'
    $group.BackColor = [System.Drawing.Color]::White
    return $group
}

function Clear-OldUiJobs {
    try {
        $jobsRoot = Join-Path (Get-SafeTempRoot) 'jobs'
        if (-not (Test-Path -LiteralPath $jobsRoot)) { return }
        $cutoff = (Get-Date).AddDays(-7)
        foreach ($dir in @(Get-ChildItem -LiteralPath $jobsRoot -Directory -ErrorAction SilentlyContinue)) {
            if ($dir.LastWriteTime -lt $cutoff) {
                Remove-DirectoryWithRetry $dir.FullName | Out-Null
            }
        }
    } catch { }
}

function Select-UiAction {
    param([string]$Name)
    if ($script:UiSuppressAction) { return }
    if ($Name -notin @('Install', 'Repair', 'Uninstall')) { return }
    $script:Action = $Name
    if (-not $script:UiReady) { return }
    $script:UiSuppressAction = $true
    try {
        foreach ($key in $script:Ui.ActionRadios.Keys) {
            $script:Ui.ActionRadios[$key].Checked = ($key -eq $Name)
        }
        foreach ($key in $script:Ui.ActionCards.Keys) {
            if ($key -eq $Name) {
                $script:Ui.ActionCards[$key].BackColor = Get-UiColor '#EFF6FF'
                $script:Ui.ActionCards[$key].BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
            } else {
                $script:Ui.ActionCards[$key].BackColor = [System.Drawing.Color]::White
            }
        }
    } finally {
        $script:UiSuppressAction = $false
    }
    if ($script:Ui.Pages.ContainsKey(2)) { Update-UiPage2 }
}

function Update-UiPage2Layout {
    $instanceVisible = ($script:Action -ne 'Install')
    $script:Ui.InstanceGroup.Visible = $instanceVisible
    if ($instanceVisible) {
        $script:Ui.PathsGroup.Location = New-Object System.Drawing.Point(16, 72)
        $script:Ui.ReposGroup.Location = New-Object System.Drawing.Point(16, 288)
        $script:Ui.PortGroup.Location = New-Object System.Drawing.Point(16, 444)
        $script:Ui.InstanceHint.Location = New-Object System.Drawing.Point(16, 588)
    } else {
        $script:Ui.PathsGroup.Location = New-Object System.Drawing.Point(16, 8)
        $script:Ui.ReposGroup.Location = New-Object System.Drawing.Point(16, 224)
        $script:Ui.PortGroup.Location = New-Object System.Drawing.Point(16, 380)
        $script:Ui.InstanceHint.Location = New-Object System.Drawing.Point(16, 500)
    }
    $script:Ui.Purge.Visible = ($script:Action -eq 'Uninstall')
}

function Set-UiPathFieldsReadOnly {
    param([bool]$ReadOnly)
    foreach ($box in @($script:Ui.InstallDir, $script:Ui.AppHome, $script:Ui.AppData)) {
        $box.ReadOnly = $ReadOnly
        if ($ReadOnly) {
            $box.BackColor = Get-UiColor '#F3F4F6'
        } else {
            $box.BackColor = [System.Drawing.Color]::White
        }
    }
    foreach ($button in @($script:Ui.BrowseInstall, $script:Ui.BrowseHome, $script:Ui.BrowseData)) {
        $button.Enabled = -not $ReadOnly
    }
}

function Update-UiPage2 {
    if (-not $script:UiReady) { return }
    if (-not $script:Ui.ContainsKey('Pages')) { return }
    Update-UiPage2Layout
    if ($script:Action -eq 'Install') {
        if (-not $script:UiDefaultsLoaded) {
            $defaults = New-DefaultConfigInput
            $script:Ui.InstallDir.Text = $defaults.InstallDir
            $script:Ui.AppHome.Text = $defaults.AppHome
            $script:Ui.AppData.Text = $defaults.AppData
            $script:Ui.Port.Value = [decimal][Math]::Min(65535, [Math]::Max(1024, $defaults.Port))
            $script:Ui.Fork.Text = $defaults.ForkUrl
            $script:Ui.Upstream.Text = $defaults.UpstreamUrl
            $script:Ui.Branch.Text = ''
            $script:Ui.Browser.Checked = $true
            $script:UiDefaultsLoaded = $true
        }
        Set-UiPathFieldsReadOnly $false
        foreach ($control in @($script:Ui.Fork, $script:Ui.Upstream, $script:Ui.Branch, $script:Ui.Port, $script:Ui.Browser, $script:Ui.AutoPort)) {
            $control.Enabled = $true
        }
        $script:Ui.Next.Text = 'Install'
        $script:Ui.InstanceHint.Text = 'Each fork needs a different install folder, App Home, AppData folder, and port.'
    } else {
        $script:UiDefaultsLoaded = $false
        Set-UiPathFieldsReadOnly $true
        $isRepair = ($script:Action -eq 'Repair')
        foreach ($control in @($script:Ui.Fork, $script:Ui.Upstream, $script:Ui.Branch, $script:Ui.Port, $script:Ui.AutoPort, $script:Ui.Browser)) {
            $control.Enabled = $isRepair
        }
        $script:Ui.Next.Text = if ($isRepair) { 'Repair' } else { 'Uninstall' }
        $script:Ui.InstanceHint.Text = if ($isRepair) { 'Repair keeps App Home, browser data, .env.local, and your edits.' } else { 'Uninstall keeps App Home and AppData unless you select purge.' }
        Refresh-UiInstanceList
    }
}

function Refresh-UiInstanceList {
    if (-not $script:Ui.ContainsKey('InstanceCombo')) { return }
    $previous = $script:SelectedInstanceId
    $records = @(Get-InstanceRecords)
    $script:Ui.InstanceRecords = $records
    $script:UiSuppressCombo = $true
    try {
        $script:Ui.InstanceCombo.Items.Clear()
        if ($records.Count -eq 0) {
            $script:Ui.InstanceCombo.Items.Add('(no installed instances)') | Out-Null
            $script:Ui.InstanceCombo.SelectedIndex = 0
            $script:Ui.InstanceCombo.Enabled = $false
            $script:SelectedInstanceId = ''
            $script:Ui.InstanceHint.Text = 'No installed instances found. Run Install first.'
            return
        }
        $script:Ui.InstanceCombo.Enabled = $true
        $selectIndex = 0
        for ($i = 0; $i -lt $records.Count; $i++) {
            $record = $records[$i]
            $script:Ui.InstanceCombo.Items.Add((Format-InstanceLabel $record)) | Out-Null
            if ($previous -and $record.InstanceId -eq $previous) { $selectIndex = $i }
        }
        $script:Ui.InstanceCombo.SelectedIndex = $selectIndex
    } finally {
        $script:UiSuppressCombo = $false
    }
    Load-UiInstanceSelection
}

function Load-UiInstanceSelection {
    if ($script:UiSuppressCombo) { return }
    if (-not $script:Ui.ContainsKey('InstanceCombo')) { return }
    $index = $script:Ui.InstanceCombo.SelectedIndex
    $records = @($script:Ui.InstanceRecords)
    if ($index -lt 0 -or $index -ge $records.Count) { return }
    $record = $records[$index]
    $marker = Read-InstanceConfig $record.InstallDir
    if (-not $marker) {
        [System.Windows.Forms.MessageBox]::Show('The selected instance is missing instance.json. Use Repair or remove the folder manually.', 'AI Town Installer', 'OK', 'Warning') | Out-Null
        return
    }
    $script:SelectedInstanceId = [string](Get-JsonValue $marker 'InstanceId' $record.InstanceId)
    $script:UiLoadedConfig = $marker
    $script:Ui.InstallDir.Text = [string](Get-JsonValue $marker 'InstallDir' $record.InstallDir)
    $script:Ui.AppHome.Text = [string](Get-JsonValue $marker 'AppHome' $record.AppHome)
    $script:Ui.AppData.Text = [string](Get-JsonValue $marker 'AppData' $record.AppData)
    $port = [int](Get-JsonValue $marker 'Port' $record.Port)
    if ($port -lt 1024 -or $port -gt 65535) { $port = 5173 }
    $script:Ui.Port.Value = [decimal]$port
    $imported = [string](Get-JsonValue $marker 'ImportedSource' '')
    $fork = [string](Get-JsonValue $marker 'ForkUrl' $script:DefaultForkUrl)
    if ($imported) { $script:Ui.Fork.Text = $imported } else { $script:Ui.Fork.Text = $fork }
    $script:Ui.Upstream.Text = [string](Get-JsonValue $marker 'UpstreamUrl' $script:DefaultUpstreamUrl)
    $script:Ui.Branch.Text = [string](Get-JsonValue $marker 'Branch' '')
    $browser = Get-JsonValue $marker 'BrowserProfile' $true
    $script:Ui.Browser.Checked = [bool]$browser
    $status = [string](Get-JsonValue $marker 'Status' '')
    if ($status -and $status -ne 'installed') {
        $script:Ui.InstanceHint.Text = 'Instance status: ' + $status + '. Repair will rebuild it.'
    }
}

function Get-UiConfig {
    $instanceId = ''
    $nodeExe = ''
    $gitExe = ''
    if ($script:Action -ne 'Install' -and $script:UiLoadedConfig) {
        $instanceId = [string](Get-JsonValue $script:UiLoadedConfig 'InstanceId' $script:SelectedInstanceId)
        $nodeExe = [string](Get-JsonValue $script:UiLoadedConfig 'NodeExe' '')
        $gitExe = [string](Get-JsonValue $script:UiLoadedConfig 'GitExe' '')
    }
    $port = [int]$script:Ui.Port.Value
    $config = [pscustomobject]@{
        InstanceId     = $instanceId
        InstallDir     = $script:Ui.InstallDir.Text
        AppHome       = $script:Ui.AppHome.Text
        AppData       = $script:Ui.AppData.Text
        Port          = $port
        ForkUrl       = $script:Ui.Fork.Text
        UpstreamUrl   = $script:Ui.Upstream.Text
        ImportedSource = ''
        Branch        = $script:Ui.Branch.Text
        BrowserProfile = [bool]$script:Ui.Browser.Checked
        NodeExe       = $nodeExe
        GitExe        = $gitExe
    }
    return (Get-NormalizedConfig $config)
}

function Show-UiValidationErrors {
    param($Errors)
    $text = "Please fix these problems:`r`n`r`n"
    foreach ($errorText in $Errors) { $text += '- ' + $errorText + "`r`n" }
    [System.Windows.Forms.MessageBox]::Show($text, 'AI Town Installer', 'OK', 'Warning') | Out-Null
}

function Confirm-And-StartUiJob {
    $config = Get-UiConfig
    if ($script:Action -ne 'Install' -and -not $script:SelectedInstanceId) {
        [System.Windows.Forms.MessageBox]::Show('Select an installed instance first.', 'AI Town Installer', 'OK', 'Warning') | Out-Null
        return
    }
    $errors = Test-InstallConfiguration -Config $config -Action $script:Action -ExistingInstanceId $script:SelectedInstanceId
    if ($errors.Count -gt 0) {
        Show-UiValidationErrors $errors
        return
    }
    $message = ''
    if ($script:Action -eq 'Install') {
        $message = "Install AI Town?`r`n`r`nInstall directory: $($config.InstallDir)`r`nApp Home: $($config.AppHome)`r`nAppData: $($config.AppData)`r`nPort: $($config.Port)"
    } elseif ($script:Action -eq 'Repair') {
        $message = "Repair this AI Town instance?`r`n`r`nInstall directory: $($config.InstallDir)`r`nApp Home and user files will be preserved.`r`nPort: $($config.Port)"
    } else {
        $message = "Uninstall this AI Town instance?`r`n`r`nInstall directory: $($config.InstallDir)`r`n`r`nRepository, dependencies, tools, and caches will be removed. App Home and AppData are kept unless purge is selected."
        if ($script:Ui.Purge.Checked) {
            $message += "`r`n`r`nPURGE is enabled: App Home and AppData will also be deleted."
        }
    }
    $answer = [System.Windows.Forms.MessageBox]::Show($message, 'Confirm ' + $script:Action, 'YesNo', 'Question')
    if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { return }
    Start-UiJob -Config $config -Purge ([bool]$script:Ui.Purge.Checked)
}

function Start-UiJob {
    param(
        $Config,
        [bool]$Purge
    )
    try {
        $jobRoot = Join-Path (Get-SafeTempRoot) ('jobs\' + (New-RandomId))
        New-DirectorySafe $jobRoot
        $script:UiJobRoot = $jobRoot
        $script:UiLogPath = Join-Path $jobRoot ($script:Action.ToLowerInvariant() + '.log')
        $script:UiResultPath = Join-Path $jobRoot 'result.json'
        $script:UiOutPath = Join-Path $jobRoot 'stdout.log'
        $script:UiErrPath = Join-Path $jobRoot 'stderr.log'
        $job = [pscustomobject]@{
            Action     = $script:Action
            Config     = $Config
            LogPath    = $script:UiLogPath
            ResultPath = $script:UiResultPath
            Console    = $false
            Purge      = $Purge
            Yes        = $true
        }
        $jobFile = Join-Path $jobRoot 'job.json'
        Write-JsonFile -Path $jobFile -Object $job
        $script:Ui.LogBox.Clear()
        $script:Ui.Progress.Value = 0
        $script:Ui.ProgressStatus.Text = 'Starting...'
        $script:Ui.ProgressStatus.ForeColor = Get-UiColor '#2563EB'
        $script:Ui.Elapsed.Text = 'Elapsed: 00:00'
        $script:UiCompleted = $false
        $script:UiResult = $null
        $script:UiLogPartial = ''
        $script:UiLogStream = $null
        $script:UiLogReader = $null
        $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $argLine = '-NoLogo -NoProfile -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" -WorkerMode -JobFile "' + $jobFile + '"'
        $process = Start-Process -FilePath $powershell -ArgumentList $argLine -PassThru -WindowStyle Hidden -RedirectStandardOutput $script:UiOutPath -RedirectStandardError $script:UiErrPath
        if (-not $process) { throw 'The worker process did not start.' }
        $script:UiWorker = $process
        $script:UiJobStart = Get-Date
        Show-UiPage 3
        $script:Ui.Timer.Start()
        Update-UiJob
    } catch {
        [System.Windows.Forms.MessageBox]::Show(('Could not start the installer worker: ' + $_.Exception.Message), 'AI Town Installer', 'OK', 'Error') | Out-Null
        $script:UiCompleted = $true
        $script:UiWorker = $null
        Show-UiPage 2
    }
}

function Open-UiLogReader {
    if ($script:UiLogReader) { return $true }
    if (-not $script:UiLogPath -or -not (Test-Path -LiteralPath $script:UiLogPath)) { return $false }
    try {
        $script:UiLogStream = [System.IO.File]::Open($script:UiLogPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        $script:UiLogReader = New-Object System.IO.StreamReader($script:UiLogStream, [System.Text.Encoding]::UTF8, $true)
        return $true
    } catch {
        return $false
    }
}

function Read-UiLog {
    if (-not (Open-UiLogReader)) { return }
    $chunk = ''
    try {
        $chunk = $script:UiLogReader.ReadToEnd()
    } catch { return }
    if (-not $chunk -and -not $script:UiLogPartial) { return }
    $combined = $script:UiLogPartial + $chunk
    $lines = $combined -split "`n"
    if ($combined.EndsWith("`n")) {
        $script:UiLogPartial = ''
        $complete = $lines
    } else {
        $script:UiLogPartial = $lines[$lines.Length - 1]
        $complete = @()
        if ($lines.Length -gt 1) { $complete = $lines[0..($lines.Length - 2)] }
    }
    $builder = New-Object System.Text.StringBuilder
    foreach ($line in $complete) {
        $text = $line.TrimEnd("`r")
        if ($text -match '^##PROGRESS\s+(\d+)\s+(.*)$') {
            $percent = [int]$Matches[1]
            $message = $Matches[2]
            if ($percent -ge 0 -and $percent -le 100) { $script:Ui.Progress.Value = $percent }
            $script:Ui.ProgressStatus.Text = $message
            continue
        }
        [void]$builder.AppendLine($text)
    }
    $display = $builder.ToString()
    if ($display) {
        $script:Ui.LogBox.AppendText($display)
        $script:Ui.LogBox.SelectionStart = $script:Ui.LogBox.TextLength
        $script:Ui.LogBox.ScrollToCaret()
    }
}

function Close-UiLogReader {
    if ($script:UiLogReader) { try { $script:UiLogReader.Dispose() } catch { }; $script:UiLogReader = $null }
    if ($script:UiLogStream) { try { $script:UiLogStream.Dispose() } catch { }; $script:UiLogStream = $null }
}

function Update-UiJob {
    if ($script:UiCompleted) { return }
    Read-UiLog
    if ($script:UiJobStart) {
        $elapsed = (Get-Date) - $script:UiJobStart
        $script:Ui.Elapsed.Text = ('Elapsed: {0:00}:{1:00}' -f [int]$elapsed.TotalMinutes, $elapsed.Seconds)
    }
    if (-not $script:UiWorker) { return }
    $exited = $false
    try {
        $script:UiWorker.Refresh()
        $exited = $script:UiWorker.HasExited
    } catch { $exited = $true }
    if (-not $exited) { return }
    try { $script:UiWorker.WaitForExit() } catch { }
    Read-UiLog
    if ($script:UiLogPartial) {
        $script:Ui.LogBox.AppendText($script:UiLogPartial + "`r`n")
        $script:UiLogPartial = ''
    }
    $result = $null
    if (Test-Path -LiteralPath $script:UiResultPath) {
        $result = Read-JsonFile $script:UiResultPath
    }
    if (-not $result) {
        $errorText = 'The installer worker stopped without writing a result.'
        try {
            if (Test-Path -LiteralPath $script:UiErrPath) {
                $stderr = Get-Content -LiteralPath $script:UiErrPath -Raw -ErrorAction SilentlyContinue
                if ($stderr) {
                    $errorText += "`r`n`r`n" + $stderr
                    $script:Ui.LogBox.AppendText("`r`n" + $stderr)
                }
            }
        } catch { }
        $result = [pscustomobject]@{
            Success        = $false
            Action         = $script:Action
            Message        = 'The operation did not complete.'
            Error          = $errorText
            InstallDir     = $script:Ui.InstallDir.Text
            AppHome        = $script:Ui.AppHome.Text
            AppData        = $script:Ui.AppData.Text
            Port           = [int]$script:Ui.Port.Value
            LogPath        = $script:UiLogPath
            WorkerLogPath  = $script:UiLogPath
            InstallLogPath = ''
            Report         = $errorText
            NodeVersion    = ''
            GitVersion     = ''
            RepoCommit     = ''
        }
    }
    Complete-UiJob $result
}

function Complete-UiJob {
    param($Result)
    if ($script:UiCompleted) { return }
    $script:UiCompleted = $true
    if ($script:Ui.Timer) { $script:Ui.Timer.Stop() }
    Close-UiLogReader
    $script:UiResult = $Result
    $success = [bool](Get-JsonValue $Result 'Success' $false)
    if ($success) {
        $script:Ui.Progress.Value = 100
        $script:Ui.ProgressStatus.Text = 'Complete'
        $script:Ui.ProgressStatus.ForeColor = Get-UiColor '#047857'
    } else {
        $script:Ui.ProgressStatus.Text = 'Failed'
        $script:Ui.ProgressStatus.ForeColor = Get-UiColor '#B91C1C'
    }
    Populate-UiReport $Result
    Show-UiPage 4
}

function Populate-UiReport {
    param($Result)
    $success = [bool](Get-JsonValue $Result 'Success' $false)
    $action = [string](Get-JsonValue $Result 'Action' $script:Action)
    if ($success) {
        $script:Ui.ReportStatus.Text = 'SUCCESS'
        $script:Ui.ReportStatus.ForeColor = Get-UiColor '#047857'
    } else {
        $script:Ui.ReportStatus.Text = 'FAILED'
        $script:Ui.ReportStatus.ForeColor = Get-UiColor '#B91C1C'
    }
    $installDir = [string](Get-JsonValue $Result 'InstallDir' '')
    $appHome = [string](Get-JsonValue $Result 'AppHome' '')
    $appData = [string](Get-JsonValue $Result 'AppData' '')
    $port = [string](Get-JsonValue $Result 'Port' '')
    $logPath = [string](Get-JsonValue $Result 'LogPath' $script:UiLogPath)
    $summary = @(
        ('Action       : ' + $action),
        ('Install dir  : ' + $installDir),
        ('App Home     : ' + $appHome),
        ('AppData      : ' + $appData),
        ('Port         : ' + $port),
        ('Log          : ' + $logPath)
    ) -join "`r`n"
    $script:Ui.ReportSummary.Text = $summary
    $report = [string](Get-JsonValue $Result 'Report' '')
    if (-not $report) {
        $report = $summary
        $errorText = [string](Get-JsonValue $Result 'Error' '')
        if ($errorText) { $report += "`r`n`r`n" + $errorText }
    }
    $script:Ui.ReportText.Text = $report
    $script:Ui.ReportOpenInstall.Enabled = (Test-Path -LiteralPath $installDir)
    $script:Ui.ReportOpenLog.Enabled = ($logPath -and (Test-Path -LiteralPath $logPath))
    $script:Ui.FinishRun.Visible = ($success -and $action -ne 'Uninstall' -and (Test-Path -LiteralPath (Join-Path $installDir 'Launch.bat')))
    if ($action -eq 'Uninstall' -and $success) {
        $script:Ui.FinishTitle.Text = 'Uninstall complete'
        $script:Ui.FinishNote.Text = 'The repository and dependencies were removed. App Home and AppData were kept unless purge was selected. The install folder is removed a moment after the wizard closes.'
        $script:Ui.FinishExit.Text = 'Exit'
    } elseif ($success) {
        $script:Ui.FinishTitle.Text = 'AI Town is ready'
        $script:Ui.FinishNote.Text = 'Launch starts the app. The first launch signs in to Convex once and opens http://127.0.0.1:' + $port + '/ai-town/.'
        $script:Ui.FinishExit.Text = 'Exit'
    } else {
        $script:Ui.FinishTitle.Text = 'Operation did not complete'
        $script:Ui.FinishNote.Text = 'Review the report and log. Repair can rebuild a partial installation. The log is fully copyable.'
        $script:Ui.FinishExit.Text = 'Exit'
    }
}

function Show-UiPage {
    param([int]$Number)
    foreach ($key in $script:Ui.Pages.Keys) {
        $script:Ui.Pages[$key].Visible = ($key -eq $Number)
    }
    $script:CurrentPage = $Number
    $script:Ui.Step.Text = "Step $Number of 5"
    $script:Ui.Footer.Visible = ($Number -ne 5)
    switch ($Number) {
        1 {
            $script:Ui.Back.Enabled = $false
            $script:Ui.Next.Enabled = $true
            $script:Ui.Next.Text = 'Next'
            Select-UiAction $script:Action
        }
        2 {
            $script:Ui.Back.Enabled = $true
            $script:Ui.Next.Enabled = $true
            Update-UiPage2
        }
        3 {
            $script:Ui.Back.Enabled = $false
            $script:Ui.Next.Enabled = $false
            if ($script:Action -eq 'Install') { $script:Ui.ProgressTitle.Text = 'Installing AI Town' }
            elseif ($script:Action -eq 'Repair') { $script:Ui.ProgressTitle.Text = 'Repairing AI Town' }
            else { $script:Ui.ProgressTitle.Text = 'Uninstalling AI Town' }
        }
        4 {
            $script:Ui.Back.Enabled = $false
            $script:Ui.Next.Enabled = $true
            $script:Ui.Next.Text = 'Next'
        }
        5 {
            $script:Ui.Back.Enabled = $false
            $script:Ui.Next.Enabled = $false
        }
    }
}

function Next-UiPage {
    if ($script:CurrentPage -eq 1) {
        Show-UiPage 2
    } elseif ($script:CurrentPage -eq 2) {
        Confirm-And-StartUiJob
    } elseif ($script:CurrentPage -eq 4) {
        Show-UiPage 5
    } elseif ($script:CurrentPage -eq 5) {
        $script:Ui.Form.Close()
    }
}

function Back-UiPage {
    if ($script:CurrentPage -eq 2) {
        Show-UiPage 1
    }
}

function Copy-UiText {
    param([string]$Text)
    try {
        [System.Windows.Forms.Clipboard]::SetText($Text)
    } catch {
        [System.Windows.Forms.MessageBox]::Show('The clipboard is busy. Try Copy again.', 'AI Town Installer', 'OK', 'Warning') | Out-Null
    }
}

function Open-UiPath {
    param([string]$Path, [bool]$Select = $false)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) {
        [System.Windows.Forms.MessageBox]::Show('That file or folder no longer exists.', 'AI Town Installer', 'OK', 'Warning') | Out-Null
        return
    }
    try {
        if ($Select) {
            Start-Process -FilePath 'explorer.exe' -ArgumentList ('/select,"' + $Path + '"') | Out-Null
        } else {
            Start-Process -FilePath $Path | Out-Null
        }
    } catch {
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'AI Town Installer', 'OK', 'Warning') | Out-Null
    }
}

function Cancel-UiJob {
    if ($script:UiCompleted -or -not $script:UiWorker) { return }
    $answer = [System.Windows.Forms.MessageBox]::Show('Cancel the current operation? Partial files may remain; Repair can clean them up.', 'Cancel operation', 'YesNo', 'Warning')
    if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { return }
    try {
        $script:Ui.ProgressStatus.Text = 'Cancelling...'
        & (Join-Path $env:SystemRoot 'System32\taskkill.exe') /PID $script:UiWorker.Id /T /F 2>&1 | Out-Null
        $script:UiWorker.WaitForExit(10000) | Out-Null
    } catch { }
    Read-UiLog
    $script:UiCompleted = $true
    if ($script:Ui.Timer) { $script:Ui.Timer.Stop() }
    Close-UiLogReader
    $result = [pscustomobject]@{
        Success        = $false
        Action         = $script:Action
        Message        = 'Cancelled by the user.'
        Error          = 'The operation was cancelled. Partial files may remain; run Repair to rebuild.'
        InstallDir     = $script:Ui.InstallDir.Text
        AppHome        = $script:Ui.AppHome.Text
        AppData        = $script:Ui.AppData.Text
        Port           = [int]$script:Ui.Port.Value
        LogPath        = $script:UiLogPath
        WorkerLogPath  = $script:UiLogPath
        InstallLogPath = ''
        Report         = 'The operation was cancelled by the user.'
        NodeVersion    = ''
        GitVersion     = ''
        RepoCommit     = ''
    }
    $script:UiResult = $result
    Populate-UiReport $result
    Show-UiPage 4
}

function Build-UiForm {
    $script:Ui = @{}
    $script:Ui.Pages = @{}
    $script:Ui.ActionRadios = @{}
    $script:Ui.ActionCards = @{}
    $script:UiDefaultsLoaded = $false
    $script:Action = 'Install'
    Add-Type -AssemblyName System.Windows.Forms | Out-Null
    Add-Type -AssemblyName System.Drawing | Out-Null
    [System.Windows.Forms.Application]::EnableVisualStyles()
    try { [System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false) } catch { }

    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'AI Town Installer'
    $form.ClientSize = New-Object System.Drawing.Size(1000, 760)
    $form.MinimumSize = $form.Size
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $form.BackColor = [System.Drawing.Color]::White
    $form.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $script:Ui.Form = $form

    $header = New-Object System.Windows.Forms.Panel
    $header.Dock = [System.Windows.Forms.DockStyle]::Top
    $header.Height = 88
    $header.BackColor = Get-UiColor '#111827'
    $form.Controls.Add($header)

    $title = New-UiLabel -Text 'AI Town Installer' -X 24 -Y 16 -Width 560 -Height 34 -Size 20 -Bold $true -Color '#FFFFFF'
    $header.Controls.Add($title)
    $subtitle = New-UiLabel -Text 'Install, repair, or remove an isolated AI Town instance.' -X 26 -Y 52 -Width 620 -Height 22 -Size 9.5 -Color '#9CA3AF'
    $header.Controls.Add($subtitle)
    $step = New-UiLabel -Text 'Step 1 of 5' -X 800 -Y 32 -Width 176 -Height 22 -Size 9.5 -Color '#9CA3AF'
    $step.TextAlign = [System.Drawing.ContentAlignment]::MiddleRight
    $header.Controls.Add($step)
    $script:Ui.Step = $step

    $footer = New-Object System.Windows.Forms.Panel
    $footer.Dock = [System.Windows.Forms.DockStyle]::Bottom
    $footer.Height = 64
    $footer.BackColor = Get-UiColor '#F3F4F6'
    $form.Controls.Add($footer)
    $script:Ui.Footer = $footer
    $back = New-UiButton -Text 'Back' -X 20 -Y 14 -Width 96 -Height 36 -Primary $false
    $back.Add_Click({ Back-UiPage })
    $footer.Controls.Add($back)
    $script:Ui.Back = $back
    $next = New-UiButton -Text 'Next' -X 884 -Y 14 -Width 96 -Height 36 -Primary $true
    $next.Add_Click({ Next-UiPage })
    $footer.Controls.Add($next)
    $script:Ui.Next = $next

    $content = New-Object System.Windows.Forms.Panel
    $content.Location = New-Object System.Drawing.Point(0, 88)
    $content.Size = New-Object System.Drawing.Size(1000, 608)
    $content.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $content.BackColor = [System.Drawing.Color]::White
    $form.Controls.Add($content)

    for ($i = 1; $i -le 5; $i++) {
        $page = New-Object System.Windows.Forms.Panel
        $page.Dock = [System.Windows.Forms.DockStyle]::Fill
        $page.BackColor = [System.Drawing.Color]::White
        $page.Visible = $false
        $content.Controls.Add($page)
        $script:Ui.Pages[$i] = $page
    }

    Build-UiPage1 $script:Ui.Pages[1]
    Build-UiPage2 $script:Ui.Pages[2]
    Build-UiPage3 $script:Ui.Pages[3]
    Build-UiPage4 $script:Ui.Pages[4]
    Build-UiPage5 $script:Ui.Pages[5]

    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 350
    $timer.Add_Tick({ Update-UiJob })
    $script:Ui.Timer = $timer

    $form.Add_FormClosing({
        param($sender, $eventArgs)
        if ($script:UiWorker -and -not $script:UiCompleted) {
            $running = $false
            try { $script:UiWorker.Refresh(); $running = -not $script:UiWorker.HasExited } catch { }
            if ($running) {
                $answer = [System.Windows.Forms.MessageBox]::Show('The installer is still working. Cancel it and close?', 'Close installer', 'YesNo', 'Warning')
                if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) {
                    $eventArgs.Cancel = $true
                    return
                }
                try { & (Join-Path $env:SystemRoot 'System32\taskkill.exe') /PID $script:UiWorker.Id /T /F 2>&1 | Out-Null } catch { }
            }
        }
        if ($script:Ui.Timer) { $script:Ui.Timer.Stop() }
        Close-UiLogReader
    })

    $form.Add_Shown({
        Show-UiPage 1
        $script:Ui.InstallDir.Focus() | Out-Null
    })
    $script:UiReady = $true
}

function Build-UiPage1 {
    param($Page)
    $title = New-UiLabel -Text 'Choose an action' -X 24 -Y 18 -Width 600 -Height 34 -Size 15 -Bold $true
    $Page.Controls.Add($title)
    $subtitle = New-UiLabel -Text 'Every instance gets its own install folder, App Home, AppData folder, and port.' -X 26 -Y 52 -Width 900 -Height 22 -Size 9.5 -Color '#6B7280'
    $Page.Controls.Add($subtitle)

    $actions = @(
        @{ Name = 'Install'; Title = 'Install'; Desc = 'Clone the repository and install all npm dependencies inside an isolated folder.' },
        @{ Name = 'Repair'; Title = 'Repair'; Desc = 'Rebuild the repository and dependencies. App Home, browser data, .env.local, and your edits are preserved.' },
        @{ Name = 'Uninstall'; Title = 'Uninstall'; Desc = 'Remove the repository, dependencies, tools, and caches. App Home and AppData are kept unless purge is selected.' }
    )
    $y = 92
    foreach ($actionInfo in $actions) {
        $card = New-Object System.Windows.Forms.Panel
        $card.Location = New-Object System.Drawing.Point(24, $y)
        $card.Size = New-Object System.Drawing.Size(932, 74)
        $card.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
        $card.BackColor = [System.Drawing.Color]::White
        $card.Tag = $actionInfo.Name
        $radio = New-Object System.Windows.Forms.RadioButton
        $radio.Text = $actionInfo.Title
        $radio.Location = New-Object System.Drawing.Point(16, 10)
        $radio.Size = New-Object System.Drawing.Size(220, 26)
        $radio.Font = New-Object System.Drawing.Font('Segoe UI', 10.5, [System.Drawing.FontStyle]::Bold)
        $radio.ForeColor = Get-UiColor '#111827'
        $radio.BackColor = [System.Drawing.Color]::Transparent
        $radio.Tag = $actionInfo.Name
        if ($actionInfo.Name -eq 'Install') { $radio.Checked = $true }
        $radio.Add_CheckedChanged({ if ($this.Checked) { Select-UiAction $this.Tag } })
        $desc = New-UiLabel -Text $actionInfo.Desc -X 36 -Y 36 -Width 870 -Height 28 -Size 9 -Color '#4B5563'
        $desc.Tag = $actionInfo.Name
        $desc.Add_Click({ Select-UiAction $this.Tag })
        $card.Controls.Add($radio)
        $card.Controls.Add($desc)
        $card.Add_Click({ Select-UiAction $this.Tag })
        $Page.Controls.Add($card)
        $script:Ui.ActionCards[$actionInfo.Name] = $card
        $script:Ui.ActionRadios[$actionInfo.Name] = $radio
        $y += 84
    }
    $existing = @(Get-InstanceRecords).Count
    $note = New-UiLabel -Text ("Existing instances: $existing. Use Repair or Uninstall to manage them.") -X 26 -Y 356 -Width 900 -Height 22 -Size 9 -Color '#6B7280'
    $Page.Controls.Add($note)
    $guard = New-UiLabel -Text 'OneDrive guard: every installer path is checked. Nothing is installed into OneDrive.' -X 26 -Y 384 -Width 900 -Height 22 -Size 9 -Bold $true -Color '#047857'
    $Page.Controls.Add($guard)
    $script:Ui.ActionCards['Install'].BackColor = Get-UiColor '#EFF6FF'
}

function Build-UiPage2 {
    param($Page)

    $instanceGroup = New-UiGroup -Text 'Installed instance' -X 16 -Y 8 -Width 968 -Height 58
    $Page.Controls.Add($instanceGroup)
    $script:Ui.InstanceGroup = $instanceGroup
    $instanceLabel = New-UiLabel -Text 'Select instance' -X 14 -Y 22 -Width 110 -Height 22 -Size 9
    $instanceGroup.Controls.Add($instanceLabel)
    $combo = New-Object System.Windows.Forms.ComboBox
    $combo.Location = New-Object System.Drawing.Point(130, 19)
    $combo.Size = New-Object System.Drawing.Size(700, 24)
    $combo.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $combo.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
    $combo.Add_SelectedIndexChanged({ Load-UiInstanceSelection })
    $instanceGroup.Controls.Add($combo)
    $script:Ui.InstanceCombo = $combo
    $refresh = New-UiButton -Text 'Refresh' -X 844 -Y 17 -Width 100 -Height 28 -Primary $false
    $refresh.Add_Click({ Refresh-UiInstanceList })
    $instanceGroup.Controls.Add($refresh)
    $instanceHint = New-UiLabel -Text '' -X 16 -Y 586 -Width 950 -Height 20 -Size 8.5 -Color '#6B7280'
    $Page.Controls.Add($instanceHint)
    $script:Ui.InstanceHint = $instanceHint

    $paths = New-UiGroup -Text 'Installation paths' -X 16 -Y 72 -Width 968 -Height 210
    $Page.Controls.Add($paths)
    $script:Ui.PathsGroup = $paths

    $labels = @(
        @{ Text = 'Install directory'; Y = 28; Box = 'InstallDir'; Browse = 'BrowseInstall'; Initial = ($env:SystemDrive + '\') },
        @{ Text = 'App Home'; Y = 82; Box = 'AppHome'; Browse = 'BrowseHome'; Initial = $env:USERPROFILE },
        @{ Text = 'AppData'; Y = 136; Box = 'AppData'; Browse = 'BrowseData'; Initial = $env:LOCALAPPDATA }
    )
    foreach ($entry in $labels) {
        $label = New-UiLabel -Text $entry.Text -X 14 -Y ($entry.Y + 2) -Width 116 -Height 22 -Size 9
        $paths.Controls.Add($label)
        $box = New-UiTextBox -X 134 -Y $entry.Y -Width 680
        $paths.Controls.Add($box)
        $browse = New-UiButton -Text 'Browse...' -X 826 -Y ($entry.Y - 2) -Width 96 -Height 28 -Primary $false
        $browse.Tag = $box
        if ($entry.Box -eq 'AppHome') {
            $browse.Add_Click({
                $initial = $this.Tag.Text
                $selected = Select-UiFolder -Description 'Choose the App Home folder for this instance' -Initial $initial -Root 'UserProfile'
                if ($selected) { $this.Tag.Text = $selected }
            })
        } elseif ($entry.Box -eq 'AppData') {
            $browse.Add_Click({
                $initial = $this.Tag.Text
                $root = 'LocalApplicationData'
                if (Test-OneDrivePath $env:LOCALAPPDATA) { $root = 'MyComputer' }
                $selected = Select-UiFolder -Description 'Choose the AppData folder for this instance' -Initial $initial -Root $root
                if ($selected) { $this.Tag.Text = $selected }
            })
        } else {
            $browse.Add_Click({
                $initial = $this.Tag.Text
                $selected = Select-UiFolder -Description 'Choose the AI Town install folder' -Initial $initial -Root 'MyComputer'
                if ($selected) { $this.Tag.Text = $selected }
            })
        }
        $paths.Controls.Add($browse)
        $script:Ui[$entry.Box] = $box
        $script:Ui[$entry.Browse] = $browse
    }
    $pathsHint = New-UiLabel -Text 'All three paths must be outside OneDrive. App Home stays under your user profile; AppData stays under AppData\Local.' -X 136 -Y 178 -Width 800 -Height 20 -Size 8.5 -Color '#6B7280'
    $paths.Controls.Add($pathsHint)

    $repos = New-UiGroup -Text 'Repositories' -X 16 -Y 288 -Width 968 -Height 150
    $Page.Controls.Add($repos)
    $script:Ui.ReposGroup = $repos
    $upLabel = New-UiLabel -Text 'Upstream repository' -X 14 -Y 28 -Width 120 -Height 22 -Size 9
    $repos.Controls.Add($upLabel)
    $upstream = New-UiTextBox -X 134 -Y 26 -Width 800
    $repos.Controls.Add($upstream)
    $script:Ui.Upstream = $upstream
    $forkLabel = New-UiLabel -Text 'Fork / import' -X 14 -Y 70 -Width 120 -Height 22 -Size 9
    $repos.Controls.Add($forkLabel)
    $fork = New-UiTextBox -X 134 -Y 68 -Width 800
    $repos.Controls.Add($fork)
    $script:Ui.Fork = $fork
    $forkHint = New-UiLabel -Text 'Git URL, owner/repo, a local folder, or a .zip file. Use a different source for each fork.' -X 136 -Y 96 -Width 790 -Height 18 -Size 8.5 -Color '#6B7280'
    $repos.Controls.Add($forkHint)
    $branchLabel = New-UiLabel -Text 'Branch or tag' -X 14 -Y 122 -Width 120 -Height 20 -Size 9
    $repos.Controls.Add($branchLabel)
    $branch = New-UiTextBox -X 134 -Y 120 -Width 260
    $repos.Controls.Add($branch)
    $script:Ui.Branch = $branch
    $branchHint = New-UiLabel -Text 'Optional. Leave blank for the default branch.' -X 410 -Y 122 -Width 300 -Height 18 -Size 8.5 -Color '#6B7280'
    $repos.Controls.Add($branchHint)

    $portGroup = New-UiGroup -Text 'Port and browser' -X 16 -Y 444 -Width 968 -Height 104
    $Page.Controls.Add($portGroup)
    $script:Ui.PortGroup = $portGroup
    $portLabel = New-UiLabel -Text 'Web port' -X 14 -Y 30 -Width 116 -Height 22 -Size 9
    $portGroup.Controls.Add($portLabel)
    $portBox = New-Object System.Windows.Forms.NumericUpDown
    $portBox.Location = New-Object System.Drawing.Point(134, 28)
    $portBox.Size = New-Object System.Drawing.Size(110, 24)
    $portBox.Minimum = [decimal]1024
    $portBox.Maximum = [decimal]65535
    $portBox.Value = [decimal]5173
    $portBox.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
    $portGroup.Controls.Add($portBox)
    $script:Ui.Port = $portBox
    $auto = New-UiButton -Text 'Auto-detect' -X 258 -Y 26 -Width 110 -Height 28 -Primary $false
    $auto.Add_Click({
        $port = Get-NextFreePort -StartPort 5173 -ExceptInstanceId $script:SelectedInstanceId
        if ($port -ge 1024 -and $port -le 65535) {
            $script:Ui.Port.Value = [decimal]$port
            $script:Ui.PortHint.Text = 'Port ' + $port + ' is free.'
        }
    })
    $portGroup.Controls.Add($auto)
    $script:Ui.AutoPort = $auto
    $portHint = New-UiLabel -Text 'Each instance needs a unique free port. Auto-detect skips ports used by other instances and the system.' -X 380 -Y 32 -Width 570 -Height 20 -Size 8.5 -Color '#6B7280'
    $portGroup.Controls.Add($portHint)
    $script:Ui.PortHint = $portHint
    $browser = New-Object System.Windows.Forms.CheckBox
    $browser.Text = 'Use an isolated Edge app window with the browser profile in App Home'
    $browser.Location = New-Object System.Drawing.Point(16, 66)
    $browser.Size = New-Object System.Drawing.Size(760, 24)
    $browser.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $browser.Checked = $true
    $portGroup.Controls.Add($browser)
    $script:Ui.Browser = $browser

    $purge = New-Object System.Windows.Forms.CheckBox
    $purge.Text = 'PURGE: also delete App Home (assets and browser data) and AppData. This cannot be undone.'
    $purge.Location = New-Object System.Drawing.Point(20, 558)
    $purge.Size = New-Object System.Drawing.Size(930, 24)
    $purge.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $purge.ForeColor = Get-UiColor '#B91C1C'
    $purge.Visible = $false
    $Page.Controls.Add($purge)
    $script:Ui.Purge = $purge
}

function Select-UiFolder {
    param(
        [string]$Description,
        [string]$Initial,
        [string]$Root = 'MyComputer'
    )
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = $Description
    $dialog.ShowNewFolderButton = $true
    if ($Initial -and (Test-Path -LiteralPath $Initial)) { $dialog.SelectedPath = $Initial }
    try {
        if ($Root -eq 'UserProfile') { $dialog.RootFolder = [System.Environment+SpecialFolder]::UserProfile }
        elseif ($Root -eq 'LocalApplicationData') { $dialog.RootFolder = [System.Environment+SpecialFolder]::LocalApplicationData }
        else { $dialog.RootFolder = [System.Environment+SpecialFolder]::MyComputer }
    } catch { }
    if ($dialog.ShowDialog($script:Ui.Form) -eq [System.Windows.Forms.DialogResult]::OK) {
        return $dialog.SelectedPath
    }
    return ''
}

function Build-UiPage3 {
    param($Page)
    $title = New-UiLabel -Text 'Installing AI Town' -X 24 -Y 18 -Width 700 -Height 34 -Size 15 -Bold $true
    $Page.Controls.Add($title)
    $script:Ui.ProgressTitle = $title
    $subtitle = New-UiLabel -Text 'The repository and all npm dependencies are installed inside the chosen folder. Nothing is installed globally.' -X 26 -Y 52 -Width 940 -Height 22 -Size 9 -Color '#6B7280'
    $Page.Controls.Add($subtitle)
    $status = New-UiLabel -Text 'Starting...' -X 26 -Y 84 -Width 930 -Height 24 -Size 10 -Bold $true -Color '#2563EB'
    $Page.Controls.Add($status)
    $script:Ui.ProgressStatus = $status
    $bar = New-Object System.Windows.Forms.ProgressBar
    $bar.Location = New-Object System.Drawing.Point(26, 112)
    $bar.Size = New-Object System.Drawing.Size(930, 18)
    $bar.Minimum = 0
    $bar.Maximum = 100
    $bar.Style = [System.Windows.Forms.ProgressBarStyle]::Continuous
    $Page.Controls.Add($bar)
    $script:Ui.Progress = $bar
    $elapsed = New-UiLabel -Text 'Elapsed: 00:00' -X 26 -Y 136 -Width 300 -Height 20 -Size 8.5 -Color '#6B7280'
    $Page.Controls.Add($elapsed)
    $script:Ui.Elapsed = $elapsed

    $logBox = New-Object System.Windows.Forms.RichTextBox
    $logBox.Location = New-Object System.Drawing.Point(26, 162)
    $logBox.Size = New-Object System.Drawing.Size(930, 330)
    $logBox.ReadOnly = $true
    $logBox.BackColor = Get-UiColor '#F8FAFC'
    $logBox.ForeColor = Get-UiColor '#111827'
    $logBox.Font = New-Object System.Drawing.Font('Consolas', 8.25)
    $logBox.WordWrap = $false
    $logBox.ScrollBars = [System.Windows.Forms.RichTextBoxScrollBars]::Both
    $logBox.DetectUrls = $false
    $logBox.HideSelection = $false
    $logBox.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $menu = New-Object System.Windows.Forms.ContextMenuStrip
    $menu.Items.Add('Copy selected', $null, { $script:Ui.LogBox.Copy() }) | Out-Null
    $menu.Items.Add('Select all', $null, { $script:Ui.LogBox.SelectAll() }) | Out-Null
    $menu.Items.Add('Copy entire log', $null, { Copy-UiText $script:Ui.LogBox.Text }) | Out-Null
    $logBox.ContextMenuStrip = $menu
    $Page.Controls.Add($logBox)
    $script:Ui.LogBox = $logBox

    $copy = New-UiButton -Text 'Copy log' -X 26 -Y 504 -Width 110 -Height 30 -Primary $false
    $copy.Add_Click({ Copy-UiText $script:Ui.LogBox.Text })
    $Page.Controls.Add($copy)
    $open = New-UiButton -Text 'Open log folder' -X 146 -Y 504 -Width 140 -Height 30 -Primary $false
    $open.Add_Click({
        if ($script:UiLogPath -and (Test-Path -LiteralPath $script:UiLogPath)) {
            Open-UiPath -Path $script:UiLogPath -Select $true
        }
    })
    $Page.Controls.Add($open)
    $cancel = New-UiButton -Text 'Cancel operation' -X 840 -Y 504 -Width 116 -Height 30 -Primary $false
    $cancel.BackColor = Get-UiColor '#FEE2E2'
    $cancel.ForeColor = Get-UiColor '#991B1B'
    $cancel.Add_Click({ Cancel-UiJob })
    $Page.Controls.Add($cancel)
    $script:Ui.Cancel = $cancel
    $note = New-UiLabel -Text 'The log updates continuously and is fully copyable. The full log file is kept under the AppData folder.' -X 300 -Y 510 -Width 520 -Height 20 -Size 8.5 -Color '#6B7280'
    $Page.Controls.Add($note)
}

function Build-UiPage4 {
    param($Page)
    $title = New-UiLabel -Text 'Result' -X 24 -Y 18 -Width 400 -Height 34 -Size 15 -Bold $true
    $Page.Controls.Add($title)
    $status = New-UiLabel -Text '' -X 26 -Y 54 -Width 300 -Height 28 -Size 14 -Bold $true
    $Page.Controls.Add($status)
    $script:Ui.ReportStatus = $status
    $summary = New-UiLabel -Text '' -X 26 -Y 88 -Width 930 -Height 112 -Size 9 -Color '#374151'
    $summary.Font = New-Object System.Drawing.Font('Consolas', 9)
    $Page.Controls.Add($summary)
    $script:Ui.ReportSummary = $summary
    $report = New-Object System.Windows.Forms.RichTextBox
    $report.Location = New-Object System.Drawing.Point(26, 208)
    $report.Size = New-Object System.Drawing.Size(930, 280)
    $report.ReadOnly = $true
    $report.BackColor = [System.Drawing.Color]::White
    $report.ForeColor = Get-UiColor '#111827'
    $report.Font = New-Object System.Drawing.Font('Consolas', 9)
    $report.WordWrap = $true
    $report.ScrollBars = [System.Windows.Forms.RichTextBoxScrollBars]::Vertical
    $report.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $Page.Controls.Add($report)
    $script:Ui.ReportText = $report
    $openInstall = New-UiButton -Text 'Open install folder' -X 26 -Y 500 -Width 150 -Height 30 -Primary $false
    $openInstall.Add_Click({ Open-UiPath -Path $script:Ui.InstallDir.Text })
    $Page.Controls.Add($openInstall)
    $script:Ui.ReportOpenInstall = $openInstall
    $openLog = New-UiButton -Text 'Open log' -X 186 -Y 500 -Width 110 -Height 30 -Primary $false
    $openLog.Add_Click({
        $path = [string](Get-JsonValue $script:UiResult 'LogPath' $script:UiLogPath)
        if ($path -and (Test-Path -LiteralPath $path)) { Open-UiPath -Path $path }
        elseif ($script:UiLogPath -and (Test-Path -LiteralPath $script:UiLogPath)) { Open-UiPath -Path $script:UiLogPath }
    })
    $Page.Controls.Add($openLog)
    $script:Ui.ReportOpenLog = $openLog
    $copyReport = New-UiButton -Text 'Copy report' -X 306 -Y 500 -Width 120 -Height 30 -Primary $false
    $copyReport.Add_Click({ Copy-UiText $script:Ui.ReportText.Text })
    $Page.Controls.Add($copyReport)
    $hint = New-UiLabel -Text 'The report includes paths, versions, and the recovery steps for this instance.' -X 446 -Y 506 -Width 500 -Height 20 -Size 8.5 -Color '#6B7280'
    $Page.Controls.Add($hint)
}

function Build-UiPage5 {
    param($Page)
    $title = New-UiLabel -Text 'AI Town is ready' -X 24 -Y 58 -Width 700 -Height 44 -Size 22 -Bold $true
    $Page.Controls.Add($title)
    $script:Ui.FinishTitle = $title
    $run = New-UiButton -Text 'Run AI Town' -X 24 -Y 130 -Width 420 -Height 72 -Primary $true
    $run.Font = New-Object System.Drawing.Font('Segoe UI', 14, [System.Drawing.FontStyle]::Bold)
    $run.Add_Click({
        $result = $script:UiResult
        $install = [string](Get-JsonValue $result 'InstallDir' $script:Ui.InstallDir.Text)
        $launch = Join-Path $install 'Launch.bat'
        if (-not (Test-Path -LiteralPath $launch)) {
            [System.Windows.Forms.MessageBox]::Show('Launch.bat was not found. Run Repair.bat to rebuild the launchers.', 'AI Town Installer', 'OK', 'Warning') | Out-Null
            return
        }
        try {
            Start-Process -FilePath $launch -WorkingDirectory $install | Out-Null
            [System.Windows.Forms.MessageBox]::Show('Launch.bat was started. The first run may ask you to sign in to Convex.', 'AI Town', 'OK', 'Information') | Out-Null
        } catch {
            [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'AI Town Installer', 'OK', 'Error') | Out-Null
        }
    })
    $Page.Controls.Add($run)
    $script:Ui.FinishRun = $run
    $exit = New-UiButton -Text 'Exit' -X 24 -Y 220 -Width 420 -Height 52 -Primary $false
    $exit.Font = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
    $exit.Add_Click({ $script:Ui.Form.Close() })
    $Page.Controls.Add($exit)
    $script:Ui.FinishExit = $exit
    $note = New-UiLabel -Text '' -X 26 -Y 300 -Width 900 -Height 100 -Size 9.5 -Color '#4B5563'
    $Page.Controls.Add($note)
    $script:Ui.FinishNote = $note
    $support = New-UiLabel -Text 'Launchers in the install folder: Launch.bat, Repair.bat, Uninstall.bat. The log and report remain available on the previous page.' -X 26 -Y 420 -Width 900 -Height 40 -Size 9 -Color '#6B7280'
    $Page.Controls.Add($support)
}

function Show-Wizard {
    param([switch]$SmokeTest)
    Clear-OldUiJobs
    Build-UiForm
    $shotDir = [string]$env:AITOWN_UI_SNAPSHOT
    if ($SmokeTest -and $shotDir) {
        New-DirectorySafe $shotDir
        $script:Ui.Form.Show()
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 500
        for ($pageNumber = 1; $pageNumber -le 5; $pageNumber++) {
            Show-UiPage $pageNumber
            [System.Windows.Forms.Application]::DoEvents()
            Start-Sleep -Milliseconds 250
            $bitmap = New-Object System.Drawing.Bitmap($script:Ui.Form.ClientSize.Width, $script:Ui.Form.ClientSize.Height)
            $rect = New-Object System.Drawing.Rectangle(0, 0, $script:Ui.Form.ClientSize.Width, $script:Ui.Form.ClientSize.Height)
            $script:Ui.Form.DrawToBitmap($bitmap, $rect)
            $bitmap.Save((Join-Path $shotDir ('page' + $pageNumber + '.png')), [System.Drawing.Imaging.ImageFormat]::Png)
            $bitmap.Dispose()
        }
        $script:Ui.Form.Close()
        return 0
    }
    if ($SmokeTest) {
        $smoke = New-Object System.Windows.Forms.Timer
        $smoke.Interval = 900
        $smoke.Add_Tick({
            $smoke.Stop()
            $script:Ui.Form.Close()
        })
        $script:Ui.Form.Add_Shown({ $smoke.Start() })
    }
    $script:Ui.Form.ShowDialog() | Out-Null
    if ($script:Ui.Timer) { $script:Ui.Timer.Stop() }
    Close-UiLogReader
    return 0
}


if ($WorkerMode) {
    if (-not $JobFile) {
        Write-Host 'The worker job file was not supplied.'
        exit 1
    }
    Invoke-Worker -JobFile $JobFile
    exit 1
}

if ($Unattended) {
    try {
        $code = Invoke-Unattended
    } catch {
        Write-Host ('The operation failed: ' + $_.Exception.Message)
        Write-Host $_.InvocationInfo.PositionMessage
        Write-Host $_.ScriptStackTrace
        $code = 1
    }
    exit $code
}

if ($SelfTest) {
    $code = 1
    try { $code = Invoke-SelfTest } catch {
        Write-Host ('Self-test error: ' + $_.Exception.Message)
        Write-Host $_.InvocationInfo.PositionMessage
        Write-Host $_.ScriptStackTrace
        $code = 1
    }
    exit $code
}

if ($Diagnose) {
    $code = 1
    try { $code = Invoke-Diagnose } catch {
        Write-Host ('Diagnose error: ' + $_.Exception.Message)
        Write-Host $_.InvocationInfo.PositionMessage
        Write-Host $_.ScriptStackTrace
        $code = 1
    }
    exit $code
}

if ($UiTest) {
    $code = 1
    try { $code = Show-Wizard -SmokeTest } catch { Write-Host ('UI test error: ' + $_.Exception.Message); $code = 1 }
    exit $code
}

if ($env:AITOWN_BOOTSTRAP_SMOKE -eq '1') {
    $smokeCode = 1
    try { $smokeCode = Show-Wizard -SmokeTest } catch {
        Write-Host ('Bootstrap smoke test error: ' + $_.Exception.Message)
        $smokeCode = 1
    }
    $global:ATF_EXIT_CODE = $smokeCode
    return
}

$exitCode = 0
try {
    $exitCode = Show-Wizard
} catch {
    $message = $_.Exception.Message
    try {
        Add-Type -AssemblyName System.Windows.Forms | Out-Null
        [System.Windows.Forms.MessageBox]::Show($message, 'AI Town Installer', 'OK', 'Error') | Out-Null
    } catch {
        Write-Host ('AI Town Installer error: ' + $message)
    }
    $exitCode = 1
}
$global:ATF_EXIT_CODE = $exitCode


