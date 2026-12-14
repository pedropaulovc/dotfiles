#!/usr/bin/env bash
set -euo pipefail

repo_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
tmp_dir=$(mktemp -d)

cleanup() {
  chmod -R u+rwx "$tmp_dir" 2>/dev/null || true
  rm -rf "$tmp_dir"
}
trap cleanup EXIT HUP INT TERM

bin_dir="$tmp_dir/bin"
fake_bin="$tmp_dir/fake-bin"
upstream_dir="$tmp_dir/upstream"
ephemeral_dir="$tmp_dir/ephemeral"
ref_root="$tmp_dir/ref"
worktree_root="$tmp_dir/worktrees"
xdg_config="$tmp_dir/config"

mkdir -p "$bin_dir" "$fake_bin" "$upstream_dir" "$ephemeral_dir" "$xdg_config"

cp "$repo_dir/dot_local/private_bin/executable_git-ref-repo" "$bin_dir/git-ref-repo"
chmod +x "$bin_dir/git-ref-repo"
for cmd in refclone refsync refrm refls; do
  target=$(cat "$repo_dir/dot_local/private_bin/symlink_${cmd}")
  [ "$target" = "git-ref-repo" ] || {
    printf 'Unexpected symlink target for %s: %s\n' "$cmd" "$target" >&2
    exit 1
  }
  ln -s "$target" "$bin_dir/$cmd"
done

# Create upstream repo with regular file, executable file, symlink, and second branch.
git -C "$upstream_dir" init -b main >/dev/null
printf 'v1\n' >"$upstream_dir/README.md"
printf '#!/bin/sh\necho ok\n' >"$upstream_dir/run.sh"
chmod +x "$upstream_dir/run.sh"
ln -s README.md "$upstream_dir/link.md"
git -C "$upstream_dir" add README.md run.sh link.md
git -C "$upstream_dir" -c user.name=test -c user.email=test@example.com commit -m 'initial' >/dev/null
v1_sha=$(git -C "$upstream_dir" rev-parse --short HEAD)

git -C "$upstream_dir" checkout -b dev >/dev/null 2>&1
printf 'dev-v1\n' >"$upstream_dir/README.md"
git -C "$upstream_dir" add README.md
git -C "$upstream_dir" -c user.name=test -c user.email=test@example.com commit -m 'dev commit' >/dev/null
dev_sha=$(git -C "$upstream_dir" rev-parse --short HEAD)
git -C "$upstream_dir" checkout main >/dev/null 2>&1

# 1. Add read-only reference via refclone symlink
"$bin_dir/refclone" "$upstream_dir" demo --ref-root "$ref_root" --worktree-root "$worktree_root" --skip-task >/dev/null

bare_path="$ref_root/demo"
worktree_path="$worktree_root/demo"
[ -d "$bare_path" ] || { printf 'Bare repo was not created at %s\n' "$bare_path" >&2; exit 1; }
[ ! -e "$ref_root/demo.git" ] || { printf 'Bare repo unexpectedly used .git suffix\n' >&2; exit 1; }
[ -f "$worktree_path/README.md" ] || { printf 'Worktree file was not created at %s\n' "$worktree_path" >&2; exit 1; }
[ -x "$worktree_path/run.sh" ] || { printf 'Executable bit was not preserved on run.sh\n' >&2; exit 1; }
[ ! -x "$worktree_path/README.md" ] || { printf 'README.md unexpectedly became executable\n' >&2; exit 1; }
[ -L "$worktree_path/link.md" ] || { printf 'Symlink link.md was not preserved\n' >&2; exit 1; }

# 2. Verify read-only enforcement (edit, create, delete, rename, git ref mutation all blocked)
if (printf 'mutated\n' >"$worktree_path/README.md") 2>/dev/null; then
  printf 'Editing a file in the reference worktree unexpectedly succeeded.\n' >&2
  exit 1
fi
if (printf 'new\n' >"$worktree_path/stray.txt") 2>/dev/null; then
  printf 'Creating a file in the reference worktree unexpectedly succeeded.\n' >&2
  exit 1
fi
if rm -f "$worktree_path/README.md" 2>/dev/null; then
  printf 'Deleting a file in the reference worktree unexpectedly succeeded.\n' >&2
  exit 1
fi
if mv "$worktree_path/README.md" "$worktree_path/renamed.md" 2>/dev/null; then
  printf 'Renaming a file in the reference worktree unexpectedly succeeded.\n' >&2
  exit 1
fi
if git -C "$worktree_path" checkout -b oops 2>/dev/null; then
  printf 'Creating a git branch in the reference worktree unexpectedly succeeded.\n' >&2
  exit 1
