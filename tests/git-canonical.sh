#!/usr/bin/env bash
set -euo pipefail

repo_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT HUP INT TERM

bin_dir="$tmp_dir/bin"
upstream_dir="$tmp_dir/upstream"
root="$tmp_dir/src"
canonical="$root/demo"
agent_worktree="$root/.wt/demo-feature"
identity=(-c user.name=test -c user.email=test@example.com)

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

publish_upstream() {
  printf '%s\n' "$1" >"$upstream_dir/README.md"
  git -C "$upstream_dir" add --all
  git -C "$upstream_dir" "${identity[@]}" commit --quiet -m "$2"
  git -C "$upstream_dir" rev-parse HEAD
}

head_sha() {
  git -C "$canonical" rev-parse HEAD
}

mkdir -p "$bin_dir" "$upstream_dir"
cp "$repo_dir/dot_local/private_bin/executable_git-canonical" "$bin_dir/git-canonical"
chmod +x "$bin_dir/git-canonical"
for cmd in canonclone canonsync canonrm canonls; do
  target=$(cat "$repo_dir/dot_local/private_bin/symlink_${cmd}")
  [ "$target" = "git-canonical" ] || fail "unexpected symlink target for $cmd: $target"
  ln -s "$target" "$bin_dir/$cmd"
done

git -C "$upstream_dir" init --quiet -b main
printf '.venv/\n' >"$upstream_dir/.gitignore"
v1=$(publish_upstream v1 initial)

# 1. canonclone: writable clone, detached at origin/main, no stale local branch.
"$bin_dir/canonclone" "$upstream_dir" demo --root "$root" --skip-task >/dev/null
[ "$(head_sha)" = "$v1" ] || fail 'canonical clone is not at upstream v1'
! git -C "$canonical" symbolic-ref --quiet HEAD >/dev/null || fail 'canonical HEAD is not detached'
[ -z "$(git -C "$canonical" branch --list main)" ] || fail 'canonical clone kept a local main branch'
[ "$(git -C "$canonical" config --get canonical.branch)" = main ] || fail 'canonical.branch is not recorded'
[ "$(git -C "$canonical" config --get core.filesRefLockTimeout)" = 10000 ] || fail 'ref lock timeout is not configured'
[ "$(git -C "$canonical" config --get maintenance.auto)" = false ] || fail 'automatic maintenance is not disabled'

# 2. Plain git agent flow from the canonical clone: worktree, commit, fetch.
git -C "$canonical" worktree add --quiet -b feature "$agent_worktree" origin/main
printf 'feature\n' >"$agent_worktree/feature.txt"
git -C "$agent_worktree" add feature.txt
git -C "$agent_worktree" "${identity[@]}" commit --quiet -m feature
git -C "$agent_worktree" fetch --quiet origin

# 3. Clean sync fast-forwards and keeps ignored files.
mkdir -p "$canonical/.venv"
printf 'env\n' >"$canonical/.venv/marker"
v2=$(publish_upstream v2 second)
"$bin_dir/canonsync" --root "$root" >/dev/null
[ "$(head_sha)" = "$v2" ] || fail 'sync did not advance the canonical clone to v2'
[ "$(cat "$canonical/README.md")" = v2 ] || fail 'sync did not update the working tree'
[ -f "$canonical/.venv/marker" ] || fail 'sync deleted an ignored file'
[ -z "$(git -C "$canonical" for-each-ref refs/canonical/rescued)" ] || fail 'a clean sync created a rescue ref'

# 4. Dirty checkout: snapshot tracked + untracked edits, then reset to origin.
printf 'edited\n' >"$canonical/README.md"
printf 'stray\n' >"$canonical/stray.txt"
v3=$(publish_upstream v3 third)
"$bin_dir/canonsync" --root "$root" >/dev/null 2>&1
[ "$(head_sha)" = "$v3" ] || fail 'dirty sync did not reset to v3'
[ -z "$(git -C "$canonical" status --porcelain)" ] || fail 'dirty sync left the checkout dirty'
[ -f "$canonical/.venv/marker" ] || fail 'dirty sync deleted an ignored file'
rescued=$(git -C "$canonical" for-each-ref --format='%(refname)' refs/canonical/rescued)
[ "$(printf '%s\n' "$rescued" | wc -l)" -eq 1 ] || fail "expected one rescue ref, got: $rescued"
[ "$(git -C "$canonical" show "$rescued:README.md")" = edited ] || fail 'rescue ref lost the tracked edit'
[ "$(git -C "$canonical" show "$rescued:stray.txt")" = stray ] || fail 'rescue ref lost the untracked file'
[ "$(git -C "$canonical" rev-parse "$rescued^")" = "$v2" ] || fail 'rescue commit is not parented on the old HEAD'

# 5. Local commit on the detached canonical HEAD: kept by ref, then reset.
printf 'local\n' >"$canonical/local.txt"
git -C "$canonical" add local.txt
git -C "$canonical" "${identity[@]}" commit --quiet -m local
local_commit=$(head_sha)
v4=$(publish_upstream v4 fourth)
"$bin_dir/canonsync" --root "$root" >/dev/null 2>&1
[ "$(head_sha)" = "$v4" ] || fail 'sync did not reset a local commit to v4'
git -C "$canonical" for-each-ref --format='%(objectname)' refs/canonical/rescued | grep -qx "$local_commit" ||
  fail 'local commit was not kept in a rescue ref'

# 6. A failing repo fails the sync instead of being reported as synced.
git -C "$canonical" remote set-url origin "$tmp_dir/missing"
if "$bin_dir/canonsync" --root "$root" >/dev/null 2>&1; then
  fail 'sync succeeded although fetch failed'
fi
git -C "$canonical" remote set-url origin "$upstream_dir"

# 7. canonls reports the clone state.
listed=$("$bin_dir/canonls" --root "$root" | awk 'NR == 2 { print $1, $2, $4, $5, $6, $7 }')
[ "$listed" = 'demo main 0 clean 1 2' ] || fail "unexpected canonls output: $listed"

# 8. canonrm refuses while agent worktrees depend on the clone, rejects traversal.
if "$bin_dir/canonrm" demo --root "$root" >/dev/null 2>&1; then
  fail 'canonrm deleted a clone that still had linked worktrees'
fi
[ -d "$canonical" ] || fail 'refused canonrm still deleted the clone'
if "$bin_dir/canonrm" ../escape --root "$root" >/dev/null 2>&1; then
  fail 'canonrm accepted a path traversal name'
fi
git -C "$canonical" worktree remove --force "$agent_worktree"
"$bin_dir/canonrm" demo --root "$root" >/dev/null
[ ! -e "$canonical" ] || fail 'canonrm did not delete the canonical clone'

printf 'git-canonical add, agent worktree flow, sync (clean, dirty, local commit, failure), list, and remove passed.\n'
