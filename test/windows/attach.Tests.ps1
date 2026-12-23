# `zmx attach` from real consoles, as agterm-win runs a Live pane: the first attach creates the session with the pane's
# shell, and after that client is gone, an attach from another process finds the same daemon and shell and joins it.

BeforeAll { . (Join-Path $PSScriptRoot 'ZmxTestHelper.ps1') }

Describe 'attach from another process' {
    BeforeEach { New-ZmxSandbox; $script:Clients = @() }
    AfterEach {
        $i = 0
        foreach ($c in $script:Clients) {
            Save-ZmxArtifact "client-$((++$i)).txt" $c.Output
            $c.Dispose()
        }
        Remove-ZmxSandbox
    }

    It 'finds the shell an earlier attach started and attaches to it' {
        $shell = Get-ZmxPaneShell
        $first = Start-ZmxAttach t-pane @($shell)
        $script:Clients += $first
        Wait-ZmxSession t-pane 20
        Wait-Until { (Get-ZmxField t-pane clients) -eq '1' } 'the first client to attach'
        # list's pid is the session's shell; the daemon is the process that started it
        $pane = Get-CimInstance Win32_Process -Filter "ProcessId=$([int](Get-ZmxField t-pane pid))"
        $pane.Name | Should -Be ([IO.Path]::GetFileName($shell))
        $daemon = $pane.ParentProcessId
        (Get-CimInstance Win32_Process -Filter "ProcessId=$daemon").Name | Should -Be $script:DaemonName

        $first.Write(((Get-ZmxEchoSplit 'first-' 'client') -join ' ') + "`r")
        Wait-ZmxOutput t-pane 'first-client' 20

        $first.Dispose()
        Wait-Until { (Get-ZmxField t-pane clients) -eq '0' } 'the first client to be dropped'
        Get-Process -Id $pane.ProcessId -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty

        # the same line again: a session already there ignores the command and only attaches
        $second = Start-ZmxAttach t-pane @($shell)
        $script:Clients += $second
        $second.Process.Id | Should -Not -Be $first.Process.Id
        Wait-Until { (Get-ZmxField t-pane clients) -eq '1' } 'the second client to attach'
        Get-ZmxSessionNames | Should -Be @('t-pane')
        [int](Get-ZmxField t-pane pid) | Should -Be $pane.ProcessId
        (Get-CimInstance Win32_Process -Filter "ProcessId=$($pane.ProcessId)").ParentProcessId | Should -Be $daemon

        # the replayed screen reaches the second client, and what it types runs in that shell
        Wait-Until { $second.Output.Contains('first-client') } 'the earlier output on the second client'
        $second.Write(((Get-ZmxEchoSplit 'second-' 'client') -join ' ') + "`r")
        Wait-Until { $second.Output.Contains('second-client') } 'the second client to see its own command' 20
        Wait-ZmxOutput t-pane 'second-client'
    }
}

# agterm-win reads a client's role from the title it reports. ConPTY passes on one title per frame, and a re-attach's
# snapshot replays the session's title right after the report, so the client repeats its role once output is quiet.
Describe 'role report through ConPTY' {
    BeforeEach { New-ZmxSandbox; $script:Clients = @() }
    AfterEach {
        $i = 0
        foreach ($c in $script:Clients) {
            Save-ZmxArtifact "role-client-$((++$i)).txt" $c.Output
            $c.Dispose()
        }
        Remove-ZmxSandbox
    }

    It 'reaches the terminal after a re-attach replays the session title' {
        $first = Start-ZmxAttach t-role @(Get-ZmxPaneShell)
        $script:Clients += $first
        Wait-ZmxSession t-role 20
        Wait-Until { (Get-ZmxField t-role clients) -eq '1' } 'the first client to attach'
        $title = if ((Get-ZmxShellKind) -eq 'cmd') { 'title zmx-shell-title' } else { "`$Host.UI.RawUI.WindowTitle = 'zmx-shell-title'" }
        $first.Write("$title`r")
        $first.Write(((Get-ZmxEchoSplit 'title-' 'set') -join ' ') + "`r")
        Wait-ZmxOutput t-role 'title-set' 20
        Wait-Until { $first.Output.Contains('zmx-shell-title') } 'the session title on the first client'
        $first.Dispose()
        Wait-Until { (Get-ZmxField t-role clients) -eq '0' } 'the first client to be dropped'

        $nonce = 'role' + [guid]::NewGuid().ToString('N').Substring(0, 8)
        $second = Start-ZmxAttach t-role @(Get-ZmxPaneShell) -Variables @{ ZMX_MANAGED = $nonce }
        $script:Clients += $second
        Wait-Until { $second.Output.Contains('zmx-shell-title') } 'the replayed session title on the second client' 20
        Wait-Until { $second.Output -match "zmx-role;${nonce}:(leader|follower):\d+" } 'the role report on the second client' 10
    }
}

Describe 'soft-wrapped lines on attach (0014, 0015)' {
    BeforeEach {
        New-ZmxSandbox
        $script:Clients = @()
        $script:Url = 'https://example.com/' + ('abcdefghij' * 10) + '/end-of-url'
        Invoke-ZmxProcess -Arguments @('attach', '--detached', 't-wrap', 'cmd.exe', '/k', 'echo', $script:Url) | Out-Null
        Wait-ZmxOutput t-wrap 'end-of-url' 20
    }
    AfterEach {
        foreach ($c in $script:Clients) { $c.Dispose() }
        Remove-ZmxSandbox
    }

    It 'replays the line whole, and row by row to a follower of another width' {
        $replays = foreach ($cols in 80, 80, 60) {
            $client = Connect-ZmxSession t-wrap -Cols $cols
            $script:Clients += $client
            Read-ZmxReplay $client 'https://example.com/'
        }
        for ($i = 0; $i -lt 3; $i++) { Save-ZmxArtifact "replay-$i.txt" $replays[$i] }
        $replays[0].Contains($script:Url) | Should -BeTrue
        $replays[1].Contains($script:Url) | Should -BeTrue
        $replays[2].Contains($script:Url.Substring(0, 80) + "`r`n" + $script:Url.Substring(80)) | Should -BeTrue
    }

    It 'reaches the terminal behind zmx attach whole' {
        $client = Start-ZmxAttach t-wrap
        $script:Clients += $client
        try {
            Wait-Until { $client.Output.Contains('end-of-url') } 'the replayed line' 20
        } finally {
            Save-ZmxArtifact 'client.txt' $client.Output
        }
        $client.Output.Contains($script:Url) | Should -BeTrue
    }
}
