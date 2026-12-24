# Review notes

Deliberate, documented limitations and review findings that were checked and should not be
reported again as new bugs. Add evidence when an entry changes.

## Known limitations

- **Open write handles survive the Homebrew prefix takeover** (review of `cca8c4f`, 2026-11-26).
  A local user who opened a file under `/opt/homebrew` for writing while it was still group- or
  world-writable (before `brewau-setup install` took the prefix over) can keep writing through
  that descriptor after the modes are tightened. brewau does not replace every previously
  writable file with a fresh inode at install time. Whoever could write there before the takeover
  could also change Homebrew's code directly, which `check_repos` flags as far as git can tell.
  Mitigation for a clean boundary: install brewau before other users have write access to the
  prefix, or log other users out / reboot after installing. Tracked as a follow-up in FIXES.md.

- **Uninstall does not stop root services that run Homebrew code** (owner decision 2026-11-26,
  after review of `3f45c41`). Uninstall hands `/opt/homebrew` back to its recorded original owner
  and modes, which is stock Homebrew. Root services (`sudo brew services`, custom system daemons)
  that then run admin-writable Homebrew code are Homebrew's normal model, and admins can already
  become root, so this is not a brewau boundary after uninstall. Uninstall refuses to hand the
  prefix back when the original owner is not an admin, because only then would it create new
  access. Do not report missing service shutdown, leftover workers, launchd label selection or
  restart instructions during uninstall as brewau bugs. An interrupted uninstall (for example
  App Management refusing a required change) leaves the same stock-Homebrew state and can be
  resumed.

- **Cask apps are no longer pinned with a delete-deny ACL** (owner decision 2026-12-01, 0.10.1).
  The `group:everyone deny delete` ACL made every Homebrew upgrade of a pinned cask fail
  (`Permission denied @ rb_file_s_rename` when Homebrew, running as `_brewau`, renames the
  backed-up bundle in the Caskroom), and the daemon cannot remove it because App Management
  refuses the ACL change. Without the pin, an administrator could swap a checked app in
  `/Applications` between brewau's check and Homebrew running its uninstall code. Administrators
  can already become root, so this does not create new access; the lock step and the signature
  checks remain. Do not report the missing pin as a new bug.

- **Removing brewau's old pin ACL has a read-to-chmod window** (review of `10381a1`, 2026-12-01).
  brewau removes `group:everyone deny delete` only when it is the app's sole ACL entry and checks
  that the ACL is empty afterwards. Between the read and `chmod -a`, only processes that may
  already change ACLs on `/Applications` apps (administrators, root, MDM agents) could add an
  entry, and an identical entry an administrator set on purpose cannot be told apart from
  brewau's old pin. Mixed ACLs are left alone and reported. Do not report this window as new.

- **Root services use their own private Homebrew cache** (review of `a8902aa`/`3ce8b50`,
  2026-12-09). Homebrew 7.0.20 refuses to download its API cache as root on a prefix root does not
  own. brewau copies only the signed API payloads from `_brewau`'s fixed default cache into a
  root-owned cache and runs root `brew services` with that cache; root never reads or writes
  `_brewau`'s cache in place. If an administrator sets `HOMEBREW_CACHE` in root's or the system's
  `brew.env`, brewau stops with a message instead of following it: that is an administrator's
  configuration, not something a brewau user can set. Do not report brew.env overrides by
  administrators as a brewau bug. Checked against the Homebrew 7.0.22 source on 2026-12-24: root
  still may not download, and needs only `api/internal/packages.<system>.jws.json`; the
  `.payload` and `.payload.index` files next to it are optional and root does not write them.

- **A changed app can be recorded as trusted after an interrupted run** (audit follow-up
  2026-12-22, also reproduced on `cd85048`). Known and still open: if brewau is killed between
  cleaning staging and the signature check, or a job runs before the repair, `brewau_record_app`
  records the app's current signature. Writing the untrusted mark before locking was rejected,
  because every kill in that window would leave a good app needing `trust-app`. Tracked in
  FIXES.md; do not report it as new.

- **Repair can bring back an app deleted after a crash** (review of the audit fixes, 2026-12-22).
  If brewau was killed while placing the fresh copy and someone then deleted the app, the original
  still in staging is restored. Deliberate: preferred over risking the only copy.

- **The open-file check does not see a closed writable mapping** (review of the audit fixes,
  2026-12-22). A program that maps a hard-linked file for shared writing and then closes the
  descriptor is not reported by the `lsof` check, which looks for descriptors open for writing.
  Its later writes go to the old inode and are missing from the copy. Accepted limit of the
  check; do not report it as new.

## Maintenance rules

- **`READ_COMMANDS` and `WRITE_COMMANDS` may only hold commands built into Homebrew** (or internal
  aliases of them), because `brew help` now accepts any word in either list as a name. A word that
  is not built in would let `brew help <word>` reach Homebrew's lookup for an external
  `brew-<word>` program, which runs as `_brewau`. Checked against Homebrew 7.0.22 on 2026-12-24:
  every current word is a built-in command or an internal alias (`ls`, `ln`, `rm`, `remove`,
  `abv`, `dr`). Do not add a non-built-in word to either list.

- **Boundary validation runs under `LC_ALL=C` per function, on purpose** (`check_command` and the
  name, tap, option, service and `brewau_lower` helpers). Do not replace this with one global
  `export LC_ALL=C`: the path that forwards the caller's locale to brew must still hand brew the
  user's real `LANG`/`LC_*`, so it does its C-locale check in a subshell. A global export would
  change the locale brew itself runs in. Checked in /bin/bash 3.2, 2026-12-24.

