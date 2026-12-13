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
    [string]$RefRoot = 'D:\src\.ref',
    [string]$WorktreeRoot = 'D:\src',
    [string]$TaskName = 'SyncGitRefRepos',
    [int]$IntervalMinutes = 10,
    [switch]$SkipTask
)

$ErrorActionPreference = 'Stop'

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
        $parts = $trimmed -split '[/\\:]'
        $resolved = $parts[-1]
    }

    if ([string]::IsNullOrWhiteSpace($resolved) -or $resolved -match '(^\.{1,2}$|^-|[^A-Za-z0-9._-])') {
        throw "Invalid repository name: '$resolved'"
    }

    return $resolved
}

function Resolve-DefaultBranch {
    param(
        [Parameter(Mandatory)][string]$RepoUrl,
        [string]$ExplicitBranch
    )

    if (-not [string]::IsNullOrWhiteSpace($ExplicitBranch)) {
        return $ExplicitBranch
    }

    $symrefLines = @(& git ls-remote --symref $RepoUrl HEAD 2>$null)
    if ($LASTEXITCODE -eq 0) {
        foreach ($line in $symrefLines) {
            if ($line -match '^ref:\s+refs/heads/([^\s]+)\s+HEAD$') {
                return $Matches[1]
            }
        }
    }

    return 'main'
}

function Set-ReadOnlyAcl {
    param([Parameter(Mandatory)][string]$Path)

    $userRule = "${env:USERNAME}:(OI)(CI)RX"
    $systemRule = 'NT AUTHORITY\SYSTEM:(OI)(CI)F'
    & icacls $Path /inheritance:r /grant:r $userRule $systemRule | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "icacls lock failed for $Path (exit $LASTEXITCODE)"
    }
}

function Set-WritableAcl {
    param([Parameter(Mandatory)][string]$Path)

    $userRule = "${env:USERNAME}:(OI)(CI)F"
    & icacls $Path /grant:r $userRule | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "icacls unlock failed for $Path (exit $LASTEXITCODE)"
    }
}

function Invoke-Git {
    param([Parameter(Mandatory)][string[]]$Arguments)

    & git @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "git $($Arguments -join ' ') failed (exit $LASTEXITCODE)"
    }
}

