#!/usr/bin/env bash
# Tests for claude-package-kit. Scaffolds one package of each kind in a temp
# directory and checks what comes out actually works. Nothing outside the temp
# directory is touched.
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NEW="$REPO/skill/bin/new-package.sh"
NEWMONO="$REPO/skill/bin/new-monorepo.sh"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"
export KIT_SKIP_MACHINE_HOOKS=1   # pre_install and post_install change the real machine, not $HOME

REPO_SNAPSHOT=$(find "$REPO" -path "$REPO/.git" -prune -o -print | sort)
pass=0; fail=0
ok(){ printf '  ok    %s\n' "$1"; pass=$((pass+1)); }
no(){ printf '  FAIL  %s\n    %s\n' "$1" "$2"; fail=$((fail+1)); }

echo "sanity"
bash -n "$NEW" && ok "scaffolder parses" || no "scaffolder parses" "syntax error"
bash -n "$NEWMONO" && ok "monorepo scaffolder parses" || no "monorepo scaffolder parses" "syntax error"
for f in "$REPO"/*.sh; do
  bash -n "$f" && ok "$(basename "$f") parses" || no "$(basename "$f") parses" "syntax error"
done
grep -q '^name: claude-package-kit' "$REPO/skill/SKILL.md" \
  && ok "SKILL.md has frontmatter" || no "SKILL.md has frontmatter" "missing name:"

echo "bad input is refused"
"$NEW" --kind hook --dir "$TMP" >/dev/null 2>&1 \
  && no "--name is required" "accepted it" || ok "--name is required"
"$NEW" --name Bad_Name --kind hook --dir "$TMP" >/dev/null 2>&1 \
  && no "rejects non-kebab-case names" "accepted it" || ok "rejects non-kebab-case names"
"$NEW" --name gsd-thing --kind hook --dir "$TMP" >"$TMP/o" 2>&1 \
  && no "rejects names containing gsd-" "accepted it" || ok "rejects names containing gsd-"
grep -q "session-start migration" "$TMP/o" \
  && ok "and says why" || no "and says why" "no explanation given"
"$NEW" --name thing --kind widget --dir "$TMP" >/dev/null 2>&1 \
  && no "rejects an unknown kind" "accepted it" || ok "rejects an unknown kind"

echo "scaffolding"
for kind in hook skill command mod; do
  out="$TMP/test-$kind"
  "$NEW" --name "test-$kind" --kind "$kind" --dir "$TMP" >/dev/null 2>&1
  [ -d "$out" ] && ok "$kind: created" || { no "$kind: created" "nothing there"; continue; }

  # Nothing may survive with a placeholder still in it.
  if grep -rl '__PKG__\|__SLUG__\|__PAYLOAD__' "$out" >/dev/null 2>&1; then
    no "$kind: all placeholders substituted" "$(grep -rl '__PKG__\|__SLUG__\|__PAYLOAD__' "$out" | head -3 | tr '\n' ' ')"
  else ok "$kind: all placeholders substituted"; fi

  bad=0
  for f in "$out"/*.sh "$out"/test/*.sh "$out"/lib/*.sh "$out"/hooks/*.sh; do
    [ -f "$f" ] || continue; bash -n "$f" 2>/dev/null || bad=1
  done
  [ "$bad" = 0 ] && ok "$kind: everything generated parses" || no "$kind: everything generated parses" "syntax error"

  for f in install.sh uninstall.sh README.md VERSION manifest.sh test/run-tests.sh test/installer-tests.sh .gitignore; do
    [ -e "$out/$f" ] || { no "$kind: has $f" "missing"; bad=1; }
  done
  [ "$bad" = 0 ] && ok "$kind: has the standard files" || true
  [ -x "$out/install.sh" ] && ok "$kind: install.sh is executable" || no "$kind: install.sh is executable" "not +x"
  # The sandbox drops bookkeeping into .claude/, so .gitignore excludes it —
  # but .claude/skills/ is where the release skill lives and must survive that.
  grep -q '^\.claude/\*$' "$out/.gitignore" && grep -q '^!\.claude/skills/$' "$out/.gitignore" \
    && ok "$kind: ignores sandbox noise but keeps .claude/skills" \
    || no "$kind: ignores sandbox noise but keeps .claude/skills" "$(cat "$out/.gitignore")"
done

echo "the bin starter"
# Its usage text has a heading that is just USAGE, which once closed a
# <<USAGE heredoc early: --help printed two lines and ran the rest as shell.
cmd="$TMP/test-command/bin/test-command"
"$cmd" --help >"$TMP/o" 2>&1; rc=$?
[ "$rc" = 0 ] && grep -q '^COMMANDS' "$TMP/o" && ! grep -q 'No such file' "$TMP/o" \
  && ok "--help prints the whole usage" || no "--help prints the whole usage" "exit $rc: $(cat "$TMP/o")"
"$cmd" no-such-command >"$TMP/o" 2>&1; rc=$?
[ "$rc" = 2 ] && grep -q 'unknown command: no-such-command' "$TMP/o" \
  && ok "an unknown command exits 2" || no "an unknown command exits 2" "exit $rc: $(cat "$TMP/o")"

echo "release machinery"
out="$TMP/test-hook"
for f in update.sh lib/update-check.sh .github/workflows/release.yml .claude/skills/release/SKILL.md; do
  [ -f "$out/$f" ] && ok "carries $f" || no "carries $f" "missing"
done
grep -q 'GITHUB_SLUG="lenny1882/test-hook"' "$out/update.sh" \
  && ok "update.sh points at the right repo" || no "update.sh points at the right repo" "$(grep GITHUB_SLUG "$out/update.sh")"
grep -q -- '-- hooks lib manifest.sh' "$out/.github/workflows/release.yml" \
  && ok "the tarball payload matches the kind" || no "the tarball payload matches the kind" "$(grep 'TAG" --' "$out/.github/workflows/release.yml")"
# install.sh sources manifest.sh, so a tarball built without it cannot install
# at all — and nothing in a git checkout ever shows that up.
grep -q -- 'manifest.sh install.sh uninstall.sh update.sh VERSION README.md' "$out/.github/workflows/release.yml" \
  && ok "the tarball carries what the installer reads" || no "the tarball carries what the installer reads" "$(grep 'TAG" --' "$out/.github/workflows/release.yml")"
# The scaffolder's own release tarball once left lib/ out for skill packages,
# so a tarball install had no update check while hook and command installs did.
grep -q -- '-- skill lib manifest.sh' "$TMP/test-skill/.github/workflows/release.yml" \
  && ok "a skill's tarball carries lib/ too" || no "a skill's tarball carries lib/ too" "$(grep 'TAG" --' "$TMP/test-skill/.github/workflows/release.yml")"

grep -q -- '-- plugin lib manifest.sh' "$TMP/test-mod/.github/workflows/release.yml" \
  && ok "a mod's tarball carries plugin/ and lib/" || no "a mod's tarball carries plugin/ and lib/" "$(grep 'TAG" --' "$TMP/test-mod/.github/workflows/release.yml")"

echo "the release lookup"
# update.sh and lib/update-check.sh get their lookup inserted by the
# scaffolder. A standalone package gets /releases/latest and nothing else.
for f in update.sh lib/update-check.sh; do
  bash -n "$out/$f" && ok "$f parses" || no "$f parses" "syntax error"
  grep -q '__LOOKUP__' "$out/$f" \
    && no "$f has its lookup inserted" "marker left in" || ok "$f has its lookup inserted"
  grep -q 'releases/latest' "$out/$f" && ! grep -q 'versions.txt' "$out/$f" \
    && ok "$f asks /releases/latest only" || no "$f asks /releases/latest only" "$(grep -n 'releases/latest\|versions.txt' "$out/$f")"
done
bash -n "$REPO/skill/template/lookup/versions-txt.sh" \
  && ok "the monorepo lookup parses" || no "the monorepo lookup parses" "syntax error"
# A stub curl stands in for the GitHub API, so this runs without network.
mkdir -p "$TMP/stub"
printf '#!/bin/sh\nprintf %s\n' "'{\"tag_name\":\"v9.9.9\",\"html_url\":\"https://example.invalid/r\"}\n200'" > "$TMP/stub/curl"
chmod +x "$TMP/stub/curl"
PATH="$TMP/stub:$PATH" "$out/update.sh" --check >"$TMP/o" 2>&1
grep -q "v9.9.9 is available" "$TMP/o" \
  && ok "update.sh reports a newer release" || no "update.sh reports a newer release" "$(tail -3 "$TMP/o")"
export XDG_STATE_HOME="$TMP/state"
"$out/lib/update-check.sh" record-install 0.1.0 "$out"
PATH="$TMP/stub:$PATH" "$out/lib/update-check.sh" check --force
"$out/lib/update-check.sh" status >"$TMP/o"
grep -q 'available: *9.9.9' "$TMP/o" \
  && ok "update-check.sh records it" || no "update-check.sh records it" "$(cat "$TMP/o")"
echo "update_available"
# check runs it once per newly found release, from the recorded repo's
# manifest.sh, with the installed version, the new one and the release URL.
cp "$out/manifest.sh" "$TMP/manifest.ua"
cat >> "$out/manifest.sh" <<'EOF'
update_available() { echo "$1 $2 $3" >> "$UA_OUT"; echo "said something"; return "${UA_RC:-0}"; }
EOF
UAL="$TMP/state/test-hook/update_available.log"; export UA_OUT="$TMP/ua-ran"
rm -f "$UA_OUT"; "$out/lib/update-check.sh" clear
KIT_SKIP_MACHINE_HOOKS=0 PATH="$TMP/stub:$PATH" "$out/lib/update-check.sh" check --force
[ "$(cat "$UA_OUT" 2>/dev/null)" = "0.1.0 9.9.9 https://example.invalid/r" ] \
  && ok "update_available runs when check finds a newer release" \
  || no "update_available runs when check finds a newer release" "$(cat "$UA_OUT" "$UAL" 2>&1)"
grep -q 'said something' "$UAL" && grep -q 'update_available ok' "$UAL" \
  && ok "its output goes to update_available.log" || no "its output goes to update_available.log" "$(cat "$UAL" 2>&1)"
KIT_SKIP_MACHINE_HOOKS=0 PATH="$TMP/stub:$PATH" "$out/lib/update-check.sh" check --force
[ "$(wc -l < "$UA_OUT")" -eq 1 ] \
  && ok "it does not run again for the same release" || no "it does not run again for the same release" "$(cat "$UA_OUT")"
rm -f "$UA_OUT"; "$out/lib/update-check.sh" clear
PATH="$TMP/stub:$PATH" "$out/lib/update-check.sh" check --force
[ ! -e "$UA_OUT" ] \
  && ok "KIT_SKIP_MACHINE_HOOKS=1 skips it" || no "KIT_SKIP_MACHINE_HOOKS=1 skips it" "ran"
"$out/lib/update-check.sh" clear
KIT_SKIP_MACHINE_HOOKS=0 UA_RC=3 PATH="$TMP/stub:$PATH" "$out/lib/update-check.sh" check --force \
  && grep -q 'update_available failed (status 3)' "$UAL" \
  && ok "a failing update_available is logged and check still exits 0" \
  || no "a failing update_available is logged and check still exits 0" "$(tail -3 "$UAL" 2>&1)"
rm -f "$UA_OUT"; "$out/lib/update-check.sh" clear
"$out/lib/update-check.sh" record-install 9.9.9 "$out"
KIT_SKIP_MACHINE_HOOKS=0 PATH="$TMP/stub:$PATH" "$out/lib/update-check.sh" check --force
[ ! -e "$UA_OUT" ] \
  && ok "it does not run when the release is what is installed" || no "it does not run when the release is what is installed" "ran"
"$out/lib/update-check.sh" record-install 0.1.0 "$out"
rm -f "$UA_OUT"; cp "$TMP/manifest.ua" "$out/manifest.sh"

echo "claude_updated"
# claude-check records Claude Code's version the first time and runs
# claude_updated, with the old and new versions, each time it changes.
cat >> "$out/manifest.sh" <<'EOF'
claude_updated() { echo "$1 $2" >> "$UA_OUT"; return "${CU_RC:-0}"; }
EOF
mkdir -p "$TMP/cl-stub"
printf '#!/bin/sh\necho "$CL_VER (Claude Code)"\n' > "$TMP/cl-stub/claude"; chmod +x "$TMP/cl-stub/claude"
CUL="$TMP/state/test-hook/claude_updated.log"; CVF="$TMP/state/test-hook/claude-version"
rm -f "$UA_OUT" "$CVF"
cc(){ PATH="$TMP/cl-stub:$PATH" CL_VER="$1" KIT_SKIP_MACHINE_HOOKS="${2:-0}" "$out/lib/update-check.sh" claude-check; }
cc 2.0.0
[ "$(cat "$CVF" 2>/dev/null)" = 2.0.0 ] && [ ! -e "$UA_OUT" ] \
  && ok "the first claude-check records the version and runs nothing" \
  || no "the first claude-check records the version and runs nothing" "$(cat "$CVF" "$UA_OUT" 2>&1)"
cc 2.0.0
[ ! -e "$UA_OUT" ] && ok "the same version runs nothing" || no "the same version runs nothing" "$(cat "$UA_OUT")"
cc 2.1.0
[ "$(cat "$UA_OUT" 2>/dev/null)" = "2.0.0 2.1.0" ] && grep -q 'claude_updated ok' "$CUL" \
  && ok "a new version runs claude_updated with old and new, logged" \
  || no "a new version runs claude_updated with old and new, logged" "$(cat "$UA_OUT" "$CUL" 2>&1)"
rm -f "$UA_OUT"
cc 2.2.0 1
[ ! -e "$UA_OUT" ] && ok "KIT_SKIP_MACHINE_HOOKS=1 skips claude_updated" || no "KIT_SKIP_MACHINE_HOOKS=1 skips claude_updated" "ran"
CU_RC=3 cc 2.3.0 && grep -q 'claude_updated failed (status 3)' "$CUL" \
  && ok "a failing claude_updated is logged and claude-check still exits 0" \
  || no "a failing claude_updated is logged and claude-check still exits 0" "$(tail -2 "$CUL" 2>&1)"
rm -f "$UA_OUT" "$CVF"; cp "$TMP/manifest.ua" "$out/manifest.sh"

printf '#!/bin/sh\nprintf %s\n' "'{}\n404'" > "$TMP/stub/curl"
PATH="$TMP/stub:$PATH" "$out/update.sh" --check >"$TMP/o" 2>&1 \
  && no "update.sh stops when there is no release" "exited 0" \
  || { grep -q "no releases yet" "$TMP/o" && ok "update.sh stops when there is no release" \
       || no "update.sh stops when there is no release" "$(tail -2 "$TMP/o")"; }

echo "version order"
# Every copy of version_gt must agree on one ordering, low to high. A test of
# the order, not of sort -V, which puts 1.0.0-rc1 above 1.0.0.
ORDER="0.9.9 1.0.0-alpha 1.0.0-alpha1 1.0.0-alpha2 1.0.0-beta8 1.0.0-rc 1.0.0-rc1 1.0.0-rc2 1.0.0-rc10 1.0.0 1.0.0.1 1.0.1 1.2 1.2.1 1.10.0 2.0.0-rc1 2.0.0"
# check_order <name> <file defining version_gt>
check_order(){
  local wrong
  wrong=$(bash -c '
    . "$1" >/dev/null 2>&1 || true
    declare -F version_gt >/dev/null || { echo "no version_gt in $1"; exit; }
    set -- $2; vs=("$@"); n=${#vs[@]}
    for ((i = 0; i < n; i++)); do for ((j = 0; j < n; j++)); do
      if version_gt "${vs[i]}" "${vs[j]}"; then r=1; else r=0; fi
      [ "$r" = "$(( j > i ))" ] || echo "${vs[i]} -> ${vs[j]} gave $r"
    done; done
    version_gt 1.2.3 1.2.3.0 && echo "1.2.3 -> 1.2.3.0 is not higher"
    version_gt "" 1.0.0 || echo "anything beats nothing"
    version_gt 1.0.0 "" && echo "nothing beats nothing"
  ' _ "$2" "$ORDER" | head -3)
  [ -z "$wrong" ] && ok "$1 orders versions" || no "$1 orders versions" "$wrong"
}
check_order "template/lookup/version-gt.sh" "$REPO/skill/template/lookup/version-gt.sh"
check_order "bin/kit-lib.sh" "$REPO/skill/bin/kit-lib.sh"
sed -n '/^version_gt() {$/,/^}$/p' "$out/update.sh" > "$TMP/vg-update.sh"
check_order "a generated update.sh" "$TMP/vg-update.sh"
sed -n '/^version_gt() {$/,/^}$/p' "$out/lib/update-check.sh" > "$TMP/vg-uc.sh"
check_order "a generated lib/update-check.sh" "$TMP/vg-uc.sh"
grep -n '^[^#]*sort -V' "$out/update.sh" "$out/lib/update-check.sh" "$REPO/skill/bin/kit-lib.sh" \
  "$REPO/skill/template/monorepo/dot-github/workflows/release.yml" >"$TMP/o" \
  && no "nothing compares versions with sort -V" "$(head -3 "$TMP/o")" || ok "nothing compares versions with sort -V"

echo "the standalone release workflow's tag check"
step_of(){ awk -v want="$2" '
  /^      - / { name = ""; inrun = 0 }
  /^      - name: / { name = substr($0, index($0, ": ") + 2); next }
  name == want && /^        run: \|/ { inrun = 1; next }
  inrun { if ($0 ~ /^          / || $0 == "") print substr($0, 11); else inrun = 0 }
' "$1"; }
step_of "$out/.github/workflows/release.yml" "Check the tag is a version" > "$TMP/wf-tag.sh"
[ -s "$TMP/wf-tag.sh" ] && ok "the step is found" || no "the step is found" "empty"
bad=""
for t in v1.2.3 v1.2.3.4 v0.2.0-rc3 v3.0.0-rc v1.0.0-alpha1 v2.3.4-beta8; do
  TAG=$t bash -e "$TMP/wf-tag.sh" >/dev/null 2>&1 || bad="$bad $t"
done
[ -z "$bad" ] && ok "accepts X.Y.Z, X.Y.Z.W and -alpha/-beta/-rc suffixes" || no "accepts X.Y.Z, X.Y.Z.W and -alpha/-beta/-rc suffixes" "refused:$bad"
bad=""
for t in v1.2 v1.2.3.4.5 v1.2.3-foo v1.2.3-rc1-x 1.2.3 vx.y.z; do
  TAG=$t bash -e "$TMP/wf-tag.sh" >/dev/null 2>&1 && bad="$bad $t"
done
[ -z "$bad" ] && ok "refuses any other tag" || no "refuses any other tag" "accepted:$bad"

echo "release channels"
# A stub GitHub: /releases/latest answers v1.5.0 (or $STUB_LATEST); the
# /releases list carries pre-releases too, newest first, and a tag that is not
# a version. Each call's URL is logged, so a test can see what was asked.
mkdir -p "$TMP/ch-stub"
cat > "$TMP/ch-stub/curl" <<STUB
#!/bin/sh
for a; do url=\$a; done
echo "\$url" >> "$TMP/ch-calls"
case "\$url" in
  *'/releases?per_page='*)
    printf '%s\n200' '[{"tag_name":"v2.0.0-rc2","html_url":"x","author":{"html_url":"y"}},{"tag_name":"nightly"},{"tag_name":"v2.0.0-rc10"},{"tag_name":"v1.5.0"}]' ;;
  *) printf '%s\n200' "{\"tag_name\":\"v\${STUB_LATEST:-1.5.0}\",\"html_url\":\"https://example.invalid/latest\"}" ;;
esac
STUB
chmod +x "$TMP/ch-stub/curl"
CH="$XDG_STATE_HOME/test-hook/channel"
echo 1.0.0 > "$out/VERSION"; rm -f "$CH"
chk(){ PATH="$TMP/ch-stub:$PATH" "$out/update.sh" --check "$@" >"$TMP/o" 2>&1; }
chk; grep -q "v1.5.0 is available" "$TMP/o" && grep -q "(stable channel)" "$TMP/o" \
  && ok "the stable channel offers the newest stable release" || no "the stable channel offers the newest stable release" "$(tail -3 "$TMP/o")"
"$out/lib/update-check.sh" record-install 1.0.0 "$out"
PATH="$TMP/ch-stub:$PATH" "$out/lib/update-check.sh" check --force
chk --pre
grep -q "v2.0.0-rc10 is available" "$TMP/o" && grep -q 'releases/tag/v2.0.0-rc10' "$TMP/o" \
  && ok "--pre offers the highest version, pre-releases included" || no "--pre offers the highest version, pre-releases included" "$(tail -4 "$TMP/o")"
[ "$(cat "$CH" 2>/dev/null)" = pre ] && ok "--pre records the channel" || no "--pre records the channel" "$(cat "$CH" 2>&1)"
[ ! -s "$XDG_STATE_HOME/test-hook/available" ] \
  && ok "--pre clears what the last check found" || no "--pre clears what the last check found" "$(cat "$XDG_STATE_HOME/test-hook/available")"
chk; grep -q "v2.0.0-rc10 is available" "$TMP/o" && grep -q "(pre channel)" "$TMP/o" \
  && ok "and keeps to it on the next run" || no "and keeps to it on the next run" "$(tail -3 "$TMP/o")"
PATH="$TMP/ch-stub:$PATH" "$out/lib/update-check.sh" check --force
"$out/lib/update-check.sh" status >"$TMP/o"
grep -q 'channel: *pre' "$TMP/o" && grep -q 'available: *2.0.0-rc10' "$TMP/o" \
  && ok "update-check.sh follows the channel" || no "update-check.sh follows the channel" "$(cat "$TMP/o")"
[ "$("$out/lib/update-check.sh" badge)" = "⬆ v2.0.0-rc10" ] \
  && ok "and its badge shows the pre-release" || no "and its badge shows the pre-release" "$("$out/lib/update-check.sh" badge)"
chk --stable; grep -q "v1.5.0 is available" "$TMP/o" && [ ! -e "$CH" ] \
  && ok "--stable goes back to stable releases" || no "--stable goes back to stable releases" "$(tail -3 "$TMP/o"; ls "$CH" 2>&1)"
[ -z "$("$out/lib/update-check.sh" badge)" ] \
  && ok "and clears the pre-release the badge showed" || no "and clears the pre-release the badge showed" "$("$out/lib/update-check.sh" badge)"
echo 2.0.0-rc2 > "$out/VERSION"
STUB_LATEST=2.0.0 chk; grep -q "v2.0.0 is available" "$TMP/o" \
  && ok "a release candidate is offered its final release" || no "a release candidate is offered its final release" "$(tail -3 "$TMP/o")"
"$out/lib/update-check.sh" record-install 2.0.0-rc2 "$out"
STUB_LATEST=2.0.0 PATH="$TMP/ch-stub:$PATH" "$out/lib/update-check.sh" check --force
[ "$("$out/lib/update-check.sh" badge)" = "⬆ v2.0.0" ] \
  && ok "and so is update-check.sh" || no "and so is update-check.sh" "badge: $("$out/lib/update-check.sh" badge)"
chk; grep -q "already on the newest release" "$TMP/o" \
  && ok "a stable release below the candidate is not offered" || no "a stable release below the candidate is not offered" "$(tail -3 "$TMP/o")"
chk --version v1.5.0; grep -q "v1.5.0 requested" "$TMP/o" && grep -q 'releases/tag/v1.5.0' "$TMP/o" \
  && ok "--version names one release, older ones included" || no "--version names one release, older ones included" "$(tail -3 "$TMP/o")"
: > "$TMP/ch-calls"; chk --version=1.4.0.2
grep -q "v1.4.0.2 requested" "$TMP/o" && [ ! -s "$TMP/ch-calls" ] \
  && ok "--version=X works too, without asking for the newest" || no "--version=X works too, without asking for the newest" "$(tail -2 "$TMP/o"; cat "$TMP/ch-calls")"
chk --version 2.0.0-rc2; grep -q "already installed" "$TMP/o" \
  && ok "--version of what is installed does nothing" || no "--version of what is installed does nothing" "$(tail -2 "$TMP/o")"
chk --version 2.0.0-rc2 --reinstall; grep -q "v2.0.0-rc2 requested" "$TMP/o" && ! grep -q "already installed" "$TMP/o" \
  && ok "--reinstall installs the installed version again" || no "--reinstall installs the installed version again" "$(tail -2 "$TMP/o")"
chk --reinstall && no "--reinstall needs --version" "exited 0" \
  || { grep -q "needs --version" "$TMP/o" && ok "--reinstall needs --version" || no "--reinstall needs --version" "$(tail -2 "$TMP/o")"; }
chk --version 1.2.3-foo && no "--version refuses what is not a version" "exited 0" \
  || { grep -q "is not a version" "$TMP/o" && ok "--version refuses what is not a version" || no "--version refuses what is not a version" "$(tail -2 "$TMP/o")"; }
printf '#!/bin/sh\nprintf %s\n' "'[]\n200'" > "$TMP/stub/curl"
PATH="$TMP/stub:$PATH" "$out/update.sh" --check --pre >"$TMP/o" 2>&1 \
  && no "the pre-release channel stops when there is no release" "exited 0" \
  || { grep -q "no releases yet" "$TMP/o" && ok "the pre-release channel stops when there is no release" \
       || no "the pre-release channel stops when there is no release" "$(tail -2 "$TMP/o")"; }
rm -f "$CH"; echo 0.1.0 > "$out/VERSION"; "$out/lib/update-check.sh" clear
unset XDG_STATE_HOME

"$NEW" --name test-bare --kind hook --dir "$TMP" --no-release >/dev/null 2>&1
[ ! -e "$TMP/test-bare/update.sh" ] && ok "--no-release leaves the release machinery out" || no "--no-release leaves the release machinery out" "update.sh present"

echo "monorepo root"
"$NEWMONO" --dir "$TMP" >/dev/null 2>&1 \
  && no "--name is required" "accepted it" || ok "--name is required"
"$NEWMONO" --name Bad_Name --dir "$TMP" >/dev/null 2>&1 \
  && no "rejects non-kebab-case names" "accepted it" || ok "rejects non-kebab-case names"
"$NEWMONO" --name test-mono --dir "$TMP" >"$TMP/o" 2>&1 \
  && ok "scaffolds a monorepo root" || no "scaffolds a monorepo root" "$(tail -3 "$TMP/o")"
M="$TMP/test-mono"
for f in README.md test/run-tests.sh .gitignore .github/workflows/release.yml .claude/skills/release/SKILL.md; do
  [ -f "$M/$f" ] && ok "carries $f" || no "carries $f" "missing"
done
[ -d "$M/packages" ] && [ -z "$(ls -A "$M/packages")" ] \
  && ok "packages/ exists and is empty" || no "packages/ exists and is empty" "$(ls -A "$M/packages" 2>&1)"
[ ! -e "$M/install.sh" ] && ok "has no root installer" || no "has no root installer" "install.sh present"
grep -rq '__[A-Z]*__' "$M" \
  && no "no placeholder left unfilled" "$(grep -rn '__[A-Z]*__' "$M" | head -3)" || ok "no placeholder left unfilled"
grep -q 'raw.githubusercontent.com/lenny1882/test-mono/versions/versions.txt' "$M/README.md" \
  && ok "the README installs through versions.txt" || no "the README installs through versions.txt" "$(grep -n versions.txt "$M/README.md")"
grep -q -- '--monorepo' "$TMP/o" \
  && ok "says how to add a package" || no "says how to add a package" "$(tail -4 "$TMP/o")"
"$M/test/run-tests.sh" >"$TMP/o" 2>&1 \
  && ok "its test runner passes with no packages" || no "its test runner passes with no packages" "$(tail -2 "$TMP/o")"
"$NEWMONO" --name test-mono --dir "$TMP" >/dev/null 2>&1 \
  && no "refuses an existing directory" "overwrote it" || ok "refuses an existing directory"
"$NEWMONO" --name test-mono-bare --dir "$TMP" --no-release >/dev/null 2>&1
[ ! -e "$TMP/test-mono-bare/.github" ] && [ ! -e "$TMP/test-mono-bare/.claude" ] \
  && ok "--no-release leaves the release machinery out" || no "--no-release leaves the release machinery out" "present"
"$NEWMONO" --name test-mono-slug --dir "$TMP" --slug someone/elsewhere >/dev/null 2>&1
grep -q 'someone/elsewhere' "$TMP/test-mono-slug/README.md" \
  && ok "--slug reaches the README" || no "--slug reaches the README" "not there"

echo "a package inside a monorepo"
"$NEW" --name mono-hook --kind hook --monorepo "$M" >"$TMP/o" 2>&1 \
  && ok "scaffolds into packages/" || no "scaffolds into packages/" "$(tail -3 "$TMP/o")"
P="$M/packages/mono-hook"
missing=""
for f in install.sh uninstall.sh update.sh lib/update-check.sh manifest.sh VERSION README.md PAYLOAD test/run-tests.sh test/installer-tests.sh hooks/mono-hook.sh; do
  [ -f "$P/$f" ] || missing="$missing $f"
done
[ -z "$missing" ] && ok "carries every package file" || no "carries every package file" "missing:$missing"
[ ! -e "$P/.github" ] && [ ! -e "$P/.claude" ] && [ ! -e "$P/.gitignore" ] \
  && ok "leaves .github, .claude and .gitignore to the root" || no "leaves .github, .claude and .gitignore to the root" "$(ls -A "$P")"
grep -q 'GITHUB_SLUG="lenny1882/test-mono"' "$P/update.sh" \
  && ok "takes the slug from the root" || no "takes the slug from the root" "$(grep GITHUB_SLUG "$P/update.sh")"
for f in update.sh lib/update-check.sh; do
  bash -n "$P/$f" && ok "$f parses" || no "$f parses" "syntax error"
  grep -q 'versions/versions.txt' "$P/$f" && ! grep -q 'api.github.com' "$P/$f" \
    && ok "$f reads versions.txt only" || no "$f reads versions.txt only" "$(grep -n 'versions.txt\|api.github.com' "$P/$f")"
done
[ "$(cat "$P/PAYLOAD")" = "hooks lib manifest.sh install.sh uninstall.sh update.sh VERSION README.md" ] \
  && ok "PAYLOAD lists what a hook tarball carries" || no "PAYLOAD lists what a hook tarball carries" "$(cat "$P/PAYLOAD")"
grep -q 'packages/mono-hook/' "$M/README.md" \
  && ok "adds its row to the root README" || no "adds its row to the root README" "no row"
grep -q 'versions/versions.txt' "$P/README.md" && ! grep -q 'releases/latest' "$P/README.md" \
  && ok "its README installs through versions.txt" || no "its README installs through versions.txt" "$(grep -n 'versions.txt\|releases/latest' "$P/README.md")"
grep -rq '__[A-Z]*__' "$P" \
  && no "no placeholder left unfilled" "$(grep -rn '__[A-Z]*__' "$P" | head -3)" || ok "no placeholder left unfilled"
# update.sh against a local versions.txt: its own line counts, a sibling's does not.
printf 'another-pkg 9.0.0\nmono-hook 0.2.0\n' > "$TMP/versions.txt"
VERSIONS_URL="file://$TMP/versions.txt" "$P/update.sh" --check >"$TMP/o" 2>&1
grep -q "v0.2.0 is available" "$TMP/o" && grep -q 'releases/tag/mono-hook-v0.2.0' "$TMP/o" \
  && ok "update.sh finds its own line in versions.txt" || no "update.sh finds its own line in versions.txt" "$(tail -3 "$TMP/o")"
printf 'another-pkg 9.0.0\n' > "$TMP/versions.txt"
VERSIONS_URL="file://$TMP/versions.txt" "$P/update.sh" --check >"$TMP/o" 2>&1 \
  && no "update.sh stops when versions.txt has no line for it" "exited 0" \
  || { grep -q "lists no release of mono-hook" "$TMP/o" && ok "update.sh stops when versions.txt has no line for it" \
       || no "update.sh stops when versions.txt has no line for it" "$(tail -2 "$TMP/o")"; }
# The pre-release column: the stable channel reads column 2, --pre the higher
# of 2 and 3. A package with only pre-releases has "-" in column 2.
export XDG_STATE_HOME="$TMP/mono-state"
printf 'another-pkg 9.0.0 9.1.0-rc1\nmono-hook 0.2.0 0.3.0-rc1\n' > "$TMP/versions.txt"
VERSIONS_URL="file://$TMP/versions.txt" "$P/update.sh" --check >"$TMP/o" 2>&1
grep -q "v0.2.0 is available" "$TMP/o" \
  && ok "the stable channel ignores the pre-release column" || no "the stable channel ignores the pre-release column" "$(tail -3 "$TMP/o")"
VERSIONS_URL="file://$TMP/versions.txt" "$P/update.sh" --check --pre >"$TMP/o" 2>&1
grep -q "v0.3.0-rc1 is available" "$TMP/o" && grep -q 'releases/tag/mono-hook-v0.3.0-rc1' "$TMP/o" \
  && ok "--pre reads the pre-release column" || no "--pre reads the pre-release column" "$(tail -3 "$TMP/o")"
printf 'mono-hook - 0.2.0-rc2\n' > "$TMP/versions.txt"
VERSIONS_URL="file://$TMP/versions.txt" "$P/update.sh" --check --stable >"$TMP/o" 2>&1 \
  && no "with only a pre-release, the stable channel finds nothing" "exited 0" \
  || { grep -q "lists no release of mono-hook" "$TMP/o" && ok "with only a pre-release, the stable channel finds nothing" \
       || no "with only a pre-release, the stable channel finds nothing" "$(tail -2 "$TMP/o")"; }
VERSIONS_URL="file://$TMP/versions.txt" "$P/update.sh" --check --pre >"$TMP/o" 2>&1
grep -q "v0.2.0-rc2 is available" "$TMP/o" \
  && ok "and the pre-release channel finds it" || no "and the pre-release channel finds it" "$(tail -3 "$TMP/o")"
VERSIONS_URL="file://$TMP/versions.txt" "$P/update.sh" --check --version 0.0.9 >"$TMP/o" 2>&1
grep -q 'releases/tag/mono-hook-v0.0.9' "$TMP/o" \
  && ok "--version names the package's own tag" || no "--version names the package's own tag" "$(tail -3 "$TMP/o")"
unset XDG_STATE_HOME
"$NEW" --name mono-skill --kind skill --monorepo "$M" --no-release >/dev/null 2>&1
[ ! -e "$M/packages/mono-skill/PAYLOAD" ] && [ ! -e "$M/packages/mono-skill/update.sh" ] \
  && ok "--no-release leaves out PAYLOAD and the update machinery" || no "--no-release leaves out PAYLOAD and the update machinery" "present"
"$NEW" --name mono-x --kind hook --monorepo "$M" --dir "$TMP" >/dev/null 2>&1 \
  && no "refuses --dir with --monorepo" "accepted it" || ok "refuses --dir with --monorepo"
"$NEW" --name mono-x --kind hook --monorepo "$TMP/test-hook" >/dev/null 2>&1 \
  && no "refuses a root that is not a monorepo" "accepted it" || ok "refuses a root that is not a monorepo"
"$NEW" --name mono-hook --kind hook --monorepo "$M" >/dev/null 2>&1 \
  && no "refuses a package that already exists" "overwrote it" || ok "refuses a package that already exists"

echo "two packages in one monorepo"
# The case the monorepo exists for: two hook packages installed side by side
# into one settings.json, each stripping only its own entries.
"$NEW" --name mono-hook2 --kind hook --monorepo "$M" >/dev/null 2>&1
P2="$M/packages/mono-hook2"
MC="$TMP/mono-claude"; mkdir -p "$MC"
printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"someone-elses-thing"}]}]}}\n' > "$MC/settings.json"
CLAUDE_DIR="$MC" "$P/install.sh" --link --yes >"$TMP/o" 2>&1 \
  && CLAUDE_DIR="$MC" "$P2/install.sh" --link --yes >>"$TMP/o" 2>&1 \
  && ok "both install" || no "both install" "$(tail -4 "$TMP/o")"
grep -q 'hooks/mono-hook.sh' "$MC/settings.json" && grep -q 'hooks/mono-hook2.sh' "$MC/settings.json" \
  && grep -q 'someone-elses-thing' "$MC/settings.json" \
  && ok "and both are registered, beside the other package" || no "and both are registered, beside the other package" "$(jq -c '.hooks' "$MC/settings.json")"
# Reinstalling moves the package's entry to the end of its event's list, and
# matching hooks run in parallel, so compare the set of entries, not the file.
entries(){ jq -c '[.hooks | to_entries[] | .key as $e | .value[] | {e: $e, m: .matcher, c: .hooks[].command}] | sort' "$MC/settings.json"; }
before=$(entries)
CLAUDE_DIR="$MC" "$P/install.sh" --link --yes >/dev/null 2>&1
[ "$before" = "$(entries)" ] \
  && ok "reinstalling one leaves the other as it was" || no "reinstalling one leaves the other as it was" "$(entries)"
CLAUDE_DIR="$MC" "$P/uninstall.sh" --yes >/dev/null 2>&1
! grep -q 'hooks/mono-hook.sh' "$MC/settings.json" && grep -q 'hooks/mono-hook2.sh' "$MC/settings.json" \
  && ok "uninstalling one leaves the other registered" || no "uninstalling one leaves the other registered" "$(jq -c '.hooks' "$MC/settings.json")"
CLAUDE_DIR="$MC" "$P2/uninstall.sh" --yes >/dev/null 2>&1
grep -q 'mono-hook' "$MC/settings.json" \
  && no "uninstalling both leaves neither" "$(jq -c '.hooks' "$MC/settings.json")" || ok "uninstalling both leaves neither"

# The root runner fails while any package's suite does, and names it. The
# generated suites fail on their behaviour TODO, so they fail here as
# scaffolded; with the TODO gone from all but one, only that one is named.
"$M/test/run-tests.sh" >"$TMP/o" 2>&1 \
  && no "the root runner fails when a package's suite does" "exited 0" \
  || ok "the root runner fails when a package's suite does"
for pkg in mono-hook mono-skill; do
  sed -i '/^no "behaviour is tested"/d' "$M/packages/$pkg/test/run-tests.sh"
done
"$M/test/run-tests.sh" >"$TMP/o" 2>&1
tail -1 "$TMP/o" | grep -q '3 packages, 1 failed: mono-hook2$' \
  && ok "and names only the one that failed" || no "and names only the one that failed" "$(tail -1 "$TMP/o")"
sed -i '/^no "behaviour is tested"/d' "$P2/test/run-tests.sh"
"$M/test/run-tests.sh" >"$TMP/o" 2>&1 \
  && ok "and passes once every suite does" || no "and passes once every suite does" "$(grep -E 'FAIL|packages,' "$TMP/o" | head -4)"

echo "the monorepo release workflow"
# The workflow's shell steps, lifted out of the YAML and run against a git copy
# of the scaffolded monorepo pushing to a local bare remote. The GitHub
# Release step needs GitHub and is left out; everything either side of it runs.
WF="$M/.github/workflows/release.yml"
grep -q "^      - '\*-v\[0-9\]\*'$" "$WF" \
  && ok "triggers on <package>-vX.Y.Z tags" || no "triggers on <package>-vX.Y.Z tags" "$(grep -A2 'tags:' "$WF")"
step_script(){ awk -v want="$1" '
  /^      - / { name = ""; inrun = 0 }
  /^      - name: / { name = substr($0, index($0, ": ") + 2); next }
  name == want && /^        run: \|/ { inrun = 1; next }
  inrun { if ($0 ~ /^          / || $0 == "") print substr($0, 11); else inrun = 0 }
' "$WF"; }
step_script "Work out the package and version from the tag" > "$TMP/wf-parse.sh"
step_script "Build install tarball" > "$TMP/wf-build.sh"
step_script "Record the version in versions.txt" | sed 's/sleep \$((attempt \* 5))/sleep 1/' > "$TMP/wf-versions.sh"
[ -s "$TMP/wf-parse.sh" ] && [ -s "$TMP/wf-build.sh" ] && [ -s "$TMP/wf-versions.sh" ] \
  && ok "its three shell steps are found" || no "its three shell steps are found" "an extracted step is empty"

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
G="$TMP/wf-repo"; cp -r "$M" "$G"
echo "working notes" > "$G/packages/mono-hook/BACKLOG.md"
git init -q --bare "$TMP/wf-remote.git"
( cd "$G" && git init -q && git add -A && git commit -qm init && git remote add origin "$TMP/wf-remote.git" && git push -q origin HEAD:refs/heads/main ) \
  || no "the scratch repo is set up" "git failed"
# Runs the parse step, then the build, then (for a stable tag) the versions
# step, the way the job would, with GITHUB_ENV carrying values between them.
release(){ (
  cd "$G" && git tag "$1" && export TAG="$1" GITHUB_ENV="$TMP/wf-env" && : > "$GITHUB_ENV"
  bash -e "$TMP/wf-parse.sh" || exit 1
  set -a; . "$GITHUB_ENV"; set +a
  bash -e "$TMP/wf-build.sh" || exit 2
  bash -e "$TMP/wf-versions.sh" || exit 3
) >"$TMP/o" 2>&1; }
listed(){ git --git-dir="$TMP/wf-remote.git" show versions:versions.txt 2>/dev/null; }

release mono-hook-v0.1.0 && ok "a stable release runs every step" || no "a stable release runs every step" "$(tail -3 "$TMP/o")"
tar -tzf "$G/mono-hook.tar.gz" > "$TMP/listing"
grep -q '^mono-hook/install.sh$' "$TMP/listing" && grep -q '^mono-hook/hooks/mono-hook.sh$' "$TMP/listing" \
  && ok "the tarball unpacks flat as mono-hook/" || no "the tarball unpacks flat as mono-hook/" "$(head -5 "$TMP/listing")"
grep -q 'BACKLOG.md\|test/\|PAYLOAD' "$TMP/listing" \
  && no "and carries only what PAYLOAD lists" "$(grep 'BACKLOG.md\|test/\|PAYLOAD' "$TMP/listing")" || ok "and carries only what PAYLOAD lists"
mkdir -p "$TMP/wf-unpack" && tar -xzf "$G/mono-hook.tar.gz" -C "$TMP/wf-unpack"
CLAUDE_DIR="$TMP/wf-claude" "$TMP/wf-unpack/mono-hook/install.sh" --yes >"$TMP/o" 2>&1 \
  && ok "and installs with nothing else from the repo present" || no "and installs with nothing else from the repo present" "$(tail -4 "$TMP/o")"
[ "$(listed)" = "mono-hook 0.1.0" ] \
  && ok "versions.txt lists it" || no "versions.txt lists it" "$(listed)"
release mono-hook2-v0.3.0 && [ "$(listed | tr '\n' ,)" = "mono-hook 0.1.0,mono-hook2 0.3.0," ] \
  && ok "a second package adds its own line" || no "a second package adds its own line" "$(listed | tr '\n' ,)"
release mono-hook-v0.2.0-rc1 && [ "$(listed | head -1)" = "mono-hook 0.1.0 0.2.0-rc1" ] \
  && ok "a pre-release goes in the third column" || no "a pre-release goes in the third column" "$(listed | tr '\n' ,) $(tail -2 "$TMP/o")"
release mono-hook-v0.2.0-rc10 && release mono-hook-v0.2.0-rc2 && [ "$(listed | head -1)" = "mono-hook 0.1.0 0.2.0-rc10" ] \
  && ok "a lower pre-release never replaces a higher one" || no "a lower pre-release never replaces a higher one" "$(listed | tr '\n' ,)"
release mono-hook-v0.1.0.1 && [ "$(listed | head -1)" = "mono-hook 0.1.0.1 0.2.0-rc10" ] \
  && ok "a four-part build tweak is a stable release, and keeps a higher pre-release" || no "a four-part build tweak is a stable release, and keeps a higher pre-release" "$(listed | tr '\n' ,) $(tail -2 "$TMP/o")"
release mono-hook-v0.2.0 && release mono-hook-v0.1.5 && [ "$(listed | head -1)" = "mono-hook 0.2.0" ] \
  && ok "the final release clears its candidate, and a lower version never replaces a higher one" || no "the final release clears its candidate, and a lower version never replaces a higher one" "$(listed | tr '\n' ,)"
release mono-hook-v0.1.9-rc1 && [ "$(listed | head -1)" = "mono-hook 0.2.0" ] \
  && ok "a pre-release below the stable version is not listed" || no "a pre-release below the stable version is not listed" "$(listed | tr '\n' ,)"
release mono-hook2-v0.4.0-beta1 && [ "$(listed | grep '^mono-hook2 ')" = "mono-hook2 0.3.0 0.4.0-beta1" ] \
  && release mono-hook2-v0.4.0-beta2 && [ "$(listed | grep '^mono-hook2 ')" = "mono-hook2 0.3.0 0.4.0-beta2" ] \
  && ok "a second package keeps its own pre-release column" || no "a second package keeps its own pre-release column" "$(listed | tr '\n' ,)"
release mono-hook-v0.3.0-foo && no "a suffix other than alpha, beta or rc fails" "accepted it" \
  || ok "a suffix other than alpha, beta or rc fails"
release mono-hook-v0.3.0.1.2 && no "a five-part version fails" "accepted it" \
  || ok "a five-part version fails"
sed -n '/^version_gt() {$/,/^}$/p' "$TMP/wf-versions.sh" > "$TMP/vg-wf.sh"
check_order "the monorepo workflow" "$TMP/vg-wf.sh"
release not-a-release && no "a tag not of the form <package>-vX.Y.Z fails" "accepted it" \
  || ok "a tag not of the form <package>-vX.Y.Z fails"
release no-such-package-v1.0.0 && no "a tag naming no package fails" "accepted it" \
  || ok "a tag naming no package fails"
# Three packages recording at once: two pushes are rejected as stale, re-read
# the branch and try again, and every line lands.
for n in 1 2 3; do git clone -q "$TMP/wf-remote.git" "$TMP/wf-clone$n" 2>/dev/null; done
for n in 1 2 3; do
  ( cd "$TMP/wf-clone$n" && PKG="racer-$n" VERSION="1.0.$n" bash -e "$TMP/wf-versions.sh" >/dev/null 2>&1 ) &
done
wait
[ "$(listed | grep -c '^racer-')" -eq 3 ] \
  && ok "three packages recorded at once all land" || no "three packages recorded at once all land" "$(listed | tr '\n' ,)"

echo "the monorepo retire workflow"
WF="$M/.github/workflows/retire.yml"
[ -f "$WF" ] && grep -q '^  workflow_dispatch:$' "$WF" \
  && ok "is generated, run by hand" || no "is generated, run by hand" "$(ls "$M/.github/workflows")"
step_script "Take the package out of versions.txt" | sed 's/sleep \$((attempt \* 5))/sleep 1/' > "$TMP/wf-retire.sh"
[ -s "$TMP/wf-retire.sh" ] && ok "its shell step is found" || no "its shell step is found" "empty"
retire(){ ( cd "$G" && PKG="$1" bash -e "$TMP/wf-retire.sh" ) >"$TMP/o" 2>&1; }
before=$(listed)
retire racer-2 && [ "$(listed)" = "$(printf '%s\n' "$before" | grep -v '^racer-2 ')" ] \
  && ok "drops that package's line and no other" || no "drops that package's line and no other" "$(listed | tr '\n' ,) $(tail -2 "$TMP/o")"
grep -q 'no longer lists racer-2 (it was: racer-2 1.0.2)' "$TMP/o" && ok "and says what it was" || no "and says what it was" "$(tail -2 "$TMP/o")"
before=$(listed)
retire racer-2 && no "a package not listed fails" "exited 0" \
  || { grep -q 'does not list racer-2' "$TMP/o" && [ "$(listed)" = "$before" ] \
         && ok "a package not listed fails, changing nothing" || no "a package not listed fails, changing nothing" "$(tail -2 "$TMP/o")"; }
retire 'x y' && no "a name with other characters fails" "exited 0" \
  || { grep -q 'is not a package name' "$TMP/o" && ok "a name with other characters fails" || no "a name with other characters fails" "$(tail -2 "$TMP/o")"; }
retire racer; [ "$(listed | grep -c '^racer-')" -eq 2 ] \
  && ok "a prefix of a name matches nothing" || no "a prefix of a name matches nothing" "$(listed | tr '\n' ,)"
# A retire racing a release: the loser re-reads the branch, and both land.
git clone -q "$TMP/wf-remote.git" "$TMP/wf-clone9" 2>/dev/null
( cd "$TMP/wf-clone9" && PKG=racer-4 VERSION=1.0.4 bash -e "$TMP/wf-versions.sh" >/dev/null 2>&1 ) &
( cd "$TMP/wf-clone1" && PKG=racer-1 bash -e "$TMP/wf-retire.sh" >/dev/null 2>&1 ) &
wait
listed | grep -q '^racer-4 1.0.4$' && ! listed | grep -q '^racer-1 ' \
  && ok "a retire racing a release: both land" || no "a retire racing a release: both land" "$(listed | tr '\n' ,)"

echo "build in the release workflow"
# build() in manifest.sh runs at the tag with the version, and what
# BUILD_OUTPUTS lists goes into the tarball; a failing build stops the release.
cat >> "$G/packages/mono-hook/manifest.sh" <<'EOF'
BUILD_OUTPUTS=(gen/built.txt)
build() { mkdir -p gen && echo "built $1" > gen/built.txt; return "${BUILD_RC:-0}"; }
EOF
( cd "$G" && git commit -qam "add build" )
release mono-hook-v0.4.0 && tar -xzf "$G/mono-hook.tar.gz" -O mono-hook/gen/built.txt > "$TMP/built" 2>/dev/null \
  && [ "$(cat "$TMP/built")" = "built 0.4.0" ] \
  && ok "monorepo: build's outputs go into the tarball" \
  || no "monorepo: build's outputs go into the tarball" "$(cat "$TMP/built" 2>&1; tail -3 "$TMP/o")"
rm -f "$G/mono-hook.tar.gz"
BUILD_RC=3 release mono-hook-v0.5.0-rc1; rc=$?
[ "$rc" -eq 2 ] && [ ! -e "$G/mono-hook.tar.gz" ] \
  && ok "monorepo: a failing build stops the release" || no "monorepo: a failing build stops the release" "rc=$rc"
# The same for a package with a repo of its own.
WF="$TMP/test-hook/.github/workflows/release.yml"
step_script "Build install tarball" > "$TMP/wf1-build.sh"
SG="$TMP/wf1-repo"; cp -r "$TMP/test-hook" "$SG"
cat >> "$SG/manifest.sh" <<'EOF'
BUILD_OUTPUTS=(gen/built.txt)
build() { mkdir -p gen && echo "built $1" > gen/built.txt; return "${BUILD_RC:-0}"; }
EOF
( cd "$SG" && git init -q && git add -A && git commit -qm init && git tag v0.4.0 ) \
  || no "the single-package scratch repo is set up" "git failed"
( cd "$SG" && TAG=v0.4.0 bash -e "$TMP/wf1-build.sh" ) >"$TMP/o" 2>&1
tar -tzf "$SG/test-hook.tar.gz" > "$TMP/listing" 2>/dev/null
[ "$(tar -xzf "$SG/test-hook.tar.gz" -O test-hook/gen/built.txt 2>/dev/null)" = "built 0.4.0" ] \
  && grep -q '^test-hook/install.sh$' "$TMP/listing" && ! grep -q '^test-hook/test/' "$TMP/listing" \
  && ok "single package: the tarball has the payload and build's outputs" \
  || no "single package: the tarball has the payload and build's outputs" "$(tail -3 "$TMP/o"; head -5 "$TMP/listing")"
rm -f "$SG/test-hook.tar.gz"
( cd "$SG" && TAG=v0.4.0 BUILD_RC=3 bash -e "$TMP/wf1-build.sh" ) >"$TMP/o" 2>&1 \
  && no "single package: a failing build stops the release" "exited 0" \
  || { [ ! -e "$SG/test-hook.tar.gz" ] && ok "single package: a failing build stops the release" \
       || no "single package: a failing build stops the release" "tarball made anyway"; }
WF="$M/.github/workflows/release.yml"
unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL

echo "the generated package installs and works"
export CLAUDE_DIR="$TMP/claude"; mkdir -p "$CLAUDE_DIR"
printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"someone-elses-thing"}]}]}}\n' > "$CLAUDE_DIR/settings.json"
"$TMP/test-hook/install.sh" --link --yes >"$TMP/o" 2>&1 \
  && ok "generated hook package installs" || no "generated hook package installs" "$(tail -4 "$TMP/o")"
grep -q "someone-elses-thing" "$CLAUDE_DIR/settings.json" \
  && ok "and leaves other packages alone" || no "and leaves other packages alone" "wiped them"
before=$(jq -S . "$CLAUDE_DIR/settings.json")
"$TMP/test-hook/install.sh" --link --yes >/dev/null 2>&1
[ "$before" = "$(jq -S . "$CLAUDE_DIR/settings.json")" ] \
  && ok "installing twice changes nothing" || no "installing twice changes nothing" "settings drifted"
"$TMP/test-hook/install.sh" --dry-run >"$TMP/o" 2>&1
grep -q "dry run" "$TMP/o" && ok "--dry-run stops before writing" || no "--dry-run stops before writing" "$(tail -2 "$TMP/o")"
"$TMP/test-hook/uninstall.sh" --yes >/dev/null 2>&1
grep -q "someone-elses-thing" "$CLAUDE_DIR/settings.json" \
  && ok "uninstall spares other packages" || no "uninstall spares other packages" "removed them"
grep -q "test-hook" "$CLAUDE_DIR/settings.json" \
  && no "uninstall removes its own entries" "still there" || ok "uninstall removes its own entries"

echo "a package bundling several hooks"
# The second script's name does not contain the package name, so OWNS alone
# never finds its entry: a reinstall would add a duplicate beside the stale one,
# and uninstall would leave it behind.
"$NEW" --name test-bundle --kind hook --dir "$TMP" >/dev/null 2>&1
B="$TMP/test-bundle"
cp "$B/hooks/test-bundle.sh" "$B/hooks/second-check.sh"
cat >>"$B/manifest.sh" <<'EOF'
FILES+=("hooks/second-check.sh:$CLAUDE_DIR/hooks/second-check.sh")
settings_merge() {
  jq '
    .hooks //= {}
    | .hooks.PreToolUse = ((.hooks.PreToolUse // []) + [
        { matcher: "Bash", hooks: [{ type: "command", command: "~/.claude/hooks/test-bundle.sh" }] },
        { matcher: "Bash", hooks: [{ type: "command", command: "~/.claude/hooks/second-check.sh" }] }
      ])
  '
}
EOF
printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"someone-elses-thing"}]}]}}\n' > "$CLAUDE_DIR/settings.json"
"$B/install.sh" --link --yes >"$TMP/o" 2>&1 \
  && ok "installs" || no "installs" "$(tail -4 "$TMP/o")"
grep -q "someone-elses-thing" "$CLAUDE_DIR/settings.json" \
  && ok "and leaves other packages alone" || no "and leaves other packages alone" "wiped them"
"$B/install.sh" --link --yes >/dev/null 2>&1
n=$(grep -c "second-check.sh" "$CLAUDE_DIR/settings.json")
[ "$n" -eq 1 ] && ok "reinstalling replaces the second script's entry" \
  || no "reinstalling replaces the second script's entry" "$n entries"
"$B/uninstall.sh" --yes >/dev/null 2>&1
grep -q "second-check.sh" "$CLAUDE_DIR/settings.json" \
  && no "uninstall removes the second script's entry" "still there" || ok "uninstall removes the second script's entry"
grep -q "someone-elses-thing" "$CLAUDE_DIR/settings.json" \
  && ok "and spares other packages" || no "and spares other packages" "removed them"

echo "a skill's state/ survives install and upgrade"
# place() runs rm -rf on the installed directory before copying or linking it
# again, so anything a skill writes beside its own files must be set aside
# first. repo-remote-control keeps per-repo config and server logs there.
S="$TMP/test-skill"; SD="$CLAUDE_DIR/skills/test-skill"
"$S/install.sh" --yes >/dev/null 2>&1
mkdir -p "$SD/state"; echo kept > "$SD/state/config"
"$S/install.sh" --yes >"$TMP/o" 2>&1
[ "$(cat "$SD/state/config" 2>/dev/null)" = kept ] \
  && ok "copy: a reinstall keeps it" || no "copy: a reinstall keeps it" "$(tail -4 "$TMP/o")"
grep -q "state/ kept" "$TMP/o" && ok "and says so" || no "and says so" "$(grep "$SD" "$TMP/o")"
echo 0.2.0 > "$S/VERSION"; echo "upgraded" >> "$S/skill/SKILL.md"
"$S/install.sh" --yes >/dev/null 2>&1
[ "$(cat "$SD/state/config" 2>/dev/null)" = kept ] && grep -q upgraded "$SD/SKILL.md" \
  && ok "copy: an upgrade keeps it and installs the new files" || no "copy: an upgrade keeps it and installs the new files" "$(ls -A "$SD")"
ls -A "$CLAUDE_DIR/skills" | grep -q '\.state\.' \
  && no "nothing is left beside the skill" "$(ls -A "$CLAUDE_DIR/skills")" || ok "nothing is left beside the skill"
"$S/install.sh" --link --yes >/dev/null 2>&1
[ -L "$SD" ] && [ "$(cat "$S/skill/state/config" 2>/dev/null)" = kept ] \
  && ok "copy to --link: it moves into the checkout" || no "copy to --link: it moves into the checkout" "$(ls -A "$S/skill")"
echo "more" >> "$S/skill/SKILL.md"
"$S/install.sh" --link --yes >/dev/null 2>&1
[ "$(cat "$SD/state/config" 2>/dev/null)" = kept ] && grep -q more "$SD/SKILL.md" \
  && ok "--link: a reinstall and an upgrade keep it" || no "--link: a reinstall and an upgrade keep it" "$(ls -A "$S/skill")"
"$S/install.sh" --yes >/dev/null 2>&1
[ ! -L "$SD" ] && [ "$(cat "$SD/state/config" 2>/dev/null)" = kept ] && [ -f "$S/skill/state/config" ] \
  && ok "--link to copy: it comes along, and the checkout keeps its own" \
  || no "--link to copy: it comes along, and the checkout keeps its own" "$(ls -A "$SD" "$S/skill" 2>&1)"
"$S/uninstall.sh" --yes >/dev/null 2>&1
mkdir -p "$TMP/gi" && git -C "$TMP/gi" init -q
cp "$S/.gitignore" "$TMP/gi/.gitignore"
git -C "$TMP/gi" check-ignore -q --no-index skill/state/config \
  && ok "a package's .gitignore ignores it" || no "a package's .gitignore ignores it" "skill/state/config is not ignored"
cp "$M/.gitignore" "$TMP/gi/.gitignore"
git -C "$TMP/gi" check-ignore -q --no-index packages/mono-skill/skill/state/config \
  && ok "a monorepo's .gitignore ignores it in every package" || no "a monorepo's .gitignore ignores it in every package" "not ignored"
git -C "$TMP/gi" check-ignore -q --no-index hooks/state/config \
  && no "and nothing else named state/" "hooks/state/ is ignored too" || ok "and nothing else named state/"

echo "uninstall and state"
# uninstall.sh removes a package's state unless --keep-state: state/ inside a
# skill's directory, and ~/.claude/<name>/ for a hook or command package.
"$S/install.sh" --yes >/dev/null 2>&1
mkdir -p "$SD/state"; echo kept > "$SD/state/config"
"$S/uninstall.sh" --yes --keep-state >/dev/null 2>&1
[ "$(cat "$SD/state/config" 2>/dev/null)" = kept ] && [ ! -e "$SD/SKILL.md" ] \
  && ok "--keep-state: a skill's state/ stays where the next install looks" \
  || no "--keep-state: a skill's state/ stays where the next install looks" "$(ls -A "$SD" 2>&1)"
"$S/install.sh" --yes >/dev/null 2>&1
[ "$(cat "$SD/state/config" 2>/dev/null)" = kept ] && [ -f "$SD/SKILL.md" ] \
  && ok "and a reinstall picks it up" || no "and a reinstall picks it up" "$(ls -A "$SD" 2>&1)"
"$S/uninstall.sh" --yes >/dev/null 2>&1
[ ! -e "$SD" ] && ok "without it, state/ goes too" || no "without it, state/ goes too" "$(ls -A "$SD")"
"$S/install.sh" --link --yes >/dev/null 2>&1
"$S/uninstall.sh" --yes >/dev/null 2>&1
[ ! -e "$SD" ] && [ -f "$S/skill/state/config" ] \
  && ok "--link: uninstall leaves the checkout's state/ alone" || no "--link: uninstall leaves the checkout's state/ alone" "$(ls -A "$S/skill")"
H="$TMP/test-hook"
"$H/install.sh" --yes >/dev/null 2>&1
mkdir -p "$CLAUDE_DIR/test-hook"; echo kept > "$CLAUDE_DIR/test-hook/log"
"$H/uninstall.sh" --yes --keep-state >/dev/null 2>&1
[ -f "$CLAUDE_DIR/test-hook/log" ] \
  && ok "--keep-state: a hook's ~/.claude/<name>/ stays" || no "--keep-state: a hook's ~/.claude/<name>/ stays" "removed"
"$H/install.sh" --yes >/dev/null 2>&1
"$H/uninstall.sh" --yes >/dev/null 2>&1
[ ! -e "$CLAUDE_DIR/test-hook" ] \
  && ok "without it, ~/.claude/<name>/ goes" || no "without it, ~/.claude/<name>/ goes" "still there"
"$NEW" --name skills --kind hook --dir "$TMP" >"$TMP/o" 2>&1 \
  && no "the scaffolder refuses a name already under ~/.claude" "accepted 'skills'" \
  || { grep -q "already a directory under ~/.claude" "$TMP/o" \
         && ok "the scaffolder refuses a name already under ~/.claude" \
         || no "the scaffolder refuses a name already under ~/.claude" "$(cat "$TMP/o")"; }
# A package named before the scaffolder refused such names: rename test-bare's
# manifest to 'skills' and check uninstall leaves Claude Code's directory alone.
mkdir -p "$CLAUDE_DIR/skills/someone-else"
sed -i 's/^PKG=.*/PKG="skills"/' "$TMP/test-bare/manifest.sh"
"$TMP/test-bare/uninstall.sh" --yes --keep-settings >"$TMP/o" 2>&1
[ -d "$CLAUDE_DIR/skills/someone-else" ] && grep -q "not removing" "$TMP/o" \
  && ok "uninstall will not delete ~/.claude/skills for a package named skills" \
  || no "uninstall will not delete ~/.claude/skills for a package named skills" "$(tail -3 "$TMP/o")"

