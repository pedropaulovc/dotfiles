$ErrorActionPreference = 'Stop'

$repoDir = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$scriptPath = Join-Path $repoDir 'dot_local/private_bin/git-canonical.ps1'

$tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('git-canonical-test-' + [System.Guid]::NewGuid().ToString('N'))
$upstreamDir = Join-Path $tempDir 'upstream'
$root = Join-Path $tempDir 'src'
$canonical = Join-Path $root 'demo'
$agentWorktree = Join-Path $root '.wt/demo-feature'
$identity = @('-c', 'user.name=test', '-c', 'user.email=test@example.com')
$homeDir = Join-Path $tempDir 'home'
$binDir = Join-Path $homeDir '.local/bin'

function Assert-That {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) {
        throw $Message
    }
}

function Publish-Upstream {
    param([string]$Content, [string]$Message)
    $Content | Set-Content -LiteralPath (Join-Path $upstreamDir 'README.md')
    & git -C $upstreamDir add --all
    & git -C $upstreamDir @identity commit --quiet -m $Message
    return (& git -C $upstreamDir rev-parse HEAD).Trim()
}

function Get-Head {
    return (& git -C $canonical rev-parse HEAD).Trim()
}

New-Item -ItemType Directory -Path $upstreamDir, $binDir -Force | Out-Null

# Install the script and the rendered `git canonical` shim into a scratch HOME.
Copy-Item -LiteralPath $scriptPath -Destination (Join-Path $binDir 'git-canonical.ps1')
& chezmoi --source $repoDir execute-template --override-data '{"platform":"windows"}' `
    --file (Join-Path $repoDir 'dot_local/private_bin/executable_git-canonical.tmpl') `
    --output (Join-Path $binDir 'git-canonical')
if ($LASTEXITCODE -ne 0) {
    throw 'Could not render the git-canonical shim.'
}
$originalHome = $env:HOME
$originalPath = $env:PATH

