[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)]
    [ValidateSet('add', 'sync', 'remove', 'list', 'install-task')]
    [string]$Action,

    [Parameter(Position = 1)]
    [string]$Target,

    [Parameter(Position = 2)]
    [string]$Name,

    [string]$Branch,
    [string]$Root = 'D:\src',
    [string]$TaskName = 'SyncGitCanonicalRepos',
    [int]$IntervalMinutes = 10,
    [string]$LogPath,
    [switch]$SkipTask
)

# Canonical clones: ordinary, writable, non-bare clones at <Root>\<name> whose
# HEAD is detached at origin/<branch>. Agents start sessions there and create
# linked worktrees (omp /wt, task isolation, `git worktree add`) for their work;
# the sync task keeps the checkout on the latest origin/<branch>.

$ErrorActionPreference = 'Stop'

$RefLockTimeoutMs = 10000
$LogMaxBytes = 1MB
$RescueRefPrefix = 'refs/canonical/rescued'
$RescueIdentity = @('-c', 'user.name=git-canonical', '-c', 'user.email=git-canonical@localhost')

function Resolve-RepoUrl {
    param([Parameter(Mandatory)][string]$Spec)

    if ($Spec -match '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$') {
        return "https://github.com/$Spec.git"
    }

    return $Spec
}

function Resolve-RepoName {
    param(
        [Parameter(Mandatory)][string]$RepoUrl,
        [string]$ExplicitName
    )

    $resolved = $ExplicitName
    if ([string]::IsNullOrWhiteSpace($resolved)) {
        $trimmed = $RepoUrl.TrimEnd('/', '\') -replace '\.git$', ''
        $resolved = ($trimmed -split '[/\\:]')[-1]
    }

    if ([string]::IsNullOrWhiteSpace($resolved) -or $resolved -match '(^\.{1,2}$|^[-.]|[^A-Za-z0-9._-])') {
        throw "Invalid repository name: '$resolved'"
    }

    return $resolved
}

function Resolve-RemoteTarget {
    param(
        [Parameter(Mandatory)][string]$RepoUrl,
        [string]$ExplicitBranch
    )

    $symrefLines = @(& git ls-remote --symref $RepoUrl HEAD 2>$null)
    $lsRemoteOk = $LASTEXITCODE -eq 0
    $isEmpty = $false
    if ($lsRemoteOk -and $symrefLines.Count -eq 0) {
        $headLines = @(& git ls-remote --heads $RepoUrl 2>$null)
        $isEmpty = $LASTEXITCODE -eq 0 -and $headLines.Count -eq 0
    }

    $branch = $ExplicitBranch
    if ([string]::IsNullOrWhiteSpace($branch)) {
        $branch = 'main'
        if ($lsRemoteOk) {
            foreach ($line in $symrefLines) {
                if ($line -match '^ref:\s+refs/heads/(\S+)\s+HEAD$') {
                    $branch = $Matches[1]
                    break
                }
            }
        }
    }

    return [pscustomobject]@{
        Branch  = $branch
        IsEmpty = $isEmpty
    }
}

function Invoke-Git {
    param([Parameter(Mandatory)][string[]]$Arguments)

    # Keep stderr: the scheduled sync only leaves its transcript, which does not
    # record native stderr, so put it in the exception message.
    $stdout = [System.Collections.Generic.List[string]]::new()
    $stderr = [System.Collections.Generic.List[string]]::new()
    foreach ($line in & git @Arguments 2>&1) {
        if ($line -is [System.Management.Automation.ErrorRecord]) {
            $stderr.Add($line.ToString())
            continue
        }
        $stdout.Add($line)
    }
    if ($LASTEXITCODE -ne 0) {
        throw "git $($Arguments -join ' ') failed (exit $LASTEXITCODE): $($stderr -join ' | ')"
    }

    return $stdout
}

function Get-CanonicalBranch {
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath (Join-Path $Path '.git') -PathType Container)) {
        return $null
    }

    $configured = & git -C $Path config --local --get canonical.branch 2>$null
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($configured)) {
        return $null
    }

    return $configured.Trim()
}