echo "pre_install and post_install"
# pre_install runs before any file is placed and a failure stops the install;
# post_install runs after, before verify_probe, and a failure fails it. Both
# get "install" or "reinstall", are skipped on a dry run and under
# KIT_SKIP_MACHINE_HOOKS=1, and say so.
cp "$H/manifest.sh" "$TMP/manifest.orig"
cat >> "$H/manifest.sh" <<'EOF'
pre_install() {
  { [ -e "$CLAUDE_DIR/hooks/test-hook.sh" ] && echo "present $1" || echo "absent $1"; } > "$CLAUDE_DIR/pre-ran"
  return "${PRE_RC:-0}"
}
post_install() {
  { [ -e "$CLAUDE_DIR/hooks/test-hook.sh" ] && echo "present $1" || echo "absent $1"; } > "$CLAUDE_DIR/post-ran"
  return "${POST_RC:-0}"
}
install_failed() { echo "$1|$2" > "$CLAUDE_DIR/failed-ran"; }
EOF
"$H/uninstall.sh" --yes >/dev/null 2>&1
rm -f "$CLAUDE_DIR"/{pre,post}-ran
KIT_SKIP_MACHINE_HOOKS=0 PRE_RC=3 "$H/install.sh" --yes >"$TMP/o" 2>&1 \
  && no "a failing pre_install stops the install" "exited 0" \
  || { [ ! -e "$CLAUDE_DIR/hooks/test-hook.sh" ] && [ ! -e "$CLAUDE_DIR/post-ran" ] \
         && grep -q 'pre_install in manifest.sh failed — nothing installed' "$TMP/o" \
         && [ ! -e "$CLAUDE_DIR/failed-ran" ] \
         && ok "a failing pre_install stops the install with nothing placed, and no install_failed" \
         || no "a failing pre_install stops the install with nothing placed, and no install_failed" "$(tail -5 "$TMP/o")"; }
