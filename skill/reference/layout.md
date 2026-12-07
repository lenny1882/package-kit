# The house layout

Taken from `claude-branch-guard`, `claude-notify` and `session-colour`, which
are the three that have been through a release cycle and are the reference for
everything else.

```
<name>/
  README.md                        problem first, then mechanism
  VERSION                          bare X.Y.Z, one line
  manifest.sh                      what gets installed and registered
  install.sh                       --link --yes --dry-run
  uninstall.sh                     --yes --keep-settings --keep-state --keep-folder
  update.sh                        newest GitHub Release, no git needed
  lib/update-check.sh              the once-a-day update notice
  hooks/ | skill/ | bin/ | plugin/  the thing itself
  test/run-tests.sh                behaviour first, installer second
  test/installer-tests.sh          the installer tests, sourced; the kit's
  .kit/                            what the kit generated; reference/upgrade.md
  .github/workflows/release.yml    tag -> GitHub Release
  .claude/skills/release/SKILL.md  how to cut one
```

`update.sh` and `lib/update-check.sh` are the same in every package bar the
name and the release lookup — they are copied by the scaffolder, not rewritten.
The lookup is inserted from `template/lookup/`: GitHub's release list for a package
with a repo to itself, `versions.txt` for one in a monorepo, each preceded by
`version-gt.sh`, which orders versions with pre-releases below their final
release. `manifest.sh` is
where a package differs.

`update.sh` unpacks the new release over the install directory, then deletes
each file the previous release's tarball had and the new one does not, so
`install.sh` cannot copy a dropped file back into `~/.claude`. The list of what
a release unpacked is kept in `.release-files` in the install directory, and
only paths on it are ever deleted: a skill's `state/`, a mod's
`marketplace.json`, a git checkout's own files and anything a package writes
there itself stay. An install with no list yet deletes nothing on its first
update and records one.

A package in a monorepo has the same layout under `<repo>/packages/<name>/`,
less `.github/`, `.claude/` and `.gitignore`, which the root owns, and plus
`PAYLOAD`, the list of what its tarball carries. See `reference/monorepo.md`.

## What every installer must do

These are not stylistic. Each one exists because of something that went wrong.

- **Honour `CLAUDE_DIR`**, defaulting to `~/.claude`, so the tests can run
  against a throwaway directory instead of the real config.
- **Merge into `settings.json`, never replace it**, and back it up first. The
  merge strips only this package's own entries — found by its name, or the
  name of any script it installs, in the command — and leaves every other
  package's alone. There is a test for this in the generated suite; keep it.
- **Be safe to run twice.** Re-running is how a package upgrades. Installing
  twice must leave `settings.json` byte-identical, which means removing your own
  entries before adding them rather than appending.
- **Write nothing when nothing changed.** Compare before writing so a no-op
  install does not churn the file or its backup.
- **Verify at the end, with a live probe.** Check the registration landed *and*
  that the thing does what it should. `claude-branch-guard` feeds its hook a
  payload it must refuse and confirms it does.
- **Say what to do next.** `/hooks` forces a settings reload in a running
  session; a newly added hook needs a restart.

## The update notice

A package with releases ships `lib/update-check.sh`, and `install.sh`
registers it on `SessionStart` (matcher `startup`) as
`~/.local/share/<name>/update-check.sh session-start`. That prints, as a
`systemMessage`, the release the last check found, then starts today's check
detached with every stream closed, so the session never waits on the network.
The check runs at most once a day, and is what fires `update_available`. The
same background job runs `claude-check` every time, which fires
`claude_updated`.

The entry is added after `settings_merge`, removed by exact command on every
reinstall and by `uninstall.sh`, and left out for a package without releases.
`UPDATE_NOTICE=0` in `manifest.sh` leaves it out, and the next install removes
one already registered.

## Where a package keeps its state

Config, per-item files, logs — anything the package writes while it runs.

- **A skill** keeps it in `state/` inside its installed directory:
  `~/.claude/skills/<name>/state/`.
- **A hook or command package** has no installed directory of its own, so it
  uses `~/.claude/<name>/`. `handoff-gate` and `inventory-guard` do this.

