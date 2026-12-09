#!/usr/bin/env bash
#
# Aplica as dependencias externas na base correta, em ordem.
#
# Autenticacao:
#   sem -u  -> autenticacao Windows/Kerberos (-E)
#   com -u  -> login SQL; senha lida de SQLCMDPASSWORD ou prompt, nunca de argv
#
# Requer: sqlcmd (mssql-tools18), jq
#
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
MANIFEST="$SCRIPT_DIR/manifest.json"

SERVER="${SQLCMD_SERVER:-localhost}"
USERNAME=""
TRUST=0
DRYRUN=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -S|--server)  SERVER="$2"; shift 2 ;;
    -u|--user)    USERNAME="$2"; shift 2 ;;
    -C|--trust)   TRUST=1; shift ;;
    -n|--dry-run) DRYRUN=1; shift ;;
    -h|--help)
      echo "Uso: $0 [-S servidor] [-u usuario] [-C] [-n]"
      echo "  -C  trust server certificate (certificado autoassinado)"
      echo "  -n  dry-run: mostra o plano sem executar"
      exit 0 ;;
    *) echo "Argumento desconhecido: $1" >&2; exit 2 ;;
  esac
done

command -v jq >/dev/null || { echo "ERRO: jq nao encontrado." >&2; exit 1; }

SQLCMD="${SQLCMD_BIN:-}"
if [[ -z "$SQLCMD" ]]; then
  for c in /opt/mssql-tools18/bin/sqlcmd /opt/mssql-tools/bin/sqlcmd sqlcmd; do
    if command -v "$c" >/dev/null 2>&1; then SQLCMD="$c"; break; fi
  done
fi
[[ -n "$SQLCMD" ]] || { echo "ERRO: sqlcmd nao encontrado." >&2; exit 1; }

LOCK="$SCRIPT_DIR/$(jq -r '.lockFile' "$MANIFEST")"
CACHE="$SCRIPT_DIR/$(jq -r '.policy.cacheDir' "$MANIFEST")"

[[ -f "$LOCK" ]] || { echo "ERRO: lock ausente. Rode fetch-external.sh --resolve" >&2; exit 1; }

LOG_DIR="$CACHE/logs"
mkdir -p "$LOG_DIR"
LOG_FILE="$LOG_DIR/deploy-$(date +%Y%m%d-%H%M%S).log"

log() { echo "$*" | tee -a "$LOG_FILE"; }

ARGS=(-S "$SERVER" -b -I -l 30)
if [[ -n "$USERNAME" ]]; then
  ARGS+=(-U "$USERNAME")
  if [[ -z "${SQLCMDPASSWORD:-}" ]]; then
    read -rsp "Senha para $USERNAME: " SQLCMDPASSWORD
    echo
    export SQLCMDPASSWORD
  fi
else
  ARGS+=(-E)
fi
[[ $TRUST -eq 1 ]] && ARGS+=(-C)

log "Servidor : $SERVER"
log "sqlcmd   : $SQLCMD"
log "Modo     : $([[ $DRYRUN -eq 1 ]] && echo 'dry-run' || echo 'EXECUCAO REAL')"
log "Log      : $LOG_FILE"

# ---------------------------------------------------------------------------
# Pre-flight: bases alvo
# ---------------------------------------------------------------------------
log ""
log "--- Pre-flight: bases alvo ---"

while read -r db; do
  [[ -z "$db" ]] && continue

  if [[ $DRYRUN -eq 1 ]]; then
    log "  [dry-run] verificar $db"
    continue
  fi

  if "$SQLCMD" "${ARGS[@]}" -Q \
     "IF DB_ID(N'$db') IS NULL BEGIN RAISERROR(N'Base $db ausente.',16,1); END" \
     >/dev/null 2>&1; then
    log "  [OK] $db"
  else
    log "ERRO: base '$db' nao existe em '$SERVER'. Abortando."
    exit 1
  fi
done < <(jq -r '.dependencies[]
             | select(.deploy.mode != "manual")
             | .deploy.target' "$MANIFEST" | sort -u)

# ---------------------------------------------------------------------------
# Deploy em ordem
# ---------------------------------------------------------------------------
executed=0
skipped=()

while IFS=$'\t' read -r order id db; do
  [[ -z "$id" ]] && continue

  log ""
  log "=== $id  ->  $db ==="

  sha="$(jq -r --arg id "$id" '.dependencies[] | select(.id==$id) | .commit' "$LOCK")"
  if [[ -z "$sha" || "$sha" == "null" ]]; then
    log "  [PULADO] ausente no lock"
    skipped+=("$id")
    continue
  fi

  mapfile -t assets < <(jq -r --arg id "$id" \
    '.dependencies[] | select(.id==$id) | .assets[] | select(endswith(".sql"))' "$MANIFEST")

  files=()
  missing=0
  for a in "${assets[@]}"; do
    [[ -z "$a" ]] && continue
    if [[ -f "$CACHE/$id/$a" ]]; then files+=("$CACHE/$id/$a"); else
      log "  [AUSENTE] $a"; missing=1
    fi
  done

  if [[ $missing -eq 1 || ${#files[@]} -eq 0 ]]; then
    log "  [PULADO] rode fetch-external.sh"
    skipped+=("$id")
    continue
  fi

  # Guarda: USE [ fixo
  blocked=0
  for f in "${files[@]}"; do
    if grep -qiE '^[[:space:]]*USE[[:space:]]+\[' "$f"; then
      log "  [ABORTADO] $(basename "$f") contem USE [ fixo"
      blocked=1
      break
    fi
  done
  if [[ $blocked -eq 1 ]]; then
    skipped+=("$id")
    continue
  fi

  DEPLOY_ARGS=("${ARGS[@]}" -d "$db")
  for f in "${files[@]}"; do
    log "  $(basename "$f")"
    DEPLOY_ARGS+=(-i "$f")
  done

  if [[ $DRYRUN -eq 1 ]]; then
    log "  [dry-run] $SQLCMD ${DEPLOY_ARGS[*]}"
    continue
  fi

  if "$SQLCMD" "${DEPLOY_ARGS[@]}" 2>&1 | tee -a "$LOG_FILE"; then
    log "  [OK] $id"
    executed=$((executed + 1))
  else
    log "ERRO: falha ao aplicar $id. Deploy interrompido."
    exit 1
  fi

done < <(jq -r '.dependencies[]
             | select(.deploy.mode != "manual" and .deploy.order != null)
             | [.deploy.order, .id, .deploy.target] | @tsv' "$MANIFEST" | sort -n)

# ---------------------------------------------------------------------------
# Instalacoes manuais e resumo
# ---------------------------------------------------------------------------
manual_count="$(jq -r '[.dependencies[] | select(.deploy.mode=="manual")] | length' "$MANIFEST")"
if [[ "$manual_count" -gt 0 ]]; then
  log ""
  log "--- Instalacao manual (licenca) ---"
  jq -r '.dependencies[] | select(.deploy.mode=="manual")
         | "  \(.id) -> \(.deploy.target)\n    \(.origin)"' "$MANIFEST" | tee -a "$LOG_FILE"
fi

log ""
log "--- Resumo ---"
log "Executadas : $executed"
log "Puladas    : ${#skipped[@]}"
for s in "${skipped[@]+"${skipped[@]}"}"; do log "  $s"; done
