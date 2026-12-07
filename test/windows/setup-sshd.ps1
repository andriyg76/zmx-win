# Starts this machine's OpenSSH Server for ssh.Tests.ps1 and writes the variables that suite reads to GITHUB_ENV
# (or prints them). Run elevated: it installs the OpenSSH.Server capability when sshd is missing and writes
# %ProgramData%\ssh. Meant for a CI runner; on a machine of your own, read it before running it.
$ErrorActionPreference = 'Stop'

if (-not (Get-Service sshd -ErrorAction SilentlyContinue)) {
    Add-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0' | Out-Null
}
Start-Service sshd

$ssh = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
$keygen = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh-keygen.exe'
$base = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [IO.Path]::GetTempPath() }
$dir = Join-Path $base 'zmx-ssh'
New-Item -ItemType Directory -Force $dir | Out-Null
$key = Join-Path $dir 'id_ed25519'
Remove-Item "$key", "$key.pub" -ErrorAction SilentlyContinue

# ArgumentList, so the empty passphrase reaches ssh-keygen as an argument of its own
$psi = [Diagnostics.ProcessStartInfo]::new($keygen)
foreach ($a in '-q', '-t', 'ed25519', '-N', '', '-f', $key) { $psi.ArgumentList.Add($a) }
$psi.UseShellExecute = $false
$p = [Diagnostics.Process]::Start($psi)
$p.WaitForExit()
if ($p.ExitCode -ne 0) { throw "ssh-keygen exited $($p.ExitCode)" }
# ssh refuses a private key that other accounts can read
icacls $key /inheritance:r /grant:r "${env:USERNAME}:F" | Out-Null

# sshd_config's `Match Group administrators` reads an administrator's keys from %ProgramData%, and only from a file
# no one but Administrators and SYSTEM can write
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if ($admin) {
    $authorized = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys'
    Copy-Item "$key.pub" $authorized -Force
    icacls $authorized /inheritance:r /grant:r '*S-1-5-32-544:F' /grant:r '*S-1-5-18:F' | Out-Null
} else {
    $authorized = Join-Path $env:USERPROFILE '.ssh\authorized_keys'
    New-Item -ItemType Directory -Force (Split-Path $authorized) | Out-Null
    Get-Content "$key.pub" | Add-Content $authorized
}

$vars = [ordered]@{
    ZMX_TEST_SSH             = "$env:USERNAME@localhost"
    ZMX_TEST_SSH_EXE         = $ssh
    ZMX_TEST_SSH_KEY         = $key
    ZMX_TEST_SSH_KNOWN_HOSTS = Join-Path $dir 'known_hosts'
}
foreach ($k in $vars.Keys) {
    if ($env:GITHUB_ENV) { "$k=$($vars[$k])" | Add-Content $env:GITHUB_ENV } else { "`$env:$k = '$($vars[$k])'" }
}

# fails here, not in every test, when the key or the server is wrong
& $ssh -i $key -o BatchMode=yes -o StrictHostKeyChecking=no -o "UserKnownHostsFile=$($vars.ZMX_TEST_SSH_KNOWN_HOSTS)" `
    $vars.ZMX_TEST_SSH 'echo zmx-ssh-ready'
if ($LASTEXITCODE -ne 0) { throw "ssh to $($vars.ZMX_TEST_SSH) exited $LASTEXITCODE" }
