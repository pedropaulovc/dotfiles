$ErrorActionPreference = "Stop"

$repoDir = (Resolve-Path (Join-Path $PSScriptRoot "..")).ProviderPath
$tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("omp-secrets-test-" + [System.Guid]::NewGuid().ToString("N"))
$agentDir = Join-Path $tempDir "agent"
$hindsightDir = Join-Path $tempDir "hindsight"
$hindsightConfigPath = Join-Path $hindsightDir "coding-agent.json"
$agyMcpDir = Join-Path $tempDir "agy-config"
$agyMcpConfigPath = Join-Path $agyMcpDir "mcp_config.json"
$fixtures = Join-Path $tempDir "azure"
$hookPath = Join-Path $tempDir "hook.ps1"
$runnerPath = Join-Path $tempDir "run.ps1"
New-Item -ItemType Directory -Path $agentDir, $hindsightDir, $agyMcpDir, $fixtures -Force | Out-Null
$oldEnvironment = @{}
foreach ($name in @("AZ_FIXTURES", "AZ_FAIL", "PI_CODING_AGENT_DIR", "HINDSIGHT_CONFIG", "AGY_MCP_CONFIG")) {
    $oldEnvironment[$name] = [Environment]::GetEnvironmentVariable($name)
}
try {
    $env:AZ_FIXTURES = $fixtures
    $env:PI_CODING_AGENT_DIR = $agentDir
    $env:HINDSIGHT_CONFIG = $hindsightConfigPath
    $env:AGY_MCP_CONFIG = $agyMcpConfigPath
    Remove-Item Env:AZ_FAIL -ErrorAction SilentlyContinue
    # Keep Azure mocked inside the child so the same test runs on Windows and Linux.
    @'
$ErrorActionPreference = "Stop"
function az {
    $command = $args -join " "
    if ($command.StartsWith("webapp config appsettings list ")) { $file = "token" }
    elseif ($command.StartsWith("keyvault secret list ")) { $file = "names" }
    elseif ($command.StartsWith("keyvault secret show ")) {
        $index = [Array]::IndexOf($args, "--name")
        $file = $args[$index + 1]
    }
    else { throw "Unexpected Azure command." }
    if ($env:AZ_FAIL -eq $file) {
        $global:LASTEXITCODE = 42
        return
    }
    $global:LASTEXITCODE = 0
    [IO.File]::ReadAllText((Join-Path $env:AZ_FIXTURES ($file + ".json")))
}
# Exercise the hook with caller tracing enabled as well.
Set-PSDebug -Trace 2
. (Join-Path $PSScriptRoot "hook.ps1")
'@ | Set-Content -LiteralPath $runnerPath -Encoding utf8
    '"fresh-test-token"' | Set-Content (Join-Path $fixtures "token.json")
    '["EXA-API-KEY","QUOTED-KEY","EMPTY-KEY"]' | Set-Content (Join-Path $fixtures "names.json")
    '"fresh-exa-secret"' | Set-Content (Join-Path $fixtures "EXA-API-KEY.json")
    '"  quote\u0027s # $dollar \\path  "' | Set-Content (Join-Path $fixtures "QUOTED-KEY.json")
    '""' | Set-Content (Join-Path $fixtures "EMPTY-KEY.json")

    & chezmoi execute-template --source $repoDir `
        --file (Join-Path $repoDir "run_onchange_after_hindsight-api-key.ps1.tmpl") `
        --override-data '{"platform":"windows"}' --output $hookPath
    if ($LASTEXITCODE -ne 0) { throw "Could not render Windows secrets hook." }
    $envPath = Join-Path $agentDir ".env"
    @(
        "OTHER_SETTING=keep"
        "# keep this comment"
        "HINDSIGHT_API_TOKEN=stale-token"
        "export HINDSIGHT_API_TOKEN=older-token"
        "EXA_API_KEY=stale-exa"
        "export EXA_API_KEY=older-exa"
    ) | Set-Content -LiteralPath $envPath -Encoding utf8
    $expected = @(
        "OTHER_SETTING=keep"
        "# keep this comment"
        "HINDSIGHT_API_TOKEN='fresh-test-token'"
        "EXA_API_KEY='fresh-exa-secret'"
        'QUOTED_KEY="  quote''s # $dollar \path  "'
        "EMPTY_KEY=''"
    )
    @'
{
  "customKey": "keep-me",
  "apiUrl": "https://stale.example",
  "apiToken": "stale-token"
}
'@ | Set-Content -LiteralPath $hindsightConfigPath -Encoding utf8
    @'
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
'@ | Set-Content -LiteralPath $agyMcpConfigPath -Encoding utf8
    $manifest = Get-Content -LiteralPath (Join-Path $repoDir ".chezmoitemplates/hindsight-coding-agent.json") -Raw | ConvertFrom-Json
    $pwshCommand = (Get-Process -Id $PID).Path
    $firstOutput = (& $pwshCommand -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $runnerPath *>&1 | Out-String)
    if ($LASTEXITCODE -ne 0) {
        $diagnostic = $firstOutput.Replace("fresh-test-token", "[redacted]").Replace("fresh-exa-secret", "[redacted]").Replace('  quote''s # $dollar \path  ', "[redacted]")
        throw "Windows secrets hook failed: $diagnostic"
    }
    if ($firstOutput -match 'fresh-test-token|fresh-exa-secret|quote.s # ') {
        throw "Windows hook leaked a secret in output or tracing."
    }
    if (Compare-Object $expected ([IO.File]::ReadAllLines($envPath))) {
        throw "Windows hook did not preserve and import dotenv entries correctly."
    }
    $actualHindsight = Get-Content -LiteralPath $hindsightConfigPath -Raw | ConvertFrom-Json
    if ($actualHindsight.customKey -ne "keep-me" -or
        $actualHindsight.serverMode -ne $manifest.config.serverMode -or
        $actualHindsight.apiUrl -ne $manifest.config.apiUrl -or
        $actualHindsight.autoUpdate -ne $manifest.config.autoUpdate -or
        $actualHindsight.bankIdTemplate -ne $manifest.config.bankIdTemplate -or
        $actualHindsight.apiToken -ne "fresh-test-token") {
        throw "Windows hook did not update Hindsight coding-agent.json correctly."
    }
    $actualMcp = Get-Content -LiteralPath $agyMcpConfigPath -Raw | ConvertFrom-Json
    if ($actualMcp.extraTopLevel -ne $true -or
        $actualMcp.mcpServers.hindsight.command -ne "node" -or
        $actualMcp.mcpServers.exa.serverUrl -ne "https://mcp.exa.ai/mcp?tools=web_search_exa,web_search_advanced_exa" -or
        $actualMcp.mcpServers.exa.headers.'x-api-key' -ne "fresh-exa-secret") {
        throw "Windows hook did not update Antigravity mcp_config.json correctly."
    }
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        foreach ($protectedPath in @($envPath, $hindsightConfigPath, $agyMcpConfigPath)) {
            $acl = Get-Acl -LiteralPath $protectedPath
            if (-not $acl.AreAccessRulesProtected -or @($acl.Access | Where-Object { $_.IdentityReference.Value -ne $identity }).Count) {
                throw "Windows ACL is not user-only for $protectedPath."
            }
        }
    }
    $firstHash = (Get-FileHash -LiteralPath $envPath -Algorithm SHA256).Hash
    $firstHindsightHash = (Get-FileHash -LiteralPath $hindsightConfigPath -Algorithm SHA256).Hash
    $firstMcpHash = (Get-FileHash -LiteralPath $agyMcpConfigPath -Algorithm SHA256).Hash
    & $pwshCommand -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $runnerPath *> (Join-Path $tempDir "repeat-output")
    if ($LASTEXITCODE -ne 0) {
        $diagnostic = [IO.File]::ReadAllText((Join-Path $tempDir "repeat-output")).Replace("fresh-test-token", "[redacted]").Replace("fresh-exa-secret", "[redacted]").Replace('  quote''s # $dollar \path  ', "[redacted]")
        throw "Repeated hook execution failed: $diagnostic"
    }
    if ((Get-FileHash $envPath -Algorithm SHA256).Hash -ne $firstHash -or
        (Get-FileHash $hindsightConfigPath -Algorithm SHA256).Hash -ne $firstHindsightHash -or
        (Get-FileHash $agyMcpConfigPath -Algorithm SHA256).Hash -ne $firstMcpHash) {
        throw "Repeated hook execution changed dotenv, coding-agent.json, or mcp_config.json content."
    }
    foreach ($failure in @("token", "names", "QUOTED-KEY")) {
        $env:AZ_FAIL = $failure
        & $pwshCommand -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $runnerPath *> (Join-Path $tempDir "failure-output")
        if ($LASTEXITCODE -eq 0) { throw "Hook succeeded despite Azure failure: $failure" }
        if ((Get-FileHash $envPath -Algorithm SHA256).Hash -ne $firstHash -or
            (Get-FileHash $hindsightConfigPath -Algorithm SHA256).Hash -ne $firstHindsightHash -or
            (Get-FileHash $agyMcpConfigPath -Algorithm SHA256).Hash -ne $firstMcpHash) {
            throw "Failed Azure fetch partially updated dotenv, coding-agent.json, or mcp_config.json."
        }
    }
    Remove-Item Env:AZ_FAIL
    foreach ($invalid in @(@("token", '""'), @("EXA-API-KEY", '""'), @("QUOTED-KEY", '"line one\nline two"'))) {
        $invalid[1] | Set-Content (Join-Path $fixtures ($invalid[0] + ".json"))
        & $pwshCommand -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $runnerPath *> (Join-Path $tempDir "invalid-output")
        if ($LASTEXITCODE -eq 0) { throw "Hook accepted invalid secret content: $($invalid[0])" }
        if ((Get-FileHash $envPath -Algorithm SHA256).Hash -ne $firstHash -or
            (Get-FileHash $hindsightConfigPath -Algorithm SHA256).Hash -ne $firstHindsightHash -or
            (Get-FileHash $agyMcpConfigPath -Algorithm SHA256).Hash -ne $firstMcpHash) {
            throw "Invalid secret partially updated dotenv, coding-agent.json, or mcp_config.json."
        }
        '"fresh-test-token"' | Set-Content (Join-Path $fixtures "token.json")
        '"fresh-exa-secret"' | Set-Content (Join-Path $fixtures "EXA-API-KEY.json")
    }
    '"  quote\u0027s # $dollar \\path  "' | Set-Content (Join-Path $fixtures "QUOTED-KEY.json")
    '["not","an","object"]' | Set-Content -LiteralPath $hindsightConfigPath -Encoding utf8
    & $pwshCommand -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $runnerPath *> (Join-Path $tempDir "invalid-json-output")
    if ($LASTEXITCODE -eq 0) { throw "Hook accepted a non-object coding-agent.json." }
    if ((Get-FileHash $envPath -Algorithm SHA256).Hash -ne $firstHash -or
        (Get-FileHash $agyMcpConfigPath -Algorithm SHA256).Hash -ne $firstMcpHash) {
        throw "Invalid coding-agent.json still modified dotenv or mcp_config.json."
    }
    '{}' | Set-Content -LiteralPath $hindsightConfigPath -Encoding utf8
    '{"mcpServers":["not-an-object"]}' | Set-Content -LiteralPath $agyMcpConfigPath -Encoding utf8
    & $pwshCommand -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $runnerPath *> (Join-Path $tempDir "invalid-mcp-output")
    if ($LASTEXITCODE -eq 0) { throw "Hook accepted non-object mcpServers in mcp_config.json." }
    if ((Get-FileHash $envPath -Algorithm SHA256).Hash -ne $firstHash) {
        throw "Invalid mcp_config.json still modified dotenv."
    }
    "OMP secrets, Hindsight coding-agent config, and Antigravity Exa MCP config imported, preserved, private, idempotent, and failure-guarded."
}
finally {
    foreach ($name in $oldEnvironment.Keys) {
        [Environment]::SetEnvironmentVariable($name, $oldEnvironment[$name])
    }
    Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
}
