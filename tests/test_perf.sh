#!/usr/bin/env bash
# Tests du budget CPU, des suites en parallèle, des imports et des lots parallèles. Lancer depuis n'importe où.
set -u
RACINE=$(cd "$(dirname "$0")/.." && pwd)
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR
# la suite tourne sous test_hooks.sh, qui règle un budget : chaque cas pose le sien
unset KIT_PERSO_NPROC KIT_PERSO_BUDGET_CPU KIT_PERSO_CODEURS KIT_PERSO_RAM_GIO KIT_PERSO_DISQUE_GIO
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

# import : urllib.request (40 à 55 ms) n'est chargé que pour interroger le réseau
depot() { # $1 = nom ; dépôt jetable sur main avec un commit
  local d="$TMP/$1"
  git init -q -b main "$d" && git -C "$d" -c user.name=t -c user.email=t@t commit -qm init --allow-empty && echo "$d"
}
D=$(depot ls)
rapide() { # $1 = hook, puis ses arguments ; « ls » ne doit pas importer urllib.request
  local h=$1; shift
  printf '{"tool_name":"Bash","tool_input":{"command":"ls"},"tool_response":{"stdout":""},"cwd":"%s"}' "$D" \
    | (cd "$D" && python3 -X importtime "$RACINE/hooks/$h" "$@") >/dev/null 2>"$TMP/imports"
  [ $? = 0 ] && grep -q '^import time:' "$TMP/imports" && ! grep -qE '\| +urllib\.request$' "$TMP/imports" \
    && ok "import : voie rapide $h" || ko "import : voie rapide $h"
}
rapide garde-deps.py
rapide garde-secret.py --hook pre
rapide verifie-runtime.py --hook pre
rapide verifie-manifestes.py --hook post
# la voie réseau, que les fixtures des autres suites contournent, reste utilisable (URL file://, hors réseau)
printf '{"a":1}' > "$TMP/reponse.json"
printf '[{"version":"v20.1.2","security":true}]' > "$TMP/index.json"
env -u GARDE_DEPS_FIXTURES -u KIT_PERSO_NODE_INDEX python3 - "$RACINE/hooks" "$TMP" <<'FIN' && ok "import : réseau" || ko "import : réseau"
import importlib.util, sys
hooks, tmp = sys.argv[1:]
def charge(nom):
    s = importlib.util.spec_from_file_location(nom.replace("-", "_"), f"{hooks}/{nom}.py")
    m = importlib.util.module_from_spec(s); s.loader.exec_module(m); return m
deps, runtime = charge("deps_communs"), charge("verifie-runtime")
runtime.URL = f"file://{tmp}/index.json"
assert deps.recupere("x", f"file://{tmp}/reponse.json") == {"a": 1}
assert runtime.lire_index(1, 4) == {20: (20, 1, 2)}
FIN

