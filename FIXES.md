# Fixes

Findings from four code reviews of `1cea65c` (0.3.0), checked against the code and against
Homebrew 7.0.10's source. Sources: **R0** own review, **R1**/**R2**/**R3** the three external
reviews, **V** found while verifying or fixing, **F** found by a review of the fixes themselves.
All fixed items have tests (`make test`) except where root is needed (noted).

## 2026-11-09: logs and review findings

| Finding | Source | Fix |
|---|---|---|
| Parallels hit the same App Management failure 59 times. | Logs | Persist a per-version block and skip it until a new version, manual upgrade or explicit retry. |
| One failing cask failed the whole run. | Logs | Record outcomes per package and continue other upgrades. |
| Offline runs reported failures. | Logs | Probe connectivity and report a quiet offline skip. |
| Stale `cask-*` temporary directories accumulated. | Logs | Clean stale temporary directories. |
| Download cache grew to 3.1 GB. | Logs | Prune with configurable `CLEANUP_PRUNE_DAYS`, default 1. |
| `brew shellenv` duplicated `/opt/brewau/bin` on PATH. | Logs | Add it only when absent. |
| Logs lacked job tags, timezone and scan completion; brew output was untagged. | Logs, review | Tag and prefix output, include timezone and record scan completion. |
| Failure messages did not identify the cause. | Logs | Report the failed package or step and reason. |
| Protection failure could discard existing blocks. | Review | Preserve blocks while recording protection failures. |
| A malformed block file interfered with `clear-blocked`. | Review | Clear first and recover malformed block state. |
| Block notifications duplicated or were deduplicated before delivery. | Review | Use one block channel, deduplicate after successful delivery and guard pending notices. |
| A stale result could explain a later failed run. | Review | Correlate the result with its run. |
| Untrusted JSON strings could inject log lines. | Review | Bound and flatten result strings and log lines. |
| A FIFO retry marker could hang the root agent. | Review | Open nonblocking without following symlinks and require a regular file. |
| A standing block hid other job failures; a single status lost independent failures. | Review | Record all failed steps in `errors`, and report them alongside blocks. |
| A scheduler failure after a block-only run was hidden. | Review | Report the scheduler failure separately when the result does not explain it. |

### 0.9.0 fixes and additions

- [x] `brewau doctor` falsely reported a visible account when `dscl` printed the native
  `dsAttrTypeNative:IsHidden` attribute; parse the attribute value correctly.
- [x] The sudo audit location in the 0.8.0 notes pointed to `/var/log/system.log`; the README
  now points to the unified log observed on this Mac.

- [x] `brew shellenv` supplies per-user npm and gem prefixes when not configured, and doctor
  checks writability and lists old shared npm globals.
- [x] Doctor checks current App Management blocks and the latest result instead of warning from
  stale log entries (with a legacy fallback when no result exists).

### 0.9.1 fixes

- [x] Paseo repeatedly failed when App Management denied app protection without Homebrew's
  explicit permissions message; recognise app-targeted denials and block the affected version.
- [x] Preserve independent failures and failed rollbacks beside blocks; match cask names
  literally and recognise shell-escaped app paths.
- [x] Keep untrusted-file and symlink checks and protect other app files beside a standing block.

### App Management redesign

- [x] Live testing on 2026-11-25 found that redundant permission changes to a protected app
  bundle in the Homebrew Cellar could abort installation. Prefix takeover and uninstall now
  skip unnecessary ownership, mode and ACL changes and explain refused required changes.
- [x] Record pending protection, retry it from the menu bar app through the signed agent, and
  ship an app-first PPPC profile and DDM example.

### 0.10.1 fix

- [x] Live use on both of the owner's Macs on 2026-12-01 found that delete-deny app pins
  prevented cask upgrades. Remove sole-entry pins and defer upgrades until removal; mixed ACLs
  are reported for manual handling, and dry runs do not change permissions (e233cbd, 10381a1,
  3ce2670).

### Job control

Live use on the owner's Mac on 2026-12-01 and 2026-12-04 exposed the self-update setup hang,
stale Homebrew cask record and stuck refresh addressed below. The original postinstall hang was
not reproduced; its likely cause was found on 2026-12-24 (see below).

- [x] Limit setup to 240 seconds and defer it until after the installer during self-update.
- [x] Repair a stale Homebrew brewau cask record without reinstalling, after setup succeeds.

- [x] Original postinstall hang: likely cause found and fixed, but the old hang itself was not
  reproduced. Setup secured the prefix one directory at a time, with several processes for each.
  In a macOS 27 VM a first install with 5276 directories hit the 240-second limit twice.
  Directories are now handled in batches, one level at a time.
- [x] Bound Homebrew refreshes in upgrades, scans and manual self-updates. After a five-minute
  timeout the job logs the warning and continues using the current tap data unless Git locks
  remain.
