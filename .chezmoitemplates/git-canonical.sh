#!/usr/bin/env bash
# Canonical clones: ordinary, writable, non-bare clones at <root>/<name> whose
# HEAD is detached at origin/<branch>. Agents start sessions there and create
# linked worktrees (omp /wt, task isolation, `git worktree add`) for their work;
# the sync timer keeps the checkout on the latest origin/<branch>.
set -euo pipefail
shopt -s inherit_errexit

ACTION=""
TARGET=""
NAME=""
BRANCH=""
ROOT="$HOME/src"
TASK_NAME="git-canonical-sync"
INTERVAL_MINUTES="10"
SKIP_TASK=0

REF_LOCK_TIMEOUT_MS=10000
RESCUE_REF_PREFIX="refs/canonical/rescued"
RESCUE_IDENTITY=(-c user.name=git-canonical -c user.email=git-canonical@localhost)

CLEANUP_REMOVE_PATH=""
SCRATCH_INDEX=""

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

warn() {
  printf 'warning: %s\n' "$*" >&2
}

info() {
  printf '%s\n' "$*"
}

usage() {
  cat <<'EOF'
Usage:
  git canonical add <owner/repo|url> [name] [-b|--branch <branch>] [options...]
  git canonical sync [name] [options...]
  git canonical remove <name> [options...]
  git canonical list [options...]
  git canonical install-task [options...]

Options:
  -b, --branch <branch>   Branch to track on add (default: remote HEAD or main)
      --root <path>       Canonical clone root (default: ~/src)
      --task-name <name>  Systemd user unit base name (default: git-canonical-sync)
      --interval <min>    Sync timer interval in minutes (default: 10)
      --skip-task         Do not auto-register the systemd user sync timer on add
  -h, --help              Show this help message
EOF
}

on_exit() {
  if [ -n "$SCRATCH_INDEX" ]; then
    rm -f -- "$SCRATCH_INDEX"
  fi
  if [ -n "$CLEANUP_REMOVE_PATH" ] && [ -e "$CLEANUP_REMOVE_PATH" ]; then
    rm -rf -- "$CLEANUP_REMOVE_PATH"
  fi
}

trap on_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

strip_trailing_slashes() {
  local p=$1
  while [ "$p" != "/" ] && [[ "$p" == */ ]]; do
    p=${p%/}
  done
  printf '%s' "$p"
}

resolve_repo_url() {
  local spec=$1
  if [ ! -e "$spec" ] && [[ "$spec" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9._-]+$ ]]; then
    printf 'https://github.com/%s.git' "$spec"
    return 0
  fi
  printf '%s' "$spec"
}