rm -f "$CLAUDE_DIR"/{pre,post}-ran
KIT_SKIP_MACHINE_HOOKS=0 "$H/install.sh" --yes >"$TMP/o" 2>&1
[ "$(cat "$CLAUDE_DIR/pre-ran" 2>/dev/null)" = "absent install" ] && grep -q 'ok    pre_install$' "$TMP/o" \
  && ok "first install: pre_install runs before the files, with \"install\"" \
  || no "first install: pre_install runs before the files, with \"install\"" "$(cat "$CLAUDE_DIR/pre-ran" 2>&1)"
[ "$(cat "$CLAUDE_DIR/post-ran" 2>/dev/null)" = "present install" ] && grep -q 'ok    post_install$' "$TMP/o" \
  && ok "first install: post_install runs after the files, with \"install\"" \
  || no "first install: post_install runs after the files, with \"install\"" "$(cat "$CLAUDE_DIR/post-ran" 2>&1)"
rm -f "$CLAUDE_DIR"/{pre,post}-ran
KIT_SKIP_MACHINE_HOOKS=0 "$H/install.sh" --yes >"$TMP/o" 2>&1
[ "$(cat "$CLAUDE_DIR/pre-ran" 2>/dev/null)" = "present reinstall" ] \
  && [ "$(cat "$CLAUDE_DIR/post-ran" 2>/dev/null)" = "present reinstall" ] \
  && ok "running it again passes \"reinstall\" to both" \
  || no "running it again passes \"reinstall\" to both" "$(cat "$CLAUDE_DIR"/{pre,post}-ran 2>&1)"
