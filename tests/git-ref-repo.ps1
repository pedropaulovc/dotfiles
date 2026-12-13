$ErrorActionPreference = 'Stop'

$repoDir = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$scriptPath = Join-Path $repoDir 'dot_local/private_bin/git-ref-repo.ps1'

$tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('git-ref-repo-test-' + [System.Guid]::NewGuid().ToString('N'))
$upstreamDir = Join-Path $tempDir 'upstream'
$refRoot = Join-Path $tempDir 'ref'
$worktreeRoot = Join-Path $tempDir 'worktrees'

New-Item -ItemType Directory -Path $upstreamDir -Force | Out-Null

try {
    & git -C $upstreamDir init -b main | Out-Null
    'v1' | Set-Content -LiteralPath (Join-Path $upstreamDir 'README.md')
    & git -C $upstreamDir add README.md
    & git -C $upstreamDir -c user.name=test -c user.email=test@example.com commit -m 'initial' | Out-Null
    $v1Sha = (& git -C $upstreamDir rev-parse --short HEAD).Trim()

    # 1. Add read-only reference
    & $scriptPath add $upstreamDir demo -RefRoot $refRoot -WorktreeRoot $worktreeRoot -SkipTask

    $barePath = Join-Path $refRoot 'demo'
    $worktreePath = Join-Path $worktreeRoot 'demo'
    if (-not (Test-Path -LiteralPath $barePath -PathType Container)) {
        throw "Bare repo was not created at $barePath"
    }
    if (Test-Path -LiteralPath (Join-Path $refRoot 'demo.git')) {
        throw 'Bare repo unexpectedly used a .git suffix.'
    }
    if (-not (Test-Path -LiteralPath (Join-Path $worktreePath 'README.md') -PathType Leaf)) {
        throw "Worktree file was not created at $worktreePath"
    }

    # 2. Verify read-only enforcement (edit, create, delete, and git ref mutation all blocked)
    $editBlocked = $false
    try {
        'mutated' | Set-Content -LiteralPath (Join-Path $worktreePath 'README.md') -ErrorAction Stop
    }
    catch {
        $editBlocked = $true
    }
    if (-not $editBlocked) {
        throw 'Editing a file in the reference worktree unexpectedly succeeded.'
    }

    $createBlocked = $false
    try {
        'new' | Set-Content -LiteralPath (Join-Path $worktreePath 'stray.txt') -ErrorAction Stop
    }
    catch {
        $createBlocked = $true
    }
    if (-not $createBlocked) {
        throw 'Creating a file in the reference worktree unexpectedly succeeded.'
    }

    & git -C $worktreePath checkout -b oops 2>$null
    if ($LASTEXITCODE -eq 0) {
        throw 'Creating a git branch in the reference worktree unexpectedly succeeded.'
    }

    # 3. Verify normal reads and git inspection work
    if ((Get-Content -LiteralPath (Join-Path $worktreePath 'README.md') -Raw).Trim() -ne 'v1') {
        throw 'Reading file content from locked reference worktree failed.'
    }
    if ((& git -C $worktreePath rev-parse --short HEAD).Trim() -ne $v1Sha) {
        throw 'Initial HEAD did not match upstream v1.'
    }

    # 4. Verify list output
    $listed = @(& $scriptPath list -RefRoot $refRoot -WorktreeRoot $worktreeRoot)
    if ($listed.Count -ne 1 -or $listed[0].Name -ne 'demo' -or $listed[0].Branch -ne 'main' -or $listed[0].Head -ne $v1Sha) {
        throw "Unexpected list output: $($listed | ConvertTo-Json -Compress)"
    }

    # 5. Advance upstream and verify sync updates HEAD and re-locks
    'v2' | Set-Content -LiteralPath (Join-Path $upstreamDir 'README.md')
    & git -C $upstreamDir add README.md
    & git -C $upstreamDir -c user.name=test -c user.email=test@example.com commit -m 'second' | Out-Null
    $v2Sha = (& git -C $upstreamDir rev-parse --short HEAD).Trim()

    & $scriptPath sync -RefRoot $refRoot -WorktreeRoot $worktreeRoot
    if ((& git -C $worktreePath rev-parse --short HEAD).Trim() -ne $v2Sha) {
        throw 'Sync did not advance worktree HEAD to upstream v2.'
    }
    if ((Get-Content -LiteralPath (Join-Path $worktreePath 'README.md') -Raw).Trim() -ne 'v2') {
        throw 'Sync did not update working tree file contents.'
    }

    $relocked = $false
    try {
        'mutated-after-sync' | Set-Content -LiteralPath (Join-Path $worktreePath 'README.md') -ErrorAction Stop
    }
    catch {
        $relocked = $true
    }
    if (-not $relocked) {
        throw 'Reference worktree was not re-locked after sync.'
    }

    # 6. Verify path traversal rejection
    $traversalBlocked = $false
    try {
        & $scriptPath remove '..\escape' -RefRoot $refRoot -WorktreeRoot $worktreeRoot
    }
    catch {
        $traversalBlocked = $true
    }
    if (-not $traversalBlocked) {
        throw 'remove accepted a path traversal name.'
    }

    # 7. Verify clean removal
    & $scriptPath remove demo -RefRoot $refRoot -WorktreeRoot $worktreeRoot
    if ((Test-Path -LiteralPath $barePath) -or (Test-Path -LiteralPath $worktreePath)) {
        throw 'remove did not delete both bare repo and worktree.'
    }

    Write-Information 'git-ref-repo.ps1 add, read-only enforcement, list, sync, and remove passed.' -InformationAction Continue
}
finally {
    foreach ($p in @((Join-Path $worktreeRoot 'demo'), (Join-Path $refRoot 'demo'))) {
        if (Test-Path -LiteralPath $p) {
            & icacls $p /grant:r "${env:USERNAME}:(OI)(CI)F" | Out-Null
        }
    }
    Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
}