- **`brewau.conf` is parsed under the caller's locale**, but only an administrator can write it
  (`settings.lock`), so it is not a boundary a `brewau_users` member can reach. Do not report it
  as a locale escalation.

- **Searches in text from other processes, files or plists run under `LC_ALL=C`, per call.** In a
  UTF-8 locale `pgrep`, `sed`, `sort`, `tr` and a regex in `awk` stop with an error at an invalid
  byte (`sort` without printing anything), `cut` drops the line with exit 0, and `grep`, with `-F`
  too, misses a match that comes after such a byte on the same line. This holds for `pgrep`/`pkill`
  with a pattern (without `-f` if the byte is in the process's own name) and for any other regex
  over such text. A command that gets the output of one run under `LC_ALL=C` needs it too: that was
  missed for the `sort` in `brewau-services`. Only exit 1 from `pgrep` means “none found”; a check
  that protects something must treat every other failure as “found”. Never a global export (see
  above). Corrected on 2026-12-24: the setup and doctor searches for processes, the search in
  `brewau_service_var_dirs`, the `grep` over `upgrade.log` in `brewau doctor`, and in
  `brewau-services` both `grep`s for the prefix's var directory (config and plist) and the
  `sort -u` over the data directories, and the `grep` over a user's plist in `restore_services`.
  Checked on macOS 27.3. Looked at then and deliberately left alone:
  - `pgrep`/`pkill -u _brewau` without a pattern: no regex.
  - The search for a running `protect` in `brewau stop` compares `awk` fields with `==`, and the
    `ps ... comm=` checks use bash globs. Neither fails on invalid bytes.
  - `grep` over `launchctl print` and ACLs: nothing foreign comes before what is searched for on
    the same line, and invalid bytes on other lines do not matter. In a shell profile the only cost
    of a miss is that `brewau setup-shell` leaves that line as it is. This does not hold for logs.
  - Paths, app names and `ls -le` output: APFS refuses file names that are not UTF-8. Text from
    `plutil` is always UTF-8. Cask tokens and brewau's own state files are ASCII.
  - These fail closed or with a message: the Team ID from `codesign` and `pkgutil` (no ID means not
    trusted), the sudoers check in `brewau doctor` (reports the file as unread), and
    `brewau setup-shell` and `brewau config`, which leave a file that is not UTF-8 unchanged and
    say so.

- **A staging directory (`app-copy.*`) is locked by whoever works in it** (`brewau_lock_staging`, a
  `flock` on `lock` in the directory, on descriptor 9). `brewau_lock_app` takes it before it changes
  anything, and without it returns with the app and the directory untouched; the next restore removes
  the empty directory. `restore_apps` takes it before it touches the directory. The tools they start
  inherit the descriptor, so the lock covers a living holder in every step of the work, also between
  two tools and when only the shell was killed. Take it in the shell that does the work: `sudo`
  closes the descriptor. A new tool that closes inherited descriptors and works on after the shell
  has ended would not be covered. Checked in /bin/bash 3.2, 2026-12-24.
  - A FIFO or symlink called `lock` could hold up or redirect the opening of the lock file, but only
    root can put one there: the parent is root:wheel 0755 and `mktemp -d` makes the directory private.
  - `restore_apps` removes `unlink-copy.*` (copies of hard-linked files) before it takes any app's
    lock, as it did before the lock existed. The lock covers `app-copy.*` only, so a lock step that is
    still alive can lose such a copy and fail.

- **`restore_apps` also runs `pgrep` every time, with or without a lock file; keep both checks.** The
  lock only stops those who take it. `pgrep` finds the rest: a tool of an older version, whose
  directory can have a lock file from a restore that was killed, and an administrator's own command,
  such as `sudo mv`, while it runs with the path in its arguments. It does not see a shell between two
  tools, so an older version's step can still be missed there; that limit is known. It needs both `-u`
  and `-U`: `-U` (real user) leaves out set-uid root programs that an ordinary user started, whose
  arguments that user picks; `-u` (effective user) leaves out what root started but now runs as
  someone else, which cannot get into the directory anyway. `-U 0` relies on sudo's default
  (`stay_setuid` not set). If an administrator sets `Defaults stay_setuid`, tools started through
  `sudo` keep the caller (`_brewau` in a scheduled run) as their real user and `pgrep` misses them;
  those that hold the lock are still covered.

- **Known limits of related checks** (review of `c1f61bc`, 2026-12-24), left as they are:
  - `brewau doctor` goes by the real user (`ruser`) when it looks for a lock holder, not by both. It
    also counts `_brewau`, so a member of `brewau_users` can hide the warning about a staged app with
    the arguments of an allowed `brew` command. It is only a warning; `restore_apps` is not affected.
  - The Git check in `brewau doctor` runs before its search for lock files, so a Git that starts in
    between can have its lock listed. The message asks to confirm that no Git is running. If the
    check fails, doctor says so but does not count it as an error.
  - The `sed` that escapes the path for that `pgrep` runs in the caller's locale. The path is
    brewau's own, and an empty pattern makes `pgrep` fail, which counts as in use.
  - `relocate_agent` treats a plist it cannot read as one with nothing to relocate. It runs as the
    user, on the user's own files.
  - The check for a running Homebrew uses `-u` alone: it looks for the prefix owner's processes.
    `brewau stop` looks for `protect` by effective user, so a user can make it refuse; it fails
    closed and gives no access.

- **A manual self-update ignores interrupt signals once it starts** (0.10.3). The menu bar app's
  self-update, like `protect`, ignores INT, TERM, HUP, QUIT and TSTP after it begins, and tells the
  user it cannot be stopped midway. Releasing the operation lock halfway would let a scheduled job
  start beside a half-finished update. Do not report the manual self-update as unresponsive to
  Ctrl-C or to closing the window.