The reason is `place()` in `install.sh`. It runs `rm -rf` on the destination and
copies or links it again, so anything else inside a skill's directory is gone
after every install and every upgrade. `place()` sets `state/` aside before that
and puts it back after, in copy and `--link` mode alike. With `--link` the
installed directory is a symlink to `skill/` in the checkout, so `state/` lives
in the checkout; `.gitignore` ignores `**/skill/state/` so it never lands in git.

`uninstall.sh` removes both kinds of state unless given `--keep-state`. With it,
a skill's `state/` is put back at `~/.claude/skills/<name>/state/`, where the
next install finds it, and `~/.claude/<name>/` is left alone. A `--link`
install's `state/` is in the checkout, and `uninstall.sh` never deletes from a
checkout.

Since `uninstall.sh` removes `~/.claude/<name>/`, a package must not be named
after a directory already there — `skills`, `hooks`, `projects` and the rest.
`new-package.sh` refuses those names and `uninstall.sh` will not delete them;
the two scripts carry the same list.

`~/.local/share/<name>/` is not state. It holds the installed copy of
`update-check.sh`, which `install.sh` replaces every time.

`STATE_DIRS` in `manifest.sh` is not for state either, despite the name. It
lists other directories `uninstall.sh` removes, unconditionally — so state put
there would ignore `--keep-state`. `uninstall.sh` already removes the package's
state and `~/.local/share/<name>/` without being told, and the templates leave
`STATE_DIRS` empty. Older packages list
`~/.local/share/<name>` in it, which is harmless: it is removed once either
way.

## Functions `manifest.sh` can define

All optional. The installers check for each with `declare -F`.

- **`settings_merge`** — reads `settings.json` on stdin, with this package's
  entries already stripped, and writes it back with them added. Undefined, and
  `install.sh` leaves `settings.json` alone.
- **`verify_probe`** — the live check at the end of `install.sh`. Non-zero is
  reported as a failed install.
- **`build`** — runs in the release workflow, not on the user's machine:
  in the package directory at the tag, with `$1` the version, before the
  tarball is packed. Each path in `BUILD_OUTPUTS`, relative to the package
  directory, is then copied into the tarball beside the committed payload.
  For files that are generated, not committed. Non-zero stops the release
  before anything is published. `reference/release.md` has the detail.
- **`pre_install`** — runs in `install.sh` after the prerequisite check,
  before any file is placed. For what has to happen before the package's files
  are replaced: stopping systemd user services that run from its directory,
  which `install.sh` deletes and copies again on every reinstall, or checking a
  prerequisite beyond `jq`. Non-zero stops the install with nothing placed.
- **`post_install`** — runs in `install.sh` after the files and settings are in
  place, before `verify_probe`. For a change outside `$HOME` that a real
  install needs, such as `loginctl enable-linger` so the package's systemd user
  services start at boot with nobody logged in, or starting the services
  `pre_install` stopped. Non-zero is reported as a failed install. It must be
  safe to run again: every reinstall and update runs it. `pre_uninstall` is
  where to undo it, if it should be undone.

  Both get `$1`: `install` when none of the package's `FILES` or `DIRS` were
  there, `reinstall` when any were — an update, or the same version run again.
  Neither runs on `--dry-run`; the dry run lists them as skipped. Neither runs
  when `KIT_SKIP_MACHINE_HOOKS=1` is set, and says so. `test/run-tests.sh` and
  `test/installer-tests.sh` export it, because their installs go into a
  throwaway `HOME` and these hooks would change the real machine.
- **`install_failed`** — runs when `install.sh` stops after `pre_install`:
  a failing `post_install` or `verify_probe`, a missing file, `settings.json`
  that will not parse, or any other error. Gets `$1`, the mode, and `$2`, the
  reason. For putting back what `pre_install` stopped, so a failed update does
  not leave services down. Not called for a stop before `pre_install`, when
  nothing has changed, nor on `--dry-run`. `update.sh` calls it too, from the
  new release's `manifest.sh`, with `reinstall` and `unpacking vX.Y.Z failed`,
  when unpacking fails after `pre_update` and `install.sh` never runs. Skipped when
  `KIT_SKIP_MACHINE_HOOKS=1` is set. Its own failure is reported; the install
  still exits with its original status.
