# --- version order -------------------------------------------------------------
# new-package.sh inserts this ahead of the release lookup, in update.sh and in
# lib/update-check.sh. The monorepo release workflow and skill/bin/kit-lib.sh
# carry copies; test/run-tests.sh checks every copy against the same cases.
#
# A version is numbers joined by dots — 1.2.3, or 1.2.3.4 for a build tweak —
# optionally followed by a pre-release suffix: -alpha, -beta or -rc, each with
# an optional number (1.0.0-rc, 1.0.0-rc3). Missing parts count as 0, so
# 1.2.3 = 1.2.3.0 and 1.2.3 < 1.2.3.4 < 1.2.4. A pre-release ranks below its
# own final release: 1.0.0-alpha1 < 1.0.0-beta8 < 1.0.0-rc < 1.0.0-rc2 <
# 1.0.0-rc10 < 1.0.0. sort -V is not used: it puts 1.0.0-rc1 above 1.0.0.

# What a lookup accepts: any version on the pre-release channel, a version
# with no suffix on the stable one. Anything else in a tag is skipped.
VERSION_RE='^[0-9]+(\.[0-9]+)*(-(alpha|beta|rc)[0-9]*)?$'
STABLE_RE='^[0-9]+(\.[0-9]+)*$'

# version_gt <a> <b> — true when <b> is a strictly higher version than <a>.
# An empty <b> is never higher; anything is higher than an empty <a>.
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