fi

# 3. Verify normal reads and git inspection work
[ "$(cat "$worktree_path/README.md")" = "v1" ] || { printf 'Reading README.md failed.\n' >&2; exit 1; }
[ "$(cat "$worktree_path/link.md")" = "v1" ] || { printf 'Reading symlink link.md failed.\n' >&2; exit 1; }
[ "$(git -C "$worktree_path" rev-parse --short HEAD)" = "$v1_sha" ] || { printf 'Initial HEAD did not match v1.\n' >&2; exit 1; }
git -C "$worktree_path" status --short --branch >/dev/null

# 4. Verify refls output
list_out=$("$bin_dir/refls" --ref-root "$ref_root" --worktree-root "$worktree_root")
printf '%s\n' "$list_out" | grep -q "^NAME " || { printf 'Missing header in refls output:\n%s\n' "$list_out" >&2; exit 1; }
printf '%s\n' "$list_out" | grep -q "demo .* main .* $v1_sha .* $worktree_path .* $bare_path" || {
  printf 'Unexpected refls output:\n%s\n' "$list_out" >&2
  exit 1
}

# 5. Advance upstream and verify refsync updates HEAD, preserves mode, and re-locks
printf 'v2\n' >"$upstream_dir/README.md"
git -C "$upstream_dir" add README.md
git -C "$upstream_dir" -c user.name=test -c user.email=test@example.com commit -m 'second' >/dev/null
v2_sha=$(git -C "$upstream_dir" rev-parse --short HEAD)

"$bin_dir/refsync" --ref-root "$ref_root" --worktree-root "$worktree_root" >/dev/null
[ "$(git -C "$worktree_path" rev-parse --short HEAD)" = "$v2_sha" ] || { printf 'Sync did not advance HEAD to v2.\n' >&2; exit 1; }
[ "$(cat "$worktree_path/README.md")" = "v2" ] || { printf 'Sync did not update README.md.\n' >&2; exit 1; }
[ -x "$worktree_path/run.sh" ] || { printf 'Sync lost executable bit on run.sh.\n' >&2; exit 1; }
[ ! -x "$worktree_path/README.md" ] || { printf 'Sync added executable bit to README.md.\n' >&2; exit 1; }
if (printf 'mutated-after-sync\n' >"$worktree_path/README.md") 2>/dev/null; then
  printf 'Reference worktree was not re-locked after sync.\n' >&2
  exit 1
fi

# 6. Verify missing worktree detection and recreation on sync
chmod -R u+rwx "$worktree_path"
rm -rf "$worktree_path"
missing_out=$("$bin_dir/refls" --ref-root "$ref_root" --worktree-root "$worktree_root")
printf '%s\n' "$missing_out" | grep -q "(missing worktree)" || {
  printf 'refls did not report missing worktree:\n%s\n' "$missing_out" >&2
  exit 1
}
"$bin_dir/refsync" demo --ref-root "$ref_root" --worktree-root "$worktree_root" >/dev/null
[ "$(git -C "$worktree_path" rev-parse --short HEAD)" = "$v2_sha" ] || { printf 'Recreated worktree HEAD mismatch.\n' >&2; exit 1; }
if (printf 'mutated-recreated\n' >"$worktree_path/README.md") 2>/dev/null; then
  printf 'Recreated worktree was not locked read-only.\n' >&2
  exit 1
fi

# 7. Verify branch switch and failed branch switch leaves config & lock intact
"$bin_dir/refsync" demo --branch dev --ref-root "$ref_root" --worktree-root "$worktree_root" >/dev/null
[ "$(git -C "$worktree_path" rev-parse --short HEAD)" = "$dev_sha" ] || { printf 'Branch switch to dev failed.\n' >&2; exit 1; }
[ "$(cat "$worktree_path/README.md")" = "dev-v1" ] || { printf 'Branch switch content mismatch.\n' >&2; exit 1; }
if "$bin_dir/refsync" demo --branch nonexistent --ref-root "$ref_root" --worktree-root "$worktree_root" >/dev/null 2>&1; then
  printf 'refsync --branch nonexistent unexpectedly succeeded.\n' >&2
  exit 1
fi
[ "$(git -C "$bare_path" config --get ref.branch)" = "dev" ] || { printf 'Failed branch switch corrupted ref.branch.\n' >&2; exit 1; }
if (printf 'mutated-after-failed-branch\n' >"$worktree_path/README.md") 2>/dev/null; then
  printf 'Worktree was left unlocked after failed branch switch.\n' >&2
  exit 1
