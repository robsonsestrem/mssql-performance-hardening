#!/usr/bin/env bash
#
# Confere SHA-256 dos arquivos em .cache contra SHA256SUMS.txt.
#
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
MANIFEST="$SCRIPT_DIR/manifest.json"

command -v jq >/dev/null || { echo "ERRO: jq nao encontrado." >&2; exit 1; }
command -v sha256sum >/dev/null || { echo "ERRO: sha256sum nao encontrado." >&2; exit 1; }

CACHE="$SCRIPT_DIR/$(jq -r '.policy.cacheDir' "$MANIFEST")"

ok=0; bad=0; noref=0; absent=0

while IFS=$'\t' read -r id mode sumsfile; do
  [[ -z "$id" ]] && continue
  [[ "$mode" == "manual" ]] && continue

  dir="$CACHE/$id"
  [[ -d "$dir" ]] || continue

  declare -A sums=()
  if [[ -n "$sumsfile" && "$sumsfile" != "null" && -f "$dir/$sumsfile" ]]; then
    while read -r hash name; do
      [[ -z "$hash" ]] && continue
      sums["${name#\*}"]="${hash^^}"
    done < <(awk '{print $1, $2}' "$dir/$sumsfile")
  fi

  while read -r asset; do
    [[ -z "$asset" ]] && continue
    [[ "$asset" == "$sumsfile" ]] && continue

    file="$dir/$asset"
    if [[ ! -f "$file" ]]; then
      echo "AUSENTE  $id/$asset"
      absent=$((absent + 1))
      continue
    fi

    got="$(sha256sum "$file" | awk '{print toupper($1)}')"

    if [[ ${#sums[@]} -eq 0 ]]; then
      echo "SEM REF  $id/$asset  $got"
      noref=$((noref + 1))
      continue
    fi

    exp="${sums[$asset]:-}"
    if [[ -z "$exp" ]]; then
      echo "SEM REF  $id/$asset nao consta em $sumsfile"
      noref=$((noref + 1))
      continue
    fi

    if [[ "$exp" == "$got" ]]; then
      echo "OK       $id/$asset"
      ok=$((ok + 1))
    else
      echo "FALHA    $id/$asset"
      echo "  esperado: $exp"
      echo "  obtido  : $got"
      bad=$((bad + 1))
    fi
  done < <(jq -r --arg id "$id" '.dependencies[] | select(.id==$id) | .assets[]' "$MANIFEST")

  unset sums
done < <(jq -r '.dependencies[]
               | [.id, .deploy.mode, (.integrity.source // "")] | @tsv' "$MANIFEST")

echo
echo "OK: $ok | Falhas: $bad | Sem referencia: $noref | Ausentes: $absent"

if [[ $bad -gt 0 ]]; then
  echo "Checksum divergente. Nao execute o deploy." >&2
  exit 1
fi
