#!/usr/bin/env bash
# Tests du suivi CI (scripts/suivi-ci.py) avec un faux gh : aucun appel réseau. Lancer depuis n'importe où.
set -u
RACINE=$(cd "$(dirname "$0")/.." && pwd)
S="$RACINE/scripts/suivi-ci.py"
ECHECS=0
ok() { echo "OK    $1"; }
ko() { echo "ECHEC $1"; ECHECS=$((ECHECS + 1)); }
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_CEILING_DIRECTORIES="$TMP"
unset KIT_PERSO_CI_PAUSE KIT_PERSO_CI_ATTENTE KIT_PERSO_CI_MAX
g() { git -c user.name=t -c user.email=t@t "$@"; }

D="$TMP/depot"; mkdir -p "$D"
g -C "$D" init -q -b main; g -C "$D" commit -q --allow-empty -m base
g -C "$D" checkout -q -b claude/sujet
SHA=$(g -C "$D" rev-parse HEAD)

# Faux gh : « run list » rejoue $FAUX/<n>.json au n-ième appel (le dernier se répète) ; <n>.err le fait échouer.
# « run view » affiche $FAUX/log. Les arguments de chaque appel sont notés dans $FAUX/appels et $FAUX/vues.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'GH'
#!/usr/bin/env bash
if [ "$2" = view ]; then echo "$*" >> "$FAUX/vues"; cat "$FAUX/log" 2>/dev/null; exit 0; fi
echo "$*" >> "$FAUX/appels"
n=$(wc -l < "$FAUX/appels")
while [ "$n" -gt 1 ] && [ ! -e "$FAUX/$n.json" ] && [ ! -e "$FAUX/$n.err" ]; do n=$((n - 1)); done
if [ -e "$FAUX/$n.err" ]; then cat "$FAUX/$n.err" >&2; exit 1; fi
cat "$FAUX/$n.json"
GH
chmod +x "$TMP/bin/gh"
export PATH="$TMP/bin:$PATH"

T0=2026-01-02T10:00:00Z
# cas : prépare un dossier de réponses neuf
cas() { FAUX=$(mktemp -d -p "$TMP"); export FAUX; : > "$FAUX/appels"; }
# run <nom> <status> <conclusion> [createdAt] [id]
run() { printf '{"name":"%s","status":"%s","conclusion":"%s","createdAt":"%s","databaseId":%s,"url":"https://exemple.invalid/%s"}' \
  "$1" "$2" "$3" "${4:-2026-01-02T10:00:05Z}" "${5:-1}" "$1"; }
runs() { local IFS=,; echo "[$*]"; }
# suivi [VAR=val...] : lance le script dans le dépôt ; code dans $CODE, sorties dans $SORTIE et $ERR
suivi() { SORTIE=$(cd "$D" && env KIT_PERSO_CI_PAUSE=0 "$@" timeout 20 python3 "$S" "$T0" 2>"$TMP/err"); CODE=$?; ERR=$(cat "$TMP/err"); }
lignes() { printf '%s\n' "$SORTIE" | wc -l; }
appels() { wc -l < "$FAUX/appels"; }
REVERIF="Revérifier : KIT_PERSO_CI_MAX=0 python3 $S $T0"

cas; runs "$(run tests completed success)" "$(run lint completed neutral)" > "$FAUX/1.json"
suivi
[ "$CODE" = 0 ] && [ "$SORTIE" = "CI verte : tests, lint" ] && ok "suivi : vert" || ko "suivi : vert ($CODE) $SORTIE $ERR"
grep -qF -- "run list --branch claude/sujet --commit $SHA --json status,conclusion,name,databaseId,createdAt,url" "$FAUX/appels" \
  && ok "suivi : vert, branche et commit courants" || ko "suivi : vert, arguments $(cat "$FAUX/appels")"

cas; runs "$(run tests completed failure '' 41)" "$(run lint completed success)" "$(run autre completed timed_out '' 42)" > "$FAUX/1.json"
for i in $(seq 1 60); do echo "log $i"; done > "$FAUX/log"
suivi
[ "$CODE" = 1 ] && grep -qF 'CI rouge : tests (failure) https://exemple.invalid/tests' <<<"$SORTIE" \
  && grep -qF 'CI rouge : autre (timed_out) https://exemple.invalid/autre' <<<"$SORTIE" \
  && ! grep -q 'CI rouge : lint' <<<"$SORTIE" && ok "suivi : rouge" || ko "suivi : rouge ($CODE) $SORTIE $ERR"
[ "$(grep -c '^log ' <<<"$SORTIE")" = 20 ] && grep -qx 'log 60' <<<"$SORTIE" && grep -qx 'log 41' <<<"$SORTIE" \
  && [ "$(cat "$FAUX/vues")" = "run view 41 --log-failed" ] && ok "suivi : rouge, 20 dernières lignes du premier run" \
  || ko "suivi : rouge, log $SORTIE"

cas; R=(); for i in $(seq 1 30); do R+=("$(run "job$i" completed failure)"); done; runs "${R[@]}" > "$FAUX/1.json"
for i in $(seq 1 60); do echo "log $i"; done > "$FAUX/log"
suivi
[ "$CODE" = 1 ] && [ "$(lignes)" -le 25 ] && grep -q 'autres runs rouges' <<<"$SORTIE" && ok "suivi : rouge, 25 lignes au plus" \
  || ko "suivi : rouge, $(lignes) lignes"