- [x] Make sudo brewau stop request cancellation for the current scan or upgrade. The worker
  finishes app protection, stops at a safe point and releases the operation lock.
- [x] Record the version after setup succeeds. An unfinished setup stays visible in scans and
  doctor and cannot advance Homebrew's cask record.
- [x] After a forced refresh, skip the run if Git lock files remain, including in ref
  directories named objects. Doctor lists stale locks and points to the policy-approved
  update-reset command.

### 0.10.3 fix

- [x] On 2026-12-09, Homebrew 7.0.20 on the owner's second Mac refused to start the root
  `tailscale` service because its API cache was missing. Prepare the cache as `_brewau`, then
  copy only Homebrew's signed API files into a private root-owned cache for root service commands.
  Refuse `HOMEBREW_CACHE` overrides in root's or the system's `brew.env` with a message
  (a8902aa, 1acc0f4).

### Open follow-ups

- [x] Live verified `brew services start tailscale` on 2026-12-24 in a macOS 27.3 VM with Homebrew
  7.0.22, after reproducing the error with main: start, list, restart and stop, with a cold and a
  warm cache.
- [x] Homebrew creates a service's working and log directories itself, since 5.1.15. The first
  version of the root cache ran root's brew with umask 077, which made new ones readable by root
  only. It runs with 022 again; the root cache itself stays 0700.
- [x] `brewau stop` right after a formula upgrade cancelled the cache preparation, so the root
  service kept running the old version. The preparation is no longer cancelled.
- [x] A root service command killed while it copied the API file left a `.api-*` file (about 17 MB)
  in the root cache. The next copy removes it.
- [x] The cache preparation for a root service had no time limit, so a slow download could hold the
  operation lock for hours. It is stopped after 5 minutes with a message, like `brew update`, and
  the service command is not run. The watchdog that enforces the limit also stops brew on Ctrl-C
  or a closed terminal; otherwise that brew would have gone on without a limit.
- [x] Ctrl-C in `sudo brewau self-update` ended the agent and released the operation lock while setup
  and brew went on without it, so a scheduled job could start next to them. The menu bar app's
  manual self-update now ignores INT, HUP, QUIT and TSTP once it starts, as `protect` does, and
  shows a notice that it cannot be stopped midway (0.10.3).
- [x] After Ctrl-C `brewau_brew_worker` exited 143 instead of dying from the signal, so a script that
  calls it went on. It now stops brew, removes its group file and ends from the same signal (0.10.3).
- [x] If `/opt/brewau/var/root-cache` was deleted by hand, commands for root services stopped with only
  a `find: ... No such file or directory`. Root service commands now recreate the folder themselves;
  a wrong owner, mode or a symlink is still refused (0.10.3).
- Live verify self-update from 0.10.1 to 0.10.2.
- [x] Measured on 2026-12-24 in a macOS 27.3 VM, after the change to batches: a package update
  with 5702 directories to lock took 18 seconds, a first install 34 and a repair 11. Before, setup
  was cut off at 240 seconds.
- Locking an app still handles one directory at a time: 24 seconds for an app with 1074 unlocked
  directories. Only apps whose directories are not yet locked are affected.

- Live verify stopping an installed launchd job and resuming it with a new run.

- Live verify pin removal and cask upgrades after installing 0.10.1.

- Open write handles from before the prefix takeover survive it (pre-existing; see
  [REVIEW-NOTES.md](REVIEW-NOTES.md)). A clean boundary would replace previously writable files
  with fresh inodes at install time.
- [x] Verified on 2026-11-26 on the owner's Mac (macOS 27.2): protection launched from the menu
  bar app set the ACL on `/Applications/Paseo.app` after the daemon was refused.
- Live verify MDM/DDM delivery and whether the agent PPPC entry lets the daemon protect at night.
- Live test blocking, offline behaviour and notifications on an installed build. The App
  Management block test is still pending: Docker updated itself before it could be reproduced.
  It can be verified with Paseo on the owner’s Mac after installation.
- Doctor's sudoers scan is lexical: aliases can cause false positives and UID or netgroup grants can escape it.
- The worktree post-start hook copies `build/` (444 MB) into every worktree.

## 2026-12-22: whole-repo audit

Audit of `cd85048`. All 20 findings are handled. Tested with mocks and fixtures only; nothing was
run against the real system.

- [x] 1. Hard-linked files stopped setup, repair and uninstall: each gets its own copy; open for
  writing or unsafe to copy still refuses.
- [x] 2. `make tap` rebuilt the package after the upload: it only checks and uses the built one,
  and compares it with the uploaded asset.
