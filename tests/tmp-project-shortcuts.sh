#!/bin/sh
set -eu

repo_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT HUP INT TERM

home_dir="$tmp_dir/home"
src_dir="$home_dir/src"
mkdir -p "$home_dir/.cargo" "$src_dir/tmp-stale" "$src_dir/tmp-fresh"
: >"$home_dir/.cargo/env"
touch -d '8 days ago' "$src_dir/tmp-stale"

call_log="$tmp_dir/call-log"

cat >"$tmp_dir/smoke.sh" <<'EOF'
set -e
. "$REPO_DIR/dot_bashrc"
set -u
omp() {
    printf '%s\n' "$*" >>"$OMP_CALL_LOG"
    case "$*" in
        'plugin marketplace update')
            [ "${FAIL_REFRESH:-0}" -eq 0 ] || return 17
            ;;
        'plugin list --json')
            if [ "${EMPTY_MARKETPLACE:-0}" -eq 1 ]; then
                printf '%s\n' '{"marketplace":[]}'
            else
                printf '%s\n' '{"marketplace":[{"id":"watch-pr@agent-plugins","scope":"user","entries":[{"scope":"user","version":"2.0.2"}]},{"id":"watch-pr@agent-plugins","scope":"project","entries":[{"scope":"project","version":"2.0.2"}]},{"id":"worktree-reset@agent-plugins","scope":"project","entries":[{"scope":"project","version":"2.2.0"}]}]}'
            fi
            ;;
        'plugin upgrade watch-pr@agent-plugins --scope user')
            [ "${FAIL_UPGRADE:-0}" -eq 0 ] || return 19
            ;;
        'plugin upgrade watch-pr@agent-plugins --scope project')
            ;;
        'plugin upgrade worktree-reset@agent-plugins --scope project')
            ;;
    esac
}

omp-plugin-upgrade
expected_omp_calls='plugin marketplace update
plugin list --json
plugin upgrade watch-pr@agent-plugins --scope user
plugin upgrade watch-pr@agent-plugins --scope project
plugin upgrade worktree-reset@agent-plugins --scope project'
[ "$(cat "$OMP_CALL_LOG")" = "$expected_omp_calls" ]
: >"$OMP_CALL_LOG"
if ! EMPTY_MARKETPLACE=1 omp-plugin-upgrade; then
    printf 'omp-plugin-upgrade failed with no marketplace plugins.\n' >&2
    exit 1
fi
expected_empty_calls='plugin marketplace update
plugin list --json'
[ "$(cat "$OMP_CALL_LOG")" = "$expected_empty_calls" ]
: >"$OMP_CALL_LOG"
if FAIL_REFRESH=1 omp-plugin-upgrade; then
    printf 'omp-plugin-upgrade continued after marketplace refresh failure.\n' >&2
    exit 1
fi
[ "$(cat "$OMP_CALL_LOG")" = 'plugin marketplace update' ]
: >"$OMP_CALL_LOG"
if FAIL_UPGRADE=1 omp-plugin-upgrade; then
    printf 'omp-plugin-upgrade hid a scoped plugin upgrade failure.\n' >&2
    exit 1
