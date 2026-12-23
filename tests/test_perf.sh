#!/usr/bin/env bash
# Tests du budget CPU, des suites en parallèle, des imports et des lots parallèles. Lancer depuis n'importe où.
set -u
RACINE=$(cd "$(dirname "$0")/.." && pwd)
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR
# la suite tourne sous test_hooks.sh, qui règle un budget : chaque cas pose le sien
unset KIT_PERSO_NPROC KIT_PERSO_BUDGET_CPU KIT_PERSO_CODEURS KIT_PERSO_RAM_GIO
ECHECS=0
ok() { echo "OK    $1"; }
ko() { echo "ECHEC $1"; ECHECS=$((ECHECS + 1)); }
TMP=$(mktemp -d) && [ -d "$TMP" ] || exit 1
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"
export PYTHONDONTWRITEBYTECODE=1

# budget
BUDGET="$RACINE/scripts/budget-cpu.py"
budget() { # $@ = variables puis « -- » puis arguments ; stdout, stderr dans $TMP/err
  local v=()
  while [ "$1" != -- ]; do v+=("$1"); shift; done; shift
  env "${v[@]}" python3 "$BUDGET" "$@" 2>"$TMP/err"
}
[ "$(budget KIT_PERSO_NPROC=8 -- --taches 7)" = "7 1" ] && [ "$(budget KIT_PERSO_NPROC=8 -- --taches 2 --min-jobs 2)" = "2 3" ] \
  && [ ! -s "$TMP/err" ] && ok "budget : défaut" || ko "budget : défaut"
[ "$(budget KIT_PERSO_NPROC=1 -- --taches 7)" = "1 1" ] && ok "budget : mono-cœur" || ko "budget : mono-cœur"
[ "$(budget KIT_PERSO_NPROC=64 -- --taches 1)" = "1 8" ] && ok "budget : plafond" || ko "budget : plafond"
[ "$(budget KIT_PERSO_NPROC=8 -- --taches 1 --detail)" = "1 7" ] && grep -q '^nproc=8 budget=7$' "$TMP/err" \
  && ok "budget : détail" || ko "budget : détail"
[ "$(budget KIT_PERSO_NPROC=8 KIT_PERSO_BUDGET_CPU=3 -- --taches 7)" = "3 1" ] && [ ! -s "$TMP/err" ] \
  && ok "budget : surcharge" || ko "budget : surcharge"
[ "$(budget KIT_PERSO_NPROC=8 KIT_PERSO_BUDGET_CPU=20 -- --taches 1)" = "1 8" ] && grep -q 'ramené à 8' "$TMP/err" \
  && ok "budget : surcharge ramenée" || ko "budget : surcharge ramenée"
for v in abc 0 -2 1.5; do
  [ "$(budget KIT_PERSO_NPROC=8 KIT_PERSO_BUDGET_CPU="$v" -- --taches 1)" = "1 7" ] && grep -q 'budget invalide' "$TMP/err" \
    && ok "budget : invalide $v" || ko "budget : invalide $v"
done
for a in '--taches x' '--taches 0' '--taches 2 --min-jobs 0' ''; do
  # shellcheck disable=SC2086
  budget KIT_PERSO_NPROC=8 -- $a >/dev/null; rc=$?
  [ -f "$BUDGET" ] && [ "$rc" = 2 ] && ok "budget : invalide arguments « $a »" || ko "budget : invalide arguments « $a »"
done
[ "$(budget KIT_PERSO_NPROC= -- --taches 1 --detail >/dev/null; sed -n 's/^nproc=\([0-9]*\) .*/\1/p' "$TMP/err")" = "$(nproc)" ] \
  && ok "budget : nproc réel" || ko "budget : nproc réel"

exit $((ECHECS > 0))
