# zmx behind this machine's OpenSSH Server, the path a Windows agterm-server's sessions would be reached by:
# plans/20261129-windows-sshd-host.md. Runs only where test/windows/setup-sshd.ps1 set ZMX_TEST_SSH.
# With ZMX_TEST_SSH_DEFAULT_SHELL=1 it also switches sshd's DefaultShell to Git Bash for one block and restores it.

BeforeAll {
    . (Join-Path $PSScriptRoot 'ZmxTestHelper.ps1')

    $script:SshExe = if ($env:ZMX_TEST_SSH_EXE) { $env:ZMX_TEST_SSH_EXE } else { Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe' }
    $script:SshOptions = @('-i', $env:ZMX_TEST_SSH_KEY, '-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=no',
        '-o', "UserKnownHostsFile=$env:ZMX_TEST_SSH_KNOWN_HOSTS", '-o', 'LogLevel=ERROR')
    $script:ZmxLog = Join-Path $env:LOCALAPPDATA 'zmx\logs\zmx.log'

    # one argv entry for a CreateProcess command line, by the rules ssh.exe's C runtime parses it with
    function ConvertTo-WinArg([string]$Arg) {
        if ($Arg -and $Arg -notmatch '[\s"]') { return $Arg }
        $escaped = [regex]::Replace($Arg, '(\\*)"', { param($m) ($m.Groups[1].Value * 2) + '\"' })
        '"' + ($escaped -replace '(\\+)$', '$1$1') + '"'
    }

    # the remote command for sshd's default DefaultShell, which runs it as `cmd.exe /c <command>`: the sandbox's
    # environment, then zmx with $ZmxArgs. Never starts with a quote, which cmd /c would strip.
    function Get-SshCmdCommand([string[]]$ZmxArgs) {
        $sets = @("set `"ZMX_DIR=$script:ZmxDir`"", 'set "ZMX_NO_DETACH_KEY=1"')
        if ($env:ZMX_TEST_SHELL) { $sets += "set `"SHELL=$env:ZMX_TEST_SHELL`"" }
        $words = @("`"$script:ZmxExe`"") + ($ZmxArgs | ForEach-Object { if ($_ -match '[\s&|<>^]') { "`"$_`"" } else { $_ } })
        (($sets | ForEach-Object { "$_&&" }) -join ' ') + ' ' + ($words -join ' ')
    }

    # ssh -T with $Command, its output collected; the ssh client's own environment carries nothing of the sandbox
    function Invoke-Ssh([string]$Command, [int]$TimeoutSeconds = 30) {
        $psi = [Diagnostics.ProcessStartInfo]::new($script:SshExe)
        foreach ($a in $script:SshOptions + @('-T', $env:ZMX_TEST_SSH, $Command)) { $psi.ArgumentList.Add($a) }
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.RedirectStandardInput = $true
        $p = [Diagnostics.Process]::Start($psi)
        $stdout = $p.StandardOutput.ReadToEndAsync()
        $stderr = $p.StandardError.ReadToEndAsync()
        $p.StandardInput.Close()
        if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
            $p.Kill($true)
            throw "ssh $Command did not exit within ${TimeoutSeconds}s"
        }
        # a daemon holding the session's stdio would keep ssh's channel, and these pipes, open
        if (-not [Threading.Tasks.Task]::WaitAll(@($stdout, $stderr), 10000)) { throw "ssh $Command exited but its output stayed open" }
        [pscustomobject]@{ Code = $p.ExitCode; Output = ($stdout.Result + $stderr.Result) -replace "`r`n", "`n" }
    }

    # ssh -tt with $Command in a process of its own under a pseudo console, as a terminal pane runs agterm's attach
    function Start-SshAttach([string]$Command, [int16]$Rows = 24, [int16]$Cols = 80) {
        $client = New-SshClient $Command $Rows $Cols
        # Before it requests a pty, Windows' ssh.exe sometimes blocks in enter_raw_mode's ReadConsoleInput until a key
        # arrives, its console still blank. Shift down and up, as win32-input-mode sends them, type nothing.
        for ($i = 0; $i -lt 10; $i++) {
            for ($t = 0; $t -lt 20; $t++) {
                if ($client.Output.Contains("`e]0;") -or $client.Process.HasExited) { return $client }
                Start-Sleep -Milliseconds 50
            }
            Write-Warning 'ssh.exe waits for a key before it requests a pty; pressing Shift'
            $client.Write("`e[16;42;0;1;16;1_`e[16;42;0;0;0;1_")
        }
        $client
    }

    function New-SshClient([string]$Command, [int16]$Rows, [int16]$Cols) {
        $environment = @{}
        foreach ($e in [Environment]::GetEnvironmentVariables().GetEnumerator()) {
            if ($e.Key -notlike 'ZMX_*') { $environment[$e.Key] = $e.Value }
        }
        # the client's own log, when artifacts are kept: how far it got if its terminal shows nothing
        $options = $script:SshOptions
        $artifacts = Get-ZmxArtifactDir
        if ($artifacts) {
            $options = @($options -ne 'LogLevel=ERROR' | Select-Object -SkipLast 1) + @('-vvv', '-E', (Join-Path $artifacts "ssh-$([guid]::NewGuid().ToString('N').Substring(0, 8)).log"))
        }
        $line = (@($script:SshExe) + $options + @('-tt', $env:ZMX_TEST_SSH, $Command) | ForEach-Object { ConvertTo-WinArg $_ }) -join ' '
        [ZmxConPty]::new($line, $environment, $script:RepoDir, $Rows, $Cols)
    }

    # a client's screen as text: escape sequences out, since a JUnit report cannot carry them in a failure message
    function Remove-Vt([string]$Text) {
        $plain = $Text -replace '\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(\x07|\x1b\\)|\x1b.', ''
        ($plain -replace '[\x00-\x08\x0b-\x1f\x7f]', '' -split "`n" | Where-Object { $_.Trim() }) -join "`n"
    }

    # Wait-Until, with what the client showed in the failure
    function Wait-Client($Client, [scriptblock]$Condition, [string]$Message, [int]$TimeoutSeconds = 30) {
        try { Wait-Until $Condition $Message $TimeoutSeconds } catch { throw "$($_.Exception.Message); the client showed: $(Remove-Vt $Client.Output)" }
    }

    function Get-ZmxLogLength { if (Test-Path $script:ZmxLog) { (Get-Item $script:ZmxLog).Length } else { 0 } }

    function Get-ZmxLogSince([long]$Offset) {
        if (-not (Test-Path $script:ZmxLog)) { return '' }
        $stream = [IO.File]::Open($script:ZmxLog, 'Open', 'Read', 'ReadWrite')
        try {
            $stream.Position = [Math]::Min($Offset, $stream.Length)
            [IO.StreamReader]::new($stream).ReadToEnd()
        } finally { $stream.Dispose() }
    }

    # the command a session runs when the test needs one of its own; /k keeps cmd running
    $script:KeepCmd = @('cmd.exe', '/k')
}

Describe 'zmx behind sshd' -Skip:(-not $env:ZMX_TEST_SSH) {
    BeforeEach { New-ZmxSandbox; $script:Clients = @(); $script:LogStart = Get-ZmxLogLength }
    AfterEach {
        $i = 0
        foreach ($c in $script:Clients) {
            Save-ZmxArtifact "client-$((++$i)).txt" $c.Output
            $c.Dispose()
        }
        Save-ZmxArtifact 'zmx-log.txt' (Get-ZmxLogSince $script:LogStart)
        Remove-ZmxSandbox
    }

    It 'creates a detached session over ssh -T that outlives the connection' {
        $r = Invoke-Ssh (Get-SshCmdCommand (@('attach', '--detached', 't-ssh-detached') + $script:KeepCmd))
        Save-ZmxArtifact 'create.txt' $r.Output
        $r.Code | Should -Be 0
        Wait-ZmxSession t-ssh-detached
        $shell = [int](Get-ZmxField t-ssh-detached pid)
        # sshd ends the connection's job when it closes; a daemon left inside it would go with it
        Start-Sleep -Seconds 3
        Get-ZmxSessionNames | Should -Contain 't-ssh-detached'
        Get-Process -Id $shell -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        Get-ZmxLogSince $script:LogStart | Should -Not -BeLike "*daemon started inside the client's job*"
    }

    It 'attaches under sshd''s pseudo console and runs what the client types' {
        (zmx attach --detached t-ssh-attach (Get-ZmxPaneShell)).Code | Should -Be 0
        Wait-ZmxSession t-ssh-attach
        $client = Start-SshAttach (Get-SshCmdCommand @('attach', 't-ssh-attach'))
        $script:Clients += $client
        Wait-Until { (Get-ZmxField t-ssh-attach clients) -eq '1' } 'the ssh client to attach' 30
        $client.Write(((Get-ZmxEchoSplit 'over-' 'ssh') -join ' ') + "`r")
        Wait-ZmxOutput t-ssh-attach 'over-ssh' 20
        Wait-Until { $client.Output.Contains('over-ssh') } 'the output to come back over ssh' 20
    }

    It 'passes a resize of the client''s terminal through to the session' {
        (zmx attach --detached t-ssh-resize powershell.exe -NoLogo -NoProfile).Code | Should -Be 0
        Wait-ZmxSession t-ssh-resize
        $client = Start-SshAttach (Get-SshCmdCommand @('attach', 't-ssh-resize')) 24 80
        $script:Clients += $client
        Wait-Until { (Get-ZmxField t-ssh-resize clients) -eq '1' } 'the ssh client to attach' 30
        $client.Write("Write-Output ('cols-'+[Console]::WindowWidth)`r")
        Wait-ZmxOutput t-ssh-resize 'cols-80' 20

        $client.Resize(30, 100)
        Start-Sleep -Seconds 1
        $client.Write("Write-Output ('cols-'+[Console]::WindowWidth)`r")
        Wait-ZmxOutput t-ssh-resize 'cols-100' 20
    }

    It 'keeps the session when the ssh client is gone, and a new attach finds its screen' {
        (zmx attach --detached t-ssh-drop (Get-ZmxPaneShell)).Code | Should -Be 0
        Wait-ZmxSession t-ssh-drop
        $shell = [int](Get-ZmxField t-ssh-drop pid)
        $first = Start-SshAttach (Get-SshCmdCommand @('attach', 't-ssh-drop'))
        $script:Clients += $first
        Wait-Until { (Get-ZmxField t-ssh-drop clients) -eq '1' } 'the first ssh client to attach' 30
        $first.Write(((Get-ZmxEchoSplit 'before-' 'drop') -join ' ') + "`r")
        Wait-ZmxOutput t-ssh-drop 'before-drop' 20
        # killing ssh.exe drops the connection as a lost network would
        $first.Dispose()

        Wait-Until { (Get-ZmxField t-ssh-drop clients) -eq '0' } 'sshd to drop the client' 30
        Get-Process -Id $shell -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty

        $second = Start-SshAttach (Get-SshCmdCommand @('attach', 't-ssh-drop'))
        $script:Clients += $second
        Wait-Until { $second.Output.Contains('before-drop') } 'the kept screen on the new ssh client' 30
    }

    It 'fails an attach whose session is gone without leaving one behind' {
        # agterm's create-only guard: an existing daemon ignores the command, a vanished one runs it and fails
        $client = Start-SshAttach (Get-SshCmdCommand @('attach', 't-ssh-gone', '/bin/sh', '-c', 'exit 1'))
        $script:Clients += $client
        Wait-Until { $client.Process.HasExited } 'the attach to end' 30
        Wait-Until { (Get-ZmxSessionNames) -notcontains 't-ssh-gone' } 'no session left behind'
    }
}

Describe 'zmx behind sshd with Git Bash as DefaultShell' -Skip:(-not ($env:ZMX_TEST_SSH -and $env:ZMX_TEST_SSH_DEFAULT_SHELL -eq '1')) {
    BeforeAll {
        $script:OpenSshKey = 'HKLM:\SOFTWARE\OpenSSH'
        $script:SavedShell = (Get-ItemProperty $script:OpenSshKey -Name DefaultShell -ErrorAction SilentlyContinue).DefaultShell
        $bash = Join-Path $env:ProgramFiles 'Git\bin\bash.exe'
        if (-not (Test-Path $bash)) { throw "Git Bash not found at $bash" }
        New-Item $script:OpenSshKey -Force -ErrorAction SilentlyContinue | Out-Null
        Set-ItemProperty $script:OpenSshKey -Name DefaultShell -Value $bash

        function ConvertTo-ShArg([string]$Arg) { "'" + ($Arg -replace "'", "'\''") + "'" }

        # agterm's attach line (agtermCore RemoteSession.attachCommand), POSIX-quoted as it reaches the account's shell
        function Get-SshAgtermAttach([string]$Name) {
            $guard = "printf '%s\n' 'agterm: remote session is gone'; exit 1"
            (@('/usr/bin/env', 'ZMX_SESSION=', 'ZMX_SESSION_PREFIX=', 'ZMX_NO_DETACH_KEY=1', "ZMX_DIR=$script:ZmxDir",
                $script:ZmxExe, 'attach', $Name, '/bin/sh', '-c', $guard) | ForEach-Object { ConvertTo-ShArg $_ }) -join ' '
        }

        function Get-SshAgtermList {
            (@('/usr/bin/env', 'ZMX_SESSION=', "ZMX_DIR=$script:ZmxDir", $script:ZmxExe, 'list', '--short') |
                ForEach-Object { ConvertTo-ShArg $_ }) -join ' '
        }

        # sshd appends the command to `bash.exe -c` unquoted, and Git Bash splits that Windows command line into words,
        # honoring single quotes, so `-c` gets only the first word. One double-quoted word reaches bash whole: what a
        # DefaultShell wrapper on the host would pass.
        function ConvertTo-OneWord([string]$Line) {
            if ($Line.Contains('"')) { throw "a line with a double quote needs escaping: $Line" }
            '"' + $Line + '"'
        }
    }
    AfterAll {
        if ($null -eq $script:SavedShell) { Remove-ItemProperty $script:OpenSshKey -Name DefaultShell -ErrorAction SilentlyContinue }
        else { Set-ItemProperty $script:OpenSshKey -Name DefaultShell -Value $script:SavedShell }
    }
    BeforeEach { New-ZmxSandbox; $script:Clients = @() }
    AfterEach {
        $i = 0
        foreach ($c in $script:Clients) {
            Save-ZmxArtifact "client-$((++$i)).txt" $c.Output
            $c.Dispose()
        }
        Remove-ZmxSandbox
    }

    It 'runs a command through Git Bash' {
        $r = Invoke-Ssh 'echo "shell=$0 bash=$BASH_VERSION"'
        $r.Output | Should -Match 'bash=\d'
        $r.Code | Should -Be 0
    }

    It 'runs only the first word of agterm''s single-quoted line' {
        (zmx attach --detached t-bash-split (Get-ZmxPaneShell)).Code | Should -Be 0
        Wait-ZmxSession t-bash-split
        $r = Invoke-Ssh (Get-SshAgtermList)
        # `/usr/bin/env` alone, which prints the environment it was given, with none of the line's assignments
        $r.Output | Should -Match '(?m)^PATH='
        $r.Output | Should -Not -BeLike '*ZMX_DIR=*'
        $r.Output | Should -Not -BeLike '*t-bash-split*'
    }

    It 'hands bash the double quotes of a one-word line without a pty' {
        $r = Invoke-Ssh (ConvertTo-OneWord (Get-SshAgtermList))
        # without a pty the quotes reach bash, which reads the whole line as one command name
        $r.Output | Should -BeLike "*'/usr/bin/env' 'ZMX_SESSION='*No such file or directory*"
        $r.Code | Should -Not -Be 0
    }

    It 'attaches with agterm''s attach line passed as one word' {
        (zmx attach --detached t-bash-attach (Get-ZmxPaneShell)).Code | Should -Be 0
        Wait-ZmxSession t-bash-attach
        $client = Start-SshAttach (ConvertTo-OneWord (Get-SshAgtermAttach 't-bash-attach'))
        $script:Clients += $client
        Wait-Client $client { (Get-ZmxField t-bash-attach clients) -eq '1' } 'the ssh client to attach'
        $client.Write(((Get-ZmxEchoSplit 'bash-' 'shell') -join ' ') + "`r")
        Wait-ZmxOutput t-bash-attach 'bash-shell' 20
    }

    It 'shows agterm''s guard, passed as one word, for a session that is gone and leaves none behind' {
        $client = Start-SshAttach (ConvertTo-OneWord (Get-SshAgtermAttach 't-bash-gone'))
        $script:Clients += $client
        Wait-Client $client { $client.Process.HasExited } 'the attach to end'
        Remove-Vt $client.Output | Should -BeLike '*agterm: remote session is gone*'
        Wait-Until { (Get-ZmxSessionNames) -notcontains 't-bash-gone' } 'no session left behind'
    }
}
