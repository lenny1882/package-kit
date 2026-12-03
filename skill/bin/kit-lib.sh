# Shared by new-package.sh, new-monorepo.sh and upgrade-package.sh: reading and
# writing a package's .kit/ record. Sourced, not run. KIT must be set to the
# kit's skill directory. See reference/upgrade.md.

kit_version() { head -1 "$KIT/VERSION" | tr -d '[:space:]'; }

# A package path and its name under .kit/files/. .github/, .claude/ and
# .gitignore are stored as dot-github/, dot-claude/ and gitignore: Claude Code
# loads skills from nested .claude/skills/ directories, so a literal .claude/
# under .kit/ would load the release skill a second time.
kit_key() {
  case "$1" in
    .github/*) printf 'dot-github/%s\n' "${1#.github/}" ;;
    .claude/*) printf 'dot-claude/%s\n' "${1#.claude/}" ;;
    .gitignore) printf 'gitignore\n' ;;
    *) printf '%s\n' "$1" ;;
  esac
}
kit_path() {
  case "$1" in
    dot-github/*) printf '.github/%s\n' "${1#dot-github/}" ;;
    dot-claude/*) printf '.claude/%s\n' "${1#dot-claude/}" ;;
    gitignore) printf '.gitignore\n' ;;
    *) printf '%s\n' "$1" ;;
  esac
}

# kit_settings <dir> key=value... — writes <dir>/.kit/settings.
kit_settings() {
  local dir="$1"; shift
  mkdir -p "$dir/.kit"
  printf '%s\n' "$@" > "$dir/.kit/settings"
}

# kit_get <dir> <key> — one value from <dir>/.kit/settings. Read with grep, so
# opening a package's record never runs anything in it.
kit_get() {
  { grep -m1 "^$2=" "$1/.kit/settings" 2>/dev/null || true; } | cut -d= -f2-
}

# kit_record <dir> <path>... — copies each kit-owned file, as it now stands in
# <dir>, into <dir>/.kit/files/.
kit_record() {
  local dir="$1" p k; shift
  for p in "$@"; do
    k=$(kit_key "$p")
    mkdir -p "$(dirname "$dir/.kit/files/$k")"
    cp "$dir/$p" "$dir/.kit/files/$k"
  done
}

# True when $2 is a strictly higher version than $1, with a pre-release below
# its own final release (1.4.0-rc1 < 1.4.0). version_gt is a copy of
# template/lookup/version-gt.sh; test/run-tests.sh checks every copy.
kit_newer_than() { version_gt "$1" "$2"; }

version_gt() {
  local a=$1 b=$2 ac bc ap="" bp="" i x y al bl ar br an bn
  [ -n "$b" ] || return 1
  [ -n "$a" ] || return 0
  ac=${a%%-*}; bc=${b%%-*}
  [ "$a" = "$ac" ] || ap=${a#*-}
  [ "$b" = "$bc" ] || bp=${b#*-}
  local IFS=.
  # shellcheck disable=SC2206
  local -a as=($ac) bs=($bc)
  i=0
  while [ "$i" -lt "${#as[@]}" ] || [ "$i" -lt "${#bs[@]}" ]; do
    x=${as[i]:-0}; y=${bs[i]:-0}
    x=${x//[!0-9]/}; y=${y//[!0-9]/}
    x=$((10#${x:-0})); y=$((10#${y:-0}))
    [ "$y" -gt "$x" ] && return 0
    [ "$y" -lt "$x" ] && return 1
    i=$((i + 1))
  done
  [ "$ap" = "$bp" ] && return 1
  [ -n "$bp" ] || return 0   # b is the final release a was a pre-release of
  [ -n "$ap" ] || return 1
  al=${ap%%[0-9]*}; bl=${bp%%[0-9]*}
  case $al in alpha) ar=1 ;; beta) ar=2 ;; rc) ar=3 ;; *) ar=0 ;; esac
  case $bl in alpha) br=1 ;; beta) br=2 ;; rc) br=3 ;; *) br=0 ;; esac
  [ "$br" -eq "$ar" ] || { [ "$br" -gt "$ar" ]; return; }
  [ "$bl" = "$al" ] || { [[ $bl > $al ]]; return; }
  an=${ap#"$al"}; bn=${bp#"$bl"}
  an=${an//[!0-9]/}; bn=${bn//[!0-9]/}
  [ "$((10#${bn:-0}))" -gt "$((10#${an:-0}))" ]
}
