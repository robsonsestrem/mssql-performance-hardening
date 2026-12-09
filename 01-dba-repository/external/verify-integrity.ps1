<#
.SYNOPSIS
    Confere o SHA-256 dos arquivos em .cache.

.DESCRIPTION
    Usa o SHA256SUMS.txt da propria dependencia, quando declarado em
    integrity.source. Sem arquivo de sums, reporta o hash calculado sem
    falhar - o commit fixado no lock ja garante reprodutibilidade.

    ASCII puro.

.EXAMPLE
    .\verify-integrity.ps1
#>
[CmdletBinding()]
param(
    [string] $ManifestPath = (Join-Path $PSScriptRoot 'manifest.json')
)

$ErrorActionPreference = 'Stop'

$manifest  = Get-Content -LiteralPath $ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
$cacheRoot = Join-Path (Split-Path -Parent $ManifestPath) ([string]$manifest.policy.cacheDir)

$ok = 0; $bad = 0; $noref = 0; $absent = 0

foreach ($dep in $manifest.dependencies) {

    if ([string]$dep.deploy.mode -eq 'manual') { continue }

    $dir = Join-Path $cacheRoot ([string]$dep.id)
    if (-not (Test-Path -LiteralPath $dir)) {
        foreach ($a in @($dep.assets)) { if ($a) { $absent++ } }
        continue
    }

    $sums = @{}
    $sumsFile = [string]$dep.integrity.source

    if (-not [string]::IsNullOrWhiteSpace($sumsFile)) {
        $sumsPath = Join-Path $dir $sumsFile
        if (Test-Path -LiteralPath $sumsPath) {
            foreach ($line in Get-Content -LiteralPath $sumsPath) {
                if ($line -match '^\s*([0-9a-fA-F]{64})\s+\*?(.+?)\s*$') {
                    $sums[$Matches[2].Trim()] = $Matches[1].ToUpper()
                }
            }
        }
    }

    foreach ($asset in @($dep.assets)) {

        if ([string]::IsNullOrWhiteSpace([string]$asset)) { continue }
        if ($asset -eq $sumsFile) { continue }

        $file = Join-Path $dir $asset
        if (-not (Test-Path -LiteralPath $file)) {
            Write-Host "[AUSENTE] $($dep.id)/$asset" -ForegroundColor DarkGray
            $absent++
            continue
        }

        $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash

        if ($sums.Count -eq 0) {
            Write-Host "[SEM REF] $($dep.id)/$asset  $hash" -ForegroundColor Yellow
            $noref++
            continue
        }

        if (-not $sums.ContainsKey($asset)) {
            Write-Host "[SEM REF] $($dep.id)/$asset nao consta em $sumsFile" -ForegroundColor Yellow
            $noref++
            continue
        }

        if ($sums[$asset] -eq $hash) {
            Write-Host "[OK]      $($dep.id)/$asset" -ForegroundColor Green
            $ok++
        }
        else {
            Write-Host "[FALHA]   $($dep.id)/$asset" -ForegroundColor Red
            Write-Host "  esperado: $($sums[$asset])"
            Write-Host "  obtido  : $hash"
            $bad++
        }
    }
}

Write-Host ""
Write-Host "OK: $ok | Falhas: $bad | Sem referencia: $noref | Ausentes: $absent"

if ($bad -gt 0) {
    Write-Host "Checksum divergente. Nao execute o deploy." -ForegroundColor Red
    exit 1
}