rm -f "$CLAUDE_DIR"/{pre,post}-ran
"$H/install.sh" --yes >"$TMP/o" 2>&1
[ ! -e "$CLAUDE_DIR/pre-ran" ] && [ ! -e "$CLAUDE_DIR/post-ran" ] \
  && grep -q 'pre_install skipped (KIT_SKIP_MACHINE_HOOKS=1)' "$TMP/o" \
  && grep -q 'post_install skipped (KIT_SKIP_MACHINE_HOOKS=1)' "$TMP/o" \
  && ok "KIT_SKIP_MACHINE_HOOKS=1 skips both and says so" \
  || no "KIT_SKIP_MACHINE_HOOKS=1 skips both and says so" "$(tail -8 "$TMP/o")"
KIT_SKIP_MACHINE_HOOKS=0 "$H/install.sh" --dry-run >"$TMP/o" 2>&1
[ ! -e "$CLAUDE_DIR/pre-ran" ] && [ ! -e "$CLAUDE_DIR/post-ran" ] \
  && grep -q 'pre_install skipped (dry run)' "$TMP/o" && grep -q 'post_install skipped (dry run)' "$TMP/o" \
  && ok "--dry-run runs neither and says so" \
  || no "--dry-run runs neither and says so" "$(tail -8 "$TMP/o")"
