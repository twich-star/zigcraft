# Cross-platform public-tree guard for Cairn.
# Runs on Windows, macOS, and Linux (PowerShell 5.1 or PowerShell 7+).
# Usage:
#   pwsh -File tools/check_public_tree.ps1
#   powershell -ExecutionPolicy Bypass -File tools/check_public_tree.ps1

$ErrorActionPreference = "Stop"

$repoRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
Push-Location $repoRoot
try {
    # Collect tracked/unignored files. Prefer git if inside a git working tree.
    $files = @()
    $gitCmd = Get-Command git -ErrorAction SilentlyContinue
    if ($gitCmd -and (Test-Path -LiteralPath (Join-Path $repoRoot ".git"))) {
        $tracked = & git ls-files --cached --others --exclude-standard 2>$null
        if ($LASTEXITCODE -eq 0 -and $tracked) {
            $files = @($tracked)
        }
    }

    if ($files.Count -eq 0) {
        $files = Get-ChildItem -Path . -Recurse -File -Force |
            Where-Object { $_.FullName -notmatch '[\\/]\.git[\\/]' -and $_.FullName -notmatch '[\\/]\.zig-cache[\\/]' -and $_.FullName -notmatch '[\\/]zig-out[\\/]' } |
            ForEach-Object { $_.FullName.Substring($repoRoot.Path.Length + 1).Replace('\', '/') }
    }

    $forbiddenExtensions = @('.jar', '.class', '.mca', '.minecraft', '.litematic', '.zip')
    $errors = New-Object System.Collections.Generic.List[string]
    $checkedCount = 0

    foreach ($rel in $files) {
        if ([string]::IsNullOrWhiteSpace($rel)) { continue }
        $relNorm = $rel.Replace('\', '/') -replace '^\./', ''
        $full = Join-Path $repoRoot $relNorm
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }
        $checkedCount++

        $ext = [System.IO.Path]::GetExtension($relNorm).ToLowerInvariant()
        if ($forbiddenExtensions -contains $ext) {
            $errors.Add("Forbidden binary/world extension: $relNorm")
            continue
        }

        if ($relNorm -match '(^|/)assets/minecraft/' -or $relNorm -match '(^|/)(prepared|local-assets|\.cairn-data)(/|$)') {
            $errors.Add("Forbidden local-asset / prepared directory path: $relNorm")
            continue
        }

        # Decompiled Java source check
        if ($ext -eq '.java') {
            $errors.Add("Java source file found (not allowed in clean-room Zig repository): $relNorm")
            continue
        }

        # Large binary file check (> 2 MiB) — documentation text/images in docs/media are exempt up to 5 MiB
        $size = (Get-Item -LiteralPath $full).Length
        if ($size -gt 2MB -and $relNorm -notmatch '^docs/media/') {
            $errors.Add("Suspiciously large file ($([math]::Round($size / 1MB, 2)) MiB): $relNorm")
        }
    }

    if ($errors.Count -gt 0) {
        Write-Host "PUBLIC-TREE CHECK FAILED:" -ForegroundColor Red
        foreach ($e in $errors) {
            Write-Host "  - $e" -ForegroundColor Red
        }
        exit 1
    }

    Write-Host "PUBLIC-TREE CHECK PASSED ($checkedCount files checked). No Mojang binaries, jars, or extracted assets found." -ForegroundColor Green
}
finally {
    Pop-Location
}
