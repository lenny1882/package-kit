#!/usr/bin/env bash
# Update __PKG__ to its newest release, then re-run the installer.
#
# "Newest" is whatever the release lookup below reports. A draft is never
# offered, and a pre-release (1.3.0-rc2, 2.0.0-beta1) only on the pre-release
# channel, which --pre turns on for this install and --stable turns off. This
# downloads that release's __PKG__.tar.gz asset and extracts it over this
# directory, so it works the same whether you installed from a downloaded
# tarball or a git clone — no git required.
#
#   ./update.sh                  check, ask, upgrade, reinstall
#   ./update.sh --check          report what is available and stop
#   ./update.sh --yes            no prompts (the reinstall inherits this)
#   ./update.sh --pre            follow pre-releases from now on, then update
#   ./update.sh --stable         follow stable releases only from now on
#   ./update.sh --version 1.2.0  install exactly that release, older or newer;
#                                the channel is left as it is
#   ./update.sh --version 1.2.0 --reinstall
#                                install it even when 1.2.0 is what is
#                                installed: for a tag deleted and pushed again
#
# Any other options are passed straight through to install.sh, so
# `./update.sh --link` upgrades a symlinked development install.
#
# Needs `curl` and `tar`.

set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT="__PKG__"
GITHUB_SLUG="__SLUG__"
TARBALL_NAME="__PKG__.tar.gz"
CURL=(curl)

[ -f "$REPO/VERSION" ] || {
  printf '%s does not look like a %s install (no VERSION file).\n' "$REPO" "$PROJECT" >&2
  exit 1
}
CURRENT="$(head -1 "$REPO/VERSION" | tr -d '[:space:]')"

# The channel is kept beside lib/update-check.sh's state, which reads it too.
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/$PROJECT"

CHECK_ONLY=0; ASSUME_YES=0; PASSTHROUGH=(); SET_CHANNEL=""; WANT=""; REINSTALL=0
while [ $# -gt 0 ]; do
  case "$1" in
    --check)    CHECK_ONLY=1 ;;
    --yes|-y)   ASSUME_YES=1; PASSTHROUGH+=("$1") ;;
    --pre)      SET_CHANNEL=pre ;;
    --stable)   SET_CHANNEL=stable ;;
    --version)  WANT="${2:-}"; shift ;;
    --version=*) WANT="${1#--version=}" ;;
    --reinstall) REINSTALL=1 ;;
    -h|--help)  sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)          PASSTHROUGH+=("$1") ;;
  esac
  shift
done

say()  { printf '%s\n' "$*"; }
die()  { printf '%s\n' "$*" >&2; exit 1; }

confirm() {
  [ "$ASSUME_YES" -eq 1 ] && return 0
  local reply
  read -r -p "$1 [Y/n] " reply </dev/tty || return 1
  case "$reply" in [Nn]*) return 1 ;; *) return 0 ;; esac
}

__LOOKUP__

WANT="${WANT#v}"
[ "$REINSTALL" -eq 0 ] || [ -n "$WANT" ] || die "--reinstall needs --version: name the release to install again."
if [ -n "$WANT" ] && ! printf '%s' "$WANT" | grep -Eq "$VERSION_RE"; then
  die "--version $WANT is not a version: give one like 1.2.3, 1.2.3.4 or 1.3.0-rc2."
fi

if [ -n "$SET_CHANNEL" ]; then
  mkdir -p "$STATE"
  if [ "$SET_CHANNEL" = pre ]; then echo pre > "$STATE/channel"; else rm -f "$STATE/channel"; fi
  # What the last daily check found was found on the other channel.
  if [ -x "$REPO/lib/update-check.sh" ]; then "$REPO/lib/update-check.sh" clear >/dev/null 2>&1 || true; fi
fi
CHANNEL=stable
[ "$(head -1 "$STATE/channel" 2>/dev/null | tr -d '[:space:]')" = pre ] && CHANNEL=pre

say "== $PROJECT — installed v$CURRENT ($CHANNEL channel)"
[ "$SET_CHANNEL" = pre ]    && say "   now following pre-releases; ./update.sh --stable goes back"
[ "$SET_CHANNEL" = stable ] && say "   now following stable releases only"

if [ -n "$WANT" ]; then
  # A named version is installed whether it is older or newer: --version is
  # also how a pre-release is left for the stable release before it. The same
  # version again only with --reinstall: a tag can be deleted and pushed again
  # on a new commit, and its version string does not change.
  if [ "$WANT" = "$CURRENT" ] && [ "$REINSTALL" -eq 0 ]; then
    say "   v$WANT is already installed; --reinstall installs it again"
    exit 0
  fi
  latest="$WANT"
  release_for "$WANT"
  say
  say "   v$latest requested."
else
  say "   asking github.com/$GITHUB_SLUG for the newest release"
  release_lookup || die "$lookup_error"
  if ! version_gt "$CURRENT" "$latest"; then
    say "   already on the newest release (latest: v$latest)"
    exit 0
  fi
  say
  say "   v$latest is available."
fi
[ -n "$rel_url" ] && say "   release notes: $rel_url"
say

if [ "$CHECK_ONLY" -eq 1 ]; then
  say "   --check given; stopping here. Run without it to upgrade."
  exit 0
fi

if [ -n "$WANT" ]; then
  if [ "$latest" = "$CURRENT" ]; then q="   Install v$latest again?"; else q="   Install v$latest in place of v$CURRENT?"; fi
  confirm "$q" || { say "   Left alone."; exit 0; }
