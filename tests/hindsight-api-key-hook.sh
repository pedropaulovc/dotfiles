#!/bin/sh
set -eu

repo_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT HUP INT TERM
mkdir -p "$tmp_dir/bin" "$tmp_dir/agent" "$tmp_dir/hindsight" "$tmp_dir/agy-config" "$tmp_dir/azure"
export AZ_FIXTURES="$tmp_dir/azure"
export PI_CODING_AGENT_DIR="$tmp_dir/agent"
export HINDSIGHT_CONFIG="$tmp_dir/hindsight/coding-agent.json"
export AGY_MCP_CONFIG="$tmp_dir/agy-config/mcp_config.json"
export PATH="$tmp_dir/bin:$PATH"

cat >"$tmp_dir/bin/az" <<'EOF'
#!/bin/sh
set -eu
case "$*" in
  'webapp config appsettings list '*) file=token ;;
  'keyvault secret list '*) file=names ;;
  'keyvault secret show '*)
    while [ "$1" != --name ]; do shift; done
    file=$2 ;;
  *) exit 40 ;;
esac
[ "${AZ_FAIL-}" != "$file" ] || exit 42
cat "$AZ_FIXTURES/$file.json"
EOF
chmod +x "$tmp_dir/bin/az"
printf '%s\n' '"fresh-test-token"' >"$AZ_FIXTURES/token.json"
printf '%s\n' '["EXA-API-KEY","QUOTED-KEY","EMPTY-KEY"]' >"$AZ_FIXTURES/names.json"
printf '%s\n' '"fresh-exa-secret"' >"$AZ_FIXTURES/EXA-API-KEY.json"
printf '%s\n' '"  quote\u0027s # $dollar \\path  "' >"$AZ_FIXTURES/QUOTED-KEY.json"
printf '%s\n' '""' >"$AZ_FIXTURES/EMPTY-KEY.json"

hook="$tmp_dir/hook.sh"
chezmoi execute-template --source "$repo_dir" \
  --file run_onchange_after_hindsight-api-key.sh.tmpl \
  --override-data '{"platform":"linux"}' --output "$hook"
cat >"$PI_CODING_AGENT_DIR/.env" <<'EOF'
OTHER_SETTING=keep
# keep this comment
HINDSIGHT_API_TOKEN=stale-token
export HINDSIGHT_API_TOKEN=older-token
EXA_API_KEY=stale-exa
export EXA_API_KEY=older-exa
EOF
cat >"$tmp_dir/expected" <<'EOF'
OTHER_SETTING=keep
# keep this comment
HINDSIGHT_API_TOKEN='fresh-test-token'
EXA_API_KEY='fresh-exa-secret'
QUOTED_KEY="  quote's # $dollar \path  "
EMPTY_KEY=''
EOF

cat >"$HINDSIGHT_CONFIG" <<'EOF'
{
  "customKey": "keep-me",
  "apiUrl": "https://stale.example",
  "apiToken": "stale-token"
}
EOF
jq --arg token "fresh-test-token" '.config + {customKey: "keep-me", apiToken: $token}' \
  "$repo_dir/.chezmoitemplates/hindsight-coding-agent.json" >"$tmp_dir/expected-hindsight.json"

cat >"$AGY_MCP_CONFIG" <<'EOF'
{
  "extraTopLevel": true,
  "mcpServers": {
    "hindsight": {
      "command": "node",
      "args": ["mcp-server.js"]
    },
    "exa": {
      "serverUrl": "https://stale.example/mcp",
      "headers": {
        "x-api-key": "stale-exa"
      }
    }
  }
}
EOF
cat >"$tmp_dir/expected-mcp.json" <<'EOF'
{
  "extraTopLevel": true,
  "mcpServers": {
    "hindsight": {
      "command": "node",
      "args": ["mcp-server.js"]
    },
    "exa": {
      "serverUrl": "https://mcp.exa.ai/mcp?tools=web_search_exa,web_search_advanced_exa",
      "headers": {
        "x-api-key": "fresh-exa-secret"
      }
    }
  }
}
EOF

sh "$hook" >"$tmp_dir/output" 2>"$tmp_dir/trace"
cmp "$tmp_dir/expected" "$PI_CODING_AGENT_DIR/.env"
jq -S . "$tmp_dir/expected-hindsight.json" >"$tmp_dir/expected-hindsight-sorted.json"
jq -S . "$HINDSIGHT_CONFIG" >"$tmp_dir/actual-hindsight-sorted.json"
cmp "$tmp_dir/expected-hindsight-sorted.json" "$tmp_dir/actual-hindsight-sorted.json"
jq -S . "$tmp_dir/expected-mcp.json" >"$tmp_dir/expected-mcp-sorted.json"
jq -S . "$AGY_MCP_CONFIG" >"$tmp_dir/actual-mcp-sorted.json"
cmp "$tmp_dir/expected-mcp-sorted.json" "$tmp_dir/actual-mcp-sorted.json"
if [ "$(stat -c '%a' "$PI_CODING_AGENT_DIR/.env")" != 600 ]; then
  printf 'OMP dotenv permissions are not 600.\n' >&2
  exit 1