[ ! -e "$CLAUDE_DIR/failed-ran" ] \
  && ok "install_failed does not run when the install succeeds" \
  || no "install_failed does not run when the install succeeds" "$(cat "$CLAUDE_DIR/failed-ran")"
KIT_SKIP_MACHINE_HOOKS=0 POST_RC=3 "$H/install.sh" --yes >"$TMP/o" 2>&1 \
  && no "a failing post_install fails the install" "exited 0" \
  || { grep -q 'post_install in manifest.sh failed' "$TMP/o" \
         && ok "a failing post_install fails the install" \
         || no "a failing post_install fails the install" "$(tail -5 "$TMP/o")"; }
[ "$(cat "$CLAUDE_DIR/failed-ran" 2>/dev/null)" = "reinstall|post_install failed" ] \
  && ok "install_failed then runs, with the mode and the reason" \
  || no "install_failed then runs, with the mode and the reason" "$(cat "$CLAUDE_DIR/failed-ran" 2>&1)"
rm -f "$CLAUDE_DIR/failed-ran"
cp "$CLAUDE_DIR/settings.json" "$TMP/settings.keep"; echo '{not json' > "$CLAUDE_DIR/settings.json"
KIT_SKIP_MACHINE_HOOKS=0 "$H/install.sh" --yes >"$TMP/o" 2>&1
[ "$(cat "$CLAUDE_DIR/failed-ran" 2>/dev/null)" = "reinstall|settings.json is not valid JSON" ] \
  && ok "install_failed runs when settings.json will not parse" \
  || no "install_failed runs when settings.json will not parse" "$(cat "$CLAUDE_DIR/failed-ran" 2>&1)"
cp "$TMP/settings.keep" "$CLAUDE_DIR/settings.json"; rm -f "$CLAUDE_DIR/failed-ran"
POST_RC=3 KIT_SKIP_MACHINE_HOOKS=1 "$H/install.sh" --yes >"$TMP/o" 2>&1
[ ! -e "$CLAUDE_DIR/failed-ran" ] \
  && ok "KIT_SKIP_MACHINE_HOOKS=1 skips install_failed" \
  || no "KIT_SKIP_MACHINE_HOOKS=1 skips install_failed" "$(tail -5 "$TMP/o")"
rm -f "$CLAUDE_DIR"/{pre,post,failed}-ran
"$H/uninstall.sh" --yes >/dev/null 2>&1
cp "$TMP/manifest.orig" "$H/manifest.sh"

echo "pre_uninstall"
# It runs before anything is removed, and a failure stops the uninstall.
cp "$H/manifest.sh" "$TMP/manifest.orig"
cat >> "$H/manifest.sh" <<'EOF'
pre_uninstall() { [ -e "$CLAUDE_DIR/hooks/test-hook.sh" ] && echo present > "$CLAUDE_DIR/pre-ran"; return "${PRE_RC:-0}"; }
EOF
"$H/install.sh" --yes >/dev/null 2>&1
KIT_SKIP_MACHINE_HOOKS=0 PRE_RC=3 "$H/uninstall.sh" --yes >/dev/null 2>&1 \
  && no "a failing pre_uninstall stops the uninstall" "exited 0" \
  || { [ -e "$CLAUDE_DIR/hooks/test-hook.sh" ] \
         && ok "a failing pre_uninstall stops the uninstall" \
         || no "a failing pre_uninstall stops the uninstall" "files removed anyway"; }
rm -f "$CLAUDE_DIR/pre-ran"
KIT_SKIP_MACHINE_HOOKS=0 "$H/uninstall.sh" --yes >/dev/null 2>&1
[ "$(cat "$CLAUDE_DIR/pre-ran" 2>/dev/null)" = present ] && [ ! -e "$CLAUDE_DIR/hooks/test-hook.sh" ] \
  && ok "pre_uninstall runs while the package is still installed" \
  || no "pre_uninstall runs while the package is still installed" "$(cat "$CLAUDE_DIR/pre-ran" 2>&1)"
