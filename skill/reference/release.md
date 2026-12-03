# Publishing and releasing

Every step here is outward-facing. Creating a repo, pushing a branch, and
publishing a release are each visible to anyone watching, and agreement to one
is not agreement to the next. Ask in the moment, each time.

## Turning a local package into a published one

1. Move the directory to `/mnt/sda/Development/github-lenny1882/<name>` — that
   is where the published ones live.
2. `git init`, and a first commit.
3. Ask before creating the GitHub repo, and ask whether it is public or private.
   `gh repo create` is the tool; the remote is `git@github.com:lenny1882/<name>.git`
   to match the others.
4. Check `update.sh` and `lib/update-check.sh` carry the right `GITHUB_SLUG` —
   the scaffolder fills in `lenny1882/<name>` by default. The repo does not have
   to be named after the package: `claude-package-kit` is published from a repo
   called `package-kit`. When they differ, pass `--slug`, and remember the two
   names are used for different things — `GITHUB_SLUG` is the repo, while
   `TARBALL_NAME`, the `--prefix` in the release workflow and the directory the
   README's install one-liner tells people to `cd` into are all the package.
5. Cut `v1.0.0` with the release process below.

## How a release works

`.github/workflows/release.yml` turns any pushed `vX.Y.Z` tag into a GitHub
Release with generated notes, and attaches an install-only tarball named
`<name>.tar.gz`. That fixed filename is what lets `update.sh` and the README's
one-liner find the newest release without knowing the version in advance:

    https://github.com/<slug>/releases/latest/download/<name>.tar.gz

The tarball deliberately excludes `.github/` and `.claude/` — GitHub's own
"Source code" links are the whole checkout, which is right for a developer and
wrong for someone who just wants to install the tool. The payload list is the
`git archive` line in the workflow; keep it current if the layout changes.
`manifest.sh` is on that line for a reason that is easy to miss — `install.sh`
sources it, so a tarball built without it stops on the first line that matters
with `No such file or directory`, while the git checkout it was tested from
installs perfectly.

A file that is generated rather than committed — a compiled binary, a bundle —
cannot be on that line, because `git archive` only sees committed files.
`build()` in `manifest.sh` makes it: the workflow runs it in the package
directory at the tag, with the version as `$1`, then copies each path in
`BUILD_OUTPUTS` into the tarball. A failing `build` stops the release before
anything is published. The runner is a bare `ubuntu-latest`, so `build`
installs whatever tools it needs.

A tag with a suffix — `v1.2.0-rc1` — publishes as a pre-release, so
`/releases/latest` skips it and nobody on the stable channel is offered it.
See "Versioning" for the forms a tag can take and how installs opt in.

## The branch rule

**A release tag is only ever created on its `release/vX.x` branch, after `main`
has been merged into it.**

GitHub fires the workflow on any `v*` tag push regardless of branch — a tag push
and a branch push are separate ref events, so the trigger cannot require it. The
guarantee is process, not CI. Each published package carries a `/release` skill
that is the only place tags should be created; follow it in order.

The `x` in `release/vX.x` is literal, and it is one branch per major line:
`1.2.0` and `1.2.1` both ship from `release/v1.x`.

In outline, and with the user's agreement at each push:

1. `main` clean, fetched, and genuinely worth releasing.
2. Bump `VERSION`, commit as `Bump version to X.Y.Z`, push `main`.
3. Move `release/vX.x` onto the new commit **without checking it out**:
   `git merge-base --is-ancestor release/vX.x main` to confirm a fast-forward,
   then `git fetch . main:release/vX.x` to move it. Check it actually moved,
   then push. A non-zero exit from the first command means the branch diverged
   some other way, so stop and ask.
4. `git tag -a vX.Y.Z release/vX.x -m "<name> vX.Y.Z"`, naming the branch, and
   verify with `git branch --contains vX.Y.Z`. Push the tag. This is the step
   that publishes.
5. Point the user at the Actions run and then the release.

Step 3 is written that way because checking the branch out and running
`git merge main` went wrong once: the merge said "Already up-to-date", the
branch never moved, and the tag ended up on `main` — the one thing the branch
rule exists to prevent. Run those commands one at a time and read the output of
each.

## In a monorepo

A package in a monorepo is released the same way, with the names changed: tags
are `<package>-vX.Y.Z`, branches `release/<package>-vX.x`, and `/release
<package>` at the repo root does it. Three things differ, all because one repo
now holds several release streams:

- **`/releases/latest` is not used.** It returns whichever package released
  last. The workflow instead records each stable release in `versions.txt` on
  the `versions` branch, after the tarball is uploaded, and installs and
  `update.sh` read that.
- **The pre-release rule looks after the version.** Every monorepo tag contains
  hyphens, so only a suffix after `vX.Y.Z` makes a pre-release. The workflow
  records it in a third column of `versions.txt`, for installs on the
  pre-release channel.
- **The payload list is `packages/<package>/PAYLOAD`**, not a line in the
  workflow, because one workflow serves every package.

The branch rule is unchanged. See `reference/monorepo.md`.

## Versioning

`VERSION` is the only source of truth — the installer reads it, `update.sh`
compares against it, and `lib/update-check.sh` records it. There is no changelog
to infer a bump from, so ask patch, minor, major, build tweak or pre-release
when it is not obvious.

A version is `X.Y.Z`, or `X.Y.Z.W` for a build tweak too small to be a patch,
optionally followed by `-alpha`, `-beta` or `-rc` and an optional number:
`1.4.0`, `1.4.0.1`, `2.0.0-alpha1`, `2.0.0-beta3`, `3.0.0-rc`. Both release
workflows reject a tag of any other form. The order is

    1.4.0 < 1.4.0.1 < 1.4.1 < 2.0.0-alpha1 < 2.0.0-beta3 < 2.0.0-rc < 2.0.0-rc2 < 2.0.0-rc10 < 2.0.0

A suffix makes a pre-release; a four-part version is a stable release. The
order is worked out by `version_gt`, in `template/lookup/version-gt.sh`, which
the scaffolder inserts into `update.sh` and `lib/update-check.sh`; the monorepo
workflow and `bin/kit-lib.sh` carry copies, and `test/run-tests.sh` checks every
copy against the same cases. `sort -V` is not used anywhere a version is
compared: it puts `1.0.0-rc1` above `1.0.0`, so someone on a release candidate
would never be offered the final release. Git's own `--sort=v:refname` does the
same unless run with `-c versionsort.suffix=-`.

**Channels.** An install follows stable releases until `./update.sh --pre` is
run in it, which writes `pre` to `channel` in its state directory
(`~/.local/state/<name>/`) and updates to the newest release of either kind.
`./update.sh --stable` removes the file. Both clear what the last daily check
found, and `lib/update-check.sh` reads the same file, so the update notice
follows the channel. On the pre-release channel a standalone package reads
GitHub's `/releases` list (the 100 newest) instead of `/releases/latest`, and
a monorepo package reads the third column of its `versions.txt` line. Either
way the highest version wins, so a final release still replaces its own
release candidates.

`./update.sh --version X` installs one release by name, older or newer, and
leaves the channel as it is. It is how a tester goes back from `2.0.0-rc1` to
`1.4.0`: `--stable` alone would not, as nothing stable is higher than the
candidate yet.
