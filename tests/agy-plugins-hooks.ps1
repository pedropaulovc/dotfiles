$ErrorActionPreference = "Stop"

$repoDir = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("agy-plugins-test-" + [System.Guid]::NewGuid().ToString("N"))
$binDir = Join-Path $tempDir "bin"
$sourceDir = Join-Path $tempDir "source"
$templatesDir = Join-Path $sourceDir ".chezmoitemplates"
$agentsDir = Join-Path $sourceDir "dot_agents"
$hookPath = Join-Path $tempDir "hook.ps1"
$hookUpdatedPath = Join-Path $tempDir "hook-updated.ps1"
$callLog = Join-Path $tempDir "agy-calls"
New-Item -ItemType Directory -Path $binDir, $templatesDir, $agentsDir -Force | Out-Null
New-Item -ItemType File -Path $callLog -Force | Out-Null

@'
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
'@ | Set-Content -LiteralPath (Join-Path $templatesDir "omp-plugins.yml") -Encoding utf8

'{"version":3,"skills":{"fixture":{"ref":"1111111111111111111111111111111111111111"}}}' |
    Set-Content -LiteralPath (Join-Path $agentsDir "dot_skill-lock.json") -Encoding utf8
Copy-Item (Join-Path $repoDir "run_onchange_agy-plugins.ps1.tmpl") $sourceDir

$fakeGit = @'
$ErrorActionPreference = "Stop"

if ($args.Count -lt 6 -or $args[0] -ne "clone" -or $args[1] -ne "--depth=1" -or $args[2] -ne "--branch" -or $args[3] -ne "main" -or $args[4] -ne "--") {
    throw "Unexpected git invocation: $($args -join ' ')"
}
$url = $args[5]
$dest = $args[6]
Add-Content -LiteralPath $env:CALL_LOG -Value ("clone " + $url)
if ($env:FAIL_CLONE -eq "1") {
    exit 1
}
New-Item -ItemType Directory -Path (Join-Path $dest "plugins\alpha"), (Join-Path $dest "plugins\beta") -Force | Out-Null
exit 0
'@
$fakeGit | Set-Content -LiteralPath (Join-Path $binDir "fake-git.ps1") -Encoding utf8

$fakeAgy = @'
$ErrorActionPreference = "Stop"

if ($args.Count -lt 3 -or $args[0] -ne "plugin" -or $args[1] -ne "install") {
    throw "Unexpected agy invocation: $($args -join ' ')"
}
$pluginDir = $args[2]
if (-not (Test-Path -LiteralPath $pluginDir -PathType Container)) {
    throw "Expected cloned plugin directory to exist: $pluginDir"
}
$pluginName = Split-Path -Leaf $pluginDir
Add-Content -LiteralPath $env:CALL_LOG -Value ("install " + $pluginName)
if ($env:FAIL_INSTALL -eq $pluginName) {
    exit 1
}
exit 0
'@
$fakeAgy | Set-Content -LiteralPath (Join-Path $binDir "fake-agy.ps1") -Encoding utf8

if ($IsWindows) {
    foreach ($tool in @("git", "agy")) {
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
    foreach ($tool in @("git", "agy")) {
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
$powerShell = if ($IsWindows) { "pwsh.exe" } else { "pwsh" }
$oldPath = [System.Environment]::GetEnvironmentVariable($pathVariable)
$oldCallLog = $env:CALL_LOG
$oldFailClone = $env:FAIL_CLONE
$oldFailInstall = $env:FAIL_INSTALL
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
            --file (Join-Path $sourceDir "run_onchange_agy-plugins.ps1.tmpl") `
            --override-data '{"platform":"windows"}' `
            --output $hookPath
        if ($LASTEXITCODE -ne 0) {
            throw "chezmoi failed to render the Windows agy plugins hook."
        }

        '{"version":3,"skills":{"fixture":{"ref":"2222222222222222222222222222222222222222"}}}' |
            Set-Content -LiteralPath (Join-Path $agentsDir "dot_skill-lock.json") -Encoding utf8

        & chezmoi --source $sourceDir execute-template `
            --file (Join-Path $sourceDir "run_onchange_agy-plugins.ps1.tmpl") `
            --override-data '{"platform":"windows"}' `
            --output $hookUpdatedPath
        if ($LASTEXITCODE -ne 0) {
            throw "chezmoi failed to re-render the Windows agy plugins hook after skill lock update."
        }
    }
    finally {
        Pop-Location
    }

    if ((Get-Content -LiteralPath $hookPath -Raw) -eq (Get-Content -LiteralPath $hookUpdatedPath -Raw)) {
        throw "Rendered Windows agy plugins hook did not change when dot_skill-lock.json changed."
    }

    function Invoke-HookCase {
        param(
            [string]$CaseName,
            [string]$FailClone,
            [string]$FailInstall,
            [string]$ExpectedOutcome,
            [string[]]$ExpectedCalls
        )

        $env:FAIL_CLONE = $FailClone
        $env:FAIL_INSTALL = $FailInstall
        Clear-Content -LiteralPath $callLog
        $outputPath = Join-Path $tempDir ($CaseName + "-output")
        & $powerShell -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $hookPath *> $outputPath
        $exitCode = $LASTEXITCODE
        $hookOutput = Get-Content -LiteralPath $outputPath -Raw

        if ($ExpectedOutcome -eq "success" -and $exitCode -ne 0) {
            throw "Expected $CaseName case to succeed: $hookOutput"
        }
        if ($ExpectedOutcome -eq "failure" -and $exitCode -eq 0) {
            throw "Expected $CaseName case to fail."
        }

        $calls = @(Get-Content -LiteralPath $callLog)
        if ($null -ne (Compare-Object -ReferenceObject $ExpectedCalls -DifferenceObject $calls -SyncWindow 0)) {
            throw "Unexpected $CaseName calls: $($calls -join ', ')"
        }
    }

    Invoke-HookCase `
        success `
        "0" `
        "" `
        success `
        @(
            "clone https://github.com/pedropaulovc/agent-plugins"
            "install alpha"
            "install beta"
        )

    Invoke-HookCase `
        clone-failure `
        "1" `
        "" `
        failure `
        @(
            "clone https://github.com/pedropaulovc/agent-plugins"
        )

    Invoke-HookCase `
        install-failure `
        "0" `
        "alpha" `
        failure `
        @(
            "clone https://github.com/pedropaulovc/agent-plugins"
            "install alpha"
        )

    "PowerShell agy plugin hook tracks dot_skill-lock.json, clones once, skips excluded plugins, and stops on failures."
}
finally {
    [System.Environment]::SetEnvironmentVariable($pathVariable, $oldPath, "Process")
    if ($null -eq $oldCallLog) { Remove-Item Env:CALL_LOG -ErrorAction SilentlyContinue } else { $env:CALL_LOG = $oldCallLog }
    if ($null -eq $oldFailClone) { Remove-Item Env:FAIL_CLONE -ErrorAction SilentlyContinue } else { $env:FAIL_CLONE = $oldFailClone }
    if ($null -eq $oldFailInstall) { Remove-Item Env:FAIL_INSTALL -ErrorAction SilentlyContinue } else { $env:FAIL_INSTALL = $oldFailInstall }
    Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
}