rm -f "$CLAUDE_DIR/pre-ran"
"$H/install.sh" --yes >/dev/null 2>&1
"$H/uninstall.sh" --yes >"$TMP/o" 2>&1
[ ! -e "$CLAUDE_DIR/pre-ran" ] && [ ! -e "$CLAUDE_DIR/hooks/test-hook.sh" ] \
  && grep -q 'pre_uninstall skipped (KIT_SKIP_MACHINE_HOOKS=1)' "$TMP/o" \
  && ok "KIT_SKIP_MACHINE_HOOKS=1 skips pre_uninstall, says so, and still uninstalls" \
  || no "KIT_SKIP_MACHINE_HOOKS=1 skips pre_uninstall, says so, and still uninstalls" "$(tail -5 "$TMP/o")"
rm -f "$CLAUDE_DIR/pre-ran"
cp "$TMP/manifest.orig" "$H/manifest.sh"

echo "pre_update and post_update"
# A stub curl serves a v9.9.9 tarball whose manifest.sh defines both hooks;
# the installed copy's manifest.sh defines neither, so they must come from the
# new release. pre_update runs before the files are replaced, post_update after
# install.sh; both get the old and new versions.
U="$TMP/upd/test-hook"; mkdir -p "$TMP/upd"; cp -r "$H" "$U"; echo 0.1.0 > "$U/VERSION"
cp -r "$U" "$TMP/upd-new"; echo 9.9.9 > "$TMP/upd-new/VERSION"
cat >> "$TMP/upd-new/manifest.sh" <<'EOF'
pre_update()  { echo "$1 $2 $(cat "$UPD_REPO/VERSION")" > "$CLAUDE_DIR/preup-ran";  return "${PREUP_RC:-0}"; }
install_failed() { echo "$1|$2" > "$CLAUDE_DIR/updfail-ran"; }
post_update() { echo "$1 $2 $(cat "$UPD_REPO/VERSION")" > "$CLAUDE_DIR/postup-ran"; return "${POSTUP_RC:-0}"; }
EOF
mkdir -p "$TMP/upd-tar/test-hook"; cp -r "$TMP/upd-new/." "$TMP/upd-tar/test-hook/"
tar -czf "$TMP/upd-hook.tar.gz" -C "$TMP/upd-tar" test-hook
mkdir -p "$TMP/upd-stub"
cat > "$TMP/upd-stub/curl" <<EOF
#!/bin/sh
for a; do [ "\$prev" = -o ] && { cp "$TMP/upd-hook.tar.gz" "\$a"; exit 0; }; prev=\$a; done
printf '%s\n200' '{"tag_name":"v9.9.9","html_url":"https://example.invalid/r"}'
EOF
chmod +x "$TMP/upd-stub/curl"
export UPD_REPO="$U"
reset_upd() { rm -rf "$U"; cp -r "$H" "$U"; echo 0.1.0 > "$U/VERSION"; rm -f "$CLAUDE_DIR"/{preup,postup}-ran; }

reset_upd
KIT_SKIP_MACHINE_HOOKS=0 PREUP_RC=3 PATH="$TMP/upd-stub:$PATH" "$U/update.sh" --yes >"$TMP/o" 2>&1 \
  && no "a failing pre_update stops the update with nothing changed" "exited 0" \
  || { [ "$(cat "$U/VERSION")" = 0.1.0 ] && [ ! -e "$CLAUDE_DIR/postup-ran" ] \
         && grep -q 'pre_update in the new release' "$TMP/o" \
         && ok "a failing pre_update stops the update with nothing changed" \
         || no "a failing pre_update stops the update with nothing changed" "$(tail -5 "$TMP/o")"; }
reset_upd
KIT_SKIP_MACHINE_HOOKS=0 PATH="$TMP/upd-stub:$PATH" "$U/update.sh" --yes >"$TMP/o" 2>&1
[ "$(cat "$CLAUDE_DIR/preup-ran" 2>/dev/null)" = "0.1.0 9.9.9 0.1.0" ] \
  && ok "pre_update comes from the new release and runs before the files change" \
  || no "pre_update comes from the new release and runs before the files change" "$(cat "$CLAUDE_DIR/preup-ran" 2>&1; tail -5 "$TMP/o")"
[ "$(cat "$CLAUDE_DIR/postup-ran" 2>/dev/null)" = "0.1.0 9.9.9 9.9.9" ] \
  && ok "post_update runs after the install, with both versions" \
  || no "post_update runs after the install, with both versions" "$(cat "$CLAUDE_DIR/postup-ran" 2>&1; tail -5 "$TMP/o")"
reset_upd
KIT_SKIP_MACHINE_HOOKS=0 POSTUP_RC=3 PATH="$TMP/upd-stub:$PATH" "$U/update.sh" --yes >"$TMP/o" 2>&1 \
  && no "a failing post_update fails the update" "exited 0" \
  || { [ "$(cat "$U/VERSION")" = 9.9.9 ] && grep -q 'post_update in manifest.sh failed' "$TMP/o" \
         && ok "a failing post_update fails the update, with the new version installed" \
         || no "a failing post_update fails the update, with the new version installed" "$(tail -5 "$TMP/o")"; }
reset_upd; rm -f "$CLAUDE_DIR/updfail-ran"
chmod a-w "$U"
KIT_SKIP_MACHINE_HOOKS=0 PATH="$TMP/upd-stub:$PATH" "$U/update.sh" --yes >"$TMP/o" 2>&1; rc=$?
chmod u+w "$U"
[ "$rc" -ne 0 ] && [ "$(cat "$CLAUDE_DIR/updfail-ran" 2>/dev/null)" = "reinstall|unpacking v9.9.9 failed" ] \
  && [ ! -e "$CLAUDE_DIR/postup-ran" ] && grep -q 'Unpacking v9.9.9 into' "$TMP/o" \
  && ok "a failed unpack calls install_failed and stops the update" \
  || no "a failed unpack calls install_failed and stops the update" "rc=$rc $(cat "$CLAUDE_DIR/updfail-ran" 2>&1) $(tail -4 "$TMP/o")"
rm -f "$CLAUDE_DIR/updfail-ran"
reset_upd
PATH="$TMP/upd-stub:$PATH" "$U/update.sh" --yes >"$TMP/o" 2>&1
[ ! -e "$CLAUDE_DIR/preup-ran" ] && [ ! -e "$CLAUDE_DIR/postup-ran" ] \
  && grep -q 'pre_update skipped (KIT_SKIP_MACHINE_HOOKS=1)' "$TMP/o" \
  && grep -q 'post_update skipped (KIT_SKIP_MACHINE_HOOKS=1)' "$TMP/o" \
  && ok "KIT_SKIP_MACHINE_HOOKS=1 skips both and says so" \
  || no "KIT_SKIP_MACHINE_HOOKS=1 skips both and says so" "$(tail -8 "$TMP/o")"
"$U/uninstall.sh" --yes >/dev/null 2>&1
rm -f "$CLAUDE_DIR"/{preup,postup,updfail}-ran; unset UPD_REPO

echo "update.sh removes what a new release dropped"
# The installed copy has files the v9.9.9 tarball does not. With no
# .release-files nothing is deleted and the list is started; with one, only the
# paths on it that the new release lacks go, and emptied directories with them.
D="$TMP/drop/test-hook"; mkdir -p "$TMP/drop"; cp -r "$H" "$D"; echo 0.1.0 > "$D/VERSION"
rm -f "$D/.release-files"
mkdir -p "$D/gone/sub" "$D/state"; echo x > "$D/gone/sub/old.txt"; echo x > "$D/hooks/old-only.sh"
echo kept > "$D/state/config"; echo mine > "$D/local-note"; echo outside > "$TMP/drop/escape"
mkdir -p "$TMP/drop-tar/test-hook"; cp -r "$H/." "$TMP/drop-tar/test-hook/"
echo 9.9.9 > "$TMP/drop-tar/test-hook/VERSION"; rm -f "$TMP/drop-tar/test-hook/.release-files"
tar -czf "$TMP/drop.tar.gz" -C "$TMP/drop-tar" test-hook
mkdir -p "$TMP/drop-stub"
cat > "$TMP/drop-stub/curl" <<STUB
#!/bin/sh
for a; do [ "\$prev" = -o ] && { cp "$TMP/drop.tar.gz" "\$a"; exit 0; }; prev=\$a; done
printf '%s\n200' '{"tag_name":"v9.9.9","html_url":"https://example.invalid/r"}'
STUB
chmod +x "$TMP/drop-stub/curl"
PATH="$TMP/drop-stub:$PATH" "$D/update.sh" --yes >"$TMP/o" 2>&1
[ -f "$D/hooks/old-only.sh" ] && [ -f "$D/gone/sub/old.txt" ] && [ "$(cat "$D/VERSION")" = 9.9.9 ] \
  && ok "an install with no file list deletes nothing" || no "an install with no file list deletes nothing" "$(ls -A "$D"; tail -4 "$TMP/o")"
grep -qx 'install.sh' "$D/.release-files" && grep -qx 'hooks/test-hook.sh' "$D/.release-files" \
  && ! grep -q '^test-hook/\|/$' "$D/.release-files" \
  && ok "and records what the release unpacked" || no "and records what the release unpacked" "$(head -5 "$D/.release-files" 2>&1)"
# The installed release is now one that listed what the next one drops, and
# two paths that are not the install's to delete.
echo 0.1.0 > "$D/VERSION"
printf '%s\n' hooks/old-only.sh gone/sub/old.txt ../escape /etc/hostname >> "$D/.release-files"
PATH="$TMP/drop-stub:$PATH" "$D/update.sh" --yes >"$TMP/o" 2>&1
[ ! -e "$D/hooks/old-only.sh" ] && [ ! -e "$D/gone" ] && [ -f "$D/hooks/test-hook.sh" ] \
  && ok "a file the new release dropped is deleted, and its emptied directories" \
  || no "a file the new release dropped is deleted, and its emptied directories" "$(ls -A "$D" "$D/hooks"; tail -4 "$TMP/o")"
grep -q 'removed hooks/old-only.sh (not in v9.9.9)' "$TMP/o" && ok "and says so" || no "and says so" "$(tail -6 "$TMP/o")"
[ "$(cat "$D/state/config")" = kept ] && [ -f "$D/local-note" ] && [ -f "$TMP/drop/escape" ] \
  && ok "nothing off the list, or outside the install, is touched" \
  || no "nothing off the list, or outside the install, is touched" "$(ls -A "$D" "$TMP/drop")"
! grep -q 'old-only\|escape' "$D/.release-files" \
  && ok "and the list is now the new release's" || no "and the list is now the new release's" "$(grep 'old-only\|escape' "$D/.release-files")"
"$D/uninstall.sh" --yes >/dev/null 2>&1

echo "update notice on SessionStart"
# install.sh registers lib/update-check.sh session-start for a package with
# releases, once however often it runs; uninstall.sh and UPDATE_NOTICE=0 take it
# out; a package without releases never gets it.
NC="~/.local/share/test-hook/update-check.sh session-start"
count_notice() { jq --arg c "$NC" '[.hooks.SessionStart[]?.hooks[]? | select(.command == $c)] | length' "$CLAUDE_DIR/settings.json"; }
"$H/install.sh" --yes >"$TMP/o" 2>&1
[ "$(count_notice)" = 1 ] && jq -e '.hooks.SessionStart[] | select(.matcher == "startup")' "$CLAUDE_DIR/settings.json" >/dev/null \
  && grep -q 'SessionStart: the update notice' "$TMP/o" \
  && ok "install registers the update notice on SessionStart startup" \
  || no "install registers the update notice on SessionStart startup" "$(jq -c .hooks "$CLAUDE_DIR/settings.json")"
"$H/install.sh" --yes >/dev/null 2>&1
[ "$(count_notice)" = 1 ] && ok "reinstalling leaves one entry" || no "reinstalling leaves one entry" "$(count_notice)"
# session-start: prints what the last check found, returns at once, and the
# check it starts in the background runs.
UCS="$HOME/.local/state/test-hook"; mkdir -p "$TMP/ns-stub"
printf '#!/bin/sh\nprintf %s\n' "'{\"tag_name\":\"v9.9.9\",\"html_url\":\"https://example.invalid/r\"}\n200'" > "$TMP/ns-stub/curl"
chmod +x "$TMP/ns-stub/curl"
printf '#!/bin/sh\necho "3.0.0 (Claude Code)"\n' > "$TMP/ns-stub/claude"; chmod +x "$TMP/ns-stub/claude"
echo 9.9.9 > "$UCS/available"; rm -f "$UCS/last-check" "$UCS/claude-version"
start=$(date +%s)
PATH="$TMP/ns-stub:$PATH" timeout 10 "$HOME/.local/share/test-hook/update-check.sh" session-start >"$TMP/o" 2>&1
took=$(( $(date +%s) - start ))
jq -e '.systemMessage | test("v9.9.9 is available")' "$TMP/o" >/dev/null && [ "$took" -le 3 ] \
  && ok "session-start prints the notice and returns at once" \
  || no "session-start prints the notice and returns at once" "took ${took}s: $(cat "$TMP/o")"
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$UCS/last-check" ] && break; sleep 0.5; done
[ "$(cat "$UCS/last-check" 2>/dev/null)" = "$(date +%F)" ] \
  && ok "session-start runs today's check in the background" \
  || no "session-start runs today's check in the background" "no stamp in $UCS"
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$UCS/claude-version" ] && break; sleep 0.5; done
[ "$(cat "$UCS/claude-version" 2>/dev/null)" = 3.0.0 ] \
  && ok "and claude-check after it" || no "and claude-check after it" "no claude-version in $UCS"
cp "$H/manifest.sh" "$TMP/manifest.nt"; echo 'UPDATE_NOTICE=0' >> "$H/manifest.sh"
"$H/install.sh" --yes >/dev/null 2>&1
[ "$(count_notice)" = 0 ] && jq -e '.hooks.PreToolUse' "$CLAUDE_DIR/settings.json" >/dev/null \
  && ok "UPDATE_NOTICE=0 takes the entry out and leaves the package's own" \
  || no "UPDATE_NOTICE=0 takes the entry out and leaves the package's own" "$(jq -c .hooks "$CLAUDE_DIR/settings.json")"
