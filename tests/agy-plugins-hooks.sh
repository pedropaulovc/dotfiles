#!/bin/sh
set -eu

repo_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT HUP INT TERM

fake_bin="$tmp_dir/bin"
source_dir="$tmp_dir/source"
call_log="$tmp_dir/agy-calls"
hook="$tmp_dir/agy-plugins.sh"
hook_updated="$tmp_dir/agy-plugins-updated.sh"
mkdir -p "$fake_bin" "$source_dir/.chezmoitemplates" "$source_dir/dot_agents"
: >"$call_log"

cat >"$source_dir/.chezmoitemplates/omp-plugins.yml" <<'EOF'
marketplace:
  name: agent-plugins
  source: pedropaulovc/agent-plugins
plugins:
  - alpha@agent-plugins
  - beta@agent-plugins
  - omp-only@agent-plugins
agy:
  exclude:
    - omp-only@agent-plugins
EOF

printf '%s\n' '{"version":3,"skills":{"fixture":{"ref":"1111111111111111111111111111111111111111"}}}' \
  >"$source_dir/dot_agents/dot_skill-lock.json"
cp "$repo_dir/run_onchange_agy-plugins.sh.tmpl" "$source_dir/"

cat >"$fake_bin/git" <<'EOF'
#!/bin/sh
set -eu

if [ "$1" != clone ] || [ "$2" != --depth=1 ] || [ "$3" != --branch ] || [ "$4" != main ] || [ "$5" != -- ]; then
  printf 'Unexpected git invocation: %s\n' "$*" >&2
  exit 1
fi
url="$6"
dest="$7"
printf 'clone %s\n' "$url" >>"$CALL_LOG"
[ "${FAIL_CLONE:-0}" = "0" ] || exit 1
mkdir -p "$dest/plugins/alpha" "$dest/plugins/beta"
EOF
chmod +x "$fake_bin/git"

cat >"$fake_bin/agy" <<'EOF'
#!/bin/sh
set -eu

if [ "$1" != plugin ] || [ "$2" != install ]; then
  printf 'Unexpected agy invocation: %s\n' "$*" >&2
  exit 1
fi
plugin_dir="$3"
if [ ! -d "$plugin_dir" ]; then
  printf 'Expected cloned plugin directory to exist: %s\n' "$plugin_dir" >&2
  exit 1
fi
plugin_name=$(basename "$plugin_dir")
printf 'install %s\n' "$plugin_name" >>"$CALL_LOG"
[ "${FAIL_INSTALL:-}" != "$plugin_name" ] || exit 1
EOF
chmod +x "$fake_bin/agy"

(
  cd "$source_dir"
  chezmoi --source "$source_dir" execute-template \
    --file "$source_dir/run_onchange_agy-plugins.sh.tmpl" \
    --override-data '{"platform":"linux"}' \
    --output "$hook"
  sh -n "$hook"

  printf '%s\n' '{"version":3,"skills":{"fixture":{"ref":"2222222222222222222222222222222222222222"}}}' \
    >"$source_dir/dot_agents/dot_skill-lock.json"

  chezmoi --source "$source_dir" execute-template \
    --file "$source_dir/run_onchange_agy-plugins.sh.tmpl" \
    --override-data '{"platform":"linux"}' \
    --output "$hook_updated"
  sh -n "$hook_updated"
)

if cmp -s "$hook" "$hook_updated"; then
  printf '%s\n' 'Rendered POSIX agy plugins hook did not change when dot_skill-lock.json changed.' >&2
  exit 1
fi

: >"$call_log"
if ! FAIL_CLONE=0 FAIL_INSTALL='' CALL_LOG="$call_log" PATH="$fake_bin:$PATH" sh "$hook" >"$tmp_dir/success-output" 2>&1; then
  printf '%s\n' 'Expected success case to succeed.' >&2
  cat "$tmp_dir/success-output" >&2
  exit 1
fi
expected_success='clone https://github.com/pedropaulovc/agent-plugins
install alpha
install beta'
if [ "$(cat "$call_log")" != "$expected_success" ]; then
  printf 'Unexpected success calls:\n%s\n' "$(cat "$call_log")" >&2
  exit 1
fi

: >"$call_log"
if FAIL_CLONE=1 FAIL_INSTALL='' CALL_LOG="$call_log" PATH="$fake_bin:$PATH" sh "$hook" >"$tmp_dir/clone-failure-output" 2>&1; then
  printf '%s\n' 'Failed clone unexpectedly succeeded.' >&2
  exit 1
fi
if [ "$(cat "$call_log")" != 'clone https://github.com/pedropaulovc/agent-plugins' ]; then
  printf 'Failed clone did not stop before installs:\n%s\n' "$(cat "$call_log")" >&2
  exit 1
fi

: >"$call_log"
if FAIL_CLONE=0 FAIL_INSTALL='alpha' CALL_LOG="$call_log" PATH="$fake_bin:$PATH" sh "$hook" >"$tmp_dir/install-failure-output" 2>&1; then
  printf '%s\n' 'Failed plugin install unexpectedly succeeded.' >&2
  exit 1
fi
expected_install_fail='clone https://github.com/pedropaulovc/agent-plugins
install alpha'
if [ "$(cat "$call_log")" != "$expected_install_fail" ]; then
  printf 'Failed install did not stop remaining installs:\n%s\n' "$(cat "$call_log")" >&2
  exit 1
fi

printf '%s\n' 'POSIX agy plugin hook tracks dot_skill-lock.json, clones once, skips excluded plugins, and stops on failures.'
