<#
.SYNOPSIS
    Aplica as dependencias externas na base correta, em ordem.

.DESCRIPTION
    Autenticacao:
      Sem -Username  -> autenticacao Windows (-E)
      Com -Username  -> login SQL. A senha e solicitada UMA vez e repassada
                        por SQLCMDPASSWORD, nunca por -P na linha de comando.

    Pre-flight (aborta antes de executar qualquer DDL):
      1. sqlcmd presente no PATH
      2. bases alvo existem na instancia
      3. nenhum script contem USE [outra_base]
      4. todos os .sql existem no cache

    ASCII puro. O PowerShell 5.1 le .ps1 sem BOM na code page ANSI;
    qualquer caractere multi-byte quebra o parser.

.PARAMETER WhatIf
    Mostra o plano completo sem executar nada.

.EXAMPLE
    .\deploy-external.ps1 -WhatIf

.EXAMPLE
    .\deploy-external.ps1 -Server OSIRIS-DATABASE -Username sa

.EXAMPLE
    .\deploy-external.ps1 -Server sql01 -Username sa -TrustServerCertificate
#>
[CmdletBinding()]
param(
    [string] $ManifestPath = (Join-Path $PSScriptRoot 'manifest.json'),
    [string] $Server = 'localhost',
    [string] $Username,
    [System.Security.SecureString] $Password,
    [switch] $TrustServerCertificate,
    [switch] $WhatIf
)

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

