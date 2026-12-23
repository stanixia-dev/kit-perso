#!/usr/bin/env bash
# Lance des suites de tests en parallèle, dans la limite du budget CPU (scripts/budget-cpu.py).
# Usage : lance-suites.sh <script>…
# Sorties dans l'ordre des arguments, sans les lignes « OK », préfixées par le nom de la suite, puis un bilan.
set -u
[ "$#" -gt 0 ] || { echo "usage : lance-suites.sh <script>…" >&2; exit 2; }
BUDGET="$(dirname "$0")/../scripts/budget-cpu.py"
read -r P _ < <(python3 "$BUDGET" --taches "$#") || P=1
TMP=$(mktemp -d) && [ -d "$TMP" ] || exit 2
trap 'rm -rf "$TMP"' EXIT
SECONDS=0

i=0
for s in "$@"; do
  i=$((i + 1))
  if [ -f "$s" ]; then
    while [ "$(jobs -rp | wc -l)" -ge "$P" ]; do wait -n; done
    ( bash "$s" >"$TMP/$i.out" 2>&1; echo $? >"$TMP/$i.code" ) &
  else
    : >"$TMP/$i.out"; echo 127 >"$TMP/$i.code"
  fi
done
wait

i=0; k=0
for s in "$@"; do
  i=$((i + 1))
  nom=${s##*/}; nom=${nom#test_}; nom=${nom%.sh}; nom=${nom//_/-}
  code=$(cat "$TMP/$i.code" 2>/dev/null) || code='?'
  grep -av '^OK' "$TMP/$i.out" | sed "s/^/$nom: /"
  if [ "$code" != 0 ] || grep -aq '^ECHEC' "$TMP/$i.out"; then
    echo "ECHEC $s (code $code)"; k=$((k + 1))
  fi
done
echo "Bilan : $# suites, $k en échec, $P en parallèle, $SECONDS s"
exit $((k > 0))
