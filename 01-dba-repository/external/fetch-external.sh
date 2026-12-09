#!/usr/bin/env bash
#
# Resolve versoes e baixa dependencias externas para .cache.
#
# Requer: curl, jq
#   RHEL/SLES : sudo dnf install -y jq || sudo zypper install -y jq
#   Ubuntu    : sudo apt-get install -y jq
#
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
MANIFEST="$SCRIPT_DIR/manifest.json"
RESOLVE=0
FORCE=0

for arg in "$@"; do
  case "$arg" in
    --resolve|-r) RESOLVE=1 ;;
    --force|-f)   FORCE=1 ;;
    -h|--help)    echo "Uso: $0 [--resolve] [--force]"; exit 0 ;;
    *) echo "Argumento desconhecido: $arg" >&2; exit 2 ;;
  esac
done

command -v jq   >/dev/null || { echo "ERRO: jq nao encontrado." >&2; exit 1; }
command -v curl >/dev/null || { echo "ERRO: curl nao encontrado." >&2; exit 1; }
[[ -f "$MANIFEST" ]] || { echo "ERRO: manifesto ausente: $MANIFEST" >&2; exit 1; }

LOCK="$SCRIPT_DIR/$(jq -r '.lockFile' "$MANIFEST")"
CACHE="$SCRIPT_DIR/$(jq -r '.policy.cacheDir' "$MANIFEST")"

gh_get() {
  curl -fsSL \
    -H 'User-Agent: mssql-performance-hardening' \
    -H 'Accept: application/vnd.github+json' \
    "$1"
}

# ---------------------------------------------------------------------------
# --resolve
# ---------------------------------------------------------------------------
if [[ $RESOLVE -eq 1 ]]; then
  echo "Resolvendo versoes via API do GitHub..."

  tmp="$(mktemp)"
  echo '[]' > "$tmp"

  while IFS=$'\t' read -r id origin branch; do
    [[ -z "$id" ]] && continue

    if [[ "$origin" != https://github.com/* ]]; then
      echo "SKIP  $id - origem nao e GitHub"
      continue
    fi

    repo="${origin#https://github.com/}"
    repo="${repo%/}"

    info="$(gh_get "https://api.github.com/repos/$repo" 2>/dev/null || true)"
    if [[ -z "$info" ]]; then
      echo "ERRO  $id - falha na API"
      continue
    fi

    [[ -z "$branch" ]] && branch="$(jq -r '.default_branch' <<<"$info")"

    commit="$(gh_get "https://api.github.com/repos/$repo/commits/$branch" 2>/dev/null \
              | jq -r '.sha // empty')"
    if [[ -z "$commit" ]]; then
      echo "ERRO  $id - falha ao obter commit de $branch"
      continue
    fi

    jq --arg id "$id" --arg br "$branch" --arg sha "$commit" \
       --arg dt "$(date +%F)" \
       '. + [{id:$id, branch:$br, commit:$sha, resolvedAt:$dt}]' \
       "$tmp" > "$tmp.new" && mv "$tmp.new" "$tmp"

    echo "PIN   $id -> $branch @ ${commit:0:8}"
  done < <(jq -r '.dependencies[]
                 | select(.deploy.mode != "manual")
                 | [.id, .origin, (.branch // "")] | @tsv' "$MANIFEST")

  jq -n --slurpfile deps "$tmp" --arg dt "$(date +%F)" \
     '{lockVersion:1, resolvedAt:$dt, dependencies:$deps[0]}' > "$LOCK"

  rm -f "$tmp"
  echo "Lock gravado: $LOCK"
  echo "Proximo passo: $0"
  exit 0
fi

# ---------------------------------------------------------------------------
# download
# ---------------------------------------------------------------------------
[[ -f "$LOCK" ]] || { echo "ERRO: lock ausente. Rode $0 --resolve" >&2; exit 1; }

mkdir -p "$CACHE"

fetched=0
skipped=()

while IFS=$'\t' read -r id origin mode redistribution; do
  [[ -z "$id" ]] && continue

  if [[ "$mode" == "manual" ]]; then
    skipped+=("$id - instalacao manual")
    continue
  fi

  case "$redistribution" in
    permissive|copyleft) ;;
    *) skipped+=("$id - licenca: $redistribution"); continue ;;
  esac

  sha="$(jq -r --arg id "$id" '.dependencies[] | select(.id==$id) | .commit' "$LOCK")"
  if [[ -z "$sha" || "$sha" == "null" ]]; then
    skipped+=("$id - ausente no lock")
    continue
  fi

  mkdir -p "$CACHE/$id"

  while read -r asset; do
    [[ -z "$asset" ]] && continue
    out="$CACHE/$id/$asset"

    if [[ -f "$out" && $FORCE -eq 0 ]]; then
      echo "SKIP  $id/$asset ja existe"
      continue
    fi

    url="$origin/raw/$sha/$asset"
    if curl -fsSL -H 'User-Agent: mssql-performance-hardening' -o "$out" "$url"; then
      echo "OK    $id/$asset ($(du -h "$out" | cut -f1))"
      fetched=$((fetched + 1))
    else
      echo "ERRO  $id/$asset"
    fi
  done < <(jq -r --arg id "$id" '.dependencies[] | select(.id==$id) | .assets[]' "$MANIFEST")

done < <(jq -r '.dependencies[]
               | [.id, .origin, .deploy.mode, .license.redistribution] | @tsv' "$MANIFEST")

echo
echo "Baixados: $fetched"
echo "Cache:    $CACHE"

if [[ ${#skipped[@]} -gt 0 ]]; then
  echo "Ignorados: ${#skipped[@]}"
  printf '  %s\n' "${skipped[@]}"
  echo
  echo "Instalacao manual: ver README.md desta pasta."
fi

echo
echo "Proximo passo: $SCRIPT_DIR/verify-integrity.sh"