# plan
PLAN="$RACINE/skills/lots-paralleles/plan-lots.py"
lot() { # $1 = case (« » ou x), $2 = numéro, $3 = « // » si parallèle, $4 = ligne Fichiers
  printf -- '- [%s] L%s — objet%s\n  Fichiers : %s\n  Fait quand : ok — `true`\n' "$1" "$2" "${3:+ (parallèle)}" "$4"
}
spec() { # $1 = dépôt, stdin = contenu de la section Lots ; commite docs/specs/s.md
  mkdir -p "$1/docs/specs"
  { printf '# S\n\nStatut : en cours\n\n## Lots\n\n'; cat; } > "$1/docs/specs/s.md"
  git -C "$1" add docs && git -C "$1" -c user.name=t -c user.email=t@t commit -qm spec --allow-empty
}
plan() { # $1 = dépôt, puis variables ; stdout, stderr dans $TMP/err
  local d=$1; shift
  (cd "$d" && env KIT_PERSO_NPROC=8 KIT_PERSO_RAM_GIO=6 KIT_PERSO_DISQUE_GIO=100 "$@" python3 "$PLAN" docs/specs/s.md 2>"$TMP/err")
}
attendu() { # $1 = dépôt, $2 = lots, $3 = codeurs, $4 = jobs
  printf 'vague %s\nbase %s\ncodeurs %s\nenv KIT_PERSO_BUDGET_CPU=%s\nenv CARGO_BUILD_JOBS=%s\nenv RUST_TEST_THREADS=%s\nenv MAKEFLAGS=-j%s' \
    "$2" "$(git -C "$1" rev-parse HEAD)" "$3" "$4" "$4" "$4" "$4"
}
D=$(depot plan); D=$(cd "$D" && pwd -P)
{ lot x 1 '' '`a`'; lot ' ' 2 // '`src/b`, `docs/specs/s.md`'; lot ' ' 3 // '`src/bb` (nouveau), la spec, `docs/specs/s.md`'; lot ' ' 4 '' '`README.md`'; } | spec "$D"
[ "$(plan "$D")" = "$(attendu "$D" 'L2 L3' 2 3)" ] && ok "plan : vague" || ko "plan : vague"
[ "$(plan "$D" KIT_PERSO_RAM_GIO=2)" = "$(attendu "$D" 'L2 L3' 1 7)" ] && ok "plan : RAM" || ko "plan : RAM"
[ "$(plan "$D" KIT_PERSO_CODEURS=1)" = "$(attendu "$D" 'L2 L3' 1 7)" ] && ok "plan : surcharge" || ko "plan : surcharge"
{ lot x 1 // '`a`'; lot ' ' 2 // '`b`'; lot x 3 // '`c`'; lot ' ' 4 // '`d`'; lot ' ' 5 // '`e`'; lot ' ' 6 '' '`f`'; } | spec "$D"
[ "$(plan "$D" KIT_PERSO_RAM_GIO=16)" = "$(attendu "$D" 'L2 L4 L5' 3 2)" ] && ok "plan : cochés" || ko "plan : cochés"
{ lot ' ' 1 // '`a`'; lot ' ' 2 // '`b`'; printf '\n> Coupure PR\n\n'; lot ' ' 3 // '`c`'; lot ' ' 4 '' '`d`'; } | spec "$D"
[ "$(plan "$D")" = "$(attendu "$D" 'L1 L2' 2 3)" ] && ok "plan : coupure" || ko "plan : coupure"
{ lot x 1 '' '`a`'; lot ' ' 2 '' '`b`'; lot ' ' 3 // '`c`'; lot ' ' 4 '' '`d`'; } | spec "$D"
[ "$(plan "$D")" = "sequentiel L2" ] && ok "plan : séquentiel" || ko "plan : séquentiel"
{ lot ' ' 1 // '`a`'; printf '\n> Coupure PR\n\n'; lot ' ' 2 // '`b`'; lot ' ' 3 '' '`c`'; } | spec "$D"
[ "$(plan "$D")" = "sequentiel L1" ] && ok "plan : séquentiel vague d'un lot" || ko "plan : séquentiel vague d'un lot"
{ lot x 1 '' '`a`'; lot x 2 '' '`b`'; } | spec "$D"
[ "$(plan "$D")" = "rien" ] && ok "plan : rien" || ko "plan : rien"

# plan : config et cargo, depuis un worktree lié (la config est celle du checkout courant, target celui du principal)
{ lot ' ' 1 // '`a`'; lot ' ' 2 // '`b`'; lot ' ' 3 '' '`c`'; } | spec "$D"
W="$TMP/wt"; git -C "$D" worktree add -q --detach "$W"
printf '# réglages\n\ncodeurs 1\nenv PYTEST_ADDOPTS=-n{jobs}\nenv MAKEFLAGS=-s -j{jobs}\nenv CACHE={racine}/c\n' > "$W/.kit-perso-lots"
[ "$(plan "$W")" = "vague L1 L2
base $(git -C "$W" rev-parse HEAD)
codeurs 1
env KIT_PERSO_BUDGET_CPU=7
env CARGO_BUILD_JOBS=7
env RUST_TEST_THREADS=7
env MAKEFLAGS='-s -j7'
env PYTEST_ADDOPTS=-n7
env CACHE=$D/c" ] && ok "plan : config" || ko "plan : config"
touch "$D/Cargo.toml"; rm "$W/.kit-perso-lots"
[ "$(plan "$W")" = "$(attendu "$W" 'L1 L2' 2 3)
env CARGO_TARGET_DIR='$D/target/lot-{lot}'" ] && ok "plan : cargo" || ko "plan : cargo"

# plan : plafond disque, 4 Gio par lot quand le dossier cargo est propre au lot
disque() { plan "$W" "KIT_PERSO_DISQUE_GIO=$1" | grep '^codeurs '; }
[ "$(disque 8)" = "codeurs 2" ] && [ "$(disque 4)" = "codeurs 1" ] && ok "plan : disque" || ko "plan : disque"
[ "$(disque 0)" = "codeurs 1" ] && ok "plan : disque plein" || ko "plan : disque plein"
printf 'env CARGO_TARGET_DIR={racine}/target\n' > "$W/.kit-perso-lots"
[ "$(plan "$W" KIT_PERSO_DISQUE_GIO=0)" = "$(attendu "$W" 'L1 L2' 2 3)
env CARGO_TARGET_DIR=$D/target" ] && ok "plan : surcharge cargo" || ko "plan : surcharge cargo"
printf 'env CARGO_TARGET_DIR=%s/absent/c-{lot}\n' "$TMP" > "$W/.kit-perso-lots"
[ "$(plan "$W" KIT_PERSO_DISQUE_GIO=0)" = "$(attendu "$W" 'L1 L2' 1 7)
env CARGO_TARGET_DIR='$TMP/absent/c-{lot}'" ] && ok "plan : surcharge cargo par lot" || ko "plan : surcharge cargo par lot"
# sans la variable de test : lecture du vrai disque, depuis le premier dossier existant
plan "$W" KIT_PERSO_DISQUE_GIO= | grep -qx 'codeurs [12]' && ok "plan : disque réel" || ko "plan : disque réel"
rm "$D/Cargo.toml" "$W/.kit-perso-lots"
[ "$(plan "$W" KIT_PERSO_DISQUE_GIO=0)" = "$(attendu "$W" 'L1 L2' 2 3)" ] && ok "plan : disque sans cargo" || ko "plan : disque sans cargo"

# plan : refus
refus() { # $1 = libellé, $2 = motif attendu sur stderr, puis variables
  local nom=$1 motif=$2 sortie rc; shift 2
  sortie=$(plan "$D" "$@"); rc=$?
  [ -f "$PLAN" ] && [ "$rc" = 2 ] && [ -z "$sortie" ] && grep -qF -- "$motif" "$TMP/err" && ok "plan : refus $nom" || ko "plan : refus $nom"
}
paire() { { lot ' ' 1 // "$1"; lot ' ' 2 // "$2"; lot ' ' 3 '' '`z`'; } | spec "$D"; }
paire '`src/a.rs`' '`x`, `./src/a.rs`'; refus "même chemin" 'src/a.rs'
paire '`src/`' '`src/a.rs`'; refus "dossier parent" 'src/a.rs'
paire 'src/a.rs' '`b`'; refus "sans backticks" 'backticks'
paire '`a`, src/c.rs' '`b`'; refus "sans backticks partiel" 'backticks'
paire '`src/*.rs`' '`b`'; refus "étoile" 'src/*.rs'
{ lot ' ' 1 // '`a`'; lot ' ' 2 // '`b`'; } | spec "$D"; refus "dernier lot parallèle" 'dernier lot'
paire '`a`' '`b`'
printf 'codeurs 2\nparallele oui\n' > "$D/.kit-perso-lots"; refus "ligne inconnue" 'parallele oui'
printf 'codeurs 17\n' > "$D/.kit-perso-lots"; refus "codeurs hors bornes" 'codeurs 17'
printf 'codeurs 2\ncodeurs 2\n' > "$D/.kit-perso-lots"; refus "codeurs répété" 'codeurs 2'
printf 'env a=1\n' > "$D/.kit-perso-lots"; refus "nom de variable" 'env a=1'
rm "$D/.kit-perso-lots"
refus "KIT_PERSO_CODEURS" 'KIT_PERSO_CODEURS' KIT_PERSO_CODEURS=zero

# plan : intégration de deux branches de lot par cherry-pick
I=$(depot integration)
{ lot ' ' 1 // '`a`'; lot ' ' 2 // '`b`'; lot ' ' 3 '' '`c`'; } | spec "$I"
g() { git -C "$I" -c user.name=t -c user.email=t@t "$@"; }
g checkout -qb claude/s; base=$(g rev-parse HEAD)
for n in 1 2; do
  g checkout -qb "claude/s-L$n" "$base"
  sed -i "s/^- \[ \] L$n /- [x] L$n /" "$I/docs/specs/s.md"; echo "$n" > "$I/fichier$n"
  g add -A; g commit -qm "lot (L$n)"
done
g checkout -q claude/s
g cherry-pick "$base..claude/s-L1" >/dev/null 2>&1 && g cherry-pick "$base..claude/s-L2" >/dev/null 2>&1 \
  && [ "$(grep -c '^- \[x\] L[12] ' "$I/docs/specs/s.md")" = 2 ] && [ -f "$I/fichier1" ] && [ -f "$I/fichier2" ] \
  && ok "plan : intégration" || ko "plan : intégration"

# doc
SKILL="$RACINE/skills/lots-paralleles/SKILL.md"
grep -q 'isolation: "worktree"' "$SKILL" 2>/dev/null && grep -q 'cherry-pick --abort' "$SKILL" && grep -q 'git worktree remove' "$SKILL" \
  && grep -qF '{lot} remplacé par L<n>' "$SKILL" && grep -qF 'target/lot-L<n>' "$SKILL" \
  && grep -q '^6\. .*rm -rf.*en échec' "$SKILL" \
  && ! grep -q '^disable-model-invocation' "$SKILL" && ok "doc : skill" || ko "doc : skill"
grep -qF '`Base : <sha>`' "$RACINE/agents/codeur.md" && grep -qF '`Env : ' "$RACINE/agents/codeur.md" && grep -qF '`Lots :`' "$RACINE/agents/codeur.md" \
  && grep -qF '(parallèle)' "$RACINE/agents/specs.md" && ok "doc : agents" || ko "doc : agents"
grep -q '^## Budget CPU et lots parallèles' "$RACINE/README.md" && grep -q 'KIT_PERSO_BUDGET_CPU' "$RACINE/README.md" \
  && grep -q '\.kit-perso-lots' "$RACINE/README.md" && grep -q '6 skills' "$RACINE/README.md" \
  && grep -qF 'lot-{lot}' "$RACINE/README.md" && grep -qF 'rm -rf <racine>/target/lot-L*' "$RACINE/README.md" \
  && ok "doc : README" || ko "doc : README"
ARCHIVE="$RACINE/docs/specs/archives/perf-serveur.md"
[ ! -e "$RACINE/docs/specs/perf-serveur.md" ] && grep -qx 'Statut : livrée' "$ARCHIVE" 2>/dev/null \
  && grep -qF 'remplacé par target-par-lot (#79)' "$ARCHIVE" && ok "doc : perf-serveur" || ko "doc : perf-serveur"

exit $((ECHECS > 0))
