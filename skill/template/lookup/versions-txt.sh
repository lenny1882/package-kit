# --- release lookup: versions.txt on the versions branch ---------------------
# new-package.sh inserts this for a package in a monorepo. There,
# /releases/latest returns whichever package released last, so the repo's
# release workflow keeps one line per package in versions.txt on the versions
# branch:
#
#   <name> <stable version> [<pre-release version>]
#
# The stable column is "-" for a package with only pre-releases so far. The
# third column is there only while a pre-release is higher than the stable
# version. The workflow writes a line only after that release's tarball is
# uploaded, so the file never names a version that cannot be downloaded.
#
# The stable channel (CHANNEL unset or "stable") reads column 2 only; the
# pre-release channel (CHANNEL=pre) takes the higher of columns 2 and 3.
#
# release_lookup sets tag, latest and rel_url, or returns 1 with the reason in
# lookup_error. release_for <version> sets tag and rel_url for one named
# version, for update.sh --version. It runs curl as "${CURL[@]}", so a caller
# can wrap it in `timeout`. VERSIONS_URL can be overridden, which is how tests
# run it against a local file.

VERSIONS_URL="${VERSIONS_URL:-https://raw.githubusercontent.com/$GITHUB_SLUG/versions/versions.txt}"

release_for() {
  tag="$PROJECT-v$1"
  rel_url="https://github.com/$GITHUB_SLUG/releases/tag/$tag"
}

release_lookup() {
  local list line stable pre
  tag=""; latest=""; rel_url=""; lookup_error=""

  list=$("${CURL[@]}" -fsSL "$VERSIONS_URL" 2>/dev/null) \
    || { lookup_error="Could not read $VERSIONS_URL — no release published yet, or no network."; return 1; }

  line=$(printf '%s\n' "$list" | awk -v p="$PROJECT" '$1 == p { print $2, $3; exit }')
  stable=$(printf '%s' "${line%% *}" | grep -E "$STABLE_RE") || true
  latest=$stable
  if [ "${CHANNEL:-stable}" = pre ]; then
    pre=$(printf '%s' "${line#* }" | grep -E "$VERSION_RE") || true
    version_gt "$latest" "$pre" && latest=$pre
  fi
  [ -n "$latest" ] || { lookup_error="$VERSIONS_URL lists no release of $PROJECT yet."; return 1; }

  release_for "$latest"
}