function Register-SyncTask {
    param(
        [Parameter(Mandatory)][string]$NameOfTask,
        [Parameter(Mandatory)][string]$ScriptPath,
        [Parameter(Mandatory)][string]$RefDir,
        [Parameter(Mandatory)][string]$WorktreeDir,
        [Parameter(Mandatory)][int]$Minutes
    )

    $argList = @(
        '-NoLogo'
        '-NoProfile'
        '-NonInteractive'
        '-WindowStyle', 'Hidden'
        '-File', "`"$ScriptPath`""
        'sync'
        '-RefRoot', "`"$RefDir`""
        '-WorktreeRoot', "`"$WorktreeDir`""
    ) -join ' '

    $taskAction = New-ScheduledTaskAction -Execute 'pwsh.exe' -Argument $argList
    $taskTrigger = New-ScheduledTaskTrigger -Once -At (Get-Date) `
        -RepetitionInterval (New-TimeSpan -Minutes $Minutes)
    $taskSettings = New-ScheduledTaskSettingsSet `
        -MultipleInstances IgnoreNew `
        -StartWhenAvailable `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries

    Register-ScheduledTask -TaskName $NameOfTask -Action $taskAction -Trigger $taskTrigger -Settings $taskSettings -Force -ErrorAction Stop | Out-Null
    Write-Information "Registered scheduled task '$NameOfTask' (every $Minutes min)" -InformationAction Continue
}

function Add-ReferenceRepo {
    if ([string]::IsNullOrWhiteSpace($Target)) {
        throw 'Usage: refclone <owner/repo|url> [name] [-Branch <branch>]'
    }

    $repoUrl = Resolve-RepoUrl -Spec $Target
    $repoName = Resolve-RepoName -RepoUrl $repoUrl -ExplicitName $Name
    $targetBranch = Resolve-DefaultBranch -RepoUrl $repoUrl -ExplicitBranch $Branch

    New-Item -ItemType Directory -Path $RefRoot -Force | Out-Null
    New-Item -ItemType Directory -Path $WorktreeRoot -Force | Out-Null

    $barePath = Join-Path $RefRoot $repoName
    $worktreePath = Join-Path $WorktreeRoot $repoName

    if (Test-Path -LiteralPath $barePath) {
        throw "Bare reference repo already exists: $barePath (use refsync $repoName or refrm $repoName)"
    }

    if (Test-Path -LiteralPath $worktreePath) {
        throw "Reference worktree already exists: $worktreePath (use refsync $repoName or refrm $repoName)"
    }

    $created = $false
    try {
        Invoke-Git -Arguments @('-c', 'core.hooksPath=NUL', 'clone', '--bare', '--single-branch', '--branch', $targetBranch, $repoUrl, $barePath)
        Invoke-Git -Arguments @('-C', $barePath, 'config', 'remote.origin.fetch', "+refs/heads/${targetBranch}:refs/remotes/origin/${targetBranch}")
        Invoke-Git -Arguments @('-C', $barePath, 'config', 'ref.branch', $targetBranch)
        Invoke-Git -Arguments @('-C', $barePath, '-c', 'core.hooksPath=NUL', 'fetch', '--prune', 'origin')
        Invoke-Git -Arguments @('-C', $barePath, 'symbolic-ref', 'HEAD', "refs/remotes/origin/$targetBranch")
        Invoke-Git -Arguments @('-C', $barePath, 'update-ref', '-d', "refs/heads/$targetBranch")
        Invoke-Git -Arguments @('-C', $barePath, '-c', 'core.hooksPath=NUL', 'worktree', 'add', '--detach', $worktreePath, "origin/$targetBranch")

        Set-ReadOnlyAcl -Path $barePath
        Set-ReadOnlyAcl -Path $worktreePath
        $created = $true
    }
    finally {
        if (-not $created) {
            if (Test-Path -LiteralPath $worktreePath) {
                Set-WritableAcl -Path $worktreePath
                Remove-Item -LiteralPath $worktreePath -Recurse -Force -ErrorAction SilentlyContinue
            }
            if (Test-Path -LiteralPath $barePath) {
                Set-WritableAcl -Path $barePath
                Remove-Item -LiteralPath $barePath -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    $head = (& git -C $worktreePath rev-parse --short HEAD).Trim()
    Write-Information "Created read-only reference $worktreePath -> origin/$targetBranch ($head)" -InformationAction Continue

    if (-not $SkipTask) {
        $existingTask = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        if ($null -eq $existingTask) {
            Register-SyncTask -NameOfTask $TaskName -ScriptPath $PSCommandPath -RefDir $RefRoot -WorktreeDir $WorktreeRoot -Minutes $IntervalMinutes
        }
    }
}

function Sync-SingleReferenceRepo {
    param(
        [Parameter(Mandatory)][string]$BarePath,
        [Parameter(Mandatory)][string]$WorktreePath
    )

    $configuredBranch = (& git -C $BarePath config --get ref.branch 2>$null)
    $targetBranch = if (-not [string]::IsNullOrWhiteSpace($Branch)) {
        $Branch
    }
    elseif (-not [string]::IsNullOrWhiteSpace($configuredBranch)) {
        $configuredBranch.Trim()
    }
    else {
        'main'
    }

    Set-WritableAcl -Path $BarePath
    if (Test-Path -LiteralPath $WorktreePath) {
        Set-WritableAcl -Path $WorktreePath
    }

    try {
        Invoke-Git -Arguments @('-C', $BarePath, '-c', 'core.hooksPath=NUL', 'fetch', '--prune', 'origin')

        $targetRef = "origin/$targetBranch"
        if (-not (Test-Path -LiteralPath $WorktreePath)) {
            Invoke-Git -Arguments @('-C', $BarePath, '-c', 'core.hooksPath=NUL', 'worktree', 'add', '--detach', $WorktreePath, $targetRef)
            $head = (& git -C $WorktreePath rev-parse --short HEAD).Trim()
            Write-Information "Recreated $WorktreePath -> $targetRef ($head)" -InformationAction Continue
            return
        }

        Invoke-Git -Arguments @('-C', $WorktreePath, '-c', 'core.hooksPath=NUL', 'checkout', '--force', '--detach', $targetRef)
        Invoke-Git -Arguments @('-C', $WorktreePath, 'clean', '-fdx')

        $head = (& git -C $WorktreePath rev-parse --short HEAD).Trim()
        Write-Information "Synced $WorktreePath -> $targetRef ($head)" -InformationAction Continue
    }
    finally {
        Set-ReadOnlyAcl -Path $BarePath
        if (Test-Path -LiteralPath $WorktreePath) {
            Set-ReadOnlyAcl -Path $WorktreePath
        }
    }
}

function Sync-ReferenceRepos {
    if (-not (Test-Path -LiteralPath $RefRoot -PathType Container)) {
        Write-Warning "Reference root does not exist: $RefRoot"
        return
    }

    $repoFilterName = if (-not [string]::IsNullOrWhiteSpace($Target)) { $Target } else { $Name }
    $bareRepos = @(Get-ChildItem -LiteralPath $RefRoot -Directory | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'HEAD') -PathType Leaf })
    if (-not [string]::IsNullOrWhiteSpace($repoFilterName)) {
        $bareRepos = @(Get-Item -LiteralPath (Join-Path $RefRoot $repoFilterName) -ErrorAction Stop)
    }

    if ($bareRepos.Count -eq 0) {
        Write-Warning "No reference repositories found under $RefRoot"
        return
    }

    foreach ($repo in $bareRepos) {
        $repoName = $repo.Name
        $worktreePath = Join-Path $WorktreeRoot $repoName
        Sync-SingleReferenceRepo -BarePath $repo.FullName -WorktreePath $worktreePath
    }
}

function Remove-ReferenceRepo {
    $repoName = if (-not [string]::IsNullOrWhiteSpace($Target)) { $Target } else { $Name }
    if ([string]::IsNullOrWhiteSpace($repoName)) {
        throw 'Usage: refrm <name>'
    }

    $safeName = Resolve-RepoName -RepoUrl $repoName -ExplicitName $repoName
    $barePath = Join-Path $RefRoot $safeName
    $worktreePath = Join-Path $WorktreeRoot $safeName

    if (-not (Test-Path -LiteralPath $barePath) -and -not (Test-Path -LiteralPath $worktreePath)) {
        throw "Reference repository '$safeName' not found under $RefRoot or $WorktreeRoot"
    }

    if (Test-Path -LiteralPath $worktreePath) {
        Set-WritableAcl -Path $worktreePath
        Remove-Item -LiteralPath $worktreePath -Recurse -Force
    }

    if (Test-Path -LiteralPath $barePath) {
        Set-WritableAcl -Path $barePath
        Remove-Item -LiteralPath $barePath -Recurse -Force
    }

    Write-Information "Removed reference repository '$safeName'" -InformationAction Continue
}

function Get-ReferenceRepos {
    if (-not (Test-Path -LiteralPath $RefRoot -PathType Container)) {
        return
    }

    $bareRepos = @(Get-ChildItem -LiteralPath $RefRoot -Directory | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'HEAD') -PathType Leaf })
    foreach ($repo in $bareRepos) {
        $repoName = $repo.Name
        $worktreePath = Join-Path $WorktreeRoot $repoName
        $trackedBranch = (& git -C $repo.FullName config --get ref.branch 2>$null)
        if ([string]::IsNullOrWhiteSpace($trackedBranch)) {
            $trackedBranch = 'main'
        }
        $head = if (Test-Path -LiteralPath $worktreePath) {
            (& git -C $worktreePath rev-parse --short HEAD 2>$null)
        }
        else {
            '(missing worktree)'
        }
        [pscustomobject]@{
            Name     = $repoName
            Branch   = $trackedBranch.Trim()
            Head     = if ($head) { $head.Trim() } else { '' }
            Worktree = $worktreePath
            Bare     = $repo.FullName
        }
    }
}

switch ($Action) {
    'add'          { Add-ReferenceRepo }
    'sync'         { Sync-ReferenceRepos }
    'remove'       { Remove-ReferenceRepo }
    'list'         { Get-ReferenceRepos }
    'install-task' { Register-SyncTask -NameOfTask $TaskName -ScriptPath $PSCommandPath -RefDir $RefRoot -WorktreeDir $WorktreeRoot -Minutes $IntervalMinutes }
}