function Get-CanonicalRepos {
    if (-not (Test-Path -LiteralPath $Root -PathType Container)) {
        return
    }

    foreach ($dir in Get-ChildItem -LiteralPath $Root -Directory) {
        $repoBranch = Get-CanonicalBranch -Path $dir.FullName
        if ($null -eq $repoBranch) {
            continue
        }

        [pscustomobject]@{ Name = $dir.Name; Path = $dir.FullName; Branch = $repoBranch }
    }
}

function Get-NamedCanonicalRepo {
    param([Parameter(Mandatory)][string]$RepoName)

    $safeName = Resolve-RepoName -RepoUrl $RepoName -ExplicitName $RepoName
    $path = Join-Path $Root $safeName
    $repoBranch = Get-CanonicalBranch -Path $path
    if ($null -eq $repoBranch) {
        throw "No canonical clone named '$safeName' under $Root"
    }

    return [pscustomobject]@{ Name = $safeName; Path = $path; Branch = $repoBranch }
}

function Set-CanonicalConfig {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$TrackedBranch
    )

    $settings = [ordered]@{
        'canonical.branch'         = $TrackedBranch
        # Many worktrees share one ref store; wait for a lock instead of failing.
        'core.filesRefLockTimeout' = "$RefLockTimeoutMs"
        'core.packedRefsTimeout'   = "$RefLockTimeoutMs"
        # Agent commands never start background gc; the sync task runs maintenance.
        'maintenance.auto'         = 'false'
        'fetch.prune'              = 'true'
    }
    foreach ($key in $settings.Keys) {
        Invoke-Git -Arguments @('-C', $Path, 'config', '--local', $key, $settings[$key]) | Out-Null
    }

    # Claude Code nests its worktrees inside the checkout; keep them out of status.
    $excludePath = Invoke-Git -Arguments @('-C', $Path, 'rev-parse', '--path-format=absolute', '--git-path', 'info/exclude')
    New-Item -ItemType Directory -Path (Split-Path -Parent $excludePath) -Force | Out-Null
    $excludeLine = '/.claude/worktrees/'
    $existing = if (Test-Path -LiteralPath $excludePath) { @(Get-Content -LiteralPath $excludePath) } else { @() }
    if ($existing -notcontains $excludeLine) {
        Add-Content -LiteralPath $excludePath -Value $excludeLine
    }
}

