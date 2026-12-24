# Changelog

All notable changes to brewau. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and versions follow [Semantic Versioning](https://semver.org/). Details of each finding behind
0.4.0 are in [FIXES.md](FIXES.md).

## [0.10.3] - 2026-12-24

### Added

- `brewau doctor` reports an app that an interrupted run left in staging.
- `brewau doctor` and setup warn when an official or allowed tap is not fetched from its default
  GitHub address.

### Changed

- Cask fonts are installed in `/Library/Fonts`, for all users, instead of `_brewau`'s home.
  `HOMEBREW_CASK_OPTS` in `/etc/homebrew/brew.env` is kept; run `sudo brewau reload` after
  changing it.
- `sudo brewau config set` of `UPGRADE_HOUR` or `UPGRADE_MINUTE` clears `UPGRADE_TIMES`, which
  overrode them.
- `brewau run` says that a scan or upgrade was requested, and that it does not start while another
  job is running. The log gets a line when that happens.
- `sudo brewau trust-app` does not run while another setup command does.
- `brew cleanup`, `brew update-reset` and `brew services` for `ALLOWED_SERVICES`, also `stop` and
  `list`, wait up to 10 seconds while a scheduled job runs, and then say that another operation is
  running.
- For maintainers: `make tap` no longer rebuilds, and requires a signed, stapled package identical
  to the uploaded one. `make notarize` uses the shared notarize script (`NOTARY_AUTH` is gone).
  The design mockup and its make targets are removed.

### Fixed

- With Homebrew 7.0.20, `brew services start` for a root service in `ALLOWED_SERVICES` (such as
  `tailscale`) failed with “Root cannot download the missing API cache file”. brewau prepares
  the cache as `_brewau`, then copies only Homebrew's signed API files into a private root-owned
  cache for the root service command. `HOMEBREW_CACHE` overrides in root's or the system's
  `brew.env` are refused with a message.
- Setup and repair secure Homebrew's directories in batches instead of one at a time. With
  thousands of directories an install or update could run into the four-minute limit for setup.
- Setup and repair no longer stop at files and folders in Homebrew that are locked in Finder
  (`uchg`) or append-only (`uappnd`), unless such a file is also hard-linked.
- Setup, repair and uninstall no longer stop at hard-linked files in Homebrew; each name gets its
  own copy. They still stop if such a file is open for writing, naming the program, or belongs to
  another account and may not safely be copied.
- An app could be lost if brewau was stopped while securing it. `sudo brewau repair` and
  uninstall now put it back, in its own folder.
- Apps with two dots in their name, such as `0 A.D..app`, can be protected.
- Retrying a failed first install is no longer treated as a repair, which could mark apps
  untrusted.
- A self-update waits up to 30 minutes, not 10 seconds, for running jobs before finishing setup.
- One unusable schedule value in `brewau.conf`, or a comment that is not UTF-8, no longer stops
  all scheduled jobs.
- Saving a new schedule no longer starts an upgrade at once for a time that had already passed.
- `sudo brewau config` no longer overwrites a schedule saved in the app while you were editing;
  your version is kept in a file it names.
- `brewau doctor` no longer reports errors for users who cannot read sudoers, under `sudo`, or
  after skipped and App Management-blocked runs.
- `brewau doctor` fails when no scheduled run has completed for 48 hours (8 days if weekly), even
  if runs are being skipped, and when `brew update` was interrupted. Its missed-run hint shows the
  times in `UPGRADE_TIMES`.
- The menu headline counts only updates that **Opdater alle** installs.
- A manual self-update started from the menu bar app can no longer be stopped halfway by closing
  the window or interrupting it. It ignores interrupt signals once it starts and shows a notice
  that it cannot be stopped midway, so a scheduled job cannot begin beside a half-finished update.
- After Ctrl-C, a hangup or a quit, the brew watchdog ends from the signal it received instead of
  exiting normally, so a script that runs a self-update directly sees the interruption. A hangup
  or quit while a root service's cache is prepared no longer leaves a temporary copy of the
  Homebrew settings behind. Commands for root services recreate a missing
  `/opt/brewau/var/root-cache` themselves; a wrong owner, mode or a symlink is still refused.
- The check whether Homebrew is still running could miss it. In a UTF-8 locale the search
  (`pgrep -f`) fails as soon as one process on the Mac has a command line that is not valid UTF-8,
  and brewau took that for “nothing is running”, so a first install could go ahead when it should
  have waited. 0.10.2 and earlier have this error too: update to 0.10.3. The new check that keeps
  repair and uninstall from touching an app another process still uses had the same error, but
  was never released with it. Both now run in a fixed C locale, and a search that fails counts as
  “still running” and is logged.
- `brewau doctor` looks for running Git and brewau processes in the C locale too, so a process
  name (Git) or command line (brewau) that is not UTF-8 no longer leads to a false warning about
  leftover Git locks (also in 0.10.2) or apps. If it cannot check for Git, it says so instead of
  calling the locks stale. Its fallback for older logs also finds app protection warnings on lines
  that are not UTF-8.
- `brew services` handles a service's config file that is not UTF-8: it finds the data directories
  in it, still names old data and missing directories, and gives the service its own copy.
- `sudo brewau repair` and uninstall leave an app in staging alone for as long as anything that an
  interrupted run started is still working on it, also when only part of that run was killed. The
  staging directory is now locked while it is in use. Without that, repair could start on top of the
  unfinished work, which could leave an extra file in the app and break its signature. Putting apps
  back is new in 0.10.3, so no released version had this error.
- Repair also looks for a process that still uses a staged app without taking that lock, such as one
  that an older version started or an administrator's own `sudo mv`. That check, and the one in
  `brewau doctor`, only count processes that root (or `_brewau`) started, so another user's program
  cannot keep an app from being put back.

### Security

- Capital letters and a cask's former names no longer get past the block on an unprotected or
  untrusted app. While an app is unprotected, brew refuses names it cannot look up and says how
  to proceed.
- Casks with apps outside `/Applications` were not checked. brew now refuses to upgrade,
  reinstall or uninstall them, scheduled runs report `protect-failed`, and the log says how to
  move them.
- Package bans: `HOMEBREW_FORBIDDEN_*` lines in `/etc/homebrew/brew.env` are no longer overridden
  by brewau's lists (run `sudo brewau reload` after changing them), and capitals or a
  `homebrew/core/` or `homebrew/cask/` prefix no longer make a ban miss. `brewau config` warns
  when a removed ban still applies.
- `brew update-reset` waits for running brewau jobs.
- The policy checks the command, its subcommand names, taps, options and service names under a
  fixed C locale, so the locale a caller passes through `sudo` cannot change which ones it
  accepts. The path that forwards the caller's locale to brew keeps doing its own check in a
  subshell, so brew still runs in the user's locale.
- `brew help`, `brew --help` and `brew -h` accept at most the name of one command built into
  Homebrew, and `brew commands` takes no arguments; a package name is no longer passed on to
  Homebrew's own command lookup.

## [0.10.2] - 2026-12-04

### Added

- `sudo brewau stop` requests a running scan or upgrade to stop at the next safe point;
  app protection and self-update always finish.

### Fixed

- A self-update could hang in the package's postinstall until macOS stopped it after ten
  minutes. Setup now has a 240-second limit and runs after the installer during self-update;
  the exact cause of the observed hang is not proven.
- A package installed outside Homebrew could leave its brewau cask record at the old version,
  offering brewau as an update. The record is repaired without reinstalling, only after setup
  completes.
- `brew update` could hang indefinitely and block all jobs. Refreshes now have a five-minute
  limit; if a forced stop leaves Git locks, the run skips upgrades and doctor shows the repair.

## [0.10.1] - 2026-12-01

### Fixed

- Cask upgrades failed with `Permission denied @ rb_file_s_rename` with Homebrew 7.0.17:
  its `cp -pR` backup carried brewau's delete-deny ACL, and Homebrew renamed the backup without
  root. brewau no longer pins apps and removes its old pin when it is the sole ACL entry. If
  App Management refuses the daemon, the menu bar app removes it and the upgrade is deferred
  until then. Mixed ACLs are left alone and `brewau doctor` provides manual guidance; dry runs
  never change permissions.

## [0.10.0] - 2026-11-26

### Added

- When App Management prevents the daemon from protecting an app, brewau records pending
  protection in `state/pending-protection.json`. The menu bar app retries it in the user's
  session through `brewau-agent protect`; upgrades needing protection first are deferred.
- An app-first App Management PPPC profile and DDM example are available in `mdm/`.

### Changed

- `brewau-agent` is signed with the stable identifier `com.kastruppro.brewau.agent`.
- A Homebrew upgrade blocked by App Management is reported separately from pending protection,
  with guidance to upgrade manually or use MDM.
- Uninstall requires the original Homebrew owner to be a member of the local admin group
  (GID 80), resumes interrupted handoffs, and explains App Management refusals. Existing
  Homebrew system services keep running. Setup operations are serialized with a lock.

### Fixed

- User App Management grants did not reach the daemon's `_brewau` account; the app now requests
  pending protection in the user's session. Updated but unprotected apps are no longer shown as
  blocked, and repeated block log messages are suppressed.
- App restart waits for slow-quitting apps before reopening them.
- Prefix takeover and uninstall no longer follow a swapped parent or change a hard-linked file
  outside the prefix. They skip unnecessary ownership, mode and ACL changes and explain refused
  required changes, including on App Management-protected bundles inside the Homebrew prefix.

## [0.9.1] - 2026-11-17

### Fixed

- Casks blocked by macOS App Management are now blocked per version and reported once even
  without Homebrew's explicit permissions message. This includes `Operation not permitted`
  from Homebrew's `cp`, `mv` or `ditto` targeting the cask's app, and failures to lock or pin
  the installed app, including native chmod ACL and xattr denials. Paseo previously failed
  every two hours. Independent failures and failed Homebrew rollbacks remain failures.
- Homebrew's shell-escaped app paths (such as `Parallels\ Desktop.app`) are recognised, and
  cask names such as `tool+` are compared literally.
- A standing block no longer skips untrusted-file and symlink checks or protection of the
  cask's other files.

## [0.9.0] - 2026-11-17

### Added

- `brew shellenv` sets `NPM_CONFIG_PREFIX=$HOME/.npm-global` and `GEM_HOME=$HOME/.gem`
  and adds their bin directories to PATH when the user has not set their own prefixes.
  This avoids `npm install -g` failing with EACCES under `/opt/homebrew`.
- `brewau doctor` checks npm and gem prefix writability and lists shared npm globals in
  `/opt/homebrew/lib/node_modules` for per-user reinstallation.

### Fixed

- `brewau doctor` no longer repeats stale App Management warnings from old log lines: it
  checks the latest result and current blocks.
- `brewau doctor` no longer reports `_brewau` as visible when `dscl` returns the native
  attribute name `dsAttrTypeNative:IsHidden`.
- The 0.8.0 release notes pointed to `/var/log/system.log` for sudo audit entries; on the
  tested Mac those entries are in the unified log.

## [0.8.0] - 2026-11-09

### Added

- Upgrade results track each package upgraded, failed or blocked. `state/last-result.json` and
  `state/last-scan-result.json` contain those lists and an `errors` array of `{stage, reason}`;
  `brewau status` lists blocked casks and all errors.
- Casks blocked by macOS App Management are skipped for that version until a newer version,
  a manual upgrade or `sudo brewau clear-blocked`. The menu shows a blocked-app card with
  “Prøv igen” and a link to System Settings → Privacy & Security → App Management. The retry
  button uses the `brewau-agent clear-blocked` sudoers entry written on install of 0.8.0.
  A notification is delivered once per blocked name and version.
- `CLEANUP_PRUNE_DAYS` controls download cache cleanup, defaults to `1` and accepts `all`.
- `brewau doctor` checks the `_brewau` account's shell, password and hidden status, and other
  sudoers files for grants. App, agent and helper use `os.Logger` under subsystem
  `com.kastruppro.brewau`.

### Changed

- A curl probe to `formulae.brew.sh` detects offline runs, which skip quietly instead of failing.
- Upgrade logs include timezone and job tags, prefix Homebrew output and record scan completion;
  failure messages name the concrete cause.
- Setup enforces a hidden `_brewau` account with a disabled login shell.
- A run whose only issue is a newly blocked cask exits 0 with status `blocked`.

### Fixed

- One failing cask no longer fails every package in a run, and an App Management block no longer
  causes repeated retries of the same version.
- Stale `cask-*` temporary directories are removed, and cleanup no longer retains download cache
  entries for 30 days. `brew shellenv` no longer repeats `/opt/brewau/bin` when already on PATH.
- Blocks, independent failures and notifications survive retry, protection and scheduler errors;
  malformed state and untrusted result strings are handled safely.

### Security

- `Defaults:_brewau log_allowed` records allowed sudo invocations in system logging, including
  `/var/log/system.log`.

## [0.7.1] - 2026-11-09

### Changed

- Upgrading brewau (package, self-update or `brew upgrade`) restarts the brewau menu bar app
  for every user who had it open, so it runs the new version. It is opened again in the
  background in that user's session.

## [0.7.0] - 2026-11-03

### Added

- Self-update through Homebrew: brewau's own tap `kastruppro/tap` carries a `brewau` cask
  (`brew install --cask kastruppro/tap/brewau`). After each scheduled upgrade, a root
  LaunchDaemon (`com.kastruppro.brewau.selfupdate`) installs a newer cask while it holds the
  scan/upgrade lock; `sudo brewau self-update` does so at once. The upgrade job leaves the
  brewau cask to it. Off when `kastruppro/tap` is not in `ALLOWED_TAPS` or `brewau` is in
  `UPGRADE_EXCLUDE`.
- `kastruppro/tap` is added to `ALLOWED_TAPS` once on install (new and existing
  configurations); removing it afterwards sticks.
- `PreventUninstall` in an MDM custom settings payload for `com.kastruppro.brewau` (computer
  scope) makes `sudo brewau uninstall` refuse. Example in `mdm/`; `brewau status` shows it.
- `make tap` points the tap's cask at a release (`scripts/update-tap`).

### Changed

- `brew uninstall brewau` is denied: it would only drop the cask record. Use
  `sudo brewau uninstall`, which now also removes that record.
- A first install started by `brew install --cask` finishes after `brew` has exited, instead
  of taking `/opt/homebrew` over under it.
- The package's preinstall no longer waits for brewau's jobs while a self-update (which holds
  their lock) installs it.

## [0.6.1] - 2026-11-03

### Fixed

- The 0.6.0 installer failed ("The installation failed") on a Mac whose `_brewau` had no
  trusted taps yet: Homebrew lists an empty trust store as `[]`, and the empty search result
  stopped `brewau-setup` under `pipefail`, after brew.env but before the LaunchDaemons. The same
  stopped `sudo brewau reload` and `config`. Tap trust now only warns when it cannot be read.

### Changed

- A denial that the configuration can lift now ends with the exact command to run, e.g.
  `sudo brewau config add ALLOWED_SERVICES tailscale` (also for taps and options), instead
  of `sudo brewau config (ALLOWED_SERVICES="tailscale")`, which was not a command.
  Values that are not plain names, and `--adopt`, get no such hint.
- When `brewau-setup` (the installer's postinstall, `reload`, ...) stops on a failing command,
  it now names the line and command, so `/var/log/install.log` shows why an install failed
  instead of only the Installer's generic error.

## [0.6.0] - 2026-11-03

### Added

- `sudo brewau config add|remove <KEY> <value>...` and `config set <KEY> <value>` change one
  setting without an editor, validate the result and apply it; `brewau config show` prints the
  configuration.
- Homebrew 7 tap trust: `brewau reload` (and install) runs `brew trust --tap` as `_brewau`
  for every tap in `ALLOWED_TAPS` and untrusts taps removed from it. `brew trust`/`brew untrust`
  with arguments are denied with a hint; without arguments they only list.

### Changed

- `sudo brewau config` opens `nano` instead of `vi` when neither `$VISUAL` nor `$EDITOR` is set.
- A comma in a list setting is refused with "separate the entries with spaces, not commas"
  instead of a generic invalid-value error.

## [0.5.1] - 2026-10-24

### Fixed

- Restarting a pending app took two tries: the confirmation alert took focus from the
  menu bar panel, which closed. Restart confirmation and errors are now shown inline.
- macOS asked "downloaded from the Internet?" again after every cask upgrade. Users
  cannot write to `_brewau`-owned apps, so Gatekeeper never stored their approval, and
  Homebrew only carries an existing approval over. brewau now marks an upgraded app as
  approved when it is signed by the Team ID recorded for the previous version and
  `spctl --assess` accepts it. First installs still ask.

## [0.5.0] - 2026-10-24

### Added

- Native Apple Silicon menu bar app with current/available version lists, settings,
  independent scans, interval/daily/weekly upgrade schedules and multiple times.
- Local notifications, launch at login, pending-restart detection and explicit per-app
  permission for forced restarts. Session actions remain in the logged-in GUI.
- A narrow native helper for validated schedule changes and trusted completion copies.
- Persistent scheduler and manual scan/upgrade LaunchDaemons with a shared OS lock,
  wake catch-up, atomic snapshots, failure reporting and safe reload behavior.
- Root-owned zsh completion copies, automatic shell setup with backups, and a repair
  action. zsh security checks remain enabled.
- brewau logo, app icon and menu bar icon (masters, exports and guidelines in
  `branding/logo/`). The menu bar icon shows waiting updates and running jobs.

### Fixed

- Unattended Homebrew upgrades no longer wait for the new default confirmation prompt.
- Homebrew leaves running cask apps open; restart is coordinated by the session app.
- A failed Homebrew refresh stops an upgrade before using stale metadata.
- The menu bar popover no longer shows an empty update list: `MenuBarExtra` windows
  sized its scroll view to zero, so it now gets the measured content height.
- Login Items lists the LaunchDaemons under brewau.app (`AssociatedBundleIdentifiers`)
  instead of the signing developer name. The app icon uses a larger mark, and the
  popover and settings headers use the brewau mark instead of a system symbol.

## [0.4.0] - Unreleased

### Security

- `brew install` gets the same check as `upgrade` before it runs: it upgrades an outdated cask,
  which runs code from the old app.
- A cask app path that is a symlink is refused instead of skipped, so brew no longer runs a
  cask's steps from wherever an admin pointed it.
- Cask apps are locked inside a directory only root can change, so an admin renaming things in
  `/Applications` can no longer point root's locking at other folders. Two runs locking the same
  app at once can no longer nest one copy inside the other.
- Locked cask apps are pinned in place with an `everyone deny delete` ACL, so admins can no
  longer swap one between brewau's signature check and Homebrew running its code.
- `brew install --adopt` is refused: it registered an app the user owned, and could keep
  changing, as a cask whose steps then ran that code as `_brewau`.
- Cask apps are locked right after every `install`, `reinstall` and `upgrade`, before any
  command that can run their code, and on every nightly run. Commands that would run code from
  an app that cannot be locked are refused.
- Locking no longer follows symlinks or changes hard-linked files elsewhere, so a user can no
  longer redirect it to system files.
- brewau records who signed each cask app. An app that others could have changed is replaced by
  a fresh copy, which must carry an intact signature from the same developer; otherwise it is
  marked untrusted until an administrator runs `sudo brewau trust-app`.
- Install and `brewau doctor` check Homebrew's repository and taps for local changes, commits
  that are not upstream, hooks, and git config that could run commands.
- Uninstall restores permissions and returns ownership without following paths users control.
  Kegs of root system daemons stay owned by root.
- `brew update-reset` no longer accepts repository paths.
- A line in `brewau.conf` that does not parse, or an unknown key, now blocks brew instead of
  being skipped, since it could be a misspelt restriction.

### Added

- `sudo brewau trust-app <app>` to trust an app again after checking it.
- `sudo brewau move-service-data <user> <formula>` to copy a service's data from before brewau.
- `brewau doctor` reports a stale `/etc/homebrew/brew.env`, untrusted apps, apps that could not
  be protected, and problems in Homebrew's repository and taps.
- `AUTO_UPGRADE` and `UPGRADE_GREEDY` accept `yes`/`no`, `true`/`false` and `on`/`off`.

### Changed

- User services are started from the plist in the formula's keg, with their paths moved to the
  user's own directory before they are first loaded. Only the service you start is touched.
- Config files a service is given as an argument (e.g. `redis.conf`) are copied with the user's
  own paths, and the service reads the copy.
- `brew services run` is refused (it could not work); use `start` and `stop`.
- `brew services list --json` returns a single JSON array, with system services included.
- Uninstall copies the data of the prefix owner's stopped services back to `/opt/homebrew/var`.
- The nightly job skips casks whose apps cannot be protected, and reports failed service
  restarts (`restart-failed`) and unprotected apps (`protect-failed`).
- Invalid schedule values and invalid tap or service names now warn and fall back to the
  default, instead of blocking every brew command; `sudo brewau config` still refuses them.
- `sudo brewau config` uses `$VISUAL` before `$EDITOR`.

### Fixed

- Services are found under Homebrew 7's names (`sh.brew.<formula>`). Before, user services were
  never relocated and system services never restarted after upgrades with current Homebrew.
- System services no longer leave their kegs owned by root, which made upgrades, cleanup and
  uninstall fail.
- Allowed commands and options at the end of a line in the allowlist (`--config`, `--help`,
  `-s`, `--pinned`, `update-reset`, ...) were refused.
- `UPGRADE_EXCLUDE` works for formulae from taps, and pinned formulae and casks no longer make
  every nightly run fail.
- `brew -v services` and `brew services --json` list system services.
- Taps with a custom remote ending in `/` are blocked.
- A first install that failed part-way grants users access when run again, including the
  previous owner of `/opt/homebrew`.
- `deny-user` on a user without access, and `doctor` with an unreadable last-run file.
- Upgrading from 0.2.0 with old config values no longer blocks brew.

## [0.3.0] - 2026-10-20

### Added

- `brew services`: services run as the calling user by default, with their files moved out of
  `/opt/homebrew/var`, which users cannot write to.
- `ALLOWED_SERVICES` lets formulae run as root system daemons (e.g. `tailscale`); services that
  need root but are not listed are refused. The nightly job restarts them after upgrades.

### Security

- Every privileged script pins `PATH`, and sudoers sets `secure_path` for `_brewau`: a program
  planted in the caller's `PATH` could run as `_brewau`.
- ACLs are removed from the prefix and cask apps; they could still grant write access.
- Uninstall closes access to `_brewau` before handing the prefix back.
- Installed taps that are not allowed are blocked by their remote URL when they use a custom
  remote.

### Fixed

- The nightly job reports failing `brew outdated` instead of "ok", and restores lost
  `UPGRADE_EXCLUDE` pins.
- `AUTO_UPGRADE=0` removes the schedule but keeps `brewau run` working.
- `brewau status` with `UPGRADE_HOUR` 08 or 09; `EDITOR` with arguments.

## [0.2.0] - 2026-10-20

### Security

- The policy checks the command line the way `brew` sees it: `brew -v sh` gave a shell as
  `_brewau`.
- Cask apps are owned by `_brewau` without group/world write, because cask uninstall steps can
  run code from inside the app.
- Installed taps that are not allowed are blocked, and `/etc/homebrew/brew.env` enforces the
  settings over other `brew.env` files.
- Audit log entries cannot be forged; `install.sh` only accepts packages from the release team.

### Added

- `brewau restore-shell`, run for every user by uninstall.
- `sudo brewau repair`.
- `UPGRADE_EXCLUDE` pins formulae, so they are not upgraded as dependencies either.

### Changed

- `sudo brewau config` only applies a configuration that parses.
- Users are added automatically only on the first install, so `deny-user` survives upgrades.
- Uninstall returns cask apps and prefix permissions to the original owner.

### Fixed

- A lock left by a killed run stopped all later runs; `brewau doctor` warns after 48 hours
  without a run.
- The LaunchDaemon is only reloaded when it changed.
- `setup-shell` works with symlinked dotfiles.

## [0.1.1] - 2026-10-20

### Fixed

- `brewau setup-shell` handles every way a profile puts `brew` in `PATH`, so the real `brew` no
  longer runs instead of the wrapper.

## [0.1.0] - 2026-10-20

### Added

- First release: a hidden `_brewau` account owns `/opt/homebrew` and runs Homebrew, including
  casks that need root, without passwords.
- The `brew` wrapper reaches `_brewau` only through `brew-policy`: allowlisted commands and
  options, plain package names, allowed taps, a clean environment and an audit log.
- A daily LaunchDaemon runs `brew update`, `upgrade --greedy` and `cleanup`.
- The `brewau` command for status, runs, logs, `doctor`, `setup-shell` and administration.
- A signed and notarized `.pkg`, and `install.sh`.
