# zmx-win as the host zmx behind Windows sshd

A planned native agterm-server for Windows (agterm-win roadmap, "Planned") would serve a Windows machine's sessions
to agterm on a Mac and to agterm-linux over ssh, as a Linux host does today.
This task checks the zmx-win side of that path before any server work starts.
It answers the prerequisites and the transport decision of agterm-win
[#198](https://github.com/andriyg76/agterm-win/issues/198).

## Already checked (static reading)

The server's `ZmxRunner` (agtermCore `AgtermServerKit/ZmxRunner.swift`) asks for nothing zmx-win lacks:

| Server call | zmx-win |
|---|---|
| `attach --detached NAME argv...` | patch 0005; an existing name fails with `session "X" exists` |
| `kill NAME [--force]` | prints `killed session X` / `cleaned up stale session X`, what `ZmxKillOutcome.parse` matches |
| `list` | `name=\tpid=\tclients=\tcreated=`, what `ZmxListParser` reads |
| `screen NAME [--all]`, `type NAME` from stdin | patch 0001 |
| `ZMX_DIR`, `ZMX_SESSION=`, `ZMX_SESSION_PREFIX=`, `ZMX_HOLD_UNTIL_ATTACH` | read |

Not zmx-win's to fix, recorded for the server task: `list`'s `pid=` is a Windows pid, which the server's `/proc`
table and `kill(pid, sig)` cannot use, and "the shell's process group" in `kill` is the session's job object here.

## To check on a live Windows host with OpenSSH Server

1. **Attach under sshd's ConPTY.**
   `ssh -tt host zmx attach t1`, then run `vim` or `htop`: input, colors, alternate screen, mouse.
   The zmx client sits in sshd's pseudo console while the daemon owns another one.
2. **Resize.** Resize the local window during the attach; the session's program must see the new size.
3. **Daemon outlives the ssh session.** Close the ssh connection (detach, then kill the local ssh), then
   `ssh host zmx list`: the session must still be listed, and a new attach must show its screen.
   Check the daemon log for `daemon started inside the client's job`: that means `CREATE_BREAKAWAY_FROM_JOB` was
   refused (`src/daemonize.zig`), and sshd closing its job would end the session.
4. **Detached create over ssh.** `ssh -T host zmx attach --detached t2 cmd.exe`, then attach with `-tt`.
5. **`ZMX_DIR` over ssh.** The same as 1-4 with `ZMX_DIR` set to a non-default folder, as the server sets it.
6. **Create-only guard.** agterm's attach appends `/bin/sh -c '<guard>'` so that an attach to a vanished daemon fails
   instead of creating a fresh one. On Windows `CreateProcessW` cannot start `/bin/sh`: record what the attaching
   user sees when the daemon is gone (the attach must still fail, and no empty session may be left behind).
7. **With Git Bash as `DefaultShell`.** agterm sends every remote command as a POSIX-quoted `/bin/sh -c` line,
   which `cmd.exe` cannot run. Repeat 1 and 5 with `HKLM\SOFTWARE\OpenSSH\DefaultShell` set to Git's `bash.exe`
   and check that MSYS path conversion leaves a `C:\...\zmx.exe` path and `ZMX_DIR` intact.

## Tests

`test/windows/ssh.Tests.ps1` runs steps 1-4, 6 and 7 against the runner's own sshd, which
`test/windows/setup-sshd.ps1` starts in the `windows` workflow; every case passes a sandbox `ZMX_DIR`, which is step 5.
Step 1 checks typed input and output, not a full-screen program: the runners have no `vim` or `htop`.

## Results

On windows-2022, windows-2025 and windows-11-arm, with PowerShell and cmd as the session shell:

- Steps 1-6 work with sshd's default `cmd.exe` DefaultShell: a detached create over `ssh -T` outlives the connection
  with no `daemon started inside the client's job` in `zmx.log`, an attach under sshd's pseudo console types and reads
  back, a resize from 80 to 100 columns reaches the session, a killed ssh client leaves the session and its screen,
  and an attach to a missing session with a `/bin/sh -c` command ends and leaves none behind.
- Step 7 fails as agterm sends it. Win32-OpenSSH appends the command to `bash.exe -c` unquoted, and Git Bash splits
  that Windows command line into words itself, honoring single quotes, so `-c` gets only `/usr/bin/env`, which prints
  its environment. agterm quotes every word of a remote command in single quotes, so no agterm command runs.
  Passed as one double-quoted word, the same line works under `ssh -tt`: the attach and its guard run, and MSYS leaves
  the `D:\...\zmx.exe` path and `ZMX_DIR` intact. Under `ssh -T` it does not: the double quotes reach bash, which
  runs the whole line as one command name. No quoting of agterm's line works both with and without a pty.
- agterm-win takes #198's option (b): a `remotes.conf` destination tagged `os=windows` gets `cmd.exe` lines
  (agterm-win `361cb38` on `claude/funny-bohr-q81nxb`), so the default DefaultShell suffices.
- A host kept on Git Bash as DefaultShell would instead need a wrapper that hands the whole command to `sh -c` as one
  argument, since sshd itself does not quote it; with the `os=windows` client no host needs one.

## Done when

- Each step above has a recorded result here (works, or the failure and its log lines).
- Steps that work become Pester cases in `test/windows` that run `ssh -tt localhost` against the runner's own
  OpenSSH Server, if the hosted Windows images can start it; otherwise this file says why they cannot.
- Each failure is fixed in zmx-win or named as a requirement for the server task.
