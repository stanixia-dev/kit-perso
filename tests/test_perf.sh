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

# suites
LANCE="$RACINE/tests/lance-suites.sh"
S="$TMP/suites"; mkdir -p "$S"
printf 'echo "OK    a"\n' > "$S/test_verte.sh"
printf 'echo "OK    a"\necho "ECHEC cas b"\nexit 1\n' > "$S/test_rouge_vif.sh"
printf 'exit 3\n' > "$S/test_muette.sh"
printf 'echo "ECHEC menti"\n' > "$S/test_menteuse.sh"
printf 'kill -TERM $$\n' > "$S/test_tuee.sh"
printf 'sleep 2\necho "lent"\n' > "$S/test_lente.sh"
printf 'echo "vite"\n' > "$S/test_vive.sh"
lance() { # $1 = budget, puis les scripts ; sortie dans $TMP/out
  local b=$1; shift
  KIT_PERSO_NPROC=8 KIT_PERSO_BUDGET_CPU="$b" bash "$LANCE" "$@" >"$TMP/out" 2>&1
}
sans_duree() { sed -E 's/, [0-9]+ en parallèle, [0-9]+ s$//' "$TMP/out"; }

lance 3 "$S/test_verte.sh" "$S/test_rouge_vif.sh" "$S/test_muette.sh"; rc=$?
[ "$rc" = 1 ] && [ "$(sans_duree)" = "rouge-vif: ECHEC cas b
ECHEC $S/test_rouge_vif.sh (code 1)
ECHEC $S/test_muette.sh (code 3)
Bilan : 3 suites, 2 en échec" ] && ok "suites : échecs" || ko "suites : échecs"
lance 3 "$S/test_verte.sh" "$S/test_verte.sh"; rc=$?
[ "$rc" = 0 ] && grep -qxE 'Bilan : 2 suites, 0 en échec, 2 en parallèle, [0-9]+ s' "$TMP/out" && [ "$(wc -l < "$TMP/out")" = 1 ] \
  && ok "suites : tout vert" || ko "suites : tout vert"
lance 3 "$S/test_absente.sh"; rc=$?
[ "$rc" = 1 ] && grep -qxF "ECHEC $S/test_absente.sh (code 127)" "$TMP/out" && grep -q '^Bilan : 1 suites, 1 en échec' "$TMP/out" \
  && ok "suites : absent" || ko "suites : absent"
lance 3 "$S/test_menteuse.sh"; rc=$?
[ "$rc" = 1 ] && grep -qxF 'menteuse: ECHEC menti' "$TMP/out" && grep -qxF "ECHEC $S/test_menteuse.sh (code 0)" "$TMP/out" \
  && ok "suites : code menteur" || ko "suites : code menteur"
lance 3 "$S/test_tuee.sh"; rc=$?
[ "$rc" = 1 ] && grep -qxF "ECHEC $S/test_tuee.sh (code 143)" "$TMP/out" && ok "suites : signal" || ko "suites : signal"
# parallèle : deux suites de 2 s ; l'ordre de sortie est celui des arguments, pas de fin
debut=$(date +%s%N)
lance 2 "$S/test_lente.sh" "$S/test_lente.sh"
[ $(( ($(date +%s%N) - debut) / 1000000 )) -lt 3500 ] && grep -q '^Bilan : 2 suites, 0 en échec, 2 en parallèle' "$TMP/out" \
  && ok "suites : parallèle" || ko "suites : parallèle"
lance 2 "$S/test_lente.sh" "$S/test_vive.sh"; par=$(sans_duree)
lance 1 "$S/test_lente.sh" "$S/test_vive.sh"
grep -q '1 en parallèle' "$TMP/out" && [ "$(sans_duree)" = "$par" ] && [ "$par" = "lente: lent
vive: vite
Bilan : 2 suites, 0 en échec" ] && ok "suites : séquentiel" || ko "suites : séquentiel"
KIT_PERSO_NPROC=8 bash "$LANCE" >/dev/null 2>&1; rc=$?
[ -f "$LANCE" ] && [ "$rc" = 2 ] && ok "suites : sans argument" || ko "suites : sans argument"

exit $((ECHECS > 0))