resolve_repo_name() {
  local repo_url=$1
  local resolved=${2-}

  if [ -z "$resolved" ]; then
    local trimmed=$repo_url
    while [[ "$trimmed" == */ || "$trimmed" == *\\ ]]; do
      trimmed=${trimmed%?}
    done
    trimmed=${trimmed%.git}
    trimmed=${trimmed##*/}
    trimmed=${trimmed##*\\}
    trimmed=${trimmed##*:}
    resolved=$trimmed
  fi

  if [ -z "$resolved" ] || [[ "$resolved" == .* ]] || [[ "$resolved" == -* ]] || [[ ! "$resolved" =~ ^[A-Za-z0-9._-]+$ ]]; then
    die "Invalid repository name: '$resolved'"
  fi

  printf '%s' "$resolved"
}

# Prints "<is_empty>\t<branch>" (is_empty is 1 when the remote has no branches).
resolve_remote_target() {
  local repo_url=$1
  local explicit_branch=${2-}

  local symref_out="" symref_rc=0 is_empty=0
  set +e
  symref_out=$(git ls-remote --symref -- "$repo_url" HEAD 2>/dev/null)
  symref_rc=$?
  set -e

  if [ "$symref_rc" -eq 0 ] && [ -z "$symref_out" ]; then
    local heads_out="" heads_rc=0
    set +e
    heads_out=$(git ls-remote --heads -- "$repo_url" 2>/dev/null)
    heads_rc=$?
    set -e
    if [ "$heads_rc" -eq 0 ] && [ -z "$heads_out" ]; then
      is_empty=1
    fi
  fi

  local branch=$explicit_branch
  if [ -z "$branch" ]; then
    branch=main
    if [ "$symref_rc" -eq 0 ]; then
      local line
      while IFS= read -r line; do
        if [[ "$line" =~ ^ref:[[:space:]]+refs/heads/([^[:space:]]+)[[:space:]]+HEAD$ ]]; then
          branch=${BASH_REMATCH[1]}
          break
        fi
      done <<<"$symref_out"
    fi
  fi

  printf '%s\t%s' "$is_empty" "$branch"
}

# Serializes this tool's own add/sync/remove; agents' git commands never take it.
acquire_lock() {
  mkdir -p -- "$ROOT"
  exec 9>"$ROOT/.git-canonical.lock"
  flock 9
}

canonical_branch() {
  local path=$1
  [ -d "$path/.git" ] && [ ! -L "$path" ] || return 1
  git -C "$path" config --local --get canonical.branch 2>/dev/null
}

discover_canonical_repos() {
  (
    shopt -s nullglob dotglob
    export LC_ALL=C
    local entry
    for entry in "$ROOT"/*/; do
      entry=${entry%/}
      if canonical_branch "$entry" >/dev/null; then
        basename -- "$entry"
      fi
    done
  )
}

require_canonical_repo() {
  local safe_name
  safe_name=$(resolve_repo_name "$1" "$1")
  canonical_branch "$ROOT/$safe_name" >/dev/null || die "No canonical clone named '$safe_name' under $ROOT"
  printf '%s' "$safe_name"
}

set_canonical_config() {
  local path=$1
  local tracked_branch=$2

  git -C "$path" config --local canonical.branch "$tracked_branch"
  # Many worktrees share one ref store; wait for a lock instead of failing.
  git -C "$path" config --local core.filesRefLockTimeout "$REF_LOCK_TIMEOUT_MS"
  git -C "$path" config --local core.packedRefsTimeout "$REF_LOCK_TIMEOUT_MS"
  # Agent commands never start background gc; the sync timer runs maintenance.
  git -C "$path" config --local maintenance.auto false
  git -C "$path" config --local fetch.prune true

  # Claude Code nests its worktrees inside the checkout; keep them out of status.
  local exclude_path exclude_line='/.claude/worktrees/'
  exclude_path=$(git -C "$path" rev-parse --path-format=absolute --git-path info/exclude)
  mkdir -p -- "$(dirname -- "$exclude_path")"
  if ! grep -qxF -- "$exclude_line" "$exclude_path" 2>/dev/null; then
    printf '%s\n' "$exclude_line" >>"$exclude_path"
  fi
}

systemd_quote() {
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//%/%%}
  printf '"%s"' "$s"
}

systemd_user_dir() {
  printf '%s/systemd/user' "${XDG_CONFIG_HOME:-$HOME/.config}"
}

register_sync_task() {
  local allow_missing_systemd=${1:-0}

  [[ "$TASK_NAME" =~ ^[A-Za-z0-9._-]+$ ]] || die "Invalid task name: '$TASK_NAME'"
  [[ "$INTERVAL_MINUTES" =~ ^[1-9][0-9]*$ ]] || die "Invalid interval minutes: '$INTERVAL_MINUTES'"

  if ! command -v systemctl >/dev/null 2>&1 || ! systemctl --user show-environment >/dev/null 2>&1; then
    if [ "$allow_missing_systemd" -eq 1 ]; then
      warn "systemctl --user is unavailable; skipping sync timer registration. Run 'git-canonical install-task' when systemd is active."
      return 0
    fi
    die "systemctl --user is unavailable; cannot register '${TASK_NAME}.timer'."
  fi

  local script_path systemd_dir
  script_path=$(readlink -f -- "$0")
  systemd_dir=$(systemd_user_dir)
  mkdir -p -- "$systemd_dir"

  cat >"$systemd_dir/${TASK_NAME}.service" <<EOF
[Unit]
Description=Sync canonical git clones to origin
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
Environment=PATH=%h/.local/bin:/usr/local/bin:/usr/bin:/bin
ExecStart=$(systemd_quote "$script_path") sync --root $(systemd_quote "$ROOT")
EOF

  cat >"$systemd_dir/${TASK_NAME}.timer" <<EOF
[Unit]
Description=Periodically sync canonical git clones

[Timer]
OnBootSec=${INTERVAL_MINUTES}min
OnUnitActiveSec=${INTERVAL_MINUTES}min
Persistent=true

[Install]
WantedBy=timers.target
EOF

  systemctl --user daemon-reload
  systemctl --user enable --now "${TASK_NAME}.timer" >/dev/null
  info "Registered systemd user timer '${TASK_NAME}.timer' (every ${INTERVAL_MINUTES} min; logs: journalctl --user -u ${TASK_NAME})"
}

add_canonical_repo() {
  if [ -z "$TARGET" ]; then
    printf 'Usage: git canonical add <owner/repo|url> [name] [-b|--branch <branch>]\n' >&2
    exit 2
  fi

  local repo_url repo_name remote_info is_empty tracked_branch path
  repo_url=$(resolve_repo_url "$TARGET")
  repo_name=$(resolve_repo_name "$repo_url" "$NAME")
  remote_info=$(resolve_remote_target "$repo_url" "$BRANCH")
  IFS=$'\t' read -r is_empty tracked_branch <<<"$remote_info"
  path="$ROOT/$repo_name"

  acquire_lock
  if [ -e "$path" ] || [ -L "$path" ]; then
    die "Path already exists: $path (use git canonical sync $repo_name or git canonical remove $repo_name)"
  fi

  CLEANUP_REMOVE_PATH=$path
  if [ "$is_empty" -eq 1 ]; then
    git clone --quiet --no-checkout -- "$repo_url" "$path"
    set_canonical_config "$path" "$tracked_branch"
    git -C "$path" symbolic-ref HEAD "refs/heads/$tracked_branch"
    CLEANUP_REMOVE_PATH=""
    info "Created canonical clone $path -> origin/$tracked_branch (empty repository)"
  else
    git clone --quiet --no-checkout --branch "$tracked_branch" -- "$repo_url" "$path"
    set_canonical_config "$path" "$tracked_branch"
    git -C "$path" checkout --quiet --detach "origin/$tracked_branch"
    # No local branch: it would go stale; worktrees branch from origin/<branch>.
    git -C "$path" branch --quiet -D "$tracked_branch"
    CLEANUP_REMOVE_PATH=""
    info "Created canonical clone $path -> origin/$tracked_branch ($(git -C "$path" rev-parse --short HEAD))"
  fi

  if [ "$SKIP_TASK" -eq 1 ]; then
    return 0
  fi
  if command -v systemctl >/dev/null 2>&1 && systemctl --user is-enabled "${TASK_NAME}.timer" >/dev/null 2>&1; then
    return 0
  fi
  register_sync_task 1
}

# Commits tracked + untracked (non-ignored) files via a scratch index so the real
# index, the shared refs/stash and HEAD stay untouched; prints the rescue ref.
save_rescue_snapshot() {
  local path=$1 head_sha=$2 is_dirty=$3
  local snapshot=$head_sha

  if [ "$is_dirty" -eq 1 ]; then
    local real_index tree
    real_index=$(git -C "$path" rev-parse --path-format=absolute --git-path index)
    SCRATCH_INDEX=$(mktemp)
    if [ -f "$real_index" ]; then
      cp -- "$real_index" "$SCRATCH_INDEX"
    else
      rm -f -- "$SCRATCH_INDEX"
    fi
    GIT_INDEX_FILE=$SCRATCH_INDEX git -C "$path" add --all
    tree=$(GIT_INDEX_FILE=$SCRATCH_INDEX git -C "$path" write-tree)
    rm -f -- "$SCRATCH_INDEX"
    SCRATCH_INDEX=""
    local parent_args=()
    if [ -n "$head_sha" ]; then
      parent_args=(-p "$head_sha")
    fi
    snapshot=$(git -C "$path" "${RESCUE_IDENTITY[@]}" commit-tree "$tree" "${parent_args[@]}" -m 'git-canonical: uncommitted changes rescued before sync')
  fi

  local ref
  ref="$RESCUE_REF_PREFIX/$(date +%Y%m%d-%H%M%S-%N)"
  git -C "$path" update-ref -m 'git-canonical rescue' "$ref" "$snapshot"
  printf '%s' "$ref"
}

sync_canonical_repo() {
  local name=$1
  local path="$ROOT/$name"
  local branch
  branch=$(canonical_branch "$path")

  git -C "$path" fetch --quiet --prune origin
  git -C "$path" worktree prune

  local target_sha="" head_sha="" is_dirty=0 is_on_branch=0 has_local_commits=0
  target_sha=$(git -C "$path" rev-parse --verify --quiet "refs/remotes/origin/$branch^{commit}" 2>/dev/null || true)
  head_sha=$(git -C "$path" rev-parse --verify --quiet 'HEAD^{commit}' 2>/dev/null || true)

  if [ -z "$target_sha" ]; then
    if [ -z "$head_sha" ]; then
      info "$name: remote origin/$branch has no commits yet"
      git -C "$path" maintenance run --auto --quiet
      return 0
    fi
    git -C "$path" rev-parse --verify "refs/remotes/origin/$branch^{commit}" >/dev/null
  fi

  [ -z "$(git -C "$path" status --porcelain)" ] || is_dirty=1

  if [ -z "$head_sha" ]; then
    if [ "$is_dirty" -eq 0 ]; then
      git -C "$path" checkout --quiet --detach "$target_sha"
      info "$name: advanced to origin/$branch (${target_sha:0:9})"
    else
      local rescue_ref
      rescue_ref=$(save_rescue_snapshot "$path" "" 1)
      git -C "$path" checkout --quiet --force --detach "$target_sha"
      git -C "$path" clean --quiet -d --force
      warn "$name: local changes in the canonical checkout saved to $rescue_ref; reset to origin/$branch (${target_sha:0:9})"
    fi
    git -C "$path" maintenance run --auto --quiet
    return 0
  fi

  ! git -C "$path" symbolic-ref --quiet HEAD >/dev/null || is_on_branch=1
  git -C "$path" merge-base --is-ancestor "$head_sha" "$target_sha" || has_local_commits=1

  if [ "$is_dirty" -eq 0 ] && [ "$is_on_branch" -eq 0 ] && [ "$head_sha" = "$target_sha" ]; then
    info "$name: up to date at origin/$branch (${target_sha:0:9})"
  elif [ "$is_dirty" -eq 0 ] && [ "$has_local_commits" -eq 0 ]; then
    git -C "$path" checkout --quiet --detach "$target_sha"
    info "$name: advanced to origin/$branch (${target_sha:0:9})"
  else
    local rescue_ref
    rescue_ref=$(save_rescue_snapshot "$path" "$head_sha" "$is_dirty")
    git -C "$path" checkout --quiet --force --detach "$target_sha"
    # -d without -x: untracked files go (they are in the snapshot), ignored files
    # (venvs, caches, .env) stay for running processes and worktree clones.
    git -C "$path" clean --quiet -d --force
    warn "$name: local changes in the canonical checkout saved to $rescue_ref; reset to origin/$branch (${target_sha:0:9})"
  fi

  git -C "$path" maintenance run --auto --quiet
}

sync_canonical_repos() {
  acquire_lock

  local repos=() repo
  local filter_name=${TARGET:-$NAME}
  if [ -n "$filter_name" ]; then
    repo=$(require_canonical_repo "$filter_name")
    repos=("$repo")
  else
    while IFS= read -r repo; do
      repos+=("$repo")
    done < <(discover_canonical_repos)
  fi

  if [ "${#repos[@]}" -eq 0 ]; then
    warn "No canonical clones found under $ROOT"
    return 0
  fi

  local failed=0 rc
  for repo in "${repos[@]}"; do
    # errexit is ignored inside `if`/`||` conditions; run each sync as a plain
    # statement in an errexit subshell so any failing git command aborts that repo.
    set +e
    (set -e; sync_canonical_repo "$repo")
    rc=$?
    set -e
    if [ "$rc" -ne 0 ]; then
      warn "$repo: sync failed (exit $rc)"
      failed=$((failed + 1))
    fi
  done

  [ "$failed" -eq 0 ] || die "$failed of ${#repos[@]} canonical clone(s) failed to sync"
}

remove_canonical_repo() {
  local repo_name=${TARGET:-$NAME}
  if [ -z "$repo_name" ]; then
    printf 'Usage: git canonical remove <name>\n' >&2
    exit 2
  fi

  acquire_lock
  local safe_name path
  safe_name=$(require_canonical_repo "$repo_name")
  path="$ROOT/$safe_name"

  git -C "$path" worktree prune
  local linked
  linked=$(git -C "$path" worktree list --porcelain | sed -n 's/^worktree //p' | tail -n +2)
  if [ -n "$linked" ]; then
    die "Refusing to remove $path: linked worktrees store their git data in it: $(printf '%s' "$linked" | paste -sd ' ' -). Remove them first (git worktree remove <path>)."
  fi

  rm -rf -- "$path"
  info "Removed canonical clone '$safe_name'"
}

list_canonical_repos() {
  local repos=() repo
  while IFS= read -r repo; do
    repos+=("$repo")
  done < <(discover_canonical_repos 2>/dev/null || true)

  [ "${#repos[@]}" -gt 0 ] || return 0

  local format_cmd=(cat)
  if command -v column >/dev/null 2>&1; then
    format_cmd=(column -t -s $'\t')
  fi

  {
    printf 'NAME\tBRANCH\tHEAD\tBEHIND\tSTATE\tWORKTREES\tRESCUED\tPATH\n'
    local path branch head behind state worktrees rescued
    for repo in "${repos[@]}"; do
      path="$ROOT/$repo"
      branch=$(canonical_branch "$path")
      head=$(git -C "$path" rev-parse --short HEAD 2>/dev/null || printf '%s' '-')
      behind=$(git -C "$path" rev-list --count "HEAD..origin/$branch" 2>/dev/null || printf '%s' '-')
      state=clean
      [ -z "$(git -C "$path" status --porcelain 2>/dev/null)" ] || state=dirty
      worktrees=$(( $(git -C "$path" worktree list --porcelain 2>/dev/null | grep -c '^worktree ') - 1 ))
      rescued=$(git -C "$path" for-each-ref "$RESCUE_REF_PREFIX" 2>/dev/null | wc -l)
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$repo" "$branch" "$head" "$behind" "$state" "$worktrees" "$rescued" "$path"
    done
  } | "${format_cmd[@]}"
}

parse_args() {
  local positionals=()
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h | --help)
        usage
        exit 0
        ;;
      --)
        shift
        positionals+=("$@")
        break
        ;;
      -b | --branch)
        [ "$#" -ge 2 ] || die "Missing value for $1"
        BRANCH=$2
        shift 2
        ;;
      --branch=*)
        BRANCH=${1#*=}
        shift
        ;;
      --root)
        [ "$#" -ge 2 ] || die "Missing value for $1"
        ROOT=$2
        shift 2
        ;;
      --root=*)
        ROOT=${1#*=}
        shift
        ;;
      --task-name)
        [ "$#" -ge 2 ] || die "Missing value for $1"
        TASK_NAME=$2
        shift 2
        ;;
      --task-name=*)
        TASK_NAME=${1#*=}
        shift
        ;;
      --interval)
        [ "$#" -ge 2 ] || die "Missing value for $1"
        INTERVAL_MINUTES=$2
        shift 2
        ;;
      --interval=*)
        INTERVAL_MINUTES=${1#*=}
        shift
        ;;
      --skip-task)
        SKIP_TASK=1
        shift
        ;;
      -*)
        die "Unknown option: $1"
        ;;
      *)
        positionals+=("$1")
        shift
        ;;
    esac
  done

  ROOT=$(strip_trailing_slashes "$ROOT")

  if [ -z "$ACTION" ]; then
    [ "${#positionals[@]}" -gt 0 ] || {
      usage >&2
      exit 2
    }
    ACTION=${positionals[0]}
    positionals=("${positionals[@]:1}")
  fi

  case "$ACTION" in
    add)
      [ "${#positionals[@]}" -le 2 ] || die "Too many arguments for add"
      TARGET=${positionals[0]-}
      NAME=${positionals[1]-}
      ;;
    sync | remove)
      [ "${#positionals[@]}" -le 1 ] || die "Too many arguments for $ACTION"
      TARGET=${positionals[0]-}
      ;;
    list | install-task)
      [ "${#positionals[@]}" -eq 0 ] || die "Unexpected arguments for $ACTION"
      ;;
    *)
      die "Unknown action: '$ACTION' (expected add, sync, remove, list, or install-task)"
      ;;
  esac
}

main() {
  parse_args "$@"

  case "$ACTION" in
    add) add_canonical_repo ;;
    sync) sync_canonical_repos ;;
    remove) remove_canonical_repo ;;
    list) list_canonical_repos ;;
    install-task) register_sync_task 0 ;;
  esac
}

main "$@"