- [x] 3. One bad schedule value stopped all scheduled jobs: the app falls back as the shell does.
- [x] 4. Capital letters and old cask names passed the untrusted-app check: both are matched.
- [x] 5. Cask apps outside `/Applications` were skipped: they are refused, with guidance.
- [x] 6. A killed setup could lose an app: interrupted staging is restored, and doctor reports it.
- [x] 7. Package bans could silently do nothing: administrator lines are kept and names normalised.
- [x] 8. A trusted tap name could point anywhere: setup and doctor warn.
- [x] 9. `sudo brewau config` could undo a schedule saved in the app: compare and install under
  `settings.lock`.
- [x] 10. Saving a schedule could start an upgrade at once: times before the change do not count.
- [x] 11. `UPGRADE_HOUR` did nothing after the app saved: `config set` clears `UPGRADE_TIMES`.
- [x] 12. Doctor reported errors on a healthy Mac: corrected, and it now counts completed runs.
- [x] 13. `brew update-reset` did not wait for the nightly job: it takes the lock.
- [x] 14. Self-update gave up on the lock after 10 seconds: it waits up to 1800.
- [x] 15. A retried first install counted as a repair: sudoers is written after the app check.
- [x] 16. `brewau run` claimed an upgrade had started: reworded, and the agent logs a busy lock.
- [x] 17. `make notarize` bypassed the shared script: it calls it.
- [x] 18. The menu headline counted pinned packages: it counts installable ones.
- [x] 19. Font casks installed into `_brewau`'s home: they go to `/Library/Fonts`.
- [x] 20. The design mockup was in main: removed.

### Follow-ups from the audit

Before the next release:

- [x] Tested in a macOS 27.3 VM on 2026-12-24:
  - upgrade over 0.10.2 with 364 hard-linked `postgresql@19` files: 10 seconds, and the running
    server kept its data
  - a font cask goes to `/Library/Fonts`
  - an app moved back from `~/Applications` as the README describes
  - uninstall
  - setup killed at 8 points while locking an app: the app was always restored whole and signed
  - install through `brew install --cask`
- [ ] Still to test: the menu's content, App Management (SIP is off in the VM image), the menu bar
  app's restart after an upgrade, the automatic update after a scheduled run, and 0.10.2 installed
  directly from its package.

Known gaps:

- [ ] macOS `stat` exits 0 when it cannot write its output. With a full disk, setup locks
  directories and files without recording their original modes (reproduced on `680d357`; in
  `prefix_lock_batch` and `take_over_prefix`).
- [ ] Uninstall handles about 340 entries per second, so about 7 minutes for 142000.
- [ ] An uninstall refused because a file is open for writing has already restored the shell
  profiles.
- [ ] A changed app can still be recorded as trusted if brewau is killed between cleaning staging
  and the signature check, or if a job runs before the repair (older than this audit). Do not
  write the untrusted mark before locking: every kill in that window would leave a good app
  needing `trust-app`. Instead, `brewau_record_app` must not silently replace a recorded Team ID
  with another one or with `-`; first decide how a real cask upgrade with a new Team ID passes.
- [ ] The scheduler dates a schedule change by the config's modification time, so a deployed file
  that keeps an old time can start one upgrade at once. Use the change time (ctime).
- [ ] The agent's `timestamp()` accepts future values: an attempt stamped while the clock was
  ahead holds upgrades back until that date.
- [ ] A skipped run while the clock is behind drops a valid `completed=` in `brewau-upgrade`, and
  doctor reports thousands of days until a run completes.
- [ ] `add_own_tap_once` writes `brewau.conf` without `settings.lock`.
- [ ] An unquoted config value with a trailing space is read differently by the app (trimmed) and
  the shell (kept).
- [ ] Preference panes, Quick Look plug-ins and screen savers from casks still go to `_brewau`'s
  home.
- [ ] The app's text for `protect-failed` always says `/Applications`, also for an app elsewhere.
- [ ] Uninstall refuses a cask app holding a multiply linked file that `_brewau` does not own.
- [ ] The mode journal records only the permission bits (`stat -f %Lp`), so set-ID and sticky
  bits of group- or world-writable entries are not restored at uninstall.
- [ ] A skipped (offline) run with a standing App Management block gets doctor's generic "offline
  or stopped" text.
- [ ] The time the name lookup in `brew-policy` takes while an app is unprotected is not measured.
- [ ] The policy lookup can miss an unprotected app if an allowed third-party tap renamed its cask
  and an official cask has the same old name.
- [ ] If `state/schedule.json` is missing or cannot be saved when a new schedule is saved, one
  upgrade can start early.
- [ ] Repair can bring back an app that was deleted after a crash. Deliberate: preferred over
  risking the only copy.

Nice to have, left out of the 20:

- [ ] `brewau restore-shell` drops the rest of `.zshrc` if the END marker is gone.
- [ ] Services started by an alias are not relocated (`brewau-services`).
- [ ] `common.sh` starts one `plutil` process per field when it reads a cask's app list.
- [ ] `app/Core.swift` still supports old result files (about 85 lines with tests).
- [ ] Remove the unused logo drafts (`branding/logo/concepts*`).