- **`pre_update`** — runs in `update.sh` after the new release is downloaded,
  before it is unpacked over the package directory. Gets `$1`, the installed
  version, and `$2`, the new one. It comes from the *new* release's
  `manifest.sh`, since that one can know every version before it. For what has
  to happen before the checkout's files change — on a `--link` install, the
  installed directory is the checkout, so `pre_install` runs too late. Non-zero
  stops the update with nothing changed.
- **`post_update`** — runs in `update.sh` after `install.sh` has succeeded,
  with the same two versions. For migrations from a known older version:
  renaming a unit, converting `state/`. Not called when `install.sh` fails, nor
  when `install.sh` is re-run by hand. Non-zero is reported as a failed update;
  the new version stays installed.

  Both update hooks are skipped with `--dry-run` and when
  `KIT_SKIP_MACHINE_HOOKS=1` is set, and say so.
- **`update_available`** — runs inside `lib/update-check.sh check` once for
  each newly found release: newer than what is installed, and not what the
  previous check found. Gets `$1`, the installed version, `$2`, the new one,
  and `$3`, the release URL. It is loaded from the `manifest.sh` in the
  recorded package directory. `check` runs in the background, started by the
  update notice's `SessionStart` entry, so the hook runs in step with finding
  the release but not with any session: it can act —
  write a file, send a desktop notification — but cannot show anything in
  Claude Code; `notice` and `hook-json` report the release from the state
  file. Its output goes to `~/.local/state/<name>/update_available.log`, and
  its failure is logged there without failing the check. Skipped when
  `KIT_SKIP_MACHINE_HOOKS=1` is set. `update-check.sh clear` makes it fire
  again for the same release.
- **`claude_updated`** — runs when Claude Code's version differs from the one
  seen last time, with `$1` the old version and `$2` the new one. The update
  notice's `SessionStart` entry runs `update-check.sh claude-check` in the
  background on every session start; the first run only records the version,
  in `~/.local/state/<name>/claude-version`. For a package that keeps
  something running on Claude Code — a Remote Control server, say — and has to
  restart it on the new version. Like `update_available` it cannot show
  anything in a session, its output and failures go to
  `~/.local/state/<name>/claude_updated.log`, and `KIT_SKIP_MACHINE_HOOKS=1`
  skips it. A package with `UPDATE_NOTICE=0` or no releases has no
  `SessionStart` entry, so nothing runs it.
- **`pre_uninstall`** — runs in `uninstall.sh` before anything is removed,
  while the package's files are still installed. For what only the package can
  undo: stopping services it started, unlinking units that point into its
  directory. Non-zero stops the uninstall with nothing removed. Skipped when
  `KIT_SKIP_MACHINE_HOOKS=1` is set, so the tests' uninstalls never stop the
  real machine's services. It runs under `--keep-state` and `--keep-settings`
  too.
- **`post_uninstall`** — runs in `uninstall.sh` once the files, state and
  settings entries are removed. For undoing a `post_install` change that needs
  none of the package's files, such as `loginctl disable-linger`, only once the
  removal has gone through. Everything is already gone, so non-zero is
  reported as a failed uninstall, not undone. Skipped when
  `KIT_SKIP_MACHINE_HOOKS=1` is set. It runs under `--keep-state` and
  `--keep-settings` too.

## A mod

A mod is a Claude Code plugin with a hooks module: `plugin/` holds
`.claude-plugin/plugin.json`, `hooks/hooks.json` naming `./register.tsx`,
`hooks/register.tsx`, its `*.test.ts`, and `types/index.d.ts` when it keeps
values in `$.state`. The plugin-authoring skill has the API.

It is not copied anywhere. `install.sh` writes `.claude-plugin/marketplace.json`
in the package directory, listing `plugin/` by the relative path `./plugin`,
then runs `claude plugin marketplace add <package directory>` and
`claude plugin install <mod>@<mod> --scope user`. A plugin whose marketplace
is a local folder and whose source is a relative path is read from that
folder, so the installed mod is `<tools-dir>/<package>/plugin` itself:
`claude plugin list` shows it as `Read from:`. That is why the release tarball
unpacked into `<tools-dir>/<package>` is the install, and why `update.sh`
unpacking the next release over it is the whole update; a running session
picks it up with `/reload-plugins`. Re-running `install.sh` skips what is
already registered, and replaces a marketplace of the same name added from
another directory.

Each package is a marketplace of one, named after the package, in a monorepo
too: every package installs from its own tarball with nothing else from the
repo present, so there is no folder a repo-wide marketplace could list them
from.

