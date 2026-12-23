#!/usr/bin/env bash
# Contre-test : rejoue les fichiers de test nouveaux ou modifiés de la branche sur le code de base.
# Usage : contre-test.sh [--base <ref>] [--fichiers <pathspec>]... -- <commande> [args...]
# Sorties : 0 rouge sur la base (attendu) ; 1 vert sur la base ; 2 erreur ; 3 aucun fichier de test.
set -u
erreur() { echo "contre-test : erreur : $1" >&2; exit 2; }

BASE=main; PATHSPECS=(); PERSO=0
while [ $# -gt 0 ]; do
  case $1 in
    --base) [ $# -ge 2 ] || erreur "--base sans valeur"; BASE=$2; shift 2 ;;
    --fichiers) [ $# -ge 2 ] || erreur "--fichiers sans valeur"; PERSO=1; PATHSPECS+=("$2"); shift 2 ;;
    --) shift; break ;;
    *) erreur "argument inconnu : $1" ;;
  esac
done
[ $# -gt 0 ] || erreur "commande absente après --"
command -v "$1" >/dev/null 2>&1 || erreur "commande introuvable : $1"
if [ "$PERSO" = 0 ]; then
  PATHSPECS=(':(glob)**/tests/**' ':(glob)**/test/**' ':(glob)**/__tests__/**' ':(glob)**/spec/**'
    ':(glob)**/*_test.*' ':(glob)**/test_*' ':(glob)**/*.test.*' ':(glob)**/*.spec.*')
fi

R=$(git rev-parse --show-toplevel 2>/dev/null) || erreur "hors d'un dépôt git"
H=$(git -C "$R" rev-parse HEAD 2>/dev/null) || erreur "HEAD introuvable"
B=$(git -C "$R" merge-base "$BASE" HEAD 2>/dev/null) || erreur "ref inconnue : $BASE"

FICHIERS=()
while IFS= read -r -d '' f; do FICHIERS+=("$f"); done < <(git -C "$R" diff -z --name-only --diff-filter=AMR "$B" "$H" -- "${PATHSPECS[@]}")
if [ ${#FICHIERS[@]} -eq 0 ]; then
  echo "contre-test : aucun fichier de test nouveau ou modifié"; exit 3
fi

T=$(mktemp -d "${TMPDIR:-/tmp}/contre-test.XXXXXX") || erreur "dossier temporaire impossible"
trap 'rm -rf "$T"' EXIT
trap 'exit 2' INT TERM
git clone -q --shared --no-checkout "$R" "$T/d" 2>/dev/null || erreur "clone impossible"
git -C "$T/d" checkout -q --detach "$B" 2>/dev/null || erreur "checkout de la base impossible"
git -C "$T/d" checkout -q "$H" -- "${FICHIERS[@]}" 2>/dev/null || erreur "checkout des fichiers de test impossible"

# chemin physique visé par le lien $1 (fichier : dossier parent résolu, puis nom) ; à appeler dans $(...)
resolu() {
  local c
  [ -L "$1" ] || return 1
  if [ -d "$1" ]; then cd -P "$1" 2>/dev/null && pwd -P; return; fi
  c=$(readlink "$1")
  [[ $c == /* ]] || c=$(dirname "$1")/$c
  (cd -P "$(dirname "$c")" 2>/dev/null && printf '%s/%s' "$(pwd -P)" "${c##*/}")
}
# chemin, relatif à $R, du fichier ou paquet local (hors node_modules) visé par le lien $1
cible_locale() {
  local c
  c=$(resolu "$1") || return 1
  case $c/ in "$R"/*) ;; *) return 1 ;; esac
  c=${c#"$R"}
  case $c/ in */node_modules/*) return 1 ;; esac
  printf '%s' "${c#/}"
}
# lier <source> <destination> : un paquet local suivi par git est pris dans le clone, le reste dans l'origine
lier() {
  local rel
  [ -e "$1" ] || [ -L "$1" ] || return 0
  if rel=$(cible_locale "$1") && { [ -e "$T/d/$rel" ] || git -C "$R" cat-file -e "$H:$rel" 2>/dev/null; }; then
    ln -s "$T/d/$rel" "$2"
  else
    ln -s "$1" "$2"
  fi
}
# lier_modules <chemin relatif d'un node_modules> : un seul lien vers l'origine ; s'il contient des liens de
# workspace, vrai dossier dans le clone (et pour .bin et les @portées), rempli lien par lien
lier_modules() {
  local e f n src="$R/$1" dest="$T/d/$1" local_=0
  for e in "$src"/* "$src"/@*/*; do
    cible_locale "$e" >/dev/null && { local_=1; break; }
  done
  if [ "$local_" = 0 ]; then ln -s "$src" "$dest"; return; fi
  mkdir "$dest" || erreur "dossier impossible : $1"
  for e in "$src"/* "$src"/.[!.]*; do
    n=${e##*/}
    case $n in
      .bin) mkdir "$dest/$n"
        # liens relatifs restant dans le dépôt recopiés tels quels : ils se résolvent alors dans le clone
        for f in "$e"/*; do
          if [ -L "$f" ] && [[ $(readlink "$f") != /* && $(resolu "$f") == "$R"/* ]]; then ln -s "$(readlink "$f")" "$dest/$n/${f##*/}"
          else lier "$f" "$dest/$n/${f##*/}"; fi
        done ;;
      @*) mkdir "$dest/$n"
        for f in "$e"/*; do lier "$f" "$dest/$n/${f##*/}"; done ;;
      # caches d'outils : pas de lien, sinon ils écrivent dans l'origine ; recréés au besoin dans le clone
      .cache|.vite|.vite-temp|.vitest) [ -d "$e" ] || lier "$e" "$dest/$n" ;;
      *) lier "$e" "$dest/$n" ;;
    esac
  done
}

[ -e "$R/node_modules" ] && [ ! -e "$T/d/node_modules" ] && [ ! -L "$T/d/node_modules" ] && lier_modules node_modules
[ -e "$R/.venv" ] && ln -s "$R/.venv" "$T/d/.venv"
# node_modules des workspaces npm (sous-dossiers), sans descendre dans node_modules, .git ni target
while IFS= read -r -d '' m; do
  rel=${m#./}; dest="$T/d/$rel"
  [ -d "$(dirname "$dest")" ] && [ ! -e "$dest" ] && [ ! -L "$dest" ] && lier_modules "$rel"
done < <(cd "$R" && find . -maxdepth 4 \( -name .git -o -name target \) -prune \
  -o -type d -name node_modules \( -path ./node_modules -o -print0 \) -prune 2>/dev/null)
if [ -f "$R/Cargo.toml" ] && [ -z "${CARGO_TARGET_DIR:-}" ]; then
  export CARGO_TARGET_DIR="$R/target/contre-test"
fi

echo "contre-test : base ${B:0:9} ; fichiers : ${FICHIERS[*]}"
(cd "$T/d" && "$@"); RC=$?
if [ "$RC" -ne 0 ]; then
  echo "CONTRE-TEST : rouge sur la base (code $RC)"; exit 0
fi
echo "CONTRE-TEST : vert sur la base"; exit 1