## 2026-12-24: locale and brew help audit

Audit of `9a5a9a5` and the tap repo, then a review of the fixes. Fixed on `fix/ponytail-2026-12-24`,
released in 0.10.3. Checked against the code and Homebrew 7.0.22; tested with the shell suite (no
root).

- [x] The policy's command, name, tap, option and service checks are bash patterns that honoured
  the locale `sudo` forwards from the caller, so a crafted locale could make them accept input
  they should reject. All boundary validation now runs under a fixed `LC_ALL=C` (`check_command`
  and the name, tap, option, service and `brewau_lower` helpers). The path that forwards the
  caller's locale to brew does its own C-locale check in a subshell, so it still hands brew the
  user's real `LANG`/`LC_*` (3edcf4a).
- [x] `brew help`, `--help` and `-h` passed a package name on to Homebrew, which runs an external
  `brew-<name>` program for a name it does not know; as `_brewau` that program runs with the
  account's sudo rights. They now take at most one name, which must be a command built into
  Homebrew, and `brew commands` takes no arguments (236c9c0, first narrowed in 59bd542).
- [x] The check of a blocked tap's remote, and of tap names, followed the caller's locale too, so
  a crafted locale could keep a tap from being blocked. Both now run under `LC_ALL=C` (55dac76).
- [x] `pgrep -f` fails with exit 3 (“illegal byte sequence”) in a UTF-8 locale as soon as one
  process on the Mac has arguments that are not valid UTF-8, and brewau read every failure as “no
  such process”. Affected: `homebrew_installing_brewau` (the same call is in 0.10.2 and every
  earlier tag checked, back to 0.7.0) and the check in `restore_apps` for a process that still uses
  a staged app (new in 0.10.3, never released). Both now run under `LC_ALL=C`; only exit 1 means
  “none found”, and any other failure counts as busy and is logged. Waiting for Homebrew stays
  limited to 30 minutes. The tests run a real process with invalid bytes in its arguments.
- [x] Same class, found by going through the other text tools in `payload/`, `scripts/` and
  `install.sh`: the Git process check in `brewau doctor` (in 0.10.2, not in 0.10.1), its search for
  the holder of a lock (new in 0.10.3), and the search for data directories in a service's config
  (0.10.2 and earlier), where one line that is not UTF-8 made `sed` stop and the rest was skipped.
  All run under `LC_ALL=C`. What was left as it is, and why: REVIEW-NOTES.md.
- [x] The previous fix let raw bytes from a service's config through to a `sort -u` in the caller's
  locale, which then failed and lost the whole list: `brew services start` no longer mentioned old
  data or missing directories. An error of the fix itself, never released. The search for the
  prefix in that config (0.10.2 and earlier) missed a path after an invalid byte on the same line,
  so the service got no copy of its config. Both, and the same search in the plist, now run under
  `LC_ALL=C`.
- [x] The Git check in `brewau doctor` still read any failure of `pgrep` as “no Git running”, and
  called lock files stale. Only exit 1 counts as that now; otherwise it says that it could not check.
- [x] The fallback for older logs in `brewau doctor` missed a warning after an invalid byte on the
  same line (0.10.2 and earlier). It runs under `LC_ALL=C`.
- [x] Nothing tested the C locale in `restore_apps` by itself: without it the check failed closed,
  and the test passed. It now also requires that a process with invalid bytes does not keep an app
  from being restored.
- [x] The check in `restore_apps` looked at the effective user, so it also counted a set-uid root
  program that an ordinary user had started, with arguments of their choice. Any user could keep
  repair from putting an app back; the comment and a test said otherwise. It failed closed and gave
  no access. The check for a lock holder in `brewau doctor` could be misled the same way, which hid
  the warning. This was there before the locale fix, but both checks are new in 0.10.3. They now go
  by the real user (`restore_apps` by both). Checked on a clean macOS 27.3 VM with brewau started by
  the installer, through `sudo` and by launchd: all of brewau's root processes had root as their
  real user too, except the waiting `sudo` itself, which never has a staged app's path in its
  arguments.
- [x] `restore_apps` could start in a staging directory that a lock step was still working in. It
  looked for tools with that path in their arguments, but the shell between two tools does not have
  it, so a step that went on after the holder of the operation lock was killed was mostly missed. In
  tests with a step still running, restore went ahead in 6 of 6 runs, and in 2 of them the app or the
  staging directory was not as it should be afterwards. New in 0.10.3 like `restore_apps` itself,
  never released. The directory now has a lock of its own, which the shell and every tool it starts
  hold (`brewau_lock_staging`): in the same test the app was left alone in 26 of 26 runs. With the
  shell killed and only a child alive, restore went ahead in 30 of 30 runs before and in none of 30
  now. The process check stays for directories without a lock file (since changed, see below).