try {
    $env:HOME = $homeDir
    $env:PATH = "$binDir;$originalPath"
    & git -C $upstreamDir init --quiet -b main
    '.venv/' | Set-Content -LiteralPath (Join-Path $upstreamDir '.gitignore')
    $v1 = Publish-Upstream -Content 'v1' -Message 'initial'

    # 1. add through `git canonical`: writable clone, detached at origin/main, no stale local branch.
    & git canonical add $upstreamDir demo -Root $root -SkipTask
    Assert-That ($LASTEXITCODE -eq 0) 'git canonical add failed.'
    Assert-That ((Get-Head) -eq $v1) 'Canonical clone is not at upstream v1.'
    & git -C $canonical symbolic-ref --quiet HEAD *> $null
    Assert-That ($LASTEXITCODE -ne 0) 'Canonical HEAD is not detached.'
    Assert-That (-not (& git -C $canonical branch --list main)) 'Canonical clone kept a local main branch.'
    Assert-That ((& git -C $canonical config --get canonical.branch) -eq 'main') 'canonical.branch is not recorded.'
    Assert-That ((& git -C $canonical config --get core.filesRefLockTimeout) -eq '10000') 'Ref lock timeout is not configured.'
    Assert-That ((& git -C $canonical config --get maintenance.auto) -eq 'false') 'Automatic maintenance is not disabled.'

    # 2. Plain git agent flow from the canonical clone: worktree, commit, fetch.
    & git -C $canonical worktree add --quiet -b feature $agentWorktree origin/main
    Assert-That ($LASTEXITCODE -eq 0) 'git worktree add from the canonical clone failed.'
    'feature' | Set-Content -LiteralPath (Join-Path $agentWorktree 'feature.txt')
    & git -C $agentWorktree add feature.txt
    & git -C $agentWorktree @identity commit --quiet -m 'feature'
    Assert-That ($LASTEXITCODE -eq 0) 'Committing in the agent worktree failed.'
    & git -C $agentWorktree fetch --quiet origin
    Assert-That ($LASTEXITCODE -eq 0) 'Fetching from the agent worktree failed.'

    # 3. Clean sync fast-forwards and keeps ignored files.
    New-Item -ItemType Directory -Path (Join-Path $canonical '.venv') | Out-Null
    'env' | Set-Content -LiteralPath (Join-Path $canonical '.venv/marker')
    $v2 = Publish-Upstream -Content 'v2' -Message 'second'
    & git canonical sync -Root $root
    Assert-That ($LASTEXITCODE -eq 0) 'git canonical sync failed.'
    Assert-That ((Get-Head) -eq $v2) 'Sync did not advance the canonical clone to v2.'
    Assert-That ((Get-Content -LiteralPath (Join-Path $canonical 'README.md') -Raw).Trim() -eq 'v2') 'Sync did not update the working tree.'
    Assert-That (Test-Path -LiteralPath (Join-Path $canonical '.venv/marker')) 'Sync deleted an ignored file.'
    Assert-That (@(& git -C $canonical for-each-ref refs/canonical/rescued).Count -eq 0) 'A clean sync created a rescue ref.'

    # 4. Dirty checkout: snapshot tracked + untracked edits, then reset to origin.
    'edited' | Set-Content -LiteralPath (Join-Path $canonical 'README.md')
    'stray' | Set-Content -LiteralPath (Join-Path $canonical 'stray.txt')
    $v3 = Publish-Upstream -Content 'v3' -Message 'third'
    & $scriptPath sync -Root $root 3> $null
    Assert-That ((Get-Head) -eq $v3) 'Dirty sync did not reset to v3.'
    Assert-That (@(& git -C $canonical status --porcelain).Count -eq 0) 'Dirty sync left the checkout dirty.'
    Assert-That (Test-Path -LiteralPath (Join-Path $canonical '.venv/marker')) 'Dirty sync deleted an ignored file.'
    $rescued = @(& git -C $canonical for-each-ref --format='%(refname)' refs/canonical/rescued)
    Assert-That ($rescued.Count -eq 1) "Expected one rescue ref, got $($rescued.Count)."
    Assert-That ((& git -C $canonical show "$($rescued[0]):README.md").Trim() -eq 'edited') 'Rescue ref lost the tracked edit.'
    Assert-That ((& git -C $canonical show "$($rescued[0]):stray.txt").Trim() -eq 'stray') 'Rescue ref lost the untracked file.'
    Assert-That ((& git -C $canonical rev-parse "$($rescued[0])^").Trim() -eq $v2) 'Rescue commit is not parented on the old HEAD.'

    # 5. Local commit on the detached canonical HEAD: kept by ref, then reset.
    'local' | Set-Content -LiteralPath (Join-Path $canonical 'local.txt')
    & git -C $canonical add local.txt
    & git -C $canonical @identity commit --quiet -m 'local'
    $localCommit = Get-Head
    $v4 = Publish-Upstream -Content 'v4' -Message 'fourth'
    & $scriptPath sync -Root $root 3> $null
    Assert-That ((Get-Head) -eq $v4) 'Sync did not reset a local commit to v4.'
    $rescuedShas = @(& git -C $canonical for-each-ref --format='%(objectname)' refs/canonical/rescued)
    Assert-That ($rescuedShas -contains $localCommit) 'Local commit was not kept in a rescue ref.'

    # 5b. A failing fetch fails the sync and the warning carries git's stderr.
    & git -C $canonical remote set-url origin (Join-Path $tempDir 'missing')
    $syncFailed = $false
    try {
        & $scriptPath sync -Root $root -WarningVariable syncWarnings -WarningAction SilentlyContinue
    }
    catch {
        $syncFailed = $true
    }
    & git -C $canonical remote set-url origin $upstreamDir
    Assert-That $syncFailed 'Sync succeeded although fetch failed.'
    Assert-That (($syncWarnings -join ' ') -match 'does not appear to be a git repository') "Sync warning lacks git's stderr: $syncWarnings"

    # 6. list reports the clone state.
    $listed = @(& $scriptPath list -Root $root)
    Assert-That ($listed.Count -eq 1) "Expected one listed clone, got $($listed.Count)."
    $entry = $listed[0]
    Assert-That ($entry.Name -eq 'demo' -and $entry.Branch -eq 'main' -and $entry.Behind -eq 0 -and $entry.State -eq 'clean' -and $entry.Worktrees -eq 1 -and $entry.Rescued -eq 2) "Unexpected list output: $($entry | ConvertTo-Json -Compress)"

    # 7. remove refuses while agent worktrees depend on the clone, rejects traversal.
    $refused = $false
    try { & $scriptPath remove demo -Root $root } catch { $refused = $true }
    Assert-That $refused 'remove deleted a clone that still had linked worktrees.'
    Assert-That (Test-Path -LiteralPath $canonical) 'Refused remove still deleted the clone.'

    $traversalBlocked = $false
    try { & $scriptPath remove '..\escape' -Root $root } catch { $traversalBlocked = $true }
    Assert-That $traversalBlocked 'remove accepted a path traversal name.'

    & git -C $canonical worktree remove --force $agentWorktree
    & $scriptPath remove demo -Root $root
    Assert-That (-not (Test-Path -LiteralPath $canonical)) 'remove did not delete the canonical clone.'

    Write-Information 'git-canonical.ps1 add, agent worktree flow, sync (clean, dirty, local commit), list, and remove passed.' -InformationAction Continue
}
finally {
    $env:HOME = $originalHome
    $env:PATH = $originalPath
    Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
}
