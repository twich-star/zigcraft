# Cross-platform public-tree guard for zigcraft.
# Runs on Windows, macOS, and Linux (PowerShell 5.1 or PowerShell 7+).
# Usage:
#   pwsh -File tools/check_public_tree.ps1
#   powershell -ExecutionPolicy Bypass -File tools/check_public_tree.ps1

$ErrorActionPreference = "Stop"

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
Push-Location $repoRoot
try {
    # Enumerate files in the working tree. Git is not required: this works on a
    # source checkout, a downloaded ZIP, and after `git init`.
    $files = Get-ChildItem -Path . -Recurse -File -Force |
        Where-Object { $_.FullName -notmatch '[\\/]\.git[\\/]' -and $_.FullName -notmatch '[\\/]\.zig-cache[\\/]' -and $_.FullName -notmatch '[\\/]zig-out[\\/]' } |
        ForEach-Object { $_.FullName.Substring($repoRoot.Length + 1).Replace('\', '/') }

    $forbiddenExtensions = @('.jar', '.class', '.mca', '.minecraft', '.litematic', '.zip', '.exe')
    $errors = New-Object System.Collections.Generic.List[string]
    $checkedCount = 0

    foreach ($rel in $files) {
        if ([string]::IsNullOrWhiteSpace($rel)) { continue }
        $relNorm = $rel -replace '^\./', ''
        $full = Join-Path $repoRoot $relNorm
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }
        $checkedCount++

        $ext = [System.IO.Path]::GetExtension($relNorm).ToLowerInvariant()
        if ($forbiddenExtensions -contains $ext) {
            $errors.Add("Forbidden binary file extension: $relNorm")
            continue
        }

        if ($relNorm -match '(^|/)assets/minecraft/' -or $relNorm -match '(^|/)(prepared|local-assets|\.zigcraft-data)(/|$)') {
            $errors.Add("Forbidden local-asset / prepared directory path: $relNorm")
            continue
        }

        # Decompiled Java source check
        if ($ext -eq '.java') {
            $errors.Add("Java source file found (not allowed in clean-room Zig repository): $relNorm")
            continue
        }

        # Large binary file check (> 2 MiB) — documentation text/images in docs/media are exempt up to 5 MiB
        $size = 0
        $item = Get-Item -LiteralPath $full -ErrorAction SilentlyContinue
        if ($null -ne $item) { $size = $item.Length }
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

    Write-Host "PUBLIC-TREE CHECK PASSED ($checkedCount files checked). No Mojang binaries, jars, or extracted assets found."
}
finally {
    Pop-Location
}