- [x] Nothing tested that this process check also needs the effective user (`-u`). It does now.
- [x] The search in a user's plist during uninstall (`restore_services`) runs under `LC_ALL=C` too.
- [x] A lock file turned the process check off. A restore that was killed after it made one in an
  older version's directory could so hide that version's `ditto`, which does not take the lock, from
  the next restore. `restore_apps` now runs the process check every time and takes the lock as well.
  That also finds an administrator's own `sudo mv` again. Never released.
- [x] `brewau_lock_app` cleared the app's flags before it had the lock, and removed the staging
  directory even without it. It now takes the lock first, and changes nothing if it cannot. The next
  restore removes the empty directory.

Reviewed on a frozen snapshot across the audit and both fix rounds, with each finding checked in
the code before it was fixed. Full shell suite and lint queued on `55dac76`.

### Open follow-ups from reviews

- [ ] `sudo brewau config set`, or `reload`, between a failed first install and the retry makes setup
  take the first install for finished: `cmd_reload` writes the sudoers file, which `cmd_install`
  reads as that sign (together with `original-owner`). If the install failed before access was
  granted, the user then gets no access to brew and the shell profile is not set up.
  `brewau doctor` shows the two commands that fix it. In both 0.10.2 and 0.10.3.
- [ ] The fixed `sleep 0.3` waits in `tests/setup_test.sh` should wait for the process instead.
- [ ] `BREW_CHECK_FAILED` has no initial value, so a variable of that name in the environment would
  silence the warning that the check for a running Homebrew failed.
- [ ] `finish-install` ends with “Homebrew is still running” also when it could not check whether
  it is, which is misleading.

## Fixed

### Security

| # | Finding | Source | Fix |
|---|---|---|---|
| 1 | `--adopt` registers an app the user owns as a cask. Homebrew compares only the `Info.plist` versions (nothing for `auto_updates` casks) and keeps the owner, so e.g. OrbStack's `postflight` and `uninstall script:` run the user's `orbctl` as `_brewau`. | R1 #1 | `--adopt` removed from the allowlist. |
| 2 | Cask apps were locked only at install and before scheduled cask upgrades. A cask shipping group/world-writable files stayed writable after a user's `brew install --cask`. | R2 sec 1, V, F | Apps are locked right after every `install`/`reinstall`/`upgrade` through the policy (also when brew fails or is interrupted: INT, TERM, HUP, QUIT and PIPE are trapped, and ignored while locking), before any command that can run their code (`uninstall`, `upgrade`, `reinstall`, `install --force`), and on every nightly run. A command that would run code from an app that could not be locked is refused; the job skips that cask (`status=protect-failed`). |
| 3 | `brewau_protect_apps` ran `find`/`chown -h`/`chmod` as root over user-writable bundles, following a symlinked intermediate directory (e.g. `chown` of `/etc/sudoers`). | R0 #1, F | New `brewau_lock_tree`: directories are locked top-down, each only after all its parents, with a physical-path check that survives newlines in names; user flags (`uchg`, `uappnd`) are cleared first; files are handled only inside locked directories; `-h` everywhere. A directory it cannot lock no longer stops the rest; it is reported. |
| 4 | Users can hard-link any file, root's included (verified: `ln /private/etc/hosts /tmp/x` works), so a root `chown`/`chmod -N` over a user tree could change files elsewhere. | V, F | A hard-linked file is replaced by a copy before it is taken over (left alone, and reported, if it has user flags). Write bits and ACLs are never removed from someone else's hard-linked file. |
| 5 | Uninstall chowned the prefix back first and then ran root `chmod` from `original-modes` through paths the owner could already swap. `read` trimmed whitespace; `.` and `..` components were accepted (`700 /opt/homebrew/..` changed `/opt`). | R0 #2, V, F | Modes are restored while `_brewau` still owns the prefix; lines are parsed verbatim; `.`/`..` components are refused; names with a newline are not recorded; `chmod -h`. |
| 6 | Uninstall handed apps back top-down (`find` + `chown -h`), so the new owner could swap a directory before root reached its contents. | V | Depth-first (`find -d`). The prefix is also handed back children first, parents last. |
| 7 | Uninstall left root daemons running from kegs that `chown -hR` gave back to the owner, undoing Homebrew's own `take_root_ownership`. | R1 #2, F | Kegs of `/Library/LaunchDaemons/homebrew.mxcl.*` stay root-owned without group/world write, and brewau warns if the new prefix owner is not an admin (the `opt/` links stay under the owner's control, as in vanilla Homebrew). Needs root; not covered by tests. |
| 8 | A config line that did not parse (`FORBIDDEN_CASKS = "firefox"`, lowercase keys) or a misspelt key (`FORBIDEN_CASKS`) was skipped, which dropped the restriction. | R1 #7, F | Both are always fatal, with the line number. No key has ever been retired, so this breaks no old config. |
| 9 | A custom tap remote with a trailing slash was passed to Homebrew without it; Homebrew strips slashes only for GitHub, GitLab and Codeberg, so the tap was not blocked although `doctor` said it was. | R3 #6 | The remote is passed on unchanged. |