fi

# 8. Verify failed fetch still re-locks bare repo and worktree
git -C "$ephemeral_dir" init -b main >/dev/null
printf 'ephemeral\n' >"$ephemeral_dir/file.txt"
git -C "$ephemeral_dir" add file.txt
git -C "$ephemeral_dir" -c user.name=test -c user.email=test@example.com commit -m 'init' >/dev/null
"$bin_dir/refclone" "$ephemeral_dir" broken --ref-root "$ref_root" --worktree-root "$worktree_root" --skip-task >/dev/null
rm -rf "$ephemeral_dir"
if "$bin_dir/refsync" broken --ref-root "$ref_root" --worktree-root "$worktree_root" >/dev/null 2>&1; then
  printf 'refsync succeeded against deleted upstream.\n' >&2
  exit 1
fi
if (printf 'mutated\n' >"$worktree_root/broken/file.txt") 2>/dev/null; then
  printf 'Worktree was left unlocked after failed fetch.\n' >&2
  exit 1
fi
if git -C "$worktree_root/broken" checkout -b oops 2>/dev/null; then
  printf 'Bare repo was left unlocked after failed fetch.\n' >&2
  exit 1
fi
"$bin_dir/refrm" broken --ref-root "$ref_root" --worktree-root "$worktree_root" >/dev/null

# 9. Verify path traversal and invalid name rejection
if "$bin_dir/refrm" '../escape' --ref-root "$ref_root" --worktree-root "$worktree_root" 2>/dev/null; then
  printf 'refrm accepted a path traversal name.\n' >&2
  exit 1
fi
if "$bin_dir/refsync" '../escape' --ref-root "$ref_root" --worktree-root "$worktree_root" 2>/dev/null; then
  printf 'refsync accepted a path traversal name.\n' >&2
  exit 1
fi

# 10. Verify systemd user timer auto-registration via refclone symlink (resolves ExecStart to git-ref-repo)
systemctl_log="$tmp_dir/systemctl.log"
cat >"$fake_bin/systemctl" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$systemctl_log"
case "\$*" in
  "--user show-environment") exit 0 ;;
  "--user is-enabled "*) exit 1 ;;
  "--user daemon-reload") exit 0 ;;
  "--user enable --now "*) exit 0 ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$fake_bin/systemctl"

"$bin_dir/refrm" demo --ref-root "$ref_root" --worktree-root "$worktree_root" >/dev/null
if [ -e "$bare_path" ] || [ -e "$worktree_path" ]; then
  printf 'refrm did not delete bare repo and worktree.\n' >&2
  exit 1
fi

PATH="$fake_bin:$PATH" XDG_CONFIG_HOME="$xdg_config" \
  "$bin_dir/refclone" "$upstream_dir" demo --ref-root "$ref_root" --worktree-root "$worktree_root" --interval 15 >/dev/null

service_file="$xdg_config/systemd/user/git-ref-repo-sync.service"
timer_file="$xdg_config/systemd/user/git-ref-repo-sync.timer"
[ -f "$service_file" ] || { printf 'Service file was not created.\n' >&2; exit 1; }
[ -f "$timer_file" ] || { printf 'Timer file was not created.\n' >&2; exit 1; }
resolved_script=$(readlink -f -- "$bin_dir/git-ref-repo")
grep -Fq "ExecStart=\"$resolved_script\" sync --ref-root \"$ref_root\" --worktree-root \"$worktree_root\"" "$service_file" || {
  printf 'Unexpected ExecStart in service file:\n%s\n' "$(cat "$service_file")" >&2
  exit 1
}
grep -Fq "OnUnitActiveSec=15min" "$timer_file" || {
  printf 'Unexpected interval in timer file:\n%s\n' "$(cat "$timer_file")" >&2
  exit 1
}
grep -Fq -- "--user daemon-reload" "$systemctl_log" || { printf 'systemctl daemon-reload was not called.\n' >&2; exit 1; }
grep -Fq -- "--user enable --now git-ref-repo-sync.timer" "$systemctl_log" || { printf 'systemctl enable --now was not called.\n' >&2; exit 1; }

# 11. Final clean removal
"$bin_dir/refrm" demo --ref-root "$ref_root" --worktree-root "$worktree_root" >/dev/null
if [ -e "$bare_path" ] || [ -e "$worktree_path" ]; then
  printf 'Final refrm did not delete bare repo and worktree.\n' >&2
  exit 1
fi

printf 'git-ref-repo Linux add, read-only enforcement, list, sync, systemd timer, and remove passed.\n'
