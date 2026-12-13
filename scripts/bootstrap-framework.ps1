<#
.SYNOPSIS
Check out the PS2Recomp framework revision this project builds against.

.DESCRIPTION
By default the framework submodule is checked out at the revision the root
repository pins, and the result is verified. Pass -Ref to check out a fork
branch or commit instead, for example a rebase candidate under validation:

    .\scripts\bootstrap-framework.ps1 -Ref game/dpej-rebase

The framework's patch stack is kept as branches of the fork named in
.gitmodules, on top of upstream ran-j/PS2Recomp. Which upstream pull requests
and local commits it contains is recorded in docs\ps2recomp-upstream.md.

The script refuses to run over uncommitted framework changes, or to leave
commits that are on no branch.
#>
[CmdletBinding()]
param(
    [string]$Ref
)

$ErrorActionPreference = "Stop"
$ProjectRoot = Split-Path -Parent $PSScriptRoot
$FrameworkRoot = Join-Path $ProjectRoot "PS2Recomp"
$UpstreamRepository = "https://github.com/ran-j/PS2Recomp.git"

function Invoke-Git {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Directory,

        [Parameter(ValueFromRemainingArguments = $true)]
        [string[]]$Arguments
    )

    $output = & git -C $Directory @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "git $($Arguments -join ' ') failed with exit code $LASTEXITCODE"
    }
    $output
}

function Test-GitRef([string]$Name) {
    & git -C $FrameworkRoot show-ref --verify --quiet $Name
    return $LASTEXITCODE -eq 0
}

$Pinned = Invoke-Git $ProjectRoot rev-parse "HEAD:PS2Recomp"

if (-not (Test-Path -LiteralPath (Join-Path $FrameworkRoot ".git"))) {
    Write-Host "Initializing the PS2Recomp submodule"
    Invoke-Git $ProjectRoot submodule update --init PS2Recomp | Out-Null
}

if (Invoke-Git $FrameworkRoot status --porcelain) {
    throw "PS2Recomp has uncommitted changes. Commit or stash them first."
}

# The upstream remote is for comparing the stack with ran-j/PS2Recomp.
$Remotes = @(Invoke-Git $FrameworkRoot remote)
if ($Remotes -notcontains "upstream") {
    Invoke-Git $FrameworkRoot remote add upstream $UpstreamRepository | Out-Null
}

Invoke-Git $FrameworkRoot fetch --quiet origin | Out-Null

if ($Ref) {
    if (Test-GitRef "refs/remotes/origin/$Ref") {
        $Target = Invoke-Git $FrameworkRoot rev-parse "refs/remotes/origin/$Ref^{commit}"
    }
    else {
        $Target = & git -C $FrameworkRoot rev-parse --verify --quiet "$Ref^{commit}"
        if ($LASTEXITCODE -ne 0) {
            throw "'$Ref' is neither a branch on origin nor a known commit."
        }
    }
}
else {
    $Target = $Pinned
    & git -C $FrameworkRoot cat-file -e "$Target^{commit}" 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "The pinned revision $Pinned is neither local nor on origin. Push it to the fork first."
    }
}

$Head = Invoke-Git $FrameworkRoot rev-parse HEAD
if ($Head -ne $Target) {
    # A detached HEAD with commits on no branch would be lost by switching.
    $OnBranch = Invoke-Git $FrameworkRoot for-each-ref --contains HEAD refs/heads refs/remotes
    if (-not $OnBranch) {
        throw "PS2Recomp HEAD $Head is on no branch. Create a branch for it first."
    }

    if ($Ref -and (Test-GitRef "refs/remotes/origin/$Ref")) {
        if (Test-GitRef "refs/heads/$Ref") {
            Invoke-Git $FrameworkRoot switch --quiet $Ref | Out-Null
            $Local = Invoke-Git $FrameworkRoot rev-parse HEAD
            if ($Local -ne $Target) {
                throw "Local branch $Ref ($Local) differs from origin/$Ref ($Target). Reconcile it first."
            }
        }
        else {
            Invoke-Git $FrameworkRoot switch --quiet --track "origin/$Ref" | Out-Null
        }
    }
    else {
        Invoke-Git $FrameworkRoot switch --quiet --detach $Target | Out-Null
    }
}

$Head = Invoke-Git $FrameworkRoot rev-parse HEAD
if ($Head -ne $Target) {
    throw "PS2Recomp is at $Head, expected $Target"
}

$Description = Invoke-Git $FrameworkRoot log -1 --format="%h %s" HEAD
Write-Host "PS2Recomp is at $Description"
if ($Head -eq $Pinned) {
    Write-Host "This is the revision the root repository pins."
}
else {
    Write-Warning ("This is not the pinned revision ($($Pinned.Substring(0, 7))). " +
        "Regenerate the game sources with scripts\recompile.ps1 before building, " +
        "and run .\scripts\bootstrap-framework.ps1 without -Ref to return to the pin.")
}