fi
expected_failed_upgrade_calls='plugin marketplace update
plugin list --json
plugin upgrade watch-pr@agent-plugins --scope user'
[ "$(cat "$OMP_CALL_LOG")" = "$expected_failed_upgrade_calls" ]
: >"$OMP_CALL_LOG"
yoh --probe
[ "$(cat "$OMP_CALL_LOG")" = '--auto-approve --model anthropic/claude-haiku-5-5 --thinking xhigh --smol anthropic/claude-haiku-5-5:xhigh --slow anthropic/claude-opus-5-6:medium --plan anthropic/claude-fable-5-2:xhigh --probe' ]
cat >"$TMP_PYO_BINARY" <<'PYOP'
#!/bin/sh
printf '%s\n' "$*" >>"$OMP_CALL_LOG"
PYOP
chmod +x "$TMP_PYO_BINARY"
PYO_BINARY="$TMP_PYO_BINARY"
: >"$OMP_CALL_LOG"
pyoh --probe
[ "$(cat "$OMP_CALL_LOG")" = '--auto-approve --model anthropic/claude-haiku-5-5 --thinking xhigh --smol anthropic/claude-haiku-5-5:xhigh --slow anthropic/claude-opus-5-6:medium --plan anthropic/claude-fable-5-2:xhigh --probe' ]
: >"$OMP_CALL_LOG"
yos --probe
[ "$(cat "$OMP_CALL_LOG")" = '--auto-approve --model openai-codex/gpt-6.2-sol:medium --thinking medium --smol openai-codex/gpt-6.1-terra:medium --slow openai-codex/gpt-6.2-sol:medium --plan openai-codex/gpt-6.3-astra:high --probe' ]
: >"$OMP_CALL_LOG"
pyos --probe
[ "$(cat "$OMP_CALL_LOG")" = '--auto-approve --model openai-codex/gpt-6.2-sol:medium --thinking medium --smol openai-codex/gpt-6.1-terra:medium --slow openai-codex/gpt-6.2-sol:medium --plan openai-codex/gpt-6.3-astra:high --probe' ]
: >"$OMP_CALL_LOG"
yot --probe
[ "$(cat "$OMP_CALL_LOG")" = '--auto-approve --model openai-codex/gpt-6.1-terra:medium --thinking medium --smol openai-codex/gpt-6.1-terra:medium --slow openai-codex/gpt-6.2-sol:medium --plan openai-codex/gpt-6.3-astra:high --probe' ]
: >"$OMP_CALL_LOG"
pyot --probe
[ "$(cat "$OMP_CALL_LOG")" = '--auto-approve --model openai-codex/gpt-6.1-terra:medium --thinking medium --smol openai-codex/gpt-6.1-terra:medium --slow openai-codex/gpt-6.2-sol:medium --plan openai-codex/gpt-6.3-astra:high --probe' ]
PYU_CALL_LOG="$HOME/pyu-calls"
export PYU_CALL_LOG
cat >"$HOME/.bashrc" <<'BASHRC'
printf '%s\n' reload >>"$PYU_CALL_LOG"
set +u
. "$REPO_DIR/dot_bashrc"
set -u
PYU_RELOADED=1
pyo() {
    printf '%s\n' "pyo $*" >>"$PYU_CALL_LOG"
    [ "${FAIL_PYO:-0}" -eq 0 ] || return 18
}
omp-plugin-upgrade() {
    printf '%s\n' plugin-upgrade >>"$PYU_CALL_LOG"
    [ "${FAIL_PLUGIN:-0}" -eq 0 ] || return 19
}
agy-plugin-upgrade() {
    printf '%s\n' agy-plugin-upgrade >>"$PYU_CALL_LOG"
    [ "${FAIL_AGY_PLUGIN:-0}" -eq 0 ] || return 20
}
[ "${FAIL_RELOAD:-0}" -eq 0 ]
BASHRC
chezmoi() {
    printf '%s\n' "chezmoi $*" >>"$PYU_CALL_LOG"
    [ "${FAIL_CHEZMOI:-0}" -eq 0 ] || return 17
}
pyu
[ "${PYU_RELOADED:-0}" -eq 1 ]
expected_pyu_calls='chezmoi update
reload
pyo update
plugin-upgrade
agy-plugin-upgrade'
[ "$(cat "$PYU_CALL_LOG")" = "$expected_pyu_calls" ]
: >"$PYU_CALL_LOG"
if FAIL_CHEZMOI=1 pyu; then
    printf 'pyu continued after chezmoi failure.\n' >&2
    exit 1
else
    [ "$?" -eq 17 ]
fi
[ "$(cat "$PYU_CALL_LOG")" = 'chezmoi update' ]
: >"$PYU_CALL_LOG"
if FAIL_RELOAD=1 pyu; then
    printf 'pyu continued after bashrc reload failure.\n' >&2
    exit 1
