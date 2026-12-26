$ErrorActionPreference = "Stop"

$repoDir = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("tmp-project-test-" + [System.Guid]::NewGuid().ToString("N"))
$sourcePath = Join-Path $tempDir "src"
$callLog = Join-Path $tempDir "call-log"
New-Item -ItemType Directory -Path (Join-Path $sourcePath "tmp-stale") -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $sourcePath "tmp-fresh") -Force | Out-Null
[System.IO.Directory]::SetLastWriteTimeUtc((Join-Path $sourcePath "tmp-stale"), [DateTime]::UtcNow.AddDays(-8))

$ompCallLog = Join-Path $tempDir "omp-call-log"
$oldFailRefresh = $env:FAIL_REFRESH
$oldFailUpgrade = $env:FAIL_UPGRADE

try {
    $profilePath = Join-Path $repoDir ".chezmoitemplates/Microsoft.PowerShell_profile.ps1"
    $escapedSourcePath = $sourcePath.Replace("'", "''")
    $profileText = (Get-Content -LiteralPath $profilePath -Raw).Replace("'C:\src'", "'$escapedSourcePath'")
    . ([scriptblock]::Create($profileText))
    @(
        "omp-plugin-upgrade",
        "agy-plugin-upgrade",
        "yct", "yc-t", "ycft", "ycot", "ycst",
        "yx", "yxs", "yxt", "yxl", "yxa", "yxc", "yxsc", "yxtc", "yxlc", "yxac", "yx-t", "yxst", "yxtt", "yxlt", "yxat",
        "ya", "yan", "yac", "yah", "yanc", "yacc", "yahc", "ya-t", "yant", "yact", "yaht",
        "yo", "yof", "yoh", "yoo", "yos", "yot", "yol", "yoa", "yoc", "yofc", "yohc", "yooc", "yosc", "yotc", "yolc", "yoac", "yo-t", "yoft", "yoht", "yoot", "yost", "yott", "yolt", "yoat",
        "pyo", "pyof", "pyoh", "pyoo", "pyos", "pyot", "pyol", "pyoa", "pyoc", "pyofc", "pyohc", "pyooc", "pyosc", "pyotc", "pyolc", "pyoac", "pyo-t", "pyoft", "pyoht", "pyoot", "pyost", "pyott", "pyolt", "pyoat"
    ) | ForEach-Object {
        if (-not (Get-Command $_ -ErrorAction SilentlyContinue)) {
            throw "Temporary shortcut was not defined: $_"
        }
    }

    $agyCallLog = Join-Path $tempDir "agy-call-log"
    function agy {
        Add-Content -LiteralPath $agyCallLog -Value ($args -join " ")
    }
    ya --probe
    yan --probe
    yac --probe
    yah --probe
    yanc --probe
    yacc --probe
    yahc --probe
    $expectedAgyCalls = @(
        "--dangerously-skip-permissions --model gemini-4-neon --probe"
        "--dangerously-skip-permissions --model gemini-4-neon --probe"
        "--dangerously-skip-permissions --model gemini-4-carbon --probe"
        "--dangerously-skip-permissions --model gemini-helium --probe"
        "--dangerously-skip-permissions --model gemini-4-neon --continue --probe"
        "--dangerously-skip-permissions --model gemini-4-carbon --continue --probe"
        "--dangerously-skip-permissions --model gemini-helium --continue --probe"
    ) -join "`n"
    if (((Get-Content -LiteralPath $agyCallLog) -join "`n") -ne $expectedAgyCalls) {
        throw "ya shortcuts did not run agy with the expected model and permission flags."
    }

    function agy {
        Add-Content -LiteralPath $agyCallLog -Value ("{0} {1}" -f (Get-Location).Path, ($args -join " "))
    }
    Clear-Content -LiteralPath $agyCallLog
    ya-t myproj --probe
    yant myproj --probe
    yact myproj --probe
    yaht myproj --probe
    $tempProjectPath = Join-Path $sourcePath "tmp-myproj"
    $expectedTempAgyCalls = @(
        "$tempProjectPath --dangerously-skip-permissions --model gemini-4-neon --probe"
        "$tempProjectPath --dangerously-skip-permissions --model gemini-4-neon --probe"
        "$tempProjectPath --dangerously-skip-permissions --model gemini-4-carbon --probe"
        "$tempProjectPath --dangerously-skip-permissions --model gemini-helium --probe"
    ) -join "`n"
    if (((Get-Content -LiteralPath $agyCallLog) -join "`n") -ne $expectedTempAgyCalls) {
        throw "ya temporary shortcuts did not run agy in the temporary project with the expected arguments."
    }

    $dogfoodCallLog = Join-Path $tempDir "dogfood-call-log"
    $dogfoodScript = Join-Path $tempDir "fake-omp-dogfood.ps1"
    @'
$args -join " " | Set-Content -LiteralPath $env:PYO_TEST_CALL_LOG
$MyInvocation.MyCommand.Path | Add-Content -LiteralPath $env:PYO_TEST_CALL_LOG
'@ | Set-Content -LiteralPath $dogfoodScript

    $oldPyoBinary = $pyoBinary
    $oldPyoCallLog = $env:PYO_TEST_CALL_LOG
    try {
        $pyoBinary = $dogfoodScript
        $env:PYO_TEST_CALL_LOG = $dogfoodCallLog
        Invoke-PinnedYoloOmp update --check
        $dogfoodCalls = @(Get-Content -LiteralPath $dogfoodCallLog)
        if ($dogfoodCalls.Count -ne 2 -or $dogfoodCalls[0] -ne "--auto-approve update --check") {
            throw "pyo update did not forward the update command to the dogfood binary."
        }
        if ((Resolve-Path $dogfoodCalls[1]).Path -ne (Resolve-Path $dogfoodScript).Path) {
            throw "pyo update invoked a temporary copy instead of the installed dogfood binary."
        }
    }
    finally {
        $pyoBinary = $oldPyoBinary
        if ($null -eq $oldPyoCallLog) {
            Remove-Item Env:PYO_TEST_CALL_LOG -ErrorAction SilentlyContinue
        }
        else {
            $env:PYO_TEST_CALL_LOG = $oldPyoCallLog
        }
    }


    function omp {
        $call = $args -join " "
        Add-Content -LiteralPath $ompCallLog -Value $call
        switch ($call) {
            "plugin marketplace update" {
                if ($env:FAIL_REFRESH -eq "1") {
                    $global:LASTEXITCODE = 17
                    return
                }
            }
            "plugin list --json" {
                @'
{
  "npm": [],
  "marketplace": [
    {
      "id": "watch-pr@agent-plugins",
      "scope": "user",
      "entries": [
        {
          "scope": "user",
          "version": "2.0.2"
        }
      ]
    },
    {
      "id": "watch-pr@agent-plugins",
      "scope": "project",
      "entries": [
        {
          "scope": "project",
          "version": "2.0.2"
        }
      ]
    },
    {
      "id": "worktree-reset@agent-plugins",
      "scope": "project",
      "entries": [
        {
          "scope": "project",
          "version": "2.2.0"
        }
      ]
    }
  ]
}
'@
            }
            "plugin upgrade watch-pr@agent-plugins --scope user" {
                if ($env:FAIL_UPGRADE -eq "1") {
                    $global:LASTEXITCODE = 19
                    return
                }
            }
            "plugin upgrade watch-pr@agent-plugins --scope project" {
            }
            "plugin upgrade worktree-reset@agent-plugins --scope project" {
            }
        }
        $global:LASTEXITCODE = 0
    }
    New-Item -ItemType File -Path $ompCallLog -Force | Out-Null
    Clear-Content -LiteralPath $ompCallLog
    yoh --probe
    $calls = @(Get-Content -LiteralPath $ompCallLog)
    if ($calls.Count -ne 1 -or $calls[0] -ne "--auto-approve --model anthropic/claude-haiku-5-5 --thinking xhigh --smol anthropic/claude-haiku-5-5:xhigh --slow anthropic/claude-opus-5-6:medium --plan anthropic/claude-fable-5-2:xhigh --probe") {
        throw "yoh did not use Claude Haiku 5.5 for its primary and smol model."
    }
    $codexCallLog = Join-Path $tempDir "codex-call-log"
    function codex {
        Add-Content -LiteralPath $codexCallLog -Value ($args -join " ")
    }
    yxs --probe
    yxt --probe
    yxl --probe
    yxa --probe
    $expectedCodexCalls = @(
        '--dangerously-bypass-approvals-and-sandbox --model gpt-6.2-sol -c model_reasoning_effort="high" --probe'
        '--dangerously-bypass-approvals-and-sandbox --model gpt-6.1-terra -c model_reasoning_effort="max" --probe'
        '--dangerously-bypass-approvals-and-sandbox --model gpt-6-luna -c model_reasoning_effort="max" --probe'
        '--dangerously-bypass-approvals-and-sandbox --model gpt-6.3-astra -c model_reasoning_effort="low" --probe'
    ) -join "`n"
    if (((Get-Content -LiteralPath $codexCallLog) -join "`n") -ne $expectedCodexCalls) {
        throw "yx shortcuts did not run codex with the expected latest model and effort flags."
    }
    Clear-Content -LiteralPath $ompCallLog
    yos --probe
    $calls = @(Get-Content -LiteralPath $ompCallLog)
    if ($calls.Count -ne 1 -or $calls[0] -ne "--auto-approve --model openai-codex/gpt-6.2-sol:medium --thinking medium --smol openai-codex/gpt-6.1-terra:medium --slow openai-codex/gpt-6.2-sol:medium --plan openai-codex/gpt-6.3-astra:high --probe") {
        throw "yos did not use the expected latest Codex models."
    }
    Clear-Content -LiteralPath $ompCallLog
    yot --probe
    $calls = @(Get-Content -LiteralPath $ompCallLog)
    if ($calls.Count -ne 1 -or $calls[0] -ne "--auto-approve --model openai-codex/gpt-6.1-terra:medium --thinking medium --smol openai-codex/gpt-6.1-terra:medium --slow openai-codex/gpt-6.2-sol:medium --plan openai-codex/gpt-6.3-astra:high --probe") {
        throw "yot did not use the expected latest Codex models."
    }
    Clear-Content -LiteralPath $ompCallLog
    $oldPyoBinary = $pyoBinary
    $oldPyoCallLog = $env:PYO_TEST_CALL_LOG
    try {
        $pyoBinary = $dogfoodScript
        $env:PYO_TEST_CALL_LOG = $dogfoodCallLog
        Clear-Content -LiteralPath $dogfoodCallLog
        pyoh update --probe
        $dogfoodCalls = @(Get-Content -LiteralPath $dogfoodCallLog)
        if ($dogfoodCalls.Count -ne 2 -or $dogfoodCalls[0] -ne "--auto-approve --model anthropic/claude-haiku-5-5 --thinking xhigh --smol anthropic/claude-haiku-5-5:xhigh --slow anthropic/claude-opus-5-6:medium --plan anthropic/claude-fable-5-2:xhigh update --probe") {
            throw "pyoh did not use Claude Haiku 5.5 for its primary and smol model."
        }
        if ((Resolve-Path $dogfoodCalls[1]).Path -ne (Resolve-Path $dogfoodScript).Path) {
            throw "pyoh update invoked a temporary copy instead of the installed dogfood binary."
        }

        $overlayPath = Join-Path $HOME '.omp/agent/no-autolearn.yml'
        function pyo { Set-Content -LiteralPath $dogfoodCallLog -Value ("{0}:{1}" -f $args.Count, ($args -join " ")) }
        Remove-Item Alias:pyo -Force
        pyo-t myproj
        if ((Get-Content -LiteralPath $dogfoodCallLog) -ne "2:--config $overlayPath") {
            throw "pyo-t without extra arguments did not pass only the no-autolearn overlay."
        }
        pyo-t myproj --probe "two words"
        if ((Get-Content -LiteralPath $dogfoodCallLog) -ne "4:--config $overlayPath --probe two words") {
            throw "pyo-t did not pass the no-autolearn overlay before the user's arguments."
        }
        Remove-Item Function:pyo
        Set-Alias -Scope Global -Name pyo -Value Invoke-PinnedYoloOmp
    }
    finally {
        $pyoBinary = $oldPyoBinary
        if ($null -eq $oldPyoCallLog) {
            Remove-Item Env:PYO_TEST_CALL_LOG -ErrorAction SilentlyContinue
        }
        else {
            $env:PYO_TEST_CALL_LOG = $oldPyoCallLog
        }
    }
    Clear-Content -LiteralPath $ompCallLog
    omp-plugin-upgrade
    $calls = @(Get-Content -LiteralPath $ompCallLog)
    $expectedCalls = @(
        "plugin marketplace update",
        "plugin list --json",
        "plugin upgrade watch-pr@agent-plugins --scope user",
        "plugin upgrade watch-pr@agent-plugins --scope project",
        "plugin upgrade worktree-reset@agent-plugins --scope project"
    )
    if ($null -ne (Compare-Object -ReferenceObject $expectedCalls -DifferenceObject $calls)) {
        throw "omp-plugin-upgrade did not target every installed plugin scope."
    }
    Clear-Content -LiteralPath $ompCallLog

    $env:FAIL_REFRESH = "1"
    $refreshFailed = $false
    try {
        omp-plugin-upgrade
    }
    catch {
        $refreshFailed = $true
    }
    if (-not $refreshFailed) {
        throw "omp-plugin-upgrade continued after marketplace refresh failure."
    }
    $calls = @(Get-Content -LiteralPath $ompCallLog)
    if ($calls.Count -ne 1 -or $calls[0] -ne "plugin marketplace update") {
        throw "omp-plugin-upgrade ran plugin listing after marketplace refresh failure."
    }
    $env:FAIL_REFRESH = $oldFailRefresh

    Clear-Content -LiteralPath $ompCallLog
    $env:FAIL_UPGRADE = "1"
    $upgradeFailed = $false
    try {
        omp-plugin-upgrade
    }
    catch {
        $upgradeFailed = $true
    }
    if (-not $upgradeFailed) {
        throw "omp-plugin-upgrade hid a scoped plugin upgrade failure."
    }
    $calls = @(Get-Content -LiteralPath $ompCallLog)
    $expectedFailedCalls = @(
        "plugin marketplace update",
        "plugin list --json",
        "plugin upgrade watch-pr@agent-plugins --scope user"
    )
    if ($null -ne (Compare-Object -ReferenceObject $expectedFailedCalls -DifferenceObject $calls)) {
        throw "omp-plugin-upgrade continued after a scoped plugin upgrade failure."
    }
    $env:FAIL_UPGRADE = $oldFailUpgrade

    $agyUpgradeLog = Join-Path $tempDir "agy-upgrade-log"
    $mockChezmoiSource = Join-Path $tempDir "mock-chezmoi"
    $mockAgyTemplate = Join-Path $mockChezmoiSource "run_onchange_agy-plugins.ps1.tmpl"
    $oldAgyUpgradeLog = $env:AGY_UPGRADE_TEST_LOG
    $oldFailAgyStage = $env:FAIL_AGY_UPGRADE_STAGE
    try {
        $env:AGY_UPGRADE_TEST_LOG = $agyUpgradeLog
        function global:chezmoi {
            $call = $args -join " "
            Add-Content -LiteralPath $env:AGY_UPGRADE_TEST_LOG -Value ("chezmoi " + $call)
            if ($args[0] -eq "source-path") {
                if ($env:FAIL_AGY_UPGRADE_STAGE -eq "source-path") {
                    $global:LASTEXITCODE = 31
                    return
                }
                $global:LASTEXITCODE = 0
                $mockChezmoiSource
                return
            }
            if ($args[0] -eq "execute-template") {
                if ($env:FAIL_AGY_UPGRADE_STAGE -eq "template") {
                    $global:LASTEXITCODE = 32
                    return
                }
                $global:LASTEXITCODE = 0
                if ($env:FAIL_AGY_UPGRADE_STAGE -eq "script") {
                    'Add-Content -LiteralPath $env:AGY_UPGRADE_TEST_LOG -Value "ran-agy-hook"; exit 33'
                }
                else {
                    'Add-Content -LiteralPath $env:AGY_UPGRADE_TEST_LOG -Value "ran-agy-hook"'
                }
                return
            }
            throw "Unexpected chezmoi call: $call"
        }

        foreach ($scenario in @(
            @{ Fail = ""; Calls = "chezmoi source-path|chezmoi execute-template --file $mockAgyTemplate|ran-agy-hook" },
            @{ Fail = "source-path"; Calls = "chezmoi source-path" },
            @{ Fail = "template"; Calls = "chezmoi source-path|chezmoi execute-template --file $mockAgyTemplate" },
            @{ Fail = "script"; Calls = "chezmoi source-path|chezmoi execute-template --file $mockAgyTemplate|ran-agy-hook" }
        )) {
            $env:FAIL_AGY_UPGRADE_STAGE = $scenario.Fail
            New-Item -ItemType File -Path $agyUpgradeLog -Force | Out-Null
            Clear-Content -LiteralPath $agyUpgradeLog
            $failed = $false
            try { agy-plugin-upgrade } catch { $failed = $true }
            if ($failed -ne [bool]$scenario.Fail) {
                throw "agy-plugin-upgrade failure behavior was wrong for stage '$($scenario.Fail)'."
            }
            $actualCalls = @(Get-Content -LiteralPath $agyUpgradeLog) -join "|"
            if ($actualCalls -ne $scenario.Calls) {
                throw "agy-plugin-upgrade calls were wrong for '$($scenario.Fail)': $actualCalls"
            }
        }
    }
    finally {
        if ($null -eq $oldAgyUpgradeLog) { Remove-Item Env:AGY_UPGRADE_TEST_LOG -ErrorAction SilentlyContinue } else { $env:AGY_UPGRADE_TEST_LOG = $oldAgyUpgradeLog }
        if ($null -eq $oldFailAgyStage) { Remove-Item Env:FAIL_AGY_UPGRADE_STAGE -ErrorAction SilentlyContinue } else { $env:FAIL_AGY_UPGRADE_STAGE = $oldFailAgyStage }
        Remove-Item Function:chezmoi -ErrorAction SilentlyContinue
    }

    $oldProfile = $PROFILE
    $oldPyuLog = $env:PYU_TEST_CALL_LOG
    $oldPyuFail = $env:FAIL_PYU_STAGE
    $pyuLog = Join-Path $tempDir "pyu-call-log"
    $mockProfilePath = Join-Path $tempDir "updated-profile.ps1"
    @'
Add-Content -LiteralPath $env:PYU_TEST_CALL_LOG -Value "reload"
if ($env:FAIL_PYU_STAGE -eq "reload") { throw "profile reload failed" }
function global:Invoke-PyuProfileMarker { "updated" }
Set-Alias -Scope Global -Name pyu-marker -Value Invoke-PyuProfileMarker -Force
'@ | Set-Content -LiteralPath $mockProfilePath
    try {
        $PROFILE = [pscustomobject]@{ CurrentUserCurrentHost = $mockProfilePath }
        $env:PYU_TEST_CALL_LOG = $pyuLog
        function global:chezmoi {
            Add-Content -LiteralPath $env:PYU_TEST_CALL_LOG -Value "chezmoi $($args -join ' ')"
            $global:LASTEXITCODE = if ($env:FAIL_PYU_STAGE -eq "chezmoi") { 21 } else { 0 }
        }
        function global:Invoke-PinnedYoloOmp {
            Add-Content -LiteralPath $env:PYU_TEST_CALL_LOG -Value "pyo $($args -join ' ')"
            $global:LASTEXITCODE = if ($env:FAIL_PYU_STAGE -eq "pyo") { 22 } else { 0 }
        }
        function global:Invoke-OmpPluginUpgrade {
            Add-Content -LiteralPath $env:PYU_TEST_CALL_LOG -Value "plugins"
            if ($env:FAIL_PYU_STAGE -eq "plugins") { throw "plugin upgrade failed" }
        }
        function global:Invoke-AgyPluginUpgrade {
            Add-Content -LiteralPath $env:PYU_TEST_CALL_LOG -Value "agy-plugins"
            if ($env:FAIL_PYU_STAGE -eq "agy-plugins") { throw "agy plugin upgrade failed" }
        }
        function global:Invoke-PyuProfileMarker { "old" }
        Set-Alias -Scope Global -Name pyu-marker -Value Invoke-PyuProfileMarker -Force
        foreach ($scenario in @(
            @{ Fail = "chezmoi"; Calls = "chezmoi update" },
            @{ Fail = "reload"; Calls = "chezmoi update|reload" },
            @{ Fail = "pyo"; Calls = "chezmoi update|reload|pyo update" },
            @{ Fail = "plugins"; Calls = "chezmoi update|reload|pyo update|plugins" },
            @{ Fail = "agy-plugins"; Calls = "chezmoi update|reload|pyo update|plugins|agy-plugins" },
            @{ Fail = ""; Calls = "chezmoi update|reload|pyo update|plugins|agy-plugins" }
        )) {
            $env:FAIL_PYU_STAGE = $scenario.Fail
            New-Item -ItemType File -Path $pyuLog -Force | Out-Null
            Clear-Content -LiteralPath $pyuLog
            $failed = $false
            try { pyu } catch { $failed = $true }
            if ($failed -ne [bool]$scenario.Fail) {
                throw "pyu failure behavior was wrong for stage '$($scenario.Fail)'."
            }
            $actualCalls = @(Get-Content -LiteralPath $pyuLog) -join "|"
            if ($actualCalls -ne $scenario.Calls) {
                throw "pyu stage order was wrong for '$($scenario.Fail)': $actualCalls"
            }
        }
        if ((Invoke-PyuProfileMarker) -ne "updated" -or (pyu-marker) -ne "updated") {
            throw "pyu did not persist profile functions and aliases in the active session."
        }
    }
    finally {
        $PROFILE = $oldProfile
        $env:PYU_TEST_CALL_LOG = $oldPyuLog
        $env:FAIL_PYU_STAGE = $oldPyuFail
        Remove-Item Function:chezmoi,Function:Invoke-PyuProfileMarker,Alias:pyu-marker -ErrorAction SilentlyContinue
        . ([scriptblock]::Create($profileText))
    }


    $pwshPath = (Get-Process -Id $PID).Path

    function Invoke-TestPyol {
        (Get-Location).Path | Set-Content -LiteralPath $callLog
        ($args -join " ") | Add-Content -LiteralPath $callLog
        if ($args -contains "--fail") {
            & $pwshPath -NoLogo -NoProfile -NonInteractive -Command "exit 17"
        }
    }
    Set-Alias -Name yc -Value Invoke-TestPyol -Force

    $missingNameFailed = $false
    try {
        yc-t
    }
    catch {
        $missingNameFailed = $true
    }
    if (-not $missingNameFailed) {
        throw "yc-t accepted a missing project name."
    }

    $traversalFailed = $false
    try {
        yc-t "..\escape"
    }
    catch {
        $traversalFailed = $true
    }
    if (-not $traversalFailed) {
        throw "yc-t accepted a path traversal project name."
    }

    $namedParameterFailed = $false
    try {
        yc-t -Command evil myproj
    }
    catch {
        $namedParameterFailed = $true
    }
    if (-not $namedParameterFailed) {
        throw "yc-t allowed a user argument to bind the internal command parameter."
    }

    yc-t myproj --flag value
    $calls = @(Get-Content -LiteralPath $callLog)
    if ($calls.Count -ne 2 -or $calls[0] -ne (Join-Path $sourcePath "tmp-myproj") -or $calls[1] -ne "--flag value") {
        throw "yc-t did not run in the temporary project or forward arguments."
    }
    if (-not (Test-Path -LiteralPath (Join-Path $sourcePath "tmp-myproj") -PathType Container)) {
        throw "yc-t did not create the temporary project."
    }
    if (Test-Path -LiteralPath (Join-Path $sourcePath "tmp-stale")) {
        throw "yc-t did not remove the stale temporary project."
    }
    if (-not (Test-Path -LiteralPath (Join-Path $sourcePath "tmp-fresh") -PathType Container)) {
        throw "yc-t removed a fresh temporary project."
    }
    $failingStalePath = Join-Path $sourcePath "tmp-failing-stale"
    New-Item -ItemType Directory -Path $failingStalePath -Force | Out-Null
    [System.IO.Directory]::SetLastWriteTimeUtc($failingStalePath, [DateTime]::UtcNow.AddDays(-8))
    $failureExitCode = $null
    try {
        yc-t failing --fail
    }
    catch {
        $failureExitCode = $LASTEXITCODE
    }

    if ($failureExitCode -ne 17) {
        throw "yc-t did not preserve the wrapped command exit code."
    }
    if (Test-Path -LiteralPath $failingStalePath) {
        throw "yc-t did not clean up after a failed wrapped command."
    }

    if (Get-Command yc-tc -ErrorAction SilentlyContinue) {
        throw "A continue temporary shortcut was unexpectedly defined."
    }

    "Temporary PowerShell shortcut created the project, forwarded arguments, and removed stale projects."
}
finally {
    Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    $env:FAIL_REFRESH = $oldFailRefresh
    if ($null -eq $oldFailUpgrade) {
        Remove-Item Env:FAIL_UPGRADE -ErrorAction SilentlyContinue
    }
    else {
        $env:FAIL_UPGRADE = $oldFailUpgrade
    }

}
