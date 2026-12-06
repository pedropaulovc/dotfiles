$ErrorActionPreference = "Stop"

$repoDir = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("hindsight-coding-agents-test-" + [System.Guid]::NewGuid().ToString("N"))
$binDir = Join-Path $tempDir "bin"
$sourceDir = Join-Path $tempDir "source"
$templatesDir = Join-Path $sourceDir ".chezmoitemplates"
$agentsDir = Join-Path $sourceDir "dot_agents"
$hookPath = Join-Path $tempDir "hook.ps1"
$hookUpdatedPath = Join-Path $tempDir "hook-updated.ps1"
$hookLinuxPath = Join-Path $tempDir "hook-linux.ps1"
$callLog = Join-Path $tempDir "npx-calls"
New-Item -ItemType Directory -Path $binDir, $templatesDir, $agentsDir -Force | Out-Null
New-Item -ItemType File -Path $callLog -Force | Out-Null

@'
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
'@ | Set-Content -LiteralPath (Join-Path $templatesDir "hindsight-coding-agent.json") -Encoding utf8
'{"version":3,"skills":{"fixture":{"ref":"1111111111111111111111111111111111111111"}}}' |
    Set-Content -LiteralPath (Join-Path $agentsDir "dot_skill-lock.json") -Encoding utf8
Copy-Item (Join-Path $repoDir "run_onchange_after_hindsight-coding-agents.ps1.tmpl") $sourceDir

@'
exit 0
'@ | Set-Content -LiteralPath (Join-Path $binDir "fake-agy.ps1") -Encoding utf8

@'
$ErrorActionPreference = "Stop"
Add-Content -LiteralPath $env:CALL_LOG -Value ($args -join " ")
if ($env:FAIL_NPX -eq "1") {
    exit 1
}
exit 0
'@ | Set-Content -LiteralPath (Join-Path $binDir "fake-npx.ps1") -Encoding utf8

if ($IsWindows) {
    foreach ($tool in @("agy", "npx")) {
        $wrapper = @"
@echo off
pushd "%~dp0"
pwsh.exe -NoLogo -NoProfile -File "fake-$tool.ps1" %*
set "exitcode=%ERRORLEVEL%"
popd
exit /b %exitcode%
"@
        $wrapper | Set-Content -LiteralPath (Join-Path $binDir "$tool.cmd") -Encoding utf8
    }
}
else {
    foreach ($tool in @("agy", "npx")) {
        $wrapper = @"
#!/bin/sh
exec pwsh -NoLogo -NoProfile -File "`$(dirname "`$0")/fake-$tool.ps1" "`$@"
"@
        $toolPath = Join-Path $binDir $tool
        $wrapper | Set-Content -LiteralPath $toolPath -Encoding utf8
        & chmod +x $toolPath
        if ($LASTEXITCODE -ne 0) {
            throw "Could not make fake $tool executable."
        }
    }
}

$pathVariable = if ($IsWindows) { "Path" } else { "PATH" }
$powerShell = (Get-Process -Id $PID).Path
$oldPath = [System.Environment]::GetEnvironmentVariable($pathVariable)
$oldCallLog = $env:CALL_LOG
$oldFailNpx = $env:FAIL_NPX
try {
    [System.Environment]::SetEnvironmentVariable(
        $pathVariable,
        $binDir + [System.IO.Path]::PathSeparator + $oldPath,
        "Process"
    )
    $env:CALL_LOG = $callLog

    Push-Location $sourceDir
    try {
        & chezmoi --source $sourceDir execute-template `
            --file (Join-Path $sourceDir "run_onchange_after_hindsight-coding-agents.ps1.tmpl") `
            --override-data '{"platform":"windows"}' `
            --output $hookPath
        if ($LASTEXITCODE -ne 0) { throw "Could not render Windows hindsight-coding-agents hook." }

        & chezmoi --source $sourceDir execute-template `
            --file (Join-Path $sourceDir "run_onchange_after_hindsight-coding-agents.ps1.tmpl") `
            --override-data '{"platform":"linux"}' `
            --output $hookLinuxPath
        if ($LASTEXITCODE -ne 0) { throw "Could not render Linux guard check." }

        '{"version":3,"skills":{"fixture":{"ref":"2222222222222222222222222222222222222222"}}}' |
            Set-Content -LiteralPath (Join-Path $agentsDir "dot_skill-lock.json") -Encoding utf8

        & chezmoi --source $sourceDir execute-template `
            --file (Join-Path $sourceDir "run_onchange_after_hindsight-coding-agents.ps1.tmpl") `
            --override-data '{"platform":"windows"}' `
            --output $hookUpdatedPath
        if ($LASTEXITCODE -ne 0) { throw "Could not re-render Windows hindsight-coding-agents hook." }
    }
    finally {
        Pop-Location
    }

    if ((Get-Item -LiteralPath $hookLinuxPath).Length -gt 0) {
        throw "Windows hindsight-coding-agents hook rendered non-empty on linux."
    }
    if ((Get-Content -LiteralPath $hookPath -Raw) -eq (Get-Content -LiteralPath $hookUpdatedPath -Raw)) {
        throw "Rendered Windows hindsight-coding-agents hook did not change when dot_skill-lock.json changed."
    }

    $env:FAIL_NPX = "0"
    Clear-Content -LiteralPath $callLog
    $successOutput = (& $powerShell -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $hookPath *>&1 | Out-String)
    if ($LASTEXITCODE -ne 0) {
        throw "Expected success case to succeed: $successOutput"
    }
    $actualCalls = @(Get-Content -LiteralPath $callLog)
    $expectedCalls = @("--yes @vectorize-io/hindsight-coding-agents@latest install antigravity-cli")
    if ($null -ne (Compare-Object -ReferenceObject $expectedCalls -DifferenceObject $actualCalls -SyncWindow 0)) {
        throw "Unexpected npx calls: $($actualCalls -join ', ')"
    }

    $env:FAIL_NPX = "1"
    Clear-Content -LiteralPath $callLog
    & $powerShell -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $hookPath *> (Join-Path $tempDir "fail-output")
    if ($LASTEXITCODE -eq 0) {
        throw "Failed npx invocation unexpectedly succeeded."
    }

    "PowerShell hindsight-coding-agents hook tracks dot_skill-lock.json, invokes npx @latest non-interactively, and propagates failures."
}
finally {
    [System.Environment]::SetEnvironmentVariable($pathVariable, $oldPath, "Process")
    if ($null -eq $oldCallLog) { Remove-Item Env:CALL_LOG -ErrorAction SilentlyContinue } else { $env:CALL_LOG = $oldCallLog }
    if ($null -eq $oldFailNpx) { Remove-Item Env:FAIL_NPX -ErrorAction SilentlyContinue } else { $env:FAIL_NPX = $oldFailNpx }
    Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
}