### Policy and allowlists

| # | Finding | Source | Fix |
|---|---|---|---|
| 10 | Allowlist entries at the end of a line never matched (`--config`, `missing`, `update-reset`, `--help`, `-s`, `--pinned`, `--include-test`, …). | R1 #8 | Shared `brewau_in_words` splits on any whitespace and rejects words containing whitespace. It also replaces the four duplicated word-list loops. |
| 10a | Fixing #10 made `update-reset` reachable, whose arguments are repository paths relative to `/`: `brew update-reset tmp` ran git as `_brewau` on a `/tmp/.git` any user can create. | F | `update-reset` takes options only. |
| 11 | `--quiet` and `--casks` were listed twice. | R2 | Removed. |
| 12 | `brew -v services` / `brew services --json` took the option as the action, so system services were not listed and the policy refused the command. | R2 bug 1 | Action and formula are the first two words wherever options are, in the wrapper and the policy. (R2's patch was not used: it dropped the formula name.) |
| 13 | The deny message told admins to edit `brewau.conf` by hand, which leaves `brew.env` stale. | R3 #4 | It now says `sudo brewau config`. |

### `brew services`

| # | Finding | Source | Fix |
|---|---|---|---|
| 14 | `brew services start/restart` as root made the keg root-owned and sticky, so `_brewau` could no longer upgrade, clean up or uninstall it. | R0 #3, R1 #3 | The keg is handed back to `_brewau` after `start`/`restart`, by the policy and by the job's restarts. `repair`/postinstall fix existing installs. |
| 15 | Any `start`/`restart`/`run` rewrote and restarted every Homebrew LaunchAgent, moving pre-brewau services' data paths away from their data. | R0 #4 | Only the named service's agent is relocated (all agents only for `--all`). |
| 16 | `brew services run` never worked: Homebrew loads the keg's plist (not relocated), and root refuses `run`. | R0 #5, R1 #5, R3 #1 | Refused with a pointer to `start`, in the wrapper and the policy. |
| 16a | Homebrew's action aliases (`s`, `load`, `r`, `ls`, …) skipped system routing and relocation. | F | Resolved to the actions they mean, in the wrapper and the policy. |
| 17 | An allowed service the user had already started as their own agent could not be stopped through brew, and a second system copy could be started. | R0 #6 | `start`/`restart` refuse while a user agent exists; `stop`/`kill` stop the user agent and the system daemon. |
| 18 | `brew services list --json` printed two arrays and a text header. | R0 #7, R1 #9 | One merged array; allowed services come from the system listing. |
| 19 | Homebrew fails creating directories in `/opt/homebrew/var` after writing the agent, so `start` reported failure although relocation then loaded the service. Conversely, a failed relocation (agent already booted out) reported success. | R3 #9, F | Exit code 0 once the relocated agent is loaded, with a note about Homebrew's error; non-zero when relocation fails. |
| 20 | `brewau_rewrite_file` returned `rm`'s status, so a failed rewrite looked like success. | R3 #7 | Returns the filter's (and the write's) status; callers report the failure. |

### Upgrade job

| # | Finding | Source | Fix |
|---|---|---|---|
| 21 | `brew outdated --quiet` prints tap formulae as `user/repo/name` (or the alias they were installed by), while pins and `UPGRADE_EXCLUDE` use plain names: user-pinned tap formulae made every run `upgrade-failed`, and tap services were never restarted. | R3 #5 | `brew outdated --json=v2` is used; pinned entries are left out; names are compared without their tap. |
| 22 | Qualified `UPGRADE_EXCLUDE` names (`acme/tools/db`) were never pinned, so they could be upgraded as dependencies. | R1 #4 | Pinned by their plain name. |
| 23 | Pinned casks were passed to `brew upgrade --cask`, which fails for a pinned cask named explicitly, so every run was `upgrade-failed`. | V | Covered by #21. |
| 24 | A failed system-service restart left `status=ok`. | R1 #6 | `status=restart-failed`. |
| 25 | `brew list --pinned` ran twice, and every brew call rescanned all taps with git. | R0 #10 | One `outdated` call; forbidden taps are computed once per run (`brewau_cache_forbidden_taps`). |

### Install, config and doctor

| # | Finding | Source | Fix |
|---|---|---|---|
| 26 | The stricter 0.3.0 validation died on old values (`AUTO_UPGRADE="no"`), failing the pkg postinstall and every brew command. | R0 #9 | `sudo brewau config` is strict. Otherwise booleans accept yes/no/true/false/on/off, an invalid schedule falls back to the default, and invalid `ALLOWED_TAPS`/`ALLOWED_SERVICES` entries are ignored (all with a warning). |
| 26a | An app that could not be locked made `brewau-setup install` (pkg postinstall, `repair`) abort under `set -e` before loading the daemon. | F | Logged as a warning; those casks are refused until the app is fixed (#2). |
| 27 | Invalid `ALLOWED_TAPS` entries (`my-tap`) were accepted silently. | R2 sec 2 | Refused by `brewau config`, ignored with a warning otherwise. |
| 28 | An install that failed after writing `original-owner` (inside `take_over_prefix`) was treated as a re-install on retry, so no users were granted access. | R3 #2 (partly) | First install unless the marker exists, or `original-owner` and sudoers both do (finished pre-marker installs). |
| 29 | `doctor` reported "no scheduled run for ~20000 days" for an unreadable `last-run`. | R2 bug 3, R3 #8 | Reports the file as unreadable. |
| 30 | `doctor` could not tell that `/etc/homebrew/brew.env` (which Homebrew applies over the policy's environment) was stale. | R3 #4 | Compares it with `brewau.conf`. |
| 31 | `deny-user` on a non-member died with dseditgroup's error. | R2 bug 4 | Says the user has no access. A deleted user's leftover membership can still be removed. (R2's patch was not used: it reported success when removal failed.) |
| 32 | `daemon_loaded` existed twice. | R3 #10 | `brewau_daemon_loaded` in `common.sh`. |
| 33 | `brewau config` ignored `VISUAL`. | V | Uses `$VISUAL`, then `$EDITOR`. |

## Follow-up (0.4.0): what the first round left open

| # | Was open | Now |
|---|---|---|
| 34 | Locking stops changes to an app but cannot undo one made while it was writable; admins can swap an app in `/Applications`. | brewau records each app's Team ID when it puts the app in place (first install, its own installs and upgrades, the nightly run). An app that someone else could have changed must, once locked, have an intact signature (`codesign --verify --deep --strict`) by the recorded Team ID; otherwise, or if it is unsigned, it is marked untrusted and brew refuses its cask's code-running commands until an admin runs `sudo brewau trust-app <app>`. `doctor` lists such apps. Only the first install takes apps as they are; `repair` does not. |
| 35 | User services were started by Homebrew with prefix paths and relocated afterwards (failed `mkdir`s in the prefix, a first load with the wrong paths). | `start`/`restart` write the agent from the keg's plist, relocated before it is ever loaded, and enable and bootstrap it as Homebrew does. Formulae without a keg plist, `--all` and `--file` still go through Homebrew plus relocation. |
| 36 | Config files that hard-code `/opt/homebrew/var` (R0 #8). | A config file given as an argument (e.g. `redis.conf`) is copied once to `~/Library/Application Support/brewau/etc` with the var path replaced by `~/Library/brewau/var`, a symlink without spaces, and the agent reads the copy. An edited copy is kept. |
| 37 | Pre-brewau service data was `_brewau`'s and could not be copied by the user (R0 #4). | `sudo brewau move-service-data <user> <formula>` copies it, with the service stopped: as root into a private directory, then moved into place as the user. Which directories, comes from the keg (#44). |
| 38 | Service data stranded at uninstall (R3 #3). | For the prefix owner's stopped services, uninstall copies the data back into the prefix (read as the user, taken over with `brewau_lock_tree`, refused if it holds a hard link to someone else's file) and points the agent at it again. Other users' and running services are named. |
| 39 | The previous prefix owner was trusted without any check. | Install checks Homebrew's repository and taps (as `_brewau`, without writing the index) for local changes, commits not upstream, a non-official Homebrew remote, and git config or hooks that run commands, and suggests `brew update-reset`. `doctor` keeps checking config and hooks. |
| 40 | `VERSION` was still 0.3.0. | 0.4.0. |

A review of this follow-up found, and these fix:

| # | Finding | Fix |
|---|---|---|
| 41 | Homebrew 7 names launchd jobs `sh.brew.<formula>`; `homebrew.mxcl.<formula>` is only the old name. Relocation, `restart_system_services` (since 0.3.0) and all the new service code looked for the old name only, so with current Homebrew user services were never relocated and system services never restarted after upgrades. | Every lookup tries both names (`brewau_service_labels`); starting a service replaces its job under either name, as Homebrew does. |
| 42 | `codesign --verify` accepts any certificate, so a self-made one could claim the recorded Team ID. | Verified against `anchor apple generic and certificate leaf[subject.OU] = "<Team ID>"`. |
| 43 | A user who held a file in the app open for writing before it was locked could still change it after the check. | A re-locked app is replaced by a fresh copy, which is what gets checked and used; a failed copy counts as unprotected. |
| 44 | `move-service-data` and the uninstall copy-back took the directories to copy from the user's own plist, so a user could have any directory under `/opt/homebrew/var` copied to them. Data named only in a config file (redis `dir`) was missed. | The directories come from the keg's plist and the config files it passes, and must resolve inside the prefix's var directory. Uninstall also points the agent back at the prefix's config files. |
| 45 | `copy_from_user`: until root took the temp directory back, the user could swap the copy for a symlink, which `brewau_lock_tree` would have followed. | The copy must be a real directory once root owns the temp directory again. |
| 46 | The git check read only `.git/config` against a denylist: `config.worktree`, a `.git` file and keys like `http.proxy` got through. | Allowlist of plain settings; `config.worktree` is read too; a `.git` that is not a plain directory is flagged. |
| 47 | `brewau_record_apps` could end `brewau-setup install` under `set -e`; `trust-app` could fail silently after deleting the record. | Guarded; `trust-app` reports the failure. |
| 48 | `start_agent` wrote the agent into `LaunchAgents` before relocating it; ignored Homebrew's per-user `services/<formula>.env`; and could reuse a `~/Library/brewau/var` that was not its link. | Prepared in a temp file; Homebrew starts services with an env override (then relocated); an existing directory there is left alone and the config file named. |

A second review of those fixes found, and these fix:

| # | Finding | Fix |
|---|---|---|
| 49 | The fresh copy of an app was staged in `/Applications`, where any admin can rename the staging directory and point root's `ditto`/`mv` elsewhere (admin to root without a password). | Staged under `/opt/brewau/var` (root only, same volume); the app's path is re-checked, and `mv -h` replaces rather than follows a symlink put there meanwhile. |
| 50 | Uninstall's copy-back changed the owner and mode of its temp directory by a path the user owned (in sticky `/tmp`), so they could swap it for a symlink to any file. | The user's directory sits inside one of root's; root takes it back with `chown -h`/`chmod -h`. |
| 51 | An app that was locked but could not be replaced by a copy was reported once, then trusted on the next run although old write handles could still reach it. | It is marked untrusted until a copy succeeds and an admin trusts it. |
| 52 | Taps whose `.git` is a file were never checked; symlinks inside `.git` (to config or hooks someone else still controls) passed. | Such taps are checked; any symlink in `.git` is flagged. |
| 53 | `brewau_service_var_dirs` failed under `pipefail` when the last plist string was a config file without var paths, so `move-service-data` and the copy-back gave up; commented-out config lines counted. | Fixed; comments are skipped. |

A third review found, and these fix:

| # | Finding | Fix |
|---|---|---|
| 54 | `brewau_cask_apps` skipped app paths that are symlinks, so the check passed and Homebrew ran the cask's `uninstall script:` from wherever an admin pointed the symlink. | Symlinked apps are listed and reported; brew refuses their casks. |
| 55 | `brew install` upgrades an outdated installed cask (Homebrew's `cmd/install.rb`), running the old app's uninstall steps without the check `upgrade` gets. | `install` is checked like `upgrade`. |
| 56 | An app was locked at its path in `/Applications`, which admins can rename, so swapping it for a symlink midway made root lock (`chown`, `chmod go-w`, `chmod -N`) another folder, e.g. `/private/tmp` or another user's home. | The app is moved into the root-only staging directory first and locked there. |
| 57 | Between the check and Homebrew running the old app's code (after the download), an admin could swap the app for their own. | Locked apps carry an `everyone deny delete` ACL, which stops anyone but root from renaming them. Homebrew moves apps as root and removes ACLs in its way. |
| 58 | Two runs locking the same app at once (the nightly job and a user's brew) could `mv` one copy into the other and report success. | Copies are moved into the app's directory, which fails if anything is at the app's path. |
| 59 | A retried first install read the prefix owner after it had been handed to `_brewau`, so the previous owner got no access. | It reads `original-owner` first. |
| 60 | The policy and the job had their own copies of "list casks, protect, record". | `brewau_protect_installed_apps` in `common.sh`. |

## Residual risk (documented in README)

- What git cannot see from before brewau: changed bottles in the Cellar, Homebrew's bundled Ruby,
  and apps as they were at the first install.
- An admin could swap an app for an older, genuine version by the same developer.
- An admin could swap an app before brewau first pins it, or right after Homebrew puts a new
  version in place and before brewau pins that one.
- Config files a service finds by itself (e.g. nginx's compiled-in path) still point into
  `/opt/homebrew/var`.
- The keg's plist is what Homebrew generated when the keg was installed; a formula whose service
  definition changed without a new keg starts with the old one.

## Review claims that did not hold

- R2 bug 2 (missing `else` after `exec`): a failed `exec` ends a non-interactive bash (rc 126), so
  nothing falls through. The services path is restructured anyway.
- R2 security 3 (`EDITOR` lost under sudo): macOS's default sudoers keeps `EDITOR` and `VISUAL`.
  `sudo -E` would hand the whole environment to root.