function Register-SyncTask {
    $logFile = if ([string]::IsNullOrWhiteSpace($LogPath)) { Join-Path $env:LOCALAPPDATA 'git-canonical\sync.log' } else { $LogPath }
    # Task Scheduler cannot resolve a bare 'pwsh.exe' when pwsh is a Store app
    # execution alias (task result 0x80070002); register the resolved path.
    $pwshPath = (Get-Command -Name 'pwsh' -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    # -WindowStyle Hidden still flashes a console every run; a headless conhost
    # never creates a window for pwsh or the git processes it starts. conhost
    # does not pass pwsh's exit code through (LastTaskResult stays 0), so sync
    # failures surface as WARNING lines in the log.
    $argList = @(
        '--headless'
        "`"$pwshPath`""
        '-NoLogo'
        '-NoProfile'
        '-NonInteractive'
        '-File', "`"$PSCommandPath`""
        'sync'
        '-Root', "`"$Root`""
        '-LogPath', "`"$logFile`""
    ) -join ' '

    $taskAction = New-ScheduledTaskAction -Execute (Join-Path $env:SystemRoot 'System32\conhost.exe') -Argument $argList
    $taskTrigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes $IntervalMinutes)
    $taskSettings = New-ScheduledTaskSettingsSet `
        -MultipleInstances IgnoreNew `
        -StartWhenAvailable `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries

    Register-ScheduledTask -TaskName $TaskName -Action $taskAction -Trigger $taskTrigger -Settings $taskSettings -Force | Out-Null
    Write-Information "Registered scheduled task '$TaskName' (every $IntervalMinutes min, log $logFile)" -InformationAction Continue
}

function Add-CanonicalRepo {
    if ([string]::IsNullOrWhiteSpace($Target)) {
        throw 'Usage: git canonical add <owner/repo|url> [name] [-Branch <branch>]'
    }

    $repoUrl = Resolve-RepoUrl -Spec $Target
    $repoName = Resolve-RepoName -RepoUrl $repoUrl -ExplicitName $Name
    $remote = Resolve-RemoteTarget -RepoUrl $repoUrl -ExplicitBranch $Branch
    $trackedBranch = $remote.Branch
    $path = Join-Path $Root $repoName

    if (Test-Path -LiteralPath $path) {
        throw "Path already exists: $path (use git canonical sync $repoName or git canonical remove $repoName)"
    }

    New-Item -ItemType Directory -Path $Root -Force | Out-Null

    $created = $false
    try {
        if ($remote.IsEmpty) {
            Invoke-Git -Arguments @('clone', '--no-checkout', $repoUrl, $path) | Out-Null
            Set-CanonicalConfig -Path $path -TrackedBranch $trackedBranch
            Invoke-Git -Arguments @('-C', $path, 'symbolic-ref', 'HEAD', "refs/heads/$trackedBranch") | Out-Null
        }
        else {
            Invoke-Git -Arguments @('clone', '--no-checkout', '--branch', $trackedBranch, $repoUrl, $path) | Out-Null
            Set-CanonicalConfig -Path $path -TrackedBranch $trackedBranch
            Invoke-Git -Arguments @('-C', $path, 'checkout', '--quiet', '--detach', "origin/$trackedBranch") | Out-Null
            # No local branch: it would go stale; worktrees branch from origin/<branch>.
            Invoke-Git -Arguments @('-C', $path, 'branch', '--quiet', '-D', $trackedBranch) | Out-Null
        }
        $created = $true
    }
    finally {
        if (-not $created -and (Test-Path -LiteralPath $path)) {
            Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    if ($remote.IsEmpty) {
        Write-Information "Created canonical clone $path -> origin/$trackedBranch (empty repository)" -InformationAction Continue
    }
    else {
        $head = Invoke-Git -Arguments @('-C', $path, 'rev-parse', '--short', 'HEAD')
        Write-Information "Created canonical clone $path -> origin/$trackedBranch ($head)" -InformationAction Continue
    }

    if ($SkipTask -or $null -ne (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)) {
        return
    }

    Register-SyncTask
}

function Save-RescueSnapshot {
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$HeadSha,
        [Parameter(Mandatory)][bool]$IsDirty
    )

    $snapshot = $HeadSha
    if ($IsDirty) {
        # Commit tracked + untracked (non-ignored) files via a scratch index so the
        # real index, the shared refs/stash and HEAD stay untouched.
        $realIndex = Invoke-Git -Arguments @('-C', $Path, 'rev-parse', '--path-format=absolute', '--git-path', 'index')
        $scratchIndex = Join-Path ([System.IO.Path]::GetTempPath()) ('git-canonical-index-' + [System.Guid]::NewGuid().ToString('N'))
        if (Test-Path -LiteralPath $realIndex) {
            Copy-Item -LiteralPath $realIndex -Destination $scratchIndex
        }

        $env:GIT_INDEX_FILE = $scratchIndex
        try {
            Invoke-Git -Arguments @('-C', $Path, 'add', '--all') | Out-Null
            $tree = Invoke-Git -Arguments @('-C', $Path, 'write-tree')
        }
        finally {
            Remove-Item Env:\GIT_INDEX_FILE
            Remove-Item -LiteralPath $scratchIndex -Force -ErrorAction SilentlyContinue
        }

        $commitArgs = @('-C', $Path) + $RescueIdentity + @('commit-tree', $tree)
        if (-not [string]::IsNullOrWhiteSpace($HeadSha)) {
            $commitArgs += @('-p', $HeadSha)
        }
        $commitArgs += @('-m', 'git-canonical: uncommitted changes rescued before sync')
        $snapshot = Invoke-Git -Arguments $commitArgs
    }

    $ref = "$RescueRefPrefix/$(Get-Date -Format 'yyyyMMdd-HHmmss-fff')"
    Invoke-Git -Arguments @('-C', $Path, 'update-ref', '-m', 'git-canonical rescue', $ref, $snapshot) | Out-Null
    return $ref
}

function Sync-CanonicalRepo {
    param([Parameter(Mandatory)][pscustomobject]$Repo)

    $path = $Repo.Path
    $targetRef = "refs/remotes/origin/$($Repo.Branch)"

    Invoke-Git -Arguments @('-C', $path, 'fetch', '--quiet', '--prune', 'origin') | Out-Null
    Invoke-Git -Arguments @('-C', $path, 'worktree', 'prune') | Out-Null

    $targetSha = "$(& git -C $path rev-parse --verify --quiet "$targetRef^{commit}" 2>$null)".Trim()
    $hasTarget = $LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($targetSha)
    $headSha = "$(& git -C $path rev-parse --verify --quiet 'HEAD^{commit}' 2>$null)".Trim()
    $hasHead = $LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($headSha)

    if (-not $hasTarget) {
        if (-not $hasHead) {
            Write-Information "$($Repo.Name): remote origin/$($Repo.Branch) has no commits yet" -InformationAction Continue
            Invoke-Git -Arguments @('-C', $path, 'maintenance', 'run', '--auto', '--quiet') | Out-Null
            return
        }

        Invoke-Git -Arguments @('-C', $path, 'rev-parse', '--verify', "$targetRef^{commit}") | Out-Null
    }

    $isDirty = @(Invoke-Git -Arguments @('-C', $path, 'status', '--porcelain')).Count -gt 0
    if (-not $hasHead) {
        if (-not $isDirty) {
            Invoke-Git -Arguments @('-C', $path, 'checkout', '--quiet', '--detach', $targetSha) | Out-Null
            Write-Information "$($Repo.Name): advanced to origin/$($Repo.Branch) ($($targetSha.Substring(0, 9)))" -InformationAction Continue
        }
        else {
            $rescueRef = Save-RescueSnapshot -Path $path -IsDirty $true
            Invoke-Git -Arguments @('-C', $path, 'checkout', '--quiet', '--force', '--detach', $targetSha) | Out-Null
            Invoke-Git -Arguments @('-C', $path, 'clean', '--quiet', '-d', '--force') | Out-Null
            Write-Warning "$($Repo.Name): local changes in the canonical checkout saved to $rescueRef; reset to origin/$($Repo.Branch) ($($targetSha.Substring(0, 9)))"
        }

        Invoke-Git -Arguments @('-C', $path, 'maintenance', 'run', '--auto', '--quiet') | Out-Null
        return
    }

    & git -C $path symbolic-ref --quiet HEAD *> $null
    $isOnBranch = $LASTEXITCODE -eq 0
    & git -C $path merge-base --is-ancestor $headSha $targetSha
    $hasLocalCommits = $LASTEXITCODE -ne 0

    if (-not $isDirty -and -not $isOnBranch -and $headSha -eq $targetSha) {
        Write-Information "$($Repo.Name): up to date at origin/$($Repo.Branch) ($($headSha.Substring(0, 9)))" -InformationAction Continue
    }
    elseif (-not $isDirty -and -not $hasLocalCommits) {
        Invoke-Git -Arguments @('-C', $path, 'checkout', '--quiet', '--detach', $targetSha) | Out-Null
        Write-Information "$($Repo.Name): advanced to origin/$($Repo.Branch) ($($targetSha.Substring(0, 9)))" -InformationAction Continue
    }
    else {
        $rescueRef = Save-RescueSnapshot -Path $path -HeadSha $headSha -IsDirty $isDirty
        Invoke-Git -Arguments @('-C', $path, 'checkout', '--quiet', '--force', '--detach', $targetSha) | Out-Null
        # -d without -x: untracked files go (they are in the snapshot), ignored files
        # (venvs, caches, .env) stay for running processes and worktree clones.
        Invoke-Git -Arguments @('-C', $path, 'clean', '--quiet', '-d', '--force') | Out-Null
        Write-Warning "$($Repo.Name): local changes in the canonical checkout saved to $rescueRef; reset to origin/$($Repo.Branch) ($($targetSha.Substring(0, 9)))"
    }

    Invoke-Git -Arguments @('-C', $path, 'maintenance', 'run', '--auto', '--quiet') | Out-Null
}

function Sync-CanonicalRepos {
    $repoName = if (-not [string]::IsNullOrWhiteSpace($Target)) { $Target } else { $Name }
    $repos = if ([string]::IsNullOrWhiteSpace($repoName)) { @(Get-CanonicalRepos) } else { @(Get-NamedCanonicalRepo -RepoName $repoName) }

    if ($repos.Count -eq 0) {
        Write-Warning "No canonical clones found under $Root"
        return
    }

    $failures = 0
    foreach ($repo in $repos) {
        try {
            Sync-CanonicalRepo -Repo $repo
        }
        catch {
            $failures++
            Write-Warning "$($repo.Name): sync failed: $($_.Exception.Message)"
        }
    }

    if ($failures -gt 0) {
        throw "$failures of $($repos.Count) canonical clone(s) failed to sync"
    }
}

function Invoke-LoggedSync {
    if ([string]::IsNullOrWhiteSpace($LogPath)) {
        Sync-CanonicalRepos
        return
    }

    New-Item -ItemType Directory -Path (Split-Path -Parent $LogPath) -Force | Out-Null
    if ((Test-Path -LiteralPath $LogPath) -and (Get-Item -LiteralPath $LogPath).Length -gt $LogMaxBytes) {
        Move-Item -LiteralPath $LogPath -Destination "$LogPath.1" -Force
    }

    Start-Transcript -LiteralPath $LogPath -Append | Out-Null
    try {
        Sync-CanonicalRepos
    }
    finally {
        Stop-Transcript | Out-Null
    }
}

function Remove-CanonicalRepo {
    $repoName = if (-not [string]::IsNullOrWhiteSpace($Target)) { $Target } else { $Name }
    if ([string]::IsNullOrWhiteSpace($repoName)) {
        throw 'Usage: git canonical remove <name>'
    }

    $repo = Get-NamedCanonicalRepo -RepoName $repoName
    Invoke-Git -Arguments @('-C', $repo.Path, 'worktree', 'prune') | Out-Null
    $linked = @(Invoke-Git -Arguments @('-C', $repo.Path, 'worktree', 'list', '--porcelain') |
            Where-Object { $_ -like 'worktree *' } |
            Select-Object -Skip 1 |
            ForEach-Object { $_.Substring('worktree '.Length) })
    if ($linked.Count -gt 0) {
        throw "Refusing to remove $($repo.Path): $($linked.Count) linked worktree(s) store their git data in it: $($linked -join ', '). Remove them first (git worktree remove <path>)."
    }

    Remove-Item -LiteralPath $repo.Path -Recurse -Force
    Write-Information "Removed canonical clone '$($repo.Name)'" -InformationAction Continue
}

function Get-CanonicalRepoStatus {
    foreach ($repo in Get-CanonicalRepos) {
        $path = $repo.Path
        $targetRef = "origin/$($repo.Branch)"
        $isDirty = @(& git -C $path status --porcelain 2>$null).Count -gt 0
        $worktrees = @(& git -C $path worktree list --porcelain 2>$null | Where-Object { $_ -like 'worktree *' }).Count - 1
        $rescued = @(& git -C $path for-each-ref --format='%(refname)' $RescueRefPrefix 2>$null).Count

        $head = "$(& git -C $path rev-parse --short HEAD 2>$null)".Trim()
        if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($head)) {
            $head = '-'
        }
        $behindRaw = "$(& git -C $path rev-list --count "HEAD..$targetRef" 2>$null)".Trim()
        $behind = if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($behindRaw)) { [int]$behindRaw } else { '-' }

        [pscustomobject]@{
            Name      = $repo.Name
            Branch    = $repo.Branch
            Head      = $head
            Behind    = $behind
            State     = if ($isDirty) { 'dirty' } else { 'clean' }
            Worktrees = $worktrees
            Rescued   = $rescued
            Path      = $path
        }
    }
}

switch ($Action) {
    'add' { Add-CanonicalRepo }
    'sync' { Invoke-LoggedSync }
    'remove' { Remove-CanonicalRepo }
    'list' { Get-CanonicalRepoStatus }
    'install-task' { Register-SyncTask }
}
