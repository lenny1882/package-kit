# --- release lookup: GitHub's release list ------------------------------------
# new-package.sh inserts this for a package that has a repo to itself. The
# newest release in the repo is then this package's newest.
#
# On the stable channel (CHANNEL unset or "stable") this asks
# /releases/latest, which skips a draft or a pre-release no matter how its
# version number sorts. On the pre-release channel (CHANNEL=pre) it reads the
# 100 most recent releases, pre-releases included, and takes the highest
# version among them by version_gt — so a final release still beats its own
# release candidates.
#
# release_lookup sets tag, latest and rel_url, or returns 1 with the reason in
# lookup_error. release_for <version> sets tag and rel_url for one named
# version, for update.sh --version. Both run curl as "${CURL[@]}", so a caller
# can wrap it in `timeout`. `jq` is used when present; otherwise a plain-text
# scrape of the API response takes over.

# Pull one string field out of a JSON blob: $1 is the JSON, $2 the field name.
# The scrape is good enough for the flat string fields read here.
json_field() {
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$1" | jq -r --arg f "$2" '.[$f] // empty'
  else
    printf '%s' "$1" \
      | grep -o "\"$2\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" | head -1 \
      | sed -E 's/.*:[[:space:]]*"(.*)"$/\1/'
  fi
}

release_for() {
  tag="v$1"
  rel_url="https://github.com/$GITHUB_SLUG/releases/tag/$tag"
}

release_lookup() {
  local response http_code json url t v
  tag=""; latest=""; rel_url=""; lookup_error=""

  if [ "${CHANNEL:-stable}" = pre ]; then
    url="https://api.github.com/repos/$GITHUB_SLUG/releases?per_page=100"
  else
    url="https://api.github.com/repos/$GITHUB_SLUG/releases/latest"
  fi
  response=$("${CURL[@]}" -sSL -w '\n%{http_code}' -H 'Accept: application/vnd.github+json' \
    "$url" 2>/dev/null) \
    || { lookup_error="Could not reach the GitHub Releases API. Check the network."; return 1; }
  http_code=$(printf '%s' "$response" | tail -1)
  json=$(printf '%s' "$response" | sed '$d')

  case "$http_code" in
    200) ;;
    404) lookup_error="GitHub reports no releases yet for $GITHUB_SLUG."; return 1 ;;
    *)   lookup_error="GitHub Releases API returned HTTP $http_code for $GITHUB_SLUG."; return 1 ;;
  esac

  if [ "${CHANNEL:-stable}" = pre ]; then
    # tag_name occurs once per release, and a quote inside a release's text is
    # escaped, so the scrape cannot pick one up from a release body.
    for t in $(printf '%s' "$json" \
        | grep -o '"tag_name"[[:space:]]*:[[:space:]]*"[^"]*"' \
        | sed -E 's/.*"([^"]*)"$/\1/'); do
      v=${t#v}
      printf '%s' "$v" | grep -Eq "$VERSION_RE" || continue
      version_gt "$latest" "$v" && { latest=$v; tag=$t; }
    done
    [ -n "$latest" ] || { lookup_error="GitHub reports no releases yet for $GITHUB_SLUG."; return 1; }
    rel_url="https://github.com/$GITHUB_SLUG/releases/tag/$tag"
    return 0
  fi

  tag=$(json_field "$json" tag_name)
  latest=$(printf '%s' "$tag" | sed 's/^v//' | grep -E "$STABLE_RE") || true
  [ -n "$latest" ] || { lookup_error="GitHub reports no releases yet for $GITHUB_SLUG."; return 1; }
  rel_url=$(json_field "$json" html_url)
}
