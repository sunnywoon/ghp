$ErrorActionPreference = 'Stop'

$repo = 'sunnywoon/ghp'
$version = if ($env:GHP_VERSION) { $env:GHP_VERSION } else { 'v0.1.0' }
if ($version -cnotmatch '^v[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.-]+)?\z') {
    throw 'GHP_VERSION must be a release tag such as v0.1.0.'
}
$asset = "ghp-example-$version.zip"

$module = Read-Host 'Project name or Go module path'
$segment = '[A-Za-z0-9]([A-Za-z0-9._-]*[A-Za-z0-9])?'
if ($module -cnotmatch "^$segment(/${segment})*\z") {
    throw 'Use a name like my-app or a Go module path like github.com/you/my-app.'
}
if ($module -ceq 'github.com/sunnywoon/ghp') {
    throw 'The project module path must differ from the framework module path.'
}
$name = ($module -split '/')[-1]
$image = $name.ToLowerInvariant() -replace '[._-]+', '-'
if ($name -match '^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)') {
    throw 'This project name is reserved on Windows.'
}
$cwd = (Get-Location).Path
$parent = Read-Host "Parent directory [$cwd]"
if ([string]::IsNullOrEmpty($parent)) {
    $parent = $cwd
}
$parent = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($parent)
[void][IO.Directory]::CreateDirectory($parent)
$target = Join-Path $parent $name

function Test-EmptyTarget {
    $existing = Get-Item -LiteralPath $target -Force -ErrorAction SilentlyContinue
    if ($null -eq $existing) {
        return
    }
    if (-not $existing.PSIsContainer -or ($existing.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Target is not a regular directory: $target"
    }
    if (Get-ChildItem -LiteralPath $target -Force | Select-Object -First 1) {
        throw "Target directory is not empty: $target"
    }
}
Test-EmptyTarget

$scratch = Join-Path $parent ('.ghp-install.' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($scratch)
try {
    $archive = Join-Path $scratch $asset
    if (Get-Command gh -ErrorAction SilentlyContinue) {
        & gh release download $version --repo $repo --pattern $asset --output $archive
        if ($LASTEXITCODE -ne 0) {
            throw "Could not download $asset. Sign in with gh auth login or set GH_TOKEN/GITHUB_TOKEN with access to $repo, and check the release tag."
        }
    } else {
        $token = if ($env:GH_TOKEN) { $env:GH_TOKEN } else { $env:GITHUB_TOKEN }
        if (-not $token) {
            throw "Private release. Sign in with GitHub CLI or set GH_TOKEN/GITHUB_TOKEN with access to $repo."
        }
        $api = "https://api.github.com/repos/$repo"
        $headers = @{ Authorization = "Bearer $token"; Accept = 'application/vnd.github+json' }
        try {
            $release = Invoke-RestMethod -Uri "$api/releases/tags/$version" -Headers $headers
        } catch {
            throw "Could not read $version. Check the release tag and your token's access to $repo."
        }
        $download = $release.assets | Where-Object { $_.name -ceq $asset }
        if (-not $download) {
            throw "Release $version does not contain $asset."
        }
        $headers.Accept = 'application/octet-stream'
        try {
            Invoke-WebRequest -UseBasicParsing -Uri "$api/releases/assets/$($download.id)" -Headers $headers -OutFile $archive
        } catch {
            throw "Could not download $asset. Check your token's access to $repo."
        }
    }

    $stage = Join-Path $scratch 'project'
    Expand-Archive -LiteralPath $archive -DestinationPath $stage
    if (-not (Test-Path -LiteralPath (Join-Path $stage 'go.mod') -PathType Leaf)) {
        throw 'Archive does not contain go.mod.'
    }

    $utf8 = [Text.UTF8Encoding]::new($false)
    foreach ($file in Get-ChildItem -LiteralPath $stage -File -Force -Recurse) {
        $contents = [IO.File]::ReadAllText($file.FullName)
        $updated = $contents.Replace('github.com/sunnywoon/ghp/example', $module)
        if ($file.DirectoryName -eq $stage) {
            if ($file.Name -cin @('Dockerfile', 'README.md', 'build.sh')) {
                $updated = $updated.Replace('ghp-example', $name)
            } elseif ($file.Name -ceq 'docker-compose.yml') {
                $updated = $updated.Replace('image: ghp-example:', "image: ${image}:")
            }
        }
        if ($updated -cne $contents) {
            [IO.File]::WriteAllText($file.FullName, $updated, $utf8)
        }
    }

    Test-EmptyTarget
    if ([IO.Directory]::Exists($target)) {
        [IO.Directory]::Delete($target)
    }
    [IO.Directory]::Move($stage, $target)
    Write-Host "Created $target (module $module)."
    Write-Host 'Configure GOPRIVATE=github.com/sunnywoon/ghp and Git credentials before fetching the private Go dependency. See README.md.'
} finally {
    Remove-Item -LiteralPath $scratch -Recurse -Force
}