else
  confirm "   Update now?" || { say "   Left alone."; exit 0; }
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
asset_url="https://github.com/$GITHUB_SLUG/releases/download/$tag/$TARBALL_NAME"
say "   downloading $TARBALL_NAME (v$latest)"
curl -fsSL -o "$tmp/$TARBALL_NAME" "$asset_url" \
  || die "Could not download $asset_url${WANT:+ — is there a release v$WANT?}"

# pre_update and post_update come from the new release's manifest.sh, which
# can know every version before it; the installed one cannot know what comes
# next. Both get the current and the new version. They are skipped with
# --dry-run and when KIT_SKIP_MACHINE_HOOKS=1, as test harnesses set it.
mkdir -p "$tmp/new"
tar -xzf "$tmp/$TARBALL_NAME" -C "$tmp/new" --strip-components=1 \
  || die "Could not unpack $TARBALL_NAME"
[ -f "$tmp/new/manifest.sh" ] || die "$TARBALL_NAME has no manifest.sh"
export CLAUDE_DIR="${CLAUDE_DIR:-$HOME/.claude}"
# The arrays are reset for the manifest, which reads them; it is the new
# release's, so its path is only known here.
# shellcheck disable=SC1090,SC2034
manifest_has() { ( FILES=(); DIRS=(); STATE_DIRS=(); REGISTRATIONS=(); . "$1" >/dev/null 2>&1; declare -F "$2" >/dev/null ); }
# shellcheck disable=SC1090,SC2034
manifest_run() { local m=$1 h=$2; shift 2; ( FILES=(); DIRS=(); STATE_DIRS=(); REGISTRATIONS=(); . "$m"; "$h" "$@" ); }
run_hooks=1
case " ${PASSTHROUGH[*]-} " in *" --dry-run "*) run_hooks=0 ;; esac

if manifest_has "$tmp/new/manifest.sh" pre_update; then
  if [ "$run_hooks" -eq 0 ]; then say "   pre_update skipped (--dry-run)"
  elif [ "${KIT_SKIP_MACHINE_HOOKS:-0}" = 1 ]; then say "   pre_update skipped (KIT_SKIP_MACHINE_HOOKS=1)"
  elif manifest_run "$tmp/new/manifest.sh" pre_update "$CURRENT" "$latest"; then say "   pre_update ok"
  else die "pre_update in the new release's manifest.sh failed — nothing changed, still at v$CURRENT."; fi
fi

say "   extracting into $REPO"
if ! tar -xzf "$tmp/$TARBALL_NAME" -C "$REPO" --strip-components=1; then
  # pre_update may have stopped services, and install.sh will not run to put
  # them back, so install_failed is called here instead.
  if manifest_has "$tmp/new/manifest.sh" install_failed; then
    if [ "$run_hooks" -eq 0 ]; then say "   install_failed skipped (--dry-run)"
    elif [ "${KIT_SKIP_MACHINE_HOOKS:-0}" = 1 ]; then say "   install_failed skipped (KIT_SKIP_MACHINE_HOOKS=1)"
    elif manifest_run "$tmp/new/manifest.sh" install_failed reinstall "unpacking v$latest failed"; then say "   install_failed ok"
    else say "   install_failed in the new release's manifest.sh failed too"; fi
  fi
  die "Unpacking v$latest into $REPO failed — $REPO may be part old, part new. Re-run ./update.sh."
fi

# A file the installed release had and this one does not is deleted, so
# install.sh cannot copy it back into ~/.claude. Only paths the previous
# release's tarball listed are candidates: a skill's state/, a git checkout's
# own files and anything a package writes here itself are never touched. The
# list is kept in .release-files; an install without one, from a kit before
# 1.6.0 or a checkout never updated, deletes nothing and starts the list.
LC_ALL=C tar -tzf "$tmp/$TARBALL_NAME" \
  | sed -e 's|^\./||' -e 's|^[^/]*/||' -e '/\/$/d' -e '/^$/d' | LC_ALL=C sort -u > "$tmp/release-files"
if [ -f "$REPO/.release-files" ]; then
  while IFS= read -r f; do
    case "/$f/" in //*|*/../*|*/./*) continue ;; esac
    if [ -L "$REPO/$f" ] || [ -f "$REPO/$f" ]; then
      rm -f "$REPO/$f" && say "   removed $f (not in v$latest)"
      d=$(dirname "$f")
      while [ "$d" != . ] && rmdir "$REPO/$d" 2>/dev/null; do d=$(dirname "$d"); done
    fi
  done < <(LC_ALL=C sort -u "$REPO/.release-files" | LC_ALL=C comm -23 - "$tmp/release-files")
fi
cp "$tmp/release-files" "$REPO/.release-files"

say "   now at v$latest"
say
say "== Re-running the installer"
"$REPO/install.sh" "${PASSTHROUGH[@]+"${PASSTHROUGH[@]}"}" \
  || die "install.sh failed after updating to v$latest — post_update not run."

if manifest_has "$REPO/manifest.sh" post_update; then
  say
  say "== After updating"
  if [ "$run_hooks" -eq 0 ]; then say "   post_update skipped (--dry-run)"
  elif [ "${KIT_SKIP_MACHINE_HOOKS:-0}" = 1 ]; then say "   post_update skipped (KIT_SKIP_MACHINE_HOOKS=1)"
  elif manifest_run "$REPO/manifest.sh" post_update "$CURRENT" "$latest"; then say "   post_update ok"
  else die "post_update in manifest.sh failed — v$latest is installed, but the step after it is not done."; fi
fi