cp "$TMP/manifest.nt" "$H/manifest.sh"
"$H/install.sh" --yes >/dev/null 2>&1
"$H/uninstall.sh" --yes >/dev/null 2>&1
[ "$(count_notice)" = 0 ] && ok "uninstall takes the entry out" || no "uninstall takes the entry out" "$(count_notice)"
"$NEW" --name nr-skill --kind skill --no-release --dir "$TMP" >/dev/null 2>&1
"$TMP/nr-skill/install.sh" --yes >"$TMP/o" 2>&1
! grep -q 'nr-skill/update-check.sh' "$CLAUDE_DIR/settings.json" && ! grep -q 'Merging into' "$TMP/o" \
  && ok "a package without releases registers nothing" \
  || no "a package without releases registers nothing" "$(tail -5 "$TMP/o")"
"$TMP/nr-skill/uninstall.sh" --yes >/dev/null 2>&1

echo "post_uninstall"
# It runs after everything is removed, is skipped under KIT_SKIP_MACHINE_HOOKS=1,
# and a failure is reported with a non-zero exit.
cp "$H/manifest.sh" "$TMP/manifest.orig"
cat >> "$H/manifest.sh" <<'EOF'
post_uninstall() { [ -e "$CLAUDE_DIR/hooks/test-hook.sh" ] && echo present > "$CLAUDE_DIR/postun-ran" || echo absent > "$CLAUDE_DIR/postun-ran"; return "${POSTUN_RC:-0}"; }
EOF
"$H/install.sh" --yes >/dev/null 2>&1
rm -f "$CLAUDE_DIR/postun-ran"
KIT_SKIP_MACHINE_HOOKS=0 "$H/uninstall.sh" --yes >"$TMP/o" 2>&1
[ "$(cat "$CLAUDE_DIR/postun-ran" 2>/dev/null)" = absent ] && grep -q 'ok    post_uninstall$' "$TMP/o" \
  && ok "post_uninstall runs once the files are gone" \
  || no "post_uninstall runs once the files are gone" "$(tail -5 "$TMP/o")"
rm -f "$CLAUDE_DIR/postun-ran"
"$H/install.sh" --yes >/dev/null 2>&1
"$H/uninstall.sh" --yes >"$TMP/o" 2>&1
[ ! -e "$CLAUDE_DIR/postun-ran" ] && grep -q 'post_uninstall skipped (KIT_SKIP_MACHINE_HOOKS=1)' "$TMP/o" \
  && ok "KIT_SKIP_MACHINE_HOOKS=1 skips post_uninstall and says so" \
  || no "KIT_SKIP_MACHINE_HOOKS=1 skips post_uninstall and says so" "$(tail -5 "$TMP/o")"
"$H/install.sh" --yes >/dev/null 2>&1
KIT_SKIP_MACHINE_HOOKS=0 POSTUN_RC=3 "$H/uninstall.sh" --yes >"$TMP/o" 2>&1 \
  && no "a failing post_uninstall fails the uninstall" "exited 0" \
  || { [ ! -e "$CLAUDE_DIR/hooks/test-hook.sh" ] && grep -q 'post_uninstall in manifest.sh failed' "$TMP/o" \
         && ok "a failing post_uninstall fails the uninstall, with the files already gone" \
         || no "a failing post_uninstall fails the uninstall, with the files already gone" "$(tail -5 "$TMP/o")"; }
rm -f "$CLAUDE_DIR/postun-ran"
cp "$TMP/manifest.orig" "$H/manifest.sh"

echo "a mod"
MD="$TMP/test-mod"
for f in plugin/.claude-plugin/plugin.json plugin/hooks/hooks.json plugin/hooks/register.tsx plugin/hooks/register.test.ts; do
  [ -f "$MD/$f" ] && ok "carries $f" || no "carries $f" "missing"
done
jq -e '.name == "test-mod"' "$MD/plugin/.claude-plugin/plugin.json" >/dev/null 2>&1 \
  && ok "plugin.json is named after the package" || no "plugin.json is named after the package" "$(cat "$MD/plugin/.claude-plugin/plugin.json")"
# The release workflow runs build() at the tag: plugin.json gets its version.
cp -r "$MD" "$TMP/mod-build"
( cd "$TMP/mod-build" && . ./manifest.sh && build 9.8.7 ) >/dev/null 2>&1
jq -e '.version == "9.8.7"' "$TMP/mod-build/plugin/.claude-plugin/plugin.json" >/dev/null 2>&1 \
  && ok "build stamps plugin.json with the release's version" || no "build stamps plugin.json with the release's version" "$(cat "$TMP/mod-build/plugin/.claude-plugin/plugin.json")"
( cd "$TMP/mod-build" && . ./manifest.sh && printf '%s\n' "${BUILD_OUTPUTS[@]}" ) | grep -qx 'plugin/.claude-plugin/plugin.json' \
  && ok "and lists it in BUILD_OUTPUTS, so the tarball carries the stamped one" || no "and lists it in BUILD_OUTPUTS, so the tarball carries the stamped one" "not listed"
rm -rf "$TMP/mod-build"
sed -i 's/^REQUIRES=()$/REQUIRES=(no-such-tool-kit-test)/' "$MD/manifest.sh"
CLAUDE_DIR="$TMP/mod-claude" "$MD/install.sh" --yes >"$TMP/o" 2>&1 \
  && no "a missing REQUIRES tool stops the install" "installed" \
  || { grep -q "Missing: no-such-tool-kit-test" "$TMP/o" && ok "a missing REQUIRES tool stops the install" || no "a missing REQUIRES tool stops the install" "$(tail -3 "$TMP/o")"; }
sed -i 's/^REQUIRES=(no-such-tool-kit-test)$/REQUIRES=()/' "$MD/manifest.sh"
if command -v claude >/dev/null 2>&1; then
  sed -i '/^no "behaviour is tested"/d' "$MD/test/run-tests.sh"
  "$MD/test/run-tests.sh" >"$TMP/o" 2>&1 \
    && ok "its own tests pass: validate, plugin test, install, uninstall, tarball" || no "its own tests pass: validate, plugin test, install, uninstall, tarball" "$(grep -A1 FAIL "$TMP/o" | head -8)"
  # An install that has moved: the marketplace of the same name is re-added
  # from the new directory, and the plugin is read from there.
  cp -r "$MD" "$TMP/mod-a"; cp -r "$MD" "$TMP/mod-b"
  CLAUDE_DIR="$TMP/mod-claude" "$TMP/mod-a/install.sh" --yes >/dev/null 2>&1
  CLAUDE_DIR="$TMP/mod-claude" "$TMP/mod-b/install.sh" --yes >"$TMP/o" 2>&1
  [ "$(CLAUDE_CONFIG_DIR="$TMP/mod-claude" claude plugin list --json 2>/dev/null | jq -r '.[] | select(.id == "test-mod@test-mod") | .readFromFolder')" = "$TMP/mod-b/plugin" ] \
    && ok "a reinstall from another directory moves the plugin there" || no "a reinstall from another directory moves the plugin there" "$(tail -6 "$TMP/o")"
  CLAUDE_DIR="$TMP/mod-claude" "$TMP/mod-b/uninstall.sh" --yes >/dev/null 2>&1
  [ ! -e "$TMP/mod-b" ] && [ -d "$TMP/mod-a" ] \
    && ok "uninstall removes its own directory only" || no "uninstall removes its own directory only" "$(ls -d "$TMP"/mod-? 2>&1)"
  mkdir "$TMP/mod-a/.git"
  CLAUDE_DIR="$TMP/mod-claude" "$TMP/mod-a/install.sh" --yes >/dev/null 2>&1
  CLAUDE_DIR="$TMP/mod-claude" "$TMP/mod-a/uninstall.sh" --yes >/dev/null 2>&1
  [ -d "$TMP/mod-a" ] && ok "and never a git checkout" || no "and never a git checkout" "removed it"
  rm -rf "$TMP/mod-a"
else
  no "claude is on PATH" "the mod tests run the claude CLI"
fi
"$NEW" --name mono-mod --kind mod --monorepo "$M" >/dev/null 2>&1
grep -q '^plugin lib manifest.sh' "$M/packages/mono-mod/PAYLOAD" \
  && ok "a mod in a monorepo lists plugin/ in PAYLOAD" || no "a mod in a monorepo lists plugin/ in PAYLOAD" "$(cat "$M/packages/mono-mod/PAYLOAD" 2>&1)"
rm -rf "$M/packages/mono-mod"

echo "upgrading a package"
UP="$REPO/skill/bin/upgrade-package.sh"
bash -n "$UP" && ok "upgrade-package.sh parses" || no "upgrade-package.sh parses" "syntax error"
"$NEW" --name up-hook --kind hook --dir "$TMP" >/dev/null 2>&1
U="$TMP/up-hook"
[ -f "$U/.kit/settings" ] && [ -f "$U/.kit/files/install.sh" ] && [ -f "$U/.kit/files/dot-github/workflows/release.yml" ] \
  && ok "the scaffolder writes .kit/" || no "the scaffolder writes .kit/" "$(find "$U/.kit" 2>&1 | head -5)"
[ ! -e "$U/.kit/files/.claude" ] && ok "with .claude/ stored as dot-claude/" || no "with .claude/ stored as dot-claude/" "a literal .claude/ under .kit/"
grep -qx "kit=$(cat "$REPO/skill/VERSION")" "$U/.kit/settings" \
  && ok ".kit/settings records the kit's version" || no ".kit/settings records the kit's version" "$(cat "$U/.kit/settings")"
"$UP" "$U" >"$TMP/o" 2>&1 && grep -q "0 to write, 0 left for you" "$TMP/o" \
  && ok "a fresh package is up to date" || no "a fresh package is up to date" "$(tail -4 "$TMP/o")"

# A newer kit: a copy of skill/ with its templates changed.
K2="$TMP/kit2"; cp -r "$REPO/skill" "$K2"; rm -f "$K2/VERSION"; echo 9.0.0 > "$K2/VERSION"
echo "# kit change one" >> "$K2/template/install.sh"
echo "# kit change two" >> "$K2/template/uninstall.sh"
sed -i 's/^set -euo pipefail$/set -euo pipefail # kit change three/' "$K2/template/update.sh"
echo "# kit change four" >> "$K2/template/manifest.hook.sh"
sed -i '2a # local tweak, near the top' "$U/uninstall.sh"
sed -i 's/^set -euo pipefail$/set -euo pipefail # local tweak/' "$U/update.sh"
echo "# local tweak to a file the kit has not changed" >> "$U/lib/update-check.sh"
owned_sum(){ ( cd "$U" && cat manifest.sh README.md VERSION test/run-tests.sh hooks/up-hook.sh | sha256sum ); }
before_owned=$(owned_sum); before_install=$(sha256sum < "$U/install.sh")
"$K2/bin/upgrade-package.sh" "$U" >"$TMP/o" 2>&1
[ "$(sha256sum < "$U/install.sh")" = "$before_install" ] \
  && ok "a dry run writes nothing" || no "a dry run writes nothing" "install.sh changed"
grep -q "stale  *install.sh" "$TMP/o" && grep -q "+# kit change one" "$TMP/o" \
  && ok "an unedited file is stale, and its diff shown" || no "an unedited file is stale, and its diff shown" "$(grep install.sh "$TMP/o")"
grep -q "merged  *uninstall.sh" "$TMP/o" \
  && ok "a hand-edited file merges with the kit's change" || no "a hand-edited file merges with the kit's change" "$(grep uninstall.sh "$TMP/o")"
grep -q "conflict  *update.sh" "$TMP/o" \
  && ok "the same line changed both ways is a conflict" || no "the same line changed both ways is a conflict" "$(grep 'update.sh' "$TMP/o" | head -2)"
grep -q "up to date  *lib/update-check.sh  (hand edits kept)" "$TMP/o" \
  && ok "a hand edit to a file the kit has not changed stands" || no "a hand edit to a file the kit has not changed stands" "$(grep update-check "$TMP/o")"
grep -q "+# kit change four" "$TMP/o" && grep -q "the template for a hook package has changed" "$TMP/o" \
  && ok "a manifest template change is shown, not applied" || no "a manifest template change is shown, not applied" "$(grep -A2 'manifest.sh' "$TMP/o" | head -4)"
"$K2/bin/upgrade-package.sh" "$U" --apply >"$TMP/o" 2>&1 \
  && no "--apply fails while a conflict is left" "exited 0" || ok "--apply fails while a conflict is left"
tail -1 "$U/install.sh" | grep -q "kit change one" && cmp -s "$U/install.sh" "$U/.kit/files/install.sh" \
  && ok "--apply writes the stale file and records it" || no "--apply writes the stale file and records it" "$(tail -1 "$U/install.sh")"
grep -q "local tweak, near the top" "$U/uninstall.sh" && grep -q "kit change two" "$U/uninstall.sh" \
  && ok "the merge keeps the hand edit and the kit's change" || no "the merge keeps the hand edit and the kit's change" "$(head -4 "$U/uninstall.sh")"
grep -q "pipefail # local tweak$" "$U/update.sh" && ! grep -q '<<<<<<<' "$U/update.sh" \
  && ok "the conflicting file is left as it was" || no "the conflicting file is left as it was" "$(grep -n 'pipefail\|<<<' "$U/update.sh")"
! grep -q "kit change three" "$U/.kit/files/update.sh" \
  && ok "and keeps its old record, to merge against later" || no "and keeps its old record, to merge against later" "record replaced"
[ -x "$U/install.sh" ] && ok "written files keep their mode" || no "written files keep their mode" "install.sh lost +x"
[ "$(owned_sum)" = "$before_owned" ] \
  && ok "manifest.sh, README.md, VERSION, the tests and the code are untouched" || no "manifest.sh, README.md, VERSION, the tests and the code are untouched" "a package-owned file changed"
"$K2/bin/upgrade-package.sh" "$U" --apply --force update.sh >"$TMP/o" 2>&1 \
  && ok "--force resolves the conflict" || no "--force resolves the conflict" "$(tail -3 "$TMP/o")"
grep -q "kit change three" "$U/update.sh" && ! grep -q "local tweak" "$U/update.sh" \
  && ok "by taking the new kit's version" || no "by taking the new kit's version" "$(grep -n pipefail "$U/update.sh")"