cas; runs "$(run tests completed cancelled)" > "$FAUX/1.json"
suivi
[ "$CODE" = 1 ] && grep -qF 'CI rouge : tests (cancelled) https://exemple.invalid/tests' <<<"$SORTIE" && ok "suivi : annulé" \
  || ko "suivi : annulé ($CODE) $SORTIE $ERR"

cas; runs "$(run tests in_progress '')" > "$FAUX/1.json"; runs "$(run tests completed success)" > "$FAUX/2.json"
suivi
[ "$CODE" = 0 ] && [ "$(appels)" = 2 ] && ok "suivi : en cours" || ko "suivi : en cours ($CODE, $(appels) appels) $SORTIE $ERR"

cas; runs "$(run vieux completed failure 2026-01-02T09:59:59Z)" "$(run saute completed skipped)" "$(run tests completed success "$T0")" > "$FAUX/1.json"
suivi
[ "$CODE" = 0 ] && [ "$SORTIE" = "CI verte : tests" ] && ok "suivi : avant T0 et sauté ignorés" || ko "suivi : avant T0 ($CODE) $SORTIE $ERR"

cas; echo '[]' > "$FAUX/1.json"
suivi KIT_PERSO_CI_MAX=0
[ "$CODE" = 3 ] && [ "$SORTIE" = "CI : aucun run depuis $T0"$'\n'"$REVERIF" ] && ok "suivi : aucun run" || ko "suivi : aucun run ($CODE) $SORTIE $ERR"

cas; runs "$(run tests queued '')" "$(run lint completed success)" > "$FAUX/1.json"
suivi KIT_PERSO_CI_ATTENTE=0
[ "$CODE" = 4 ] && [ "$SORTIE" = "CI : runner occupé ou hors ligne"$'\n'"$REVERIF" ] && ok "suivi : file" || ko "suivi : file ($CODE) $SORTIE $ERR"

cas; runs "$(run tests in_progress '')" "$(run lint queued '')" > "$FAUX/1.json"
suivi KIT_PERSO_CI_ATTENTE=0 KIT_PERSO_CI_MAX=1
[ "$CODE" = 5 ] && [ "$SORTIE" = "CI : toujours en cours après 1 s"$'\n'"$REVERIF" ] && ok "suivi : plafond" || ko "suivi : plafond ($CODE) $SORTIE $ERR"

cas; runs "$(run tests completed failure)" "$(run lint in_progress '')" > "$FAUX/1.json"
suivi KIT_PERSO_CI_MAX=0
[ "$CODE" = 1 ] && grep -q '^CI rouge : tests' <<<"$SORTIE" && ok "suivi : plafond avec un run déjà rouge" || ko "suivi : plafond rouge ($CODE) $SORTIE $ERR"

for t in "" hier 2026-01-02 "2026-01-02T10:00:00+01:00" "2026-13-02T10:00:00Z"; do
  cas; SORTIE=$(cd "$D" && python3 "$S" "$t" 2>"$TMP/err"); CODE=$?
  [ "$CODE" = 2 ] && [ -z "$SORTIE" ] && grep -q usage "$TMP/err" && [ "$(appels)" = 0 ] && ok "(négatif) suivi : T0 invalide « $t »" \
    || ko "suivi : T0 invalide « $t » ($CODE)"
done
cas; SORTIE=$(cd "$D" && python3 "$S" 2>"$TMP/err"); CODE=$?
[ "$CODE" = 2 ] && grep -q usage "$TMP/err" && ok "(négatif) suivi : T0 invalide, absent" || ko "suivi : T0 absent ($CODE)"

cas; mkdir -p "$TMP/vide"; SORTIE=$(cd "$TMP/vide" && python3 "$S" "$T0" 2>"$TMP/err"); CODE=$?
[ "$CODE" = 2 ] && [ -z "$SORTIE" ] && grep -q '^suivi-ci : ' "$TMP/err" && [ "$(appels)" = 0 ] && ok "(négatif) suivi : hors dépôt" || ko "suivi : hors dépôt ($CODE)"

cas; printf 'HTTP 403 refusé\ndétail\n' > "$FAUX/1.err"
suivi KIT_PERSO_CI_MAX=0
[ "$CODE" = 2 ] && [ -z "$SORTIE" ] && [ "$ERR" = "suivi-ci : gh en échec : HTTP 403 refusé" ] && [ "$(appels)" = 3 ] \
  && ok "(négatif) suivi : gh en échec" || ko "suivi : gh en échec ($CODE, $(appels) appels) $SORTIE $ERR"

cas; echo panne > "$FAUX/1.err"; echo panne > "$FAUX/2.err"; runs "$(run tests in_progress '')" > "$FAUX/3.json"
echo panne > "$FAUX/4.err"; echo panne > "$FAUX/5.err"; runs "$(run tests completed success)" > "$FAUX/6.json"
suivi
[ "$CODE" = 0 ] && [ "$(appels)" = 6 ] && ok "suivi : gh en échec non consécutif, compteur remis à zéro" || ko "suivi : compteur ($CODE, $(appels)) $ERR"

[ "$ECHECS" = 0 ] && echo "Tous les tests passent." || echo "$ECHECS échec(s)."
exit $((ECHECS > 0))
