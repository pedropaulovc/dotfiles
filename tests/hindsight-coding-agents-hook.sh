#!/bin/sh
set -eu

repo_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT HUP INT TERM

fake_bin="$tmp_dir/bin"
source_dir="$tmp_dir/source"
call_log="$tmp_dir/npx-calls"
hook="$tmp_dir/hindsight-coding-agents.sh"
hook_updated="$tmp_dir/hindsight-coding-agents-updated.sh"
hook_windows="$tmp_dir/hindsight-coding-agents-windows.sh"
mkdir -p "$fake_bin" "$source_dir/.chezmoitemplates" "$source_dir/dot_agents"
: >"$call_log"

cat >"$source_dir/.chezmoitemplates/hindsight-coding-agent.json" <<'EOF'
{
  "package": "@vectorize-io/hindsight-coding-agents",
  "harness": "antigravity-cli",
  "config": {
    "serverMode": "self-hosted",
    "apiUrl": "https://hindsight.vza.net",
    "autoUpdate": false,
    "bankIdTemplate": "omp-{gitProject}"
  }
}
EOF
printf '%s\n' '{"version":3,"skills":{"fixture":{"ref":"1111111111111111111111111111111111111111"}}}' \
  >"$source_dir/dot_agents/dot_skill-lock.json"
cp "$repo_dir/run_onchange_after_hindsight-coding-agents.sh.tmpl" "$source_dir/"

cat >"$fake_bin/agy" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod +x "$fake_bin/agy"

cat >"$fake_bin/npx" <<'EOF'
#!/bin/sh
set -eu
printf '%s\n' "$*" >>"$CALL_LOG"
[ "${FAIL_NPX:-0}" = "0" ] || exit 1
EOF
chmod +x "$fake_bin/npx"

(
  cd "$source_dir"
  chezmoi --source "$source_dir" execute-template \
    --file "$source_dir/run_onchange_after_hindsight-coding-agents.sh.tmpl" \
    --override-data '{"platform":"linux"}' \
    --output "$hook"
  sh -n "$hook"

  chezmoi --source "$source_dir" execute-template \
    --file "$source_dir/run_onchange_after_hindsight-coding-agents.sh.tmpl" \
    --override-data '{"platform":"windows"}' \
    --output "$hook_windows"

  printf '%s\n' '{"version":3,"skills":{"fixture":{"ref":"2222222222222222222222222222222222222222"}}}' \
    >"$source_dir/dot_agents/dot_skill-lock.json"

  chezmoi --source "$source_dir" execute-template \
    --file "$source_dir/run_onchange_after_hindsight-coding-agents.sh.tmpl" \
    --override-data '{"platform":"linux"}' \
    --output "$hook_updated"
  sh -n "$hook_updated"
)

if [ -s "$hook_windows" ]; then
  printf '%s\n' 'POSIX hindsight-coding-agents hook rendered non-empty on windows.' >&2
  exit 1
fi
if cmp -s "$hook" "$hook_updated"; then
  printf '%s\n' 'Rendered POSIX hindsight-coding-agents hook did not change when dot_skill-lock.json changed.' >&2
  exit 1
fi

: >"$call_log"
if ! FAIL_NPX=0 CALL_LOG="$call_log" PATH="$fake_bin:$PATH" sh "$hook" >"$tmp_dir/success-output" 2>&1; then
  printf '%s\n' 'Expected success case to succeed.' >&2
  cat "$tmp_dir/success-output" >&2
  exit 1
fi
if [ "$(cat "$call_log")" != '--yes @vectorize-io/hindsight-coding-agents@latest install antigravity-cli' ]; then
  printf 'Unexpected npx call: %s\n' "$(cat "$call_log")" >&2
  exit 1
fi

: >"$call_log"
if FAIL_NPX=1 CALL_LOG="$call_log" PATH="$fake_bin:$PATH" sh "$hook" >"$tmp_dir/fail-output" 2>&1; then
  printf '%s\n' 'Failed npx invocation unexpectedly succeeded.' >&2
  exit 1
fi

printf '%s\n' 'POSIX hindsight-coding-agents hook tracks dot_skill-lock.json, invokes npx @latest non-interactively, and propagates failures.'