fi
[ "$(cat "$PYU_CALL_LOG")" = 'chezmoi update
reload' ]
: >"$PYU_CALL_LOG"
if FAIL_PYO=1 pyu; then
    printf 'pyu continued after pyo update failure.\n' >&2
    exit 1
else
    [ "$?" -eq 18 ]
fi
[ "$(cat "$PYU_CALL_LOG")" = 'chezmoi update
reload
pyo update' ]
: >"$PYU_CALL_LOG"
if FAIL_PLUGIN=1 pyu; then
    printf 'pyu hid plugin upgrade failure.\n' >&2
    exit 1
else
    [ "$?" -eq 19 ]
fi
[ "$(cat "$PYU_CALL_LOG")" = 'chezmoi update
reload
pyo update
plugin-upgrade' ]
: >"$PYU_CALL_LOG"
if FAIL_AGY_PLUGIN=1 pyu; then
    printf 'pyu hid agy plugin upgrade failure.\n' >&2
    exit 1
else
    [ "$?" -eq 20 ]
fi
[ "$(cat "$PYU_CALL_LOG")" = "$expected_pyu_calls" ]

set +u
. "$REPO_DIR/dot_bashrc"
set -u
AGY_UPGRADE_LOG="$HOME/agy-upgrade-calls"
export AGY_UPGRADE_LOG
chezmoi() {
    printf 'chezmoi %s\n' "$*" >>"$AGY_UPGRADE_LOG"
    case "$1" in
        source-path)
            [ "${FAIL_SOURCE:-0}" -eq 0 ] || return 31
            printf '%s\n' '/mock/chezmoi'
            ;;
        execute-template)
            [ "${FAIL_TEMPLATE:-0}" -eq 0 ] || return 32
            if [ "${FAIL_SCRIPT:-0}" -eq 1 ]; then
                printf '%s\n' 'printf "%s\n" ran-agy-hook >>"$AGY_UPGRADE_LOG"; exit 33'
            else
                printf '%s\n' 'printf "%s\n" ran-agy-hook >>"$AGY_UPGRADE_LOG"'
            fi
            ;;
        *)
            return 99
            ;;
    esac
}
: >"$AGY_UPGRADE_LOG"
agy-plugin-upgrade
expected_agy_upgrade_calls='chezmoi source-path
chezmoi execute-template --file /mock/chezmoi/run_onchange_agy-plugins.sh.tmpl
ran-agy-hook'
[ "$(cat "$AGY_UPGRADE_LOG")" = "$expected_agy_upgrade_calls" ]
: >"$AGY_UPGRADE_LOG"
if FAIL_SOURCE=1 agy-plugin-upgrade; then
    printf 'agy-plugin-upgrade continued after source-path failure.\n' >&2
    exit 1
else
    [ "$?" -eq 31 ]
fi
[ "$(cat "$AGY_UPGRADE_LOG")" = 'chezmoi source-path' ]
: >"$AGY_UPGRADE_LOG"
if FAIL_TEMPLATE=1 agy-plugin-upgrade; then
    printf 'agy-plugin-upgrade continued after template failure.\n' >&2
    exit 1
else
    [ "$?" -eq 32 ]
