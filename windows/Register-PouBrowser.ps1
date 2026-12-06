#Requires -Version 5.1
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)]
    [string] $Executable,

    [ValidateSet('Register', 'Unregister')]
    [string] $Action = 'Register'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
    throw 'PouBrowser web associations require Windows.'
}

$binary = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Executable)
if ($binary -notmatch '^[A-Za-z]:\\' -or $binary -match '["%|\x00-\x1f]' -or
    [IO.Path]::GetFileName($binary) -ine 'PouBrowser.exe') {
    throw 'Use the local path of a built PouBrowser.exe. The path cannot contain a percent sign.'
}
if ($Action -eq 'Register' -and -not (Test-Path -LiteralPath $binary -PathType Leaf)) {
    throw 'PouBrowser.exe does not exist at that path.'
}
if (-not $PSCmdlet.ShouldProcess($binary, "$Action PouBrowser for HTTP and HTTPS in the current Windows account")) {
    return
}

if (-not ('PouBrowserSetup.Shell' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace PouBrowserSetup
{
    public static class Shell
    {
        [DllImport("shell32.dll", ExactSpelling = true)]
        private static extern void SHChangeNotify(int change, uint flags, IntPtr first, IntPtr second);

        public static void RefreshAssociations()
        {
            const int AssociationChanged = 0x08000000;
            const uint IdListAndFlush = 0x1000;
            SHChangeNotify(AssociationChanged, IdListAndFlush, IntPtr.Zero, IntPtr.Zero);
        }
    }
}
'@
}

$appName = 'PouBrowser'
$progId = 'NoWaddleAround.PouBrowser.Url'
$browserKey = 'Software\Clients\StartMenuInternet\NoWaddleAround.PouBrowser'
$capabilities = "$browserKey\Capabilities"
$protocol = "Software\Classes\$progId"
$registered = 'Software\RegisteredApplications'
$ownership = 'Software\NoWaddleAround\PouBrowser\WebRegistration'
$openFormat = '"{0}" --open-url "%1"'
$browserFormat = '"{0}"'
$protocolCommand = "$protocol\shell\open\command"
$browserCommand = "$browserKey\shell\open\command"
$entries = [ordered]@{}
$entries[$protocol] = @{ '' = 'PouBrowser web link'; 'URL Protocol' = '' }
$entries[$protocolCommand] = @{ '' = $openFormat -f $binary }
$entries[$browserKey] = @{ '' = $appName }
$entries[$browserCommand] = @{ '' = $browserFormat -f $binary }
$entries[$capabilities] = @{
    ApplicationName = $appName
    ApplicationDescription = 'Open HTTP and HTTPS links in PouBrowser.'
}
$entries["$capabilities\URLAssociations"] = @{ http = $progId; https = $progId }
$entries[$registered] = @{ $appName = $capabilities }

function Read-RegistryValue([string] $Path, [string] $Name) {
    $key = $registry.OpenSubKey($Path)
    if ($null -eq $key) { return }
    try {
        $value = $key.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        if ($null -ne $value) {
            if ($key.GetValueKind($Name) -ne [Microsoft.Win32.RegistryValueKind]::String) {
                throw "Unexpected registry value type at $Path."
            }
            return $value
        }
    }
    finally { $key.Dispose() }
}

function Write-RegistryValues([string] $Path, [hashtable] $Values) {
    $key = $registry.CreateSubKey($Path)
    try {
        foreach ($name in $Values.Keys) {
            $key.SetValue($name, $Values[$name], [Microsoft.Win32.RegistryValueKind]::String)
        }
    }
    finally { $key.Dispose() }
}

function Remove-RegistryValues([string] $Path, [hashtable] $Values) {
    $key = $registry.OpenSubKey($Path, $true)
    if ($null -eq $key) { return }
    try {
        foreach ($name in $Values.Keys) {
            $actual = $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            if ($actual -is [string] -and $key.GetValueKind($name) -eq [Microsoft.Win32.RegistryValueKind]::String -and
                [string]::Equals($actual, $Values[$name], [StringComparison]::Ordinal)) {
                $key.DeleteValue($name, $false)
            }
        }
    }
    finally { $key.Dispose() }
}

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
try { $sid = $identity.User.Value }
finally { $identity.Dispose() }
$lock = [Threading.Mutex]::new($false, "Global\NoWaddleAround.PouBrowser.Registration.$sid")
$ownsLock = $false
try {
    try { $ownsLock = $lock.WaitOne(3000) }
    catch [Threading.AbandonedMutexException] { $ownsLock = $true }
    if (-not $ownsLock) { throw 'Another PouBrowser registration is running.' }

    $registry = [Microsoft.Win32.RegistryKey]::OpenBaseKey(
        [Microsoft.Win32.RegistryHive]::CurrentUser, [Microsoft.Win32.RegistryView]::Registry64)
    try {
        $existing = Read-RegistryValue $registered $appName
        if ($null -ne $existing -and -not [string]::Equals($existing, $capabilities, [StringComparison]::OrdinalIgnoreCase)) {
            throw 'The Windows entry named PouBrowser belongs to a different registration.'
        }
        $owner = Read-RegistryValue $ownership 'ExecutablePaths'
        $paths = [string[]] @()
        if ($null -ne $owner) { $paths = $owner.Split('|') }
        $currentProtocol = Read-RegistryValue $protocolCommand ''
        $currentBrowser = Read-RegistryValue $browserCommand ''
        $knownProtocol = @($paths | ForEach-Object { $openFormat -f $_ })
        $knownBrowser = @($paths | ForEach-Object { $browserFormat -f $_ })
        if (($null -ne $currentProtocol -and [Array]::IndexOf($knownProtocol, $currentProtocol) -lt 0) -or
            ($null -ne $currentBrowser -and [Array]::IndexOf($knownBrowser, $currentBrowser) -lt 0) -or
            ($null -ne $existing -and $paths.Length -eq 0)) {
            throw 'The PouBrowser keys contain a registration this script did not create.'
        }

        if ($Action -eq 'Register') {
            if ($paths.Length -eq 0) {
                foreach ($path in $entries.Keys) {
                    foreach ($name in $entries[$path].Keys) {
                        if ($null -ne (Read-RegistryValue $path $name)) {
                            throw 'The PouBrowser keys contain values this script did not create.'
                        }
                    }
                }
            }
            # Keep the prior paths until both commands have been written.
            $staged = @($paths | Where-Object { -not [string]::Equals($_, $binary, [StringComparison]::Ordinal) }) + $binary
            Write-RegistryValues $ownership @{ ExecutablePaths = ($staged -join '|') }
            foreach ($path in $entries.Keys) {
                Write-RegistryValues $path $entries[$path]
            }
            Write-RegistryValues $ownership @{ ExecutablePaths = $binary }
        }
        else {
            if ($paths.Length -eq 0) { return }
            if (-not [string]::Equals($paths[-1], $binary, [StringComparison]::Ordinal)) {
                throw 'The registered PouBrowser executable differs from the requested path.'
            }
            Remove-RegistryValues $registered $entries[$registered]
            $entries.Remove($registered)
            $entries[$protocolCommand] = @{ '' = $currentProtocol }
            $entries[$browserCommand] = @{ '' = $currentBrowser }
            foreach ($path in $entries.Keys) {
                Remove-RegistryValues $path $entries[$path]
            }
            Remove-RegistryValues $ownership @{ ExecutablePaths = $owner }
        }
    }
    finally { $registry.Dispose() }
}
finally {
    if ($ownsLock) { $lock.ReleaseMutex() }
    $lock.Dispose()
}

[PouBrowserSetup.Shell]::RefreshAssociations()