fi
if [ "$(stat -c '%a' "$HINDSIGHT_CONFIG")" != 600 ]; then
  printf 'Hindsight coding-agent.json permissions are not 600.\n' >&2
  exit 1
fi
if [ "$(stat -c '%a' "$AGY_MCP_CONFIG")" != 600 ]; then
  printf 'Antigravity mcp_config.json permissions are not 600.\n' >&2
  exit 1
fi
if grep -E 'fresh-test-token|fresh-exa-secret|quote.s # ' "$tmp_dir/output" "$tmp_dir/trace" >/dev/null; then
  printf 'Hook leaked secrets in its output or trace.\n' >&2
  exit 1
fi
cp "$HINDSIGHT_CONFIG" "$tmp_dir/first-hindsight.json"
cp "$AGY_MCP_CONFIG" "$tmp_dir/first-mcp.json"
sh "$hook" >"$tmp_dir/repeat-output" 2>"$tmp_dir/repeat-trace"
cmp "$tmp_dir/expected" "$PI_CODING_AGENT_DIR/.env"
cmp "$tmp_dir/first-hindsight.json" "$HINDSIGHT_CONFIG"
cmp "$tmp_dir/first-mcp.json" "$AGY_MCP_CONFIG"

# Fail after the token and one vault value have already been read.
for failure in token names QUOTED-KEY; do
  if AZ_FAIL="$failure" sh "$hook" >"$tmp_dir/failure-output" 2>"$tmp_dir/failure-trace"; then
    printf 'Hook succeeded despite Azure failure: %s\n' "$failure" >&2
    exit 1
  fi
  cmp "$tmp_dir/expected" "$PI_CODING_AGENT_DIR/.env"
  cmp "$tmp_dir/first-hindsight.json" "$HINDSIGHT_CONFIG"
  cmp "$tmp_dir/first-mcp.json" "$AGY_MCP_CONFIG"
done
printf '%s\n' '""' >"$AZ_FIXTURES/token.json"
if sh "$hook" >"$tmp_dir/empty-output" 2>"$tmp_dir/empty-trace"; then
  printf 'Hook accepted an empty Hindsight token.\n' >&2
  exit 1
fi
cmp "$tmp_dir/expected" "$PI_CODING_AGENT_DIR/.env"
cmp "$tmp_dir/first-hindsight.json" "$HINDSIGHT_CONFIG"
cmp "$tmp_dir/first-mcp.json" "$AGY_MCP_CONFIG"
printf '%s\n' '"fresh-test-token"' >"$AZ_FIXTURES/token.json"
printf '%s\n' '""' >"$AZ_FIXTURES/EXA-API-KEY.json"
if sh "$hook" >"$tmp_dir/empty-exa-output" 2>"$tmp_dir/empty-exa-trace"; then
  printf 'Hook accepted an empty Exa API key.\n' >&2
  exit 1
fi
cmp "$tmp_dir/expected" "$PI_CODING_AGENT_DIR/.env"
cmp "$tmp_dir/first-hindsight.json" "$HINDSIGHT_CONFIG"
cmp "$tmp_dir/first-mcp.json" "$AGY_MCP_CONFIG"
printf '%s\n' '"fresh-exa-secret"' >"$AZ_FIXTURES/EXA-API-KEY.json"
printf '%s\n' '"line one\nline two"' >"$AZ_FIXTURES/QUOTED-KEY.json"
if sh "$hook" >"$tmp_dir/multiline-output" 2>"$tmp_dir/multiline-trace"; then
  printf 'Hook accepted a value OMP cannot read losslessly.\n' >&2
  exit 1
fi
cmp "$tmp_dir/expected" "$PI_CODING_AGENT_DIR/.env"
cmp "$tmp_dir/first-hindsight.json" "$HINDSIGHT_CONFIG"
cmp "$tmp_dir/first-mcp.json" "$AGY_MCP_CONFIG"
printf '%s\n' '"  quote\u0027s # $dollar \\path  "' >"$AZ_FIXTURES/QUOTED-KEY.json"
printf '%s\n' '["not","an","object"]' >"$HINDSIGHT_CONFIG"
if sh "$hook" >"$tmp_dir/invalid-json-output" 2>"$tmp_dir/invalid-json-trace"; then
  printf 'Hook accepted a non-object coding-agent.json.\n' >&2
  exit 1
fi
cmp "$tmp_dir/expected" "$PI_CODING_AGENT_DIR/.env"
cmp "$tmp_dir/first-mcp.json" "$AGY_MCP_CONFIG"
printf '%s\n' '{}' >"$HINDSIGHT_CONFIG"
printf '%s\n' '{"mcpServers":["not-an-object"]}' >"$AGY_MCP_CONFIG"
if sh "$hook" >"$tmp_dir/invalid-mcp-output" 2>"$tmp_dir/invalid-mcp-trace"; then
  printf 'Hook accepted non-object mcpServers in mcp_config.json.\n' >&2
  exit 1
fi
cmp "$tmp_dir/expected" "$PI_CODING_AGENT_DIR/.env"

printf 'OMP secrets, Hindsight coding-agent config, and Antigravity Exa MCP config imported, preserved, private, idempotent, and failure-guarded.\n'
