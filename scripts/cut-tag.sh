#!/usr/bin/env bash
# Bump the .NET version, commit it, tag it and push both.
#
# Inputs (environment):
#   INPUT_VERSION_LEVEL     patch | minor | major
#   INPUT_PROPS_PATH        path to Directory.Build.props
#   INPUT_COMMIT_CHANGES    "true" to commit the bumped props file
#   INPUT_COMMIT_MESSAGE    commit message; {version} is replaced
#   INPUT_SKIP_PUSH         "true" to stay local (no push, no remote lookups)
#   INPUT_MAX_ATTEMPTS      push attempts before giving up (default 3)
#   INPUT_RETRY_DELAY       seconds of backoff per attempt (default 5)
#
# Outputs (GITHUB_OUTPUT): version, tag, mode
#
# Versioning: with Directory.Build.props the file holds the last released version
# and the bump is committed; without it (retrofits) the latest v-prefixed tag is the
# version and nothing is committed.
#
# A rejected push (another merge landed during the run, or a transient server
# error) is retried from the branch's current tip: the bump is recomputed there,
# so the tag always marks a commit that is on the branch and the version is never
# one that is already tagged.
set -euo pipefail

level="${INPUT_VERSION_LEVEL:-patch}"
props="${INPUT_PROPS_PATH:-Directory.Build.props}"
commit_changes="${INPUT_COMMIT_CHANGES:-true}"
commit_message="${INPUT_COMMIT_MESSAGE:-}"
[ -n "$commit_message" ] || commit_message="Bump version to {version} [skip ci]"
skip_push="${INPUT_SKIP_PUSH:-false}"
max_attempts="${INPUT_MAX_ATTEMPTS:-3}"
output="${GITHUB_OUTPUT:-/dev/null}"

case "$level" in
  patch|minor|major) ;;
  *) echo "Error: Invalid version-level. Must be 'patch', 'minor', or 'major'"; exit 1 ;;
esac

if [ -f "$props" ]; then mode="props"; else mode="tags"; fi
echo "mode=$mode" >> "$output"

# The branch a bump commit is pushed to: the checked-out branch, else (a detached
# checkout) the branch the workflow ran on. A run on a pull request or a tag has no
# branch to push to, so it is refused rather than pushed to a new branch named
# after its ref.
branch=$(git symbolic-ref --short -q HEAD || true)
if [ -z "$branch" ]; then
  case "${GITHUB_REF:-}" in
    refs/heads/?*) branch="${GITHUB_REF#refs/heads/}" ;;
  esac
fi

# True when tag v$1 exists on the remote. Exit 2 from ls-remote means "no such ref";
# anything else is a real failure, never read as "free".
remote_tag_exists() {
  [ "$skip_push" = "true" ] && return 1
  local rc=0
  git ls-remote --exit-code origin "refs/tags/v$1" >/dev/null 2>&1 || rc=$?
  case $rc in
    0) return 0 ;;
    2) return 1 ;;
    *) echo "Error: git ls-remote failed while checking v$1 (exit $rc)"; exit 1 ;;
  esac
}

current_version() {
  if [ "$mode" = "props" ]; then
    local v
    v=$(sed -n 's|.*<VersionPrefix>\([^<]*\)</VersionPrefix>.*|\1|p' "$props" | head -n 1)
    if [ -z "$v" ]; then
      echo "Error: Could not find VersionPrefix in $props" >&2
      exit 1
    fi
    echo "$v"
  else
    # A shallow checkout has no tags; fetch them so callers need no fetch-depth: 0.
    git fetch --tags --force --quiet 2>/dev/null || true
    local latest
    latest=$(git tag --sort=-version:refname | awk '/^v[0-9]+\.[0-9]+\.[0-9]+$/ { print; exit }')
    if [ -n "$latest" ]; then echo "${latest#v}"; else echo "0.0.0"; fi
  fi
}