- **`REQUIRES`** in `manifest.sh` lists the commands the mod runs, such as
  `perl`. `install.sh` checks them with `jq`, and `claude` for a mod, before
  it installs anything. Any kind of package can set it.
- **`build`** stamps `plugin.json`'s `version` from the tag, so a mod's
  manifest says `0.0.0` in the repo and the release's version once released.
- **No `settings.json` entries.** `claude plugin` writes Claude Code's own
  records; `UPDATE_NOTICE=0` leaves out the SessionStart update notice.
- **`uninstall.sh`** runs `claude plugin uninstall`, then
  `claude plugin marketplace remove`, then deletes the package directory,
  unless it is a git checkout or `--keep-folder` is given.
- **Tests.** `test/installer-tests.sh` runs `claude plugin validate plugin`,
  which has to print `✔ Validation passed`, and `claude plugin test plugin`
  when there is a `*.test.ts(x)`. It installs into a throwaway config
  directory (`CLAUDE_CONFIG_DIR`, set from `CLAUDE_DIR`) and checks the plugin
  is read from `plugin/`. `claude plugin validate` tries to reach
  api.anthropic.com and passes without it. Its plugin-directory warnings
  (README, LICENSE, icon, author) are for a directory listing and do not fail
  it.

## Registering a hook

Two mistakes cost a working guard, both of them silent.

**A typed slash command is not a `Skill` tool call.** When Claude reaches for a
skill, `PreToolUse` sees it with matcher `Skill`. When the user types
`/gsd:plan-phase`, it goes to `UserPromptExpansion` instead and a `PreToolUse`
hook never runs. A guard on planning commands registered only on `PreToolUse`
lets every typed one through. Register on both, and read the name from
`.tool_input.skill` *or* `.command_name` — the field differs by event, so a
script ported across without that change finds nothing and waves everything
past while looking installed.

**Guarding a tool is not guarding the job.** A hook that holds `Read` at the
prompt does not stop the file being read; Claude will reach for `cat` through
`Bash` instead and carry on. Work out every tool that reaches the thing you care
about, or accept the guard is advisory.

See `reference/hook-events.md` for the payloads and what each event does with
exit 2.

## Naming

Kebab-case, and never containing `gsd-`. GSD's session-start migration deletes
any hook whose command contains that substring — a registration once vanished
between sessions with no error and took a while to find. The scaffolder refuses
such a name.

The package name doubles as the substring the installer uses to find its own
settings entries, so name the installed script after the package.

### Renaming is an accepted risk

The installer finds a package's own entries by the names it installs *now*: the
package name and each script's basename. Rename either and a reinstall no
longer recognises the entries registered under the old name. They stay in
`settings.json` beside the new ones, pointing at a script that no longer exists,
and the new version's `uninstall.sh` cannot remove them either.

This is accepted rather than handled. Renames are rare, and the handling on
offer — a list of former names in `manifest.sh`, or a record of registered
commands in the state directory — is machinery for a case a person can deal
with directly. **Whoever ships a rename must say so in the release, and whoever
installs it must run the old version's `uninstall.sh` first, then install the
new version from scratch.** Only the old version's uninstaller knows the old
names. `update.sh` does not do this for them: it extracts the new version over
the old, so the old `uninstall.sh` is gone before anything runs.

A possible guard, not built: `update.sh` could compare the package name and
the script names in the downloaded `manifest.sh` against the installed one, and
refuse to continue on a mismatch, telling the user to uninstall and install
from scratch.

`maestro-drive` handles its own rename from `maestro-remote-mac` with a
`LEGACY_OWNS` list in its manifest. That is the package's choice, not the kit's.

## Tests

`test/run-tests.sh`, no framework, plain bash, `ok`/`no` counters and a
`N passed, M failed` line. It must redirect `HOME` and `CLAUDE_DIR` into a temp
directory and clean up after itself.

Test the behaviour by feeding the thing the JSON Claude Code would actually send
and checking the decision it returns. Two traps found the hard way:

- `jq -e` on an **empty file** exits 0, so "no output" reads as a match. Check
  `[ -s "$file" ]` first.
- Comparing `settings.json` before and after with `diff` shows reordering as
  though it were a change. Compare sorted sets of matcher/command pairs instead.