fi
[ "$(cat "$AGY_UPGRADE_LOG")" = 'chezmoi source-path
chezmoi execute-template --file /mock/chezmoi/run_onchange_agy-plugins.sh.tmpl' ]
: >"$AGY_UPGRADE_LOG"
if FAIL_SCRIPT=1 agy-plugin-upgrade; then
    printf 'agy-plugin-upgrade hid rendered hook failure.\n' >&2
    exit 1
else
    [ "$?" -eq 33 ]
fi
[ "$(cat "$AGY_UPGRADE_LOG")" = "$expected_agy_upgrade_calls" ]
unset -f chezmoi


for shortcut in \
    omp-plugin-upgrade agy-plugin-upgrade \
    yc-t ycft ycot ycst ygt \
    yx yxs yxt yxl yxa yxc yxsc yxtc yxlc yxac yx-t yxst yxtt yxlt yxat \
    ya yan yac yah yanc yacc yahc ya-t yant yact yaht \
    yo yof yoh yoo yos yot yol yoa yoc yofc yohc yooc yosc yotc yolc yoac yo-t yoft yoht yoot yost yott yolt yoat \
    pyo pyu pyof pyoh pyoo pyos pyot pyol pyoa pyoc pyofc pyohc pyooc pyosc pyotc pyolc pyoac pyo-t pyoft pyoht pyoot pyost pyott pyolt pyoat; do

    type "$shortcut" >/dev/null
done

CODEX_CALL_LOG="$HOME/codex-calls"
codex() {
    printf '%s\n' "$*" >>"$CODEX_CALL_LOG"
}
: >"$CODEX_CALL_LOG"
yxs --probe
yxt --probe
yxl --probe
yxa --probe
expected_codex_calls='--dangerously-bypass-approvals-and-sandbox --model gpt-6.2-sol -c model_reasoning_effort="high" --probe
--dangerously-bypass-approvals-and-sandbox --model gpt-6.1-terra -c model_reasoning_effort="max" --probe
--dangerously-bypass-approvals-and-sandbox --model gpt-6-luna -c model_reasoning_effort="max" --probe
--dangerously-bypass-approvals-and-sandbox --model gpt-6.3-astra -c model_reasoning_effort="low" --probe'
[ "$(cat "$CODEX_CALL_LOG")" = "$expected_codex_calls" ]

AGY_CALL_LOG="$HOME/agy-calls"
agy() {
    printf '%s\n' "$*" >>"$AGY_CALL_LOG"
}
: >"$AGY_CALL_LOG"
ya --probe
yan --probe
yac --probe
yah --probe
yanc --probe
yacc --probe
yahc --probe
expected_agy_calls='--dangerously-skip-permissions --model gemini-4-neon --probe
--dangerously-skip-permissions --model gemini-4-neon --probe
--dangerously-skip-permissions --model gemini-4-carbon --probe
--dangerously-skip-permissions --model gemini-helium --probe
--dangerously-skip-permissions --model gemini-4-neon --continue --probe
--dangerously-skip-permissions --model gemini-4-carbon --continue --probe
--dangerously-skip-permissions --model gemini-helium --continue --probe'
[ "$(cat "$AGY_CALL_LOG")" = "$expected_agy_calls" ]

agy() {
    printf '%s %s\n' "$PWD" "$*" >>"$AGY_CALL_LOG"
}
: >"$AGY_CALL_LOG"
ya-t myproj --probe
yant myproj --probe
yact myproj --probe
yaht myproj --probe
expected_agy_temp_calls="$HOME/src/tmp-myproj --dangerously-skip-permissions --model gemini-4-neon --probe
$HOME/src/tmp-myproj --dangerously-skip-permissions --model gemini-4-neon --probe
$HOME/src/tmp-myproj --dangerously-skip-permissions --model gemini-4-carbon --probe
$HOME/src/tmp-myproj --dangerously-skip-permissions --model gemini-helium --probe"
[ "$(cat "$AGY_CALL_LOG")" = "$expected_agy_temp_calls" ]

PYO_BINARY="$TMP_PYO_BINARY"
: >"$OMP_CALL_LOG"
pyo-t myproj
pyo-t myproj --probe
[ "$(cat "$OMP_CALL_LOG")" = "--auto-approve --config $HOME/.omp/agent/no-autolearn.yml
--auto-approve --config $HOME/.omp/agent/no-autolearn.yml --probe" ]

yc() {
    printf '%s\n' "$PWD" >"$CALL_LOG"
    printf '%s\n' "$*" >>"$CALL_LOG"
    [ "${1-}" != '--fail' ] || return 17
}

if yc-t; then
    printf 'yc-t accepted a missing project name.\n' >&2
    exit 1
else
    status=$?
    [ "$status" -eq 2 ]
fi

if yc-t ../escape; then
    printf 'yc-t accepted a path traversal project name.\n' >&2
    exit 1
else
    status=$?
    [ "$status" -eq 2 ]
fi
mkdir -p "$HOME/outside"
ln -s "$HOME/outside" "$HOME/src/tmp-linked"
if yc-t linked; then
    printf 'yc-t followed a symbolic-link project path.\n' >&2
    exit 1
else
    status=$?
    [ "$status" -eq 2 ]
fi
[ -L "$HOME/src/tmp-linked" ]

yc-t myproj --flag value
[ "$(sed -n '1p' "$CALL_LOG")" = "$HOME/src/tmp-myproj" ]
[ "$(sed -n '2p' "$CALL_LOG")" = '--flag value' ]
[ -d "$HOME/src/tmp-myproj" ]
[ ! -d "$HOME/src/tmp-stale" ]
[ -d "$HOME/src/tmp-fresh" ]

mkdir -p "$HOME/src/tmp-failing-stale"
touch -d '8 days ago' "$HOME/src/tmp-failing-stale"
if yc-t failing --fail; then
    printf 'yc-t hid the wrapped command failure.\n' >&2
else
    status=$?
    [ "$status" -eq 17 ]
fi
[ ! -d "$HOME/src/tmp-failing-stale" ]
mkdir -p "$HOME/src/tmp-uninspectable" "$HOME/fake-bin"
touch -d '8 days ago' "$HOME/src/tmp-uninspectable"
cat >"$HOME/fake-bin/find" <<'FIND'
#!/bin/sh
case "$*" in
    *-newermt*) exit 1 ;;
    *) exec /usr/bin/find "$@" ;;
esac
FIND
chmod +x "$HOME/fake-bin/find"
old_path=$PATH
PATH="$HOME/fake-bin:$PATH"
yc-t uninspectable
PATH=$old_path
[ -d "$HOME/src/tmp-uninspectable" ]


if type yc-tc >/dev/null 2>&1; then
    printf 'A continue temporary shortcut was unexpectedly defined.\n' >&2
    exit 1
fi
EOF

HOME="$home_dir" REPO_DIR="$repo_dir" CALL_LOG="$call_log" \
    OMP_CALL_LOG="$tmp_dir/omp-call-log" TMP_PYO_BINARY="$tmp_dir/fake-pyo" \
    bash --noprofile --norc -i "$tmp_dir/smoke.sh"


printf 'Temporary Bash shortcut created the project, forwarded arguments, and removed stale projects.\n'
