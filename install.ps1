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
    $downloadUrl = "https://github.com/$repo/releases/download/$version/$asset"
    $downloaded = $false

    if (Get-Command gh -ErrorAction SilentlyContinue) {
        $previousGhPromptDisabled = $env:GH_PROMPT_DISABLED
        $hadGhPromptDisabled = Test-Path Env:GH_PROMPT_DISABLED
        $env:GH_PROMPT_DISABLED = '1'
        try {
            & gh release download $version --repo $repo --pattern $asset --output $archive
            if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $archive -PathType Leaf)) {
                $downloaded = $true
            }
        } catch {
            $downloaded = $false
        } finally {
            if ($hadGhPromptDisabled) {
                $env:GH_PROMPT_DISABLED = $previousGhPromptDisabled
            } else {
                Remove-Item Env:GH_PROMPT_DISABLED -ErrorAction SilentlyContinue
            }
        }
        if (-not $downloaded) {
            Remove-Item -LiteralPath $archive -Force -ErrorAction SilentlyContinue
            Write-Warning 'gh download failed; falling back to HTTPS download.'
        }
    }

    if (-not $downloaded) {
        try {
            Invoke-WebRequest -UseBasicParsing -Uri $downloadUrl -OutFile $archive
            if (Test-Path -LiteralPath $archive -PathType Leaf) {
                $downloaded = $true
            }
        } catch {
            Remove-Item -LiteralPath $archive -Force -ErrorAction SilentlyContinue
            $token = if ($env:GH_TOKEN) { $env:GH_TOKEN } else { $env:GITHUB_TOKEN }
            if ($token) {
                $api = "https://api.github.com/repos/$repo"
                $headers = @{ Authorization = "Bearer $token"; Accept = 'application/vnd.github+json' }
                try {
                    $release = Invoke-RestMethod -Uri "$api/releases/tags/$version" -Headers $headers
                    $download = $release.assets | Where-Object { $_.name -ceq $asset } | Select-Object -First 1
                    if ($download) {
                        $headers.Accept = 'application/octet-stream'
                        Invoke-WebRequest -UseBasicParsing -Uri "$api/releases/assets/$($download.id)" -Headers $headers -OutFile $archive
                        if (Test-Path -LiteralPath $archive -PathType Leaf) {
                            $downloaded = $true
                        }
                    }
                } catch {
                    Remove-Item -LiteralPath $archive -Force -ErrorAction SilentlyContinue
                    $downloaded = $false
                }
            }
        }
    }

    if (-not $downloaded) {
        throw "Could not download $asset from $downloadUrl. Check the release tag ($version) and your network connection (or set GH_TOKEN/GITHUB_TOKEN if rate-limited)."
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
    Write-Host "Created $target (module $module). See README.md for next steps."
} finally {
    Remove-Item -LiteralPath $scratch -Recurse -Force
}