# Bump from the working tree, skip versions already tagged, commit and tag locally.
bump_and_tag() {
  local current major minor patch skips=0
  current=$(current_version)
  echo "Current version: $current"
  IFS='.' read -r major minor patch <<< "$current"
  case "$level" in
    major) major=$((major + 1)); minor=0; patch=0 ;;
    minor) minor=$((minor + 1)); patch=0 ;;
    patch) patch=$((patch + 1)) ;;
  esac
  # The version file can fall behind the tags (a lost bump, a revert): move forward
  # to the first free version instead of colliding with an existing release.
  while remote_tag_exists "$major.$minor.$patch"; do
    echo "v$major.$minor.$patch is already tagged; trying the next patch"
    skips=$((skips + 1))
    if [ "$skips" -ge 50 ]; then
      echo "Error: 50 versions after $current are already tagged. Set VersionPrefix in $props to the next unreleased version."
      exit 1
    fi
    patch=$((patch + 1))
  done
  version="$major.$minor.$patch"
  tag="v$version"
  echo "New version: $version"

  if [ "$mode" = "props" ]; then
    sed -i.bak "s/<VersionPrefix>$current<\/VersionPrefix>/<VersionPrefix>$version<\/VersionPrefix>/" "$props"
    rm -f "$props.bak"
    if [ "$commit_changes" = "true" ]; then
      git add "$props"
      git commit -m "${commit_message//\{version\}/$version}"
      echo "Committed version changes"
    else
      echo "Skipping commit (commit-changes is false)"
    fi
  else
    echo "Tag-driven mode: no version file to commit"
  fi

  git tag -a "$tag" -m "Release $tag"
  echo "Created tag: $tag"
}

pushes_commit() { [ "$mode" = "props" ] && [ "$commit_changes" = "true" ]; }

if pushes_commit && [ "$skip_push" != "true" ] && [ -z "$branch" ]; then
  echo "Error: the checkout is not on a branch (ref: ${GITHUB_REF:-none}). The bump commit needs a branch to push to: run this from a push to a branch, or set skip-push."
  exit 1
fi

# With commit-changes off, the bumped props file is never committed, so a retry must
# start from the file as it was, not from the version this attempt wrote into it.
props_backup=""
if [ "$mode" = "props" ] && ! pushes_commit; then
  props_backup=$(mktemp)
  cp "$props" "$props_backup"
fi

bump_and_tag

if [ "$skip_push" = "true" ]; then
  echo "Skipping push (skip-push is true)"
else
  attempt=1
  commit_pushed=false
  while :; do
    ok=true
    if pushes_commit && [ "$commit_pushed" = "false" ]; then
      if git push origin "HEAD:refs/heads/$branch"; then commit_pushed=true; else ok=false; fi
    fi
    if [ "$ok" = "true" ]; then
      git push origin "refs/tags/$tag" || ok=false
    fi
    if [ "$ok" = "true" ]; then
      echo "Pushed changes and tag to origin"
      break
    fi
    if [ "$attempt" -ge "$max_attempts" ]; then
      echo "Error: push failed after $max_attempts attempts. Re-run the workflow; the bump is recomputed from the branch's current tip."
      exit 1
    fi
    attempt=$((attempt + 1))
    sleep $(( (attempt - 1) * ${INPUT_RETRY_DELAY:-5} ))
    if pushes_commit && [ "$commit_pushed" = "true" ]; then
      # The bump commit is on the branch; only the tag is missing. Retry the tag as is.
      echo "Tag push failed; retrying the tag (attempt $attempt/$max_attempts)"
      continue
    fi
    echo "Push rejected; recomputing the bump from origin/$branch (attempt $attempt/$max_attempts)"
    git tag -d "$tag" >/dev/null
    if pushes_commit; then
      git fetch --quiet origin "$branch"
      git reset --hard FETCH_HEAD
    elif [ -n "$props_backup" ]; then
      cp "$props_backup" "$props"
    fi
    bump_and_tag
  done
fi

echo "version=$version" >> "$output"
echo "tag=$tag" >> "$output"
