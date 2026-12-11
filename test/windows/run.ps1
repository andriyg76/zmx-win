# Runs the Windows integration suite against zig-out\bin\zmx.exe (or -Zmx).
#   pwsh test/windows/run.ps1                   # sessions run zmx's default shell, PowerShell
#   pwsh test/windows/run.ps1 -Shell cmd.exe    # sessions run cmd
#   -DaemonName names the daemon's executable, for a drop-in that keeps its own name (default: -Zmx's file name)
param(
    [string]$Shell,
    [string]$Zmx,
    [string]$DaemonName,
    [string]$ResultPath
)
$ErrorActionPreference = 'Stop'
Import-Module Pester -MinimumVersion 5.5

if ($Shell) { $env:ZMX_TEST_SHELL = $Shell } else { Remove-Item Env:ZMX_TEST_SHELL -ErrorAction SilentlyContinue }
if ($Zmx) { $env:ZMX_TEST_EXE = (Resolve-Path $Zmx).Path }
if ($DaemonName) { $env:ZMX_TEST_DAEMON_NAME = $DaemonName } else { Remove-Item Env:ZMX_TEST_DAEMON_NAME -ErrorAction SilentlyContinue }

$os = Get-CimInstance Win32_OperatingSystem
"OS: $($os.Caption) $($os.Version)"

$config = New-PesterConfiguration
$config.Run.Path = $PSScriptRoot
$config.Run.Exit = $true
$config.Output.Verbosity = 'Detailed'
if ($ResultPath) {
    $config.TestResult.Enabled = $true
    $config.TestResult.OutputFormat = 'JUnitXml'
    $config.TestResult.OutputPath = $ResultPath
}
Invoke-Pester -Configuration $config