grep -qx "kit=9.0.0" "$U/.kit/settings" && ok ".kit/settings records the new kit" || no ".kit/settings records the new kit" "$(grep kit= "$U/.kit/settings")"
"$K2/bin/upgrade-package.sh" "$U" >"$TMP/o" 2>&1 && grep -q "0 to write, 0 left for you" "$TMP/o" \
  && ok "and a second run finds nothing to do" || no "and a second run finds nothing to do" "$(tail -3 "$TMP/o")"
grep -q "template for a hook package has changed" "$TMP/o" \
  && no "the manifest notice is given once" "repeated" || ok "the manifest notice is given once"
"$UP" "$U" >"$TMP/o" 2>&1 \
  && no "an older kit refuses" "ran" || { grep -q "newer than this kit" "$TMP/o" && ok "an older kit refuses" || no "an older kit refuses" "$(tail -2 "$TMP/o")"; }
"$UP" "$U" --allow-downgrade >"$TMP/o" 2>&1; grep -q "stale  *install.sh" "$TMP/o" \
  && ok "unless --allow-downgrade" || no "unless --allow-downgrade" "$(tail -3 "$TMP/o")"
"$UP" "$U" --force manifest.sh >"$TMP/o" 2>&1 --allow-downgrade \
  && no "--force refuses a file the kit does not own" "accepted" || ok "--force refuses a file the kit does not own"

echo "upgrading a package made before .kit/"
"$NEW" --name old-skill --kind skill --dir "$TMP" >/dev/null 2>&1
O="$TMP/old-skill"; rm -rf "$O/.kit"
echo "# hand edit" >> "$O/install.sh"
"$UP" "$O" >"$TMP/o" 2>&1
grep -q "no .kit/" "$TMP/o" && grep -q "== old-skill (skill)" "$TMP/o" && grep -q "slug=lenny1882/old-skill monorepo=0 release=1 payload=skill lib" "$TMP/o" \
  && ok "reads its settings from the package" || no "reads its settings from the package" "$(sed -n 1,5p "$TMP/o")"
grep -q "hand-edited  *install.sh" "$TMP/o" && grep -q "up to date  *uninstall.sh" "$TMP/o" \
  && ok "a differing file is hand-edited, a matching one up to date" || no "a differing file is hand-edited, a matching one up to date" "$(grep 'install.sh' "$TMP/o")"
"$UP" "$O" --apply --adopt install.sh >"$TMP/o" 2>&1 \
  && ok "--adopt keeps the hand edit" || no "--adopt keeps the hand edit" "$(tail -3 "$TMP/o")"
tail -1 "$O/install.sh" | grep -q "hand edit" && [ -f "$O/.kit/files/install.sh" ] && ! grep -q "hand edit" "$O/.kit/files/install.sh" \
  && ok "and records the render as its origin" || no "and records the render as its origin" "$(ls "$O/.kit/files" 2>&1)"
sed -i '/^. "\$REPO\/test\/installer-tests.sh"$/d' "$O/test/run-tests.sh"
"$UP" "$O" >"$TMP/o" 2>&1
grep -q "does not source test/installer-tests.sh" "$TMP/o" \
  && ok "says when run-tests.sh does not source the installer tests" || no "says when run-tests.sh does not source the installer tests" "no notice"
cp -r "$P" "$TMP/old-mono-copy"; rm -rf "$P/.kit"
"$UP" "$P" >"$TMP/o" 2>&1
grep -q "slug=lenny1882/test-mono monorepo=1" "$TMP/o" && grep -q "up to date  *update.sh" "$TMP/o" \
  && ok "a monorepo package keeps its versions.txt lookup" || no "a monorepo package keeps its versions.txt lookup" "$(sed -n 3,14p "$TMP/o")"
rm -rf "$P"; mv "$TMP/old-mono-copy" "$P"

cp -r "$TMP/test-mod" "$TMP/old-mod"; rm -rf "$TMP/old-mod/.kit"
"$UP" "$TMP/old-mod" >"$TMP/o" 2>&1
grep -q "== old-mod (mod)\|== test-mod (mod)" "$TMP/o" \
  && ok "upgrade-package.sh recognises a mod without .kit/" || no "upgrade-package.sh recognises a mod without .kit/" "$(sed -n 1,3p "$TMP/o")"
rm -rf "$TMP/old-mod"

echo "upgrading a monorepo root"
"$UP" --root "$M" >"$TMP/o" 2>&1 && grep -q "0 to write, 0 left for you" "$TMP/o" \
  && ok "a fresh root is up to date" || no "a fresh root is up to date" "$(tail -4 "$TMP/o")"
echo "# kit change" >> "$K2/template/monorepo/test/run-tests.sh"
"$K2/bin/upgrade-package.sh" --root "$M" >"$TMP/o" 2>&1
grep -q "stale  *test/run-tests.sh" "$TMP/o" \
  && ok "its test runner is kit-owned" || no "its test runner is kit-owned" "$(grep run-tests "$TMP/o")"
"$UP" --root "$P" >"$TMP/o" 2>&1 \
  && no "--root refuses a package" "accepted" || ok "--root refuses a package"

echo "generated scripts pass shellcheck"
# Every kind, standalone, without releases and inside a monorepo, and the
# monorepo root: a package's own lint should find nothing in the kit's files.
if command -v shellcheck >/dev/null 2>&1; then
  SC="$TMP/shellcheck"; mkdir -p "$SC/solo"
  "$NEWMONO" --name sc-mono --dir "$SC" --slug o/sc-mono >/dev/null 2>&1
  for kind in hook skill command mod; do
    "$NEW" --name "sc-$kind" --kind "$kind" --dir "$SC/solo" >/dev/null 2>&1
    "$NEW" --name "sc-norel-$kind" --kind "$kind" --no-release --dir "$SC/solo" >/dev/null 2>&1
    "$NEW" --name "sc-in-$kind" --kind "$kind" --monorepo "$SC/sc-mono" >/dev/null 2>&1
  done
  n=$(find "$SC" -name '*.sh' -not -path '*/.kit/*' | wc -l)
  if [ "$n" -lt 70 ]; then no "generated scripts pass shellcheck" "only $n scripts generated"
  elif find "$SC" -name '*.sh' -not -path '*/.kit/*' -print0 | xargs -0 shellcheck -f gcc >"$TMP/o" 2>&1; then
    ok "generated scripts pass shellcheck ($n files)"
  else no "generated scripts pass shellcheck" "$(sed "s|$SC/||" "$TMP/o" | head -12)"; fi
else
  no "generated scripts pass shellcheck" "shellcheck is not on PATH"
fi

echo "the kit is up to date with itself"
# The kit is a skill package carrying its own .kit/. Its install.sh and the
# rest must be what its own template generates, or they have drifted.
"$UP" "$REPO" >"$TMP/o" 2>&1 && grep -q "0 to write, 0 left for you" "$TMP/o" \
  && ok "upgrade-package.sh finds nothing to do on the kit" || no "upgrade-package.sh finds nothing to do on the kit" "$(grep -v 'up to date' "$TMP/o" | head -12)"
# "Hand edits kept" is up to date for a package, but for the kit it is drift.
# The release skill is the one exception: it says where the kit's VERSION lives.
drift=$(grep "(hand edits kept)" "$TMP/o" | grep -v "\.claude/skills/release/SKILL\.md" || true)
[ -z "$drift" ] && ok "and none of the kit's own files differs from its template" \
  || no "and none of the kit's own files differs from its template" "$drift"

echo "the generated tests fail until behaviour is tested"
"$TMP/test-hook/test/run-tests.sh" >"$TMP/o" 2>&1
grep -q "no behaviour tests written yet" "$TMP/o" \
  && ok "the TODO is a failing test, not a comment" || no "the TODO is a failing test, not a comment" "$(tail -3 "$TMP/o")"
grep -qE '^[1-9][0-9]* passed' "$TMP/o" \
  && ok "the installer tests pass in a fresh package" || no "the installer tests pass in a fresh package" "$(tail -3 "$TMP/o")"
echo "the kit is packaged the way it packages other things"
for f in manifest.sh install.sh uninstall.sh update.sh lib/update-check.sh \
         .github/workflows/release.yml .claude/skills/release/SKILL.md; do
  [ -e "$REPO/$f" ] && ok "carries $f" || no "carries $f" "missing"
done
grep -q 'GITHUB_SLUG="lenny1882/package-kit"' "$REPO/update.sh" \
  && ok "update.sh points at the repo" || no "update.sh points at the repo" "$(grep GITHUB_SLUG "$REPO/update.sh")"
# The repo name and the package name differ, so the tarball is not named after
# the repo. update.sh and the README one-liner both have to agree on which.
grep -q 'TARBALL_NAME="claude-package-kit.tar.gz"' "$REPO/update.sh" \
  && ok "update.sh looks for the right tarball" || no "update.sh looks for the right tarball" "$(grep TARBALL_NAME "$REPO/update.sh")"
grep -q -- '-- skill lib manifest.sh' "$REPO/.github/workflows/release.yml" \
  && ok "its own tarball payload matches its kind" || no "its own tarball payload matches its kind" "$(grep 'TAG" --' "$REPO/.github/workflows/release.yml")"

echo "the kit's own installer tests"
# The installer-tests.sh every package gets, run against the kit itself.
export CLAUDE_DIR="$TMP/self-installer"; mkdir -p "$CLAUDE_DIR"
. "$REPO/test/installer-tests.sh"

echo "the kit installs itself"
export CLAUDE_DIR="$TMP/self"; mkdir -p "$CLAUDE_DIR"
printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"someone-elses-thing"}]}]}}\n' \
  > "$CLAUDE_DIR/settings.json"
"$REPO/install.sh" --link --yes >"$TMP/o" 2>&1 \
  && ok "installs" || no "installs" "$(tail -5 "$TMP/o")"
grep -q "it does what it is supposed to" "$TMP/o" \
  && ok "the probe scaffolds a package for real" || no "the probe scaffolds a package for real" "$(tail -5 "$TMP/o")"
[ -f "$CLAUDE_DIR/skills/claude-package-kit/SKILL.md" ] \
  && ok "the skill lands where Claude Code looks" || no "the skill lands where Claude Code looks" "not in $CLAUDE_DIR/skills"
[ -x "$CLAUDE_DIR/skills/claude-package-kit/bin/new-package.sh" ] \
  && ok "the scaffolder is executable once installed" || no "the scaffolder is executable once installed" "not +x"
[ -x "$HOME/.local/share/claude-package-kit/update-check.sh" ] \
  && ok "the update check is installed" || no "the update check is installed" "missing"
# The installed kit is a copy of skill/ alone, so its version has to live there
# for .kit/settings to record which kit scaffolded a package.
[ -L "$REPO/VERSION" ] && [ "$(readlink "$REPO/VERSION")" = skill/VERSION ] \
  && ok "VERSION is a symlink to skill/VERSION" || no "VERSION is a symlink to skill/VERSION" "$(ls -l "$REPO/VERSION")"
[ "$(cat "$CLAUDE_DIR/skills/claude-package-kit/VERSION" 2>/dev/null)" = "$(cat "$REPO/VERSION")" ] \
  && ok "the installed kit knows its version" || no "the installed kit knows its version" "no VERSION in the skill"
before=$(jq -S . "$CLAUDE_DIR/settings.json")
"$REPO/install.sh" --link --yes >/dev/null 2>&1 \
  && ok "installing twice is safe" || no "installing twice is safe" "second run failed"
[ "$before" = "$(jq -S . "$CLAUDE_DIR/settings.json")" ] \
  && ok "a skill package never touches settings.json" || no "a skill package never touches settings.json" "settings changed"
"$REPO/install.sh" --dry-run >"$TMP/o" 2>&1
grep -q "dry run" "$TMP/o" && ok "--dry-run writes nothing" || no "--dry-run writes nothing" "$(tail -3 "$TMP/o")"
"$REPO/uninstall.sh" --yes >"$TMP/o" 2>&1 \
  && ok "uninstalls" || no "uninstalls" "$(tail -3 "$TMP/o")"
[ -e "$CLAUDE_DIR/skills/claude-package-kit" ] \
  && no "uninstall removes the skill" "still there" || ok "uninstall removes the skill"
grep -q "someone-elses-thing" "$CLAUDE_DIR/settings.json" \
  && ok "and leaves other packages alone" || no "and leaves other packages alone" "removed them"


echo "the release tarball is enough to install from"
# The question a git checkout can never answer: is the payload list complete?
# CI builds the tarball with git archive at the tag; this builds the same file
# list out of the checkout and installs it, which is the part that matters.
payload=$(sed -n 's/^ *"\$TAG" -- //p' "$REPO/.github/workflows/release.yml")
[ -n "$payload" ] && ok "found the payload list in the workflow" || no "found the payload list in the workflow" "no git archive line"
mkdir -p "$TMP/tarball/claude-package-kit"
( cd "$REPO" && tar -cf - $payload ) | ( cd "$TMP/tarball/claude-package-kit" && tar -xf - )
export CLAUDE_DIR="$TMP/tarball-claude"; mkdir -p "$CLAUDE_DIR"
"$TMP/tarball/claude-package-kit/install.sh" --yes >"$TMP/o" 2>&1 \
  && ok "a tarball install works" || no "a tarball install works" "$(tail -4 "$TMP/o")"
grep -q "it does what it is supposed to" "$TMP/o" \
  && ok "and the probe passes from a copy install" || no "and the probe passes from a copy install" "$(tail -4 "$TMP/o")"
[ -f "$CLAUDE_DIR/skills/claude-package-kit/bin/new-package.sh" ] \
  && ok "the scaffolder survives the round trip" || no "the scaffolder survives the round trip" "missing"
[ -f "$CLAUDE_DIR/skills/claude-package-kit/VERSION" ] \
  && ok "and so does its VERSION" || no "and so does its VERSION" "missing from a tarball install"

echo "the suite itself"
# A test run must leave the checkout exactly as it found it. This is here
# because one of these suites did not: python's py_compile wrote a __pycache__
# directory into the source tree, which shows up as an untracked file long
# after anyone remembers running the tests.
after=$(find "$REPO" -path "$REPO/.git" -prune -o -print | sort)
[ "$REPO_SNAPSHOT" = "$after" ] \
  && ok "leaves nothing behind in the checkout" || no "leaves nothing behind in the checkout" "$(diff <(printf '%s\n' "$REPO_SNAPSHOT") <(printf '%s\n' "$after") | head -4)"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]
