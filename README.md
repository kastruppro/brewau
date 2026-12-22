# brewau

![macOS](https://img.shields.io/badge/macOS-14%2B-blue)

Unattended, isolated Homebrew for macOS, modelled on [Workbrew](https://workbrew.com)'s agent
but local and self-hosted. Apps and formulae stay up to date on your schedule, including casks that
need `sudo`, without anyone typing a password.

Includes a native SwiftUI menu bar app for Apple Silicon, with an update list,
independent scanning and upgrade schedules, notifications, and per-app restart
permissions. Requires macOS 14+. See [the app guide](app/README.md).

## How it works

```
you ── brew ──▶ /opt/brewau/bin/brew                     (wrapper, root-owned)
                   │ sudo -u _brewau  (brewau_users only)
                   ▼
               /opt/brewau/libexec/brew-policy           (allowlist, audit log)
                   │ exec, clean environment
                   ▼
               /opt/homebrew/bin/brew  as _brewau        (owns /opt/homebrew)
                   │ sudo -E  (NOPASSWD, only for _brewau)
                   ▼
               root: pkg installers, /Applications moves

launchd ── scheduler ──▶ brewau-agent as _brewau ──▶ brewau-upgrade ──▶ brew update / upgrade / cleanup
GUI ── validated schedule settings / scan / upgrade requests ──▶ existing privilege boundary
```

| Piece | Workbrew equivalent |
|---|---|
| `_brewau` hidden service account, owns `/opt/homebrew` | `workbrew` + `_workbrewd` |
| `/etc/sudoers.d/brewau`: `_brewau ALL=(root) NOPASSWD: ALL` | `/etc/sudoers.d/workbrew` |
| `brewau_users` group gates who may run `brew` | `workbrew_users` |
| `/opt/brewau/bin/brew` wrapper + `brew-policy` | `/opt/workbrew/bin/brew` |
| LaunchDaemon `com.kastruppro.brewau.upgrade` | `com.workbrew.workbrew-agent` |
| `/opt/brewau/etc/brewau.conf` | Console policies / Brew Configurations |

## Security model

`_brewau` is root-equivalent: Homebrew cask steps and package scripts need unrestricted
root sudo. Whatever can make `_brewau` run code therefore gets root, so the isolation only
holds if nothing but the policy can steer it. `ALLOWED_TAPS` is a root-trust list: adding a
tap permits its code to run as root. The account is hidden and has a disabled login shell;
`brewau doctor` checks account and sudoers drift. Allowed sudo invocations are recorded in
the unified log. To find them, run:

```sh
/usr/bin/log show --predicate 'process == "sudo" AND eventMessage CONTAINS "_brewau"'
```

- `/opt/homebrew` is owned by `_brewau` with group/world write and ACLs removed, so neither
  you nor other admins' processes can plant code that Homebrew will run.
- The wrapper reaches `_brewau` only through `brew-policy`, which is root-owned and
  default-deny. It and the other privileged scripts pin `PATH` before running anything, and
  sudoers sets `secure_path` for `_brewau`, so programs planted in your `PATH` never run there.
  - only allowlisted subcommands (`install`, `upgrade`, `info`, …). `sh`, `ruby`, `irb`, `edit`,
    `extract`, `bundle`, `services`, `tap-new`, developer commands and unknown commands are refused;
  - only allowlisted options (`--cc`, `--appdir`, `--interactive`, `--debug`, … are refused);
  - the command line is checked the way `brew` will see it (`brew -v sh` is `brew sh -v`);
  - package arguments must be plain names: no paths, URLs or `file://`;
  - packages and taps outside `homebrew/*` must be in `ALLOWED_TAPS`; taps that are installed
    but not allowed are passed to Homebrew as `HOMEBREW_FORBIDDEN_TAPS`, so unqualified names
    and dependencies cannot resolve to them either;
  - brew runs with `env -i` plus a fixed environment and a private temp directory, so `HOMEBREW_*`
    variables cannot be injected. `/etc/homebrew/brew.env` (with
    `HOMEBREW_SYSTEM_ENV_TAKES_PRIORITY`) keeps prefix or user `brew.env` files from overriding
    the enforced settings. `HOMEBREW_FORBIDDEN_FORMULAE` and `HOMEBREW_FORBIDDEN_CASKS` lines you
    put in that file yourself are added to brewau's lists; run `sudo brewau reload` after a change;
  - fonts from casks go to `/Library/Fonts`, for every user, because `~/Library/Fonts` would be
    `_brewau`'s. `HOMEBREW_CASK_OPTS` in `/etc/homebrew/brew.env` is added to that and wins where
    both set the same directory (run `sudo brewau reload` after a change). Set in the prefix's or
    `_brewau`'s own `brew.env` it replaces brewau's option, so repeat `--fontdir=/Library/Fonts`
    there. Do not set `--appdir` outside `/Applications`; see below.
- Apps installed by casks are owned by `_brewau`, without group/world write or ACLs, because cask
  upgrade/uninstall steps can run code from inside the app (e.g. `uninstall script:`). They are
  locked right after every `install`, `reinstall` and `upgrade`, and again before any command
  that can run their code (`uninstall`, `upgrade`, `reinstall`, and `install`, which upgrades an
  outdated cask) and on every nightly run, in case an updater replaced them. If an app cannot be
  locked, brew refuses those commands for its cask and the nightly job skips it (`brewau doctor`
  reports it). Until that is solved, brew looks up every other name given to those commands, since
  it may be an older name of that cask, refuses a name it does not find, and does not update
  itself first. Locking runs as root over files users may still be changing, so it moves the app
  into a directory only root can change first, works top-down, never follows a symlink, and
  replaces hard-linked files by copies rather than change the file they share. An app path that
  is a symlink is refused. An app outside `/Applications` (a cask installed with `--appdir` before
  brewau, for example in `~/Applications`) cannot be protected, since whoever owns that folder can
  replace the app at any time: root leaves it alone, brew refuses to upgrade, reinstall or
  uninstall its cask, and the nightly job skips that cask, upgrades the rest and reports the run
  as `protect-failed`. Reinstalling would put it back in the same folder. To move it, an
  administrator removes any `--appdir` from `HOMEBREW_CASK_OPTS` in `brew.env` and runs
  `sudo brewau reload` (brewau's own block in `/etc/homebrew/brew.env` repeats those options until
  then), deletes the app, runs `sudo rm -rf /opt/homebrew/Caskroom/<cask>` (Homebrew's record of the
  cask; no code from the app runs) and then `brew install --cask <cask>`. `--adopt` is refused: it
  would register an app you own, and can keep changing, as a cask.
- Locking stops changes; it cannot undo one. So brewau records who signed each app (its Team ID,
  from a certificate Apple issued) when it puts the app in place. When it finds an app that
  someone else could have changed, it locks it, replaces it by a fresh copy (so that files they
  still hold open are no longer the app's), and checks the copy's signature: it must be intact
  (`codesign --verify --deep --strict`) and by the same Team ID. If not, or if the app is
  unsigned, the app is marked untrusted and brew refuses the commands that would run its code,
  until an administrator has checked it and runs `sudo brewau trust-app /Applications/<App>.app`
  (`brewau doctor` lists such apps).
- At install, brewau checks Homebrew's repository and taps for local changes, commits that are
  not upstream, hooks, and any repository git config beyond the plain settings git and Homebrew
  write (code the previous owner could have left for `_brewau` to run); `brewau doctor` keeps
  checking the config and hooks. Both also warn when an official or allowed tap is not fetched
  from its default address, `https://github.com/<user>/homebrew-<repo>`: `ALLOWED_TAPS` trusts a
  name, and an existing tap with that name can point to another server. If you did not set that
  up, remove the tap with `brew untap` and tap it again.
- Every invocation is logged with the calling user to `/opt/brewau/var/log/audit.log`.

Residual risk, shared with Workbrew:
- A cask that ships a `.pkg` runs its installer as root. You are trusting the casks you install
  and the taps in `ALLOWED_TAPS`.
- Whoever owned `/opt/homebrew` and the cask apps before brewau took them over is trusted beyond
  what the install check sees: changed bottles in the Cellar, Homebrew's bundled Ruby, and the
  apps as they were at the first install (their signatures become the record).
- An admin can swap an app in `/Applications` between brewau's check and Homebrew running
  its code. An administrator can already become root. brewau locks apps and checks signatures
  when it detects they could have been changed; an older genuine version can still be substituted.
- Everyone in `brewau_users` shares one package set: they can uninstall or untap what others use.

## Install

Requires an Apple Silicon Mac with Homebrew in `/opt/homebrew`.

```sh
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/kastruppro/brewau/main/install.sh)"
/opt/brewau/bin/brewau setup-shell   # points `brew shellenv` in your profile at the wrapper
# open a new terminal
brewau doctor
```

`install.sh` only installs a package that is notarized and signed by the brewau release team
(override with `BREWAU_TEAM_ID` for forks).

Or with Homebrew itself:

```sh
brew install --cask kastruppro/tap/brewau
```

When Homebrew installs it, the package finishes setting up only after `brew` has exited (a
one-shot `com.kastruppro.brewau.finish-install` job, log in `/var/log/brewau-install.log`), since
taking `/opt/homebrew` over under the running `brew` would break its last steps.

Alternatively download `brewau.pkg` from Releases, or deploy it with MDM. The installer:
creates `_brewau` and `brewau_users`, transfers `/opt/homebrew` and the apps of installed casks
to `_brewau`, allowlists any taps you already have, and loads the daily job. On the first install
only, it also adds the console user and the previous prefix owner to `brewau_users`; upgrades
leave group membership alone, so `deny-user` sticks.

After `brewau setup-shell`, open a new shell so its `eval "$(brew shellenv)"` takes effect.
Unless you have configured your own prefix, it sets npm's prefix to `~/.npm-global` and
`GEM_HOME` to `~/.gem`, and adds their `bin` directories to PATH. Set `NPM_CONFIG_PREFIX`
(or `npm_config_prefix` or an npm user config `prefix`) and `GEM_HOME` before shellenv to use
your own prefixes. `npm install -g` and `gem install` then use those per-user locations.

`brewau doctor` lists existing shared npm globals under `/opt/homebrew/lib/node_modules`.
Reinstall each package as your user with `npm install -g <package>` after opening the new shell;
check that it works before removing the old shared copy through your administrator.

## Updating brewau

brewau updates itself from its own tap, `kastruppro/tap`, which it adds to `ALLOWED_TAPS` (once,
on install; remove it to turn self-update off, or put `brewau` in `UPGRADE_EXCLUDE`). After each
scheduled upgrade, the root job `com.kastruppro.brewau.selfupdate` installs a newer
`kastruppro/tap/brewau` cask, holding the same lock as scans and upgrades: the upgrade job itself
cannot, because the package refuses to install while a brewau job runs. `sudo brewau self-update`
updates at once; `brew upgrade` updates it as well, when no job is running.

The cask deliberately has no `uninstall` stanza: Homebrew runs a cask's uninstall directives,
`pkgutil` and `script` included, on every upgrade, which would remove brewau. brewau is removed
with `sudo brewau uninstall`; `brew uninstall brewau` is denied.

The tap is trusted like any tap in `ALLOWED_TAPS`: whoever can push to it can run code as root on
every Mac that uses brewau. Keep it to maintainers with 2FA and branch protection.

## Managed Macs (MDM)

A custom settings payload for preference domain `com.kastruppro.brewau`, scoped to the computer,
can stop `sudo brewau uninstall`: see [`mdm/com.kastruppro.brewau.plist`](mdm/com.kastruppro.brewau.plist).

| Key | Meaning |
|---|---|
| `PreventUninstall` | `true`: `sudo brewau uninstall` refuses until the MDM removes the setting |

brewau only reads `/Library/Managed Preferences/com.kastruppro.brewau.plist`, and only if root owns
it and nobody else can write it. This stops the uninstall command, not a root user deleting files;
`brewau status` shows when it is in force.

## Usage

`brew` works as before, within the policy. Additionally:

```sh
brewau status          # schedule, last run, what was upgraded
brewau run             # run the upgrade job now
brewau scan            # refresh the GUI's update list without installing
brewau log -f          # follow the upgrade log
brewau log --audit     # who ran which brew command
brewau doctor          # health check
brewau restore-shell   # undo setup-shell

brewau config show     # print the configuration

sudo brewau stop       # stop a running scan or upgrade at the next safe point
sudo brewau config     # edit policy/schedule ($VISUAL, $EDITOR or nano); only applied if it validates
sudo brewau config add ALLOWED_TAPS openai/tools     # add to a list (and trust the tap)
sudo brewau config remove ALLOWED_TAPS openai/tools
sudo brewau config set UPGRADE_MODE daily
sudo brewau allow-user alice
sudo brewau clear-blocked # retry App Management-blocked casks, including protection failures
sudo brewau repair     # re-apply ownership, permissions and system files
sudo brewau trust-app /Applications/Foo.app   # after checking an app brewau marked untrusted
sudo brewau self-update                       # update brewau now from kastruppro/tap
sudo brewau move-service-data alice postgresql@17   # data from before brewau, see Services
sudo brewau uninstall  # closes access to _brewau first, then returns /opt/homebrew, apps,
                       # permissions and shell profiles
```

Uninstall stops brewau and returns Homebrew to its original owner and modes. The original owner
must be a member of the macOS admin group. Existing Homebrew system services keep running. If
App Management blocks a required change, grant App Management to the app you ran uninstall from,
such as Terminal, under System Settings → Privacy & Security. Run `sudo brewau uninstall` again
to continue where it stopped.

Services the owner of
`/opt/homebrew` ran as themselves get their data
copied back to `/opt/homebrew/var` and are pointed at it again, if they are stopped and nothing
is in the way there (the copy in `~/Library/Application Support/brewau/var` stays). Other
users' and running services are named: move their data before the next `brew services start`.

## Configuration

`/opt/brewau/etc/brewau.conf` (root-owned, parsed and never executed):

| Key | Default | Meaning |
|---|---|---|
| `ALLOWED_TAPS` | existing taps | extra taps users may install from; brewau also `brew trust`s them (Homebrew 7+) |
| `FORBIDDEN_FORMULAE`, `FORBIDDEN_CASKS` | empty | never installable; capitals and a `homebrew/core/` or `homebrew/cask/` prefix do not matter, but `config remove` needs the entry as it is written |
| `EXTRA_ALLOWED_OPTIONS` | empty | brew options (`--flag`, not subcommands) to allow beyond the built-in list |
| `AUTO_UPGRADE` | `1` | enable the nightly job; with `0`, `brewau run` still starts one by hand |
| `CLEANUP_PRUNE_DAYS` | `1` | remove cached downloads older than this many days; accepts `all` |
| `UPGRADE_GREEDY` | `1` | include self-updating casks |
| `ALLOWED_SERVICES` | empty | formulae whose `brew services` run as root system daemons (e.g. `tailscale`) |
| `UPGRADE_EXCLUDE` | empty | never auto-upgrade these, with or without their tap (formulae are pinned, so they are not upgraded as dependencies either) |
| `UPGRADE_HOUR`, `UPGRADE_MINUTE` | `4`, `0` | when to run while `UPGRADE_TIMES` is empty; setting either with `sudo brewau config set` clears `UPGRADE_TIMES`. A run missed while asleep happens on wake, a run missed while powered off is skipped (`brewau doctor` warns after 48 hours) |
| `UPGRADE_TIMES` | empty | one or more times to run, in minutes since midnight (`180 900` is 03:00 and 15:00); overrides `UPGRADE_HOUR` and `UPGRADE_MINUTE`. The app saves its schedule here |

Lists are separated by spaces, not commas (`ALLOWED_TAPS="acme/tools openai/tools"`); a comma
is refused with a hint. `config add` and `config remove` take entries as separate arguments or
comma-separated. Homebrew 7 loads a third-party tap only once it is trusted; `brewau reload`
trusts every tap in `ALLOWED_TAPS` for `_brewau` and stops trusting taps removed from it, so
users never run `brew trust` themselves (only listing with a bare `brew trust` is allowed).

`AUTO_UPGRADE` and `UPGRADE_GREEDY` also accept `yes`/`no`, `true`/`false` and `on`/`off`.
`sudo brewau config` refuses anything it does not understand. A file edited by hand is checked
on every `brew` command: a line that is not `KEY="value"` or an unknown key blocks brew until it
is fixed (either could be a misspelt restriction), while an invalid time or switch, or an
invalid tap or service name, only warns, and the default is used or the entry is ignored. After
editing by hand, run `sudo brewau reload`: forbidden packages are enforced through
`/etc/homebrew/brew.env`, which takes priority over everything else (`brewau doctor` reports a
stale one).

## Services

`brew services` works, in two modes:

- **As you (default).** The service runs as a LaunchAgent for your account, like vanilla
  Homebrew, without any extra privileges. Because you cannot write to `/opt/homebrew/var`, its
  paths there (logs, data, working directory) are moved to
  `~/Library/Application Support/brewau/var`: brewau writes the agent itself from the plist
  Homebrew put in the formula's keg, with those paths, and loads it the way Homebrew does
  (`brew services list`, `info` and `stop` work as usual). Formulae without such a plist,
  services whose environment you override in `~/.homebrew/services/<formula>.env`, and `--all`
  or `--file` go through Homebrew and are moved afterwards. Data directories that a
  formula normally creates during installation (e.g. a database cluster) start out empty there,
  and brewau names them; initialise them yourself, e.g.
  `initdb -D ~/Library/Application\ Support/brewau/var/postgresql@17`. Data the service had in
  `/opt/homebrew/var` before brewau (the directories its keg's plist and config name) can be
  copied over by an administrator, with the service stopped:
  `sudo brewau move-service-data <user> <formula>`. That data belongs to whoever ran the
  service before; the administrator decides who gets a copy. A config file the service is given
  as an argument (e.g. `redis.conf`) that points into `/opt/homebrew/var` is copied to
  `~/Library/Application Support/brewau/etc` with your paths (by way of `~/Library/brewau/var`,
  which has no spaces), and the service reads the copy; edit that one. Config files a service
  finds by itself (e.g. nginx's) are not moved. `brew services run` is not supported, because
  Homebrew would run the service with its files in `/opt/homebrew/var`; use `start` and `stop`.
- **As a system daemon (root).** Formulae listed in `ALLOWED_SERVICES` run as root
  LaunchDaemons, started at boot. Use it for services that need root, which Homebrew marks as
  `require_root` (e.g. `tailscale`, `dnsmasq`, `unbound`); brewau refuses to start those as you.
  Only `list`, `info`, `start`, `stop`, `restart` and `kill` are allowed, without
  `--file` or `--sudo-service-user`. The nightly job restarts them after upgrading their formula.
  Homebrew makes a root service's keg root-owned; brewau hands it back to `_brewau` (which has
  root anyway), so upgrades keep working. If you ran the service as your own agent before it
  was allowed, `brew services stop` it first: brewau will not start a second, system copy.
  `brew services list --json` returns one array, with allowed services as the system sees them.

```sh
sudo brewau config add ALLOWED_SERVICES tailscale
brew install tailscale
brew services start tailscale # root daemon
sudo tailscale up             # first login; add --operator=$USER to use tailscale without sudo
```

Anything in `ALLOWED_SERVICES` runs as root, so a vulnerability in it is a root compromise.

Upgrade and scan results are stored in `/opt/brewau/var/state/last-result.json` and
`/opt/brewau/var/state/last-scan-result.json`, including upgraded, failed and blocked packages
and an `errors` array of stage and reason. `brewau status` lists errors and blocked casks.

`brew update` has a five-minute limit in upgrades, scans and manual self-updates. After a
timeout, brewau logs a warning and continues with the current tap data, unless Git was left locked.

## Troubleshooting

If a cask upgrade was interrupted, run `brew reinstall --cask <name>` if needed.

**`Operation not permitted` when a cask changes its app** (e.g. Parallels:
`chown: /Applications/Parallels Desktop.app/...: Operation not permitted`). macOS App Management
can block changes to app bundles, including app protection, even by root. For a manual Homebrew
command, enable your terminal in System Settings → Privacy & Security → App Management.

App Management grants are per user: a grant made in your account does not reach the scheduled
job running as `_brewau`. Enable **brewau** in System Settings → Privacy & Security → App
Management. When the daemon cannot protect an app or remove an old pin, it records the item in
`state/pending-protection.json`. If the refusal happens before upgrading, the upgrade is deferred;
if afterwards, the app is updated but remains unprotected until the menu bar app protects it.
The app attempts protection automatically and offers “Beskyt nu”. You can also run:

```sh
sudo /opt/brewau/libexec/brewau-agent protect
```

A Homebrew upgrade itself refused by App Management remains blocked per version: upgrade it
manually from an allowed terminal or use MDM. After access is granted, retry with “Prøv igen” or
`sudo brewau clear-blocked`. The [MDM guide](mdm/README.md) provides an app-first PPPC profile
and a DDM example; its agent-path grant remains unverified.

## Limitations

- `brew bundle` is blocked: Brewfiles are Ruby.
- Files under `/opt/homebrew` are no longer writable by you. npm global and gem installs use
  per-user prefixes after shell setup; editing configs in `/opt/homebrew/etc` still requires
  appropriate privileges (e.g. `sudo -u _brewau` for one-off config edits).
- Apps installed by casks can no longer update themselves as you (they are owned by
  `_brewau`); the nightly job updates them instead, including self-updating ones with
  `UPGRADE_GREEDY=1`.
- macOS "App Management" may stop a background upgrade or defer app protection. Check the menu
  bar app or `brewau log` after the first run.
- Intel Macs (`/usr/local`) are not supported.

## Building and releasing

```sh
make test                  # policy, config and shell-profile tests
make app-check             # native schedule, parsing, locking and completion checks
make app                   # build/brewau.app (development signature)
make pkg                   # unsigned build/brewau-<version>-unsigned.pkg
make install               # install this checkout locally (sudo)

make release               # build, sign, notarize and staple build/brewau-<version>.pkg
# upload build/brewau-<version>.pkg and build/brewau.pkg to GitHub release v<version>
make tap TAP_DIR=../homebrew-tap   # point the cask at the release; then push the tap
```

`make release` notarizes with `~/CODE/_scripts/notarize.sh` (set `NOTARIZE` to use another
script; it is called as `<script> --profile <name> <pkg>`) and the `notarytool` keychain
profile `kastruppro-notary` (`NOTARY_PROFILE`), which must already be in the keychain. That
script only accepts the brewau release team's signature, so forks need their own, and set
`APPLICATION_IDENTITY` and `INSTALLER_IDENTITY`. `make tap` builds nothing: it uses the package
`make release` left in `build/`, and refuses one that is missing, unsigned or not stapled. It also
downloads `brewau-<version>.pkg` from the release and stops if it is not there yet or differs from
the local package, for example after another `make release`. Forks set `RELEASE_URL` (the part
before `/v<version>/`) and change the cask's `url` to match.

The package installs `/Applications/brewau.app`, the native helper and four
LaunchDaemons (scheduler, manual scan, manual upgrade, self-update). Existing configuration
and access rules are preserved. The installer prepares shell profiles, with
backups, for existing local members of `brewau_users`. Open the app and enable
notifications and launch at login in its settings. No GUI is needed for scans
or scheduled upgrades to continue.
