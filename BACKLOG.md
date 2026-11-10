# Backlog

## update.sh keeps files a new release deleted

Reported from claude-skills on 2 Nov 2026, against kit 1.3.0.

`skill/template/update.sh` unpacks the new tarball straight over `$REPO`
(`tar -xzf … -C "$REPO" --strip-components=1`). A file removed between
versions stays in `$REPO`, and `install.sh` copies it back into `~/.claude`.
Seen with repo-remote-control-session 1.0.0 → 1.0.1: the deleted
`skill/systemd/rrc-session@.service` stayed in both the install directory and
`~/.claude/skills/repo-remote-control-session/systemd/`.

Fix: unpack into `$REPO.new` beside `$REPO` (same filesystem; `$tmp` is under
`/tmp`), rename `$REPO` → `$REPO.old` and `$REPO.new` → `$REPO`, and delete
`$REPO.old` once `install.sh` succeeds. The install directory holds only
tarball contents, so nothing is lost by replacing it whole. Apply to
`skill/template/update.sh`, `.kit/files/update.sh` and the root `update.sh`.
Add a test in `test/run-tests.sh` where a file is deleted between two
releases.

## Release workflow cannot retire a package from versions.txt

Reported from claude-skills on 2 Nov 2026, against kit 1.3.0.

The "Record the version in versions.txt" step in
`skill/template/monorepo/dot-github/workflows/release.yml` only adds a
package's line or raises its version. When a package is retired, its line
stays, and the only way to remove it is hand-editing the `versions` branch,
which only the workflow is meant to write. Case: `repo-remote-control 1.1.0`
in claude-skills, replaced by repo-remote-control-session and
repo-remote-control-server.

Fix: a `workflow_dispatch` workflow taking a package name that drops its
line using the same fetch → `mktree` → push retry loop, and fails if the
package is not listed.

## The bin starter's usage heredoc ends at its own USAGE heading

Reported from claude-impersonator on 10 Nov 2026, against kit 1.3.0, while
building embedding-lib.

`skill/template/starters/bin/__PKG__` opens its usage text with
`cat <<USAGE`, and the text has a section heading that is just `USAGE`. That
heading closes the heredoc. `--help` prints only the first two lines, the
rest runs as shell (`line N: command: No such file or directory`), and an
unknown command exits 1 instead of 2. Packages already scaffolded from this
starter carry the same bug and need the same edit by hand.

Fix: use a delimiter the text doesn't contain (`cat <<EOF` … `EOF`). Add a
test in `test/run-tests.sh` that scaffolds a command package and checks
`--help` prints the COMMANDS section and an unknown command exits 2.