function ConvertFrom-SecureStringPlain {
    param([System.Security.SecureString] $Secure)
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
    try   { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
}

$script:LogPath = $null

function Write-Log {
    param([string] $Message, [string] $Color = 'Gray')
    Write-Host $Message -ForegroundColor $Color
    if ($script:LogPath) {
        $line = "{0}  {1}" -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message
        Add-Content -LiteralPath $script:LogPath -Value $line -Encoding UTF8
    }
}

# ---------------------------------------------------------------------------
# 1. Validacoes de ambiente
# ---------------------------------------------------------------------------

if (-not (Get-Command sqlcmd -ErrorAction SilentlyContinue)) {
    throw "sqlcmd nao encontrado no PATH. Instale mssql-tools ou use o SSMS."
}

$root      = Split-Path -Parent $ManifestPath
$manifest  = Get-Content -LiteralPath $ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
$lockPath  = Join-Path $root ([string]$manifest.lockFile)
$cacheRoot = Join-Path $root ([string]$manifest.policy.cacheDir)

if (-not (Test-Path -LiteralPath $lockPath)) {
    throw "Lock ausente: $lockPath . Rode .\fetch-external.ps1 -ResolvePins"
}

$lock = Get-Content -LiteralPath $lockPath -Raw -Encoding UTF8 | ConvertFrom-Json

$logDir = Join-Path $cacheRoot 'logs'
if (-not (Test-Path -LiteralPath $logDir)) {
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
}
$script:LogPath = Join-Path $logDir ("deploy-{0}.log" -f (Get-Date).ToString('yyyyMMdd-HHmmss'))

Write-Log "Servidor : $Server"
Write-Log "Modo     : $(if ($WhatIf) { 'WhatIf - nenhuma alteracao sera aplicada' } else { 'EXECUCAO REAL' })"
Write-Log "Auth     : $(if ($Username) { "SQL ($Username)" } else { 'Windows (-E)' })"
Write-Log "TrustCert: $([bool]$TrustServerCertificate)"
Write-Log "Log      : $script:LogPath"

# ---------------------------------------------------------------------------
# 2. Senha - solicitada uma vez, nunca por -P
# ---------------------------------------------------------------------------

$plainPassword   = $null
$previousPassword = $env:SQLCMDPASSWORD

if ($Username) {
    $secure = if ($Password) { $Password }
              else { Read-Host -Prompt "Senha para $Username" -AsSecureString }
    $plainPassword = ConvertFrom-SecureStringPlain -Secure $secure
}

$baseArgs = @('-S', $Server, '-b', '-I', '-l', '30')
if ($Username) { $baseArgs += @('-U', $Username) } else { $baseArgs += '-E' }
if ($TrustServerCertificate) { $baseArgs += '-C' }

try {

    if ($plainPassword) { $env:SQLCMDPASSWORD = $plainPassword }

    # -----------------------------------------------------------------------
    # 3. Pre-flight - bases alvo
    # -----------------------------------------------------------------------

    $targets = @($manifest.dependencies |
        Where-Object { $_.deploy.mode -ne 'manual' } |
        ForEach-Object { [string]$_.deploy.target } |
        Select-Object -Unique)

    Write-Log ""
    Write-Log "--- Pre-flight: bases alvo ---" Cyan

    foreach ($db in $targets) {
        $check = "IF DB_ID(N'$db') IS NULL BEGIN RAISERROR(N'Base $db ausente.',16,1); END"

        if ($WhatIf) {
            Write-Log "  [WhatIf] verificar existencia de $db" DarkGray
            continue
        }

        & sqlcmd @baseArgs -Q $check | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "Base '$db' nao existe em '$Server'. Crie antes de fazer o deploy."
        }
        Write-Log "  [OK] $db" Green
    }

    # -----------------------------------------------------------------------
    # 4. Plano ordenado
    # -----------------------------------------------------------------------

    $plan = $manifest.dependencies |
        Where-Object { $_.deploy.mode -ne 'manual' -and $null -ne $_.deploy.order } |
        Sort-Object { [int]$_.deploy.order }

    Write-Log ""
    Write-Log "--- Plano de deploy ---" Cyan

    $executed = 0
    $skipped  = New-Object System.Collections.ArrayList

    foreach ($dep in $plan) {

        $id = [string]$dep.id
        $db = [string]$dep.deploy.target
        $dir = Join-Path $cacheRoot $id

        Write-Log ""
        Write-Log "=== $id  ->  $db ===" Cyan

        $lockDep = $lock.dependencies | Where-Object { $_.id -eq $id } | Select-Object -First 1
        if (-not $lockDep) {
            Write-Log "  [PULADO] ausente no lock. Rode -ResolvePins" Yellow
            [void]$skipped.Add($id)
            continue
        }

        # Arquivos .sql na ordem declarada em assets
        $files   = @()
        $missing = $false

        foreach ($asset in @($dep.assets)) {
            if ([string]::IsNullOrWhiteSpace([string]$asset)) { continue }
            if ($asset -notlike '*.sql') { continue }

            $full = Join-Path $dir $asset
            if (-not (Test-Path -LiteralPath $full)) {
                Write-Log "  [AUSENTE] $asset" Yellow
                $missing = $true
                continue
            }
            $files += $full
        }

        if ($missing -or $files.Count -eq 0) {
            Write-Log "  [PULADO] rode fetch-external.ps1" Yellow
            [void]$skipped.Add($id)
            continue
        }

        # Guarda: USE [ fixo indica objeto no lugar errado
        $blocked = $false
        foreach ($f in $files) {
            $hit = Select-String -LiteralPath $f -Pattern '^\s*USE\s+\[' -List
            if ($hit) {
                Write-Log "  [ABORTADO] $([System.IO.Path]::GetFileName($f)) contem: $($hit.Line.Trim())" Red
                $blocked = $true
                break
            }
        }
        if ($blocked) {
            [void]$skipped.Add($id)
            continue
        }

        $args = $baseArgs + @('-d', $db)
        foreach ($f in $files) {
            Write-Log "  $([System.IO.Path]::GetFileName($f))"
            $args += @('-i', $f)
        }

        if ($WhatIf) {
            Write-Log "  [WhatIf] sqlcmd $($args -join ' ')" DarkGray
            continue
        }

        & sqlcmd @args
        if ($LASTEXITCODE -ne 0) {
            throw "Falha ao aplicar $id (exit $LASTEXITCODE). Deploy interrompido."
        }

        Write-Log "  [OK] $id" Green
        $executed++
    }

    # -----------------------------------------------------------------------
    # 5. Instalacoes manuais
    # -----------------------------------------------------------------------

    $manual = @($manifest.dependencies | Where-Object { $_.deploy.mode -eq 'manual' })

    if ($manual.Count -gt 0) {
        Write-Log ""
        Write-Log "--- Instalacao manual (licenca) ---" Yellow
        foreach ($dep in $manual) {
            Write-Log "  $($dep.id) -> $($dep.deploy.target)"
            Write-Log "    $($dep.origin)" DarkGray
        }
    }

    # -----------------------------------------------------------------------
    # 6. Resumo
    # -----------------------------------------------------------------------

    Write-Log ""
    Write-Log "--- Resumo ---" Cyan
    Write-Log "Executadas : $executed"
    Write-Log "Puladas    : $($skipped.Count)"
    if ($skipped.Count -gt 0) {
        foreach ($s in $skipped) { Write-Log "  $s" Yellow }
    }

    if (-not $WhatIf -and $executed -gt 0) {
        Write-Log ""
        Write-Log "Validar:"
        Write-Log "  sqlcmd -S $Server -d DBA_PerformanceHub -Q `"SELECT name FROM sys.objects WHERE name IN ('CommandExecute','CommandLog','IndexOptimize','DatabaseIntegrityCheck') ORDER BY name`""
        Write-Log "  sqlcmd -S $Server -d master -Q `"SELECT name FROM sys.objects WHERE name = 'sp_WhoIsActive'`""
    }

}
finally {
    if ($null -eq $previousPassword) {
        Remove-Item Env:\SQLCMDPASSWORD -ErrorAction SilentlyContinue
    }
    else {
        $env:SQLCMDPASSWORD = $previousPassword
    }
    $plainPassword = $null
}
