#!/usr/bin/env bash
# Tests hors réseau du générateur ci-projet. Lancer depuis n'importe où.
set -u
RACINE=$(cd "$(dirname "$0")/.." && pwd)
G="$RACINE/skills/ci-projet/genere-ci.py"
ECHECS=0
ok() { echo "OK    $1"; }
ko() { echo "ECHEC $1"; ECHECS=$((ECHECS + 1)); }
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
T0=$(mktemp -d) || exit 2; TMP=$(cd "$T0" && pwd -P) || exit 2
case "$TMP" in /*) ;; *) echo "TMP non absolu : $TMP" >&2; exit 2;; esac
case "$TMP/" in "$RACINE"/*|"$PWD"/) echo "TMP dans le dépôt : $TMP" >&2; exit 2;; esac
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"
g() { git -c user.name=t -c user.email=t@t "$@"; }
SHA=0123456789abcdef0123456789abcdef01234567

mkdepot() { # $1 = dossier ; manifestes suivants
  local d=$1; shift
  mkdir -p "$d"; g -C "$d" init -q -b main
  for f in "$@"; do echo "x" > "$d/$f"; done
  echo base > "$d/README"; g -C "$d" add -A; g -C "$d" commit -q -m init
}

mkdepot "$TMP/tout" Cargo.toml Cargo.lock package.json pyproject.toml
O="$TMP/o"
D="$O/kit-perso-deps.yml"; T="$O/kit-perso-tests.yml"
python3 "$G" --depot "$TMP/tout" --ref $SHA --sortie "$O" >"$TMP/stdout" 2>/dev/null
[ -f "$D" ] && grep -q "^  deps:" "$D" || ko "job deps manquant"
[ -f "$T" ] && for j in rust node python; do grep -q "^  $j:" "$T" || ko "job $j manquant"; done
grep -q "ref: $SHA" "$D" && grep -q 'repository: stanixia-dev/kit-perso' "$D" && ! grep -q '^  \(rust\|node\|python\):' "$D" && ok "deps seul dans kit-perso-deps.yml, SHA" || ko "SHA ou repository"
python3 "$G" --depot "$TMP/tout" --ref $SHA --sortie "$O" 2>/dev/null | grep -q 'Require status checks : `deps`, `resume` (' \
  && ok "checks : deps et resume" || ko "checks : deps et resume"
grep -q -- '--locked' "$T" && grep -q 'npm install' "$T" && ok "variantes lockfile" || ko "variantes lockfile"
head -1 "$D" | grep -q "^# Généré par kit-perso 3\..* kit figé à $SHA\$" && head -1 "$T" | grep -q '^# Généré par' && ok "1re ligne" || ko "1re ligne"

# propriétés de sécurité : un événement par workflow, pas de if sur l'événement
grep -q '^  pull_request_target:' "$D" && ! grep -q '^  pull_request:' "$D" && ! grep -q '^  push:' "$D" \
  && grep -q '^  pull_request:' "$T" && ! grep -q 'pull_request_target' "$T" && ! grep -q 'github.event_name' "$D" "$T" \
  && ok "un événement par workflow, sans if" || ko "événements des workflows"
for f in "$D" "$T"; do
  n_co=$(grep -c 'uses: actions/checkout@' "$f"); n_pc=$(grep -c 'persist-credentials: false' "$f")
  n_pin=$(grep -c 'uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1' "$f")
  n_uses=$(grep -c 'uses:' "$f"); n_pin_tous=$(grep -cE 'uses: [^ ]+@[0-9a-f]{40} # v' "$f")
  [ "$n_co" = "$n_pc" ] && [ "$n_co" = "$n_pin" ] && [ "$n_uses" = "$n_pin_tous" ] && ! grep -q 'secrets\.' "$f" && ! grep -q 'token:' "$f" && ! grep -E '^\s*-?\s*run:.*\$\{\{' "$f" >/dev/null \
    && ok "propriétés de sécurité de ${f##*/}" || ko "propriétés de sécurité de ${f##*/}"
  python3 -c 'import sys; sys.exit(1 if "\t" in open(sys.argv[1]).read() else 0)' "$f" && ok "pas de tabulation ${f##*/}" || ko "tabulation ${f##*/}"
done
# job node : runtime épinglé et contrôlé
sed -n '/^  node:/,/^  [a-z]*:$/p' "$T" > "$TMP/node.yml"
grep -q 'node-version-file: .nvmrc' "$TMP/node.yml" && grep -q 'check-latest: true' "$TMP/node.yml" && grep -q 'package-manager-cache: false' "$TMP/node.yml" \
  && grep -q 'npm_config_engine_strict' "$TMP/node.yml" && grep -q 'uses: actions/setup-node@949feb2413d6458794dcd2491c4babbbce0c15c1 # v7.0*' "$TMP/node.yml" \
  && grep -q 'ref: '"$SHA" "$TMP/node.yml" && grep -q 'path: .kit-perso' "$TMP/node.yml" \
  && [ "$(grep -c 'persist-credentials: false' "$TMP/node.yml")" = 2 ] \
  && ok "job node : setup-node, engine-strict, checkout du kit" || ko "contenu du job node"
l_run=$(grep -n 'run: python3 .kit-perso/hooks/verifie-runtime.py --ci && rm -rf .kit-perso$' "$TMP/node.yml" | cut -d: -f1)
l_npm=$(grep -n 'run: npm ' "$TMP/node.yml" | head -1 | cut -d: -f1)
[ -n "$l_run" ] && [ -n "$l_npm" ] && [ "$l_run" -lt "$l_npm" ] && ok "verifie-runtime avant npm" || ko "ordre verifie-runtime / npm"
! grep -qE 'uses: actions/setup-node|verifie-runtime' "$D" && ! sed -n '/^  rust:/,/^  node:/p;/^  python:/,$p' "$T" | grep -qE 'setup-node|kit-perso/hooks' \
  && ok "rust et python inchangés" || ko "rust ou python modifiés"
grep -q 'path: kit' "$D" && grep -q 'path: pr' "$D" && ok "chemins kit et pr distincts" || ko "chemins kit et pr"

grep -q 'git push origin main' "$TMP/stdout" && grep -q 'Rulesets' "$TMP/stdout" && grep -q 'relancer /kit-perso:ci-projet' "$TMP/stdout" \
  && grep -q "cp \"$D\"" "$TMP/stdout" && grep -q "cp \"$T\"" "$TMP/stdout" && grep -q 'git add .github/workflows/kit-perso-deps.yml .github/workflows/kit-perso-tests.yml' "$TMP/stdout" \
  && grep -q 'kit-perso-tests / ' "$TMP/stdout" && ok "commande imprimée" || ko "commande imprimée"

# sans tests (y compris reste d'une génération précédente) et sans manifeste
cp "$T" "$TMP/o/ancien-tests.yml"; rm -f "$T"; cp "$TMP/o/ancien-tests.yml" "$T"
python3 "$G" --depot "$TMP/tout" --ref $SHA --sans-tests --sortie "$TMP/a" >/dev/null 2>&1
mkdepot "$TMP/vide"
python3 "$G" --depot "$TMP/vide" --ref $SHA --sortie "$TMP/b" >/dev/null 2>&1
python3 "$G" --depot "$TMP/tout" --ref $SHA --sans-tests --sortie "$O" >/dev/null 2>&1
for d in "$TMP/a" "$TMP/b" "$O"; do
  grep -q '^  deps:' "$d/kit-perso-deps.yml" && [ ! -e "$d/kit-perso-tests.yml" ] || { ko "seul deps ($d)"; continue; }
done
ok "--sans-tests et sans manifeste : seul deps (reste ancien supprimé)"

# refus
refuse() { # $1 = libellé, reste = arguments ; vérifie exit 2 et rien d'écrit
  local l=$1; shift
  python3 "$G" "$@" >/dev/null 2>&1; local c=$?
  [ "$c" = 2 ] && ok "refus : $l" || ko "refus : $l (exit $c)"
}
refuse "ref invalide" --depot "$TMP/tout" --ref abc --sortie "$TMP/r1"
[ ! -e "$TMP/r1" ] && ok "rien écrit (ref invalide)" || ko "écrit malgré ref invalide"
refuse "ref majuscules" --depot "$TMP/tout" --ref "${SHA^^}" --sortie "$TMP/r1"
refuse "sortie sous .github" --depot "$TMP/tout" --ref $SHA --sortie "$TMP/x/.github/workflows"
[ ! -e "$TMP/x" ] && ok "rien écrit (.github)" || ko "écrit sous .github"
refuse "sortie dans l'arbre" --depot "$TMP/tout" --ref $SHA --sortie "$TMP/tout/kp"
[ ! -e "$TMP/tout/kp" ] && ok "rien écrit (arbre)" || ko "écrit dans l'arbre"
mkdir -p "$TMP/horsgit"
refuse "hors dépôt git" --depot "$TMP/horsgit" --ref $SHA --sortie "$TMP/r2"

# .nvmrc et .npmrc générés
python3 "$G" --depot "$TMP/tout" --ref $SHA --sortie "$TMP/n0" >"$TMP/stdout0" 2>"$TMP/err0"
[ "$(cat "$TMP/n0/.nvmrc" 2>/dev/null)" = "lts/*" ] && [ "$(cat "$TMP/n0/.npmrc" 2>/dev/null)" = "engine-strict=true" ] \
  && grep -q "cp -n \"$TMP/n0/.nvmrc\" .nvmrc" "$TMP/stdout0" && grep -q "cp -n \"$TMP/n0/.npmrc\" .npmrc" "$TMP/stdout0" \
  && grep -q 'git add .github/workflows/kit-perso-deps.yml .github/workflows/kit-perso-tests.yml .nvmrc .npmrc ' "$TMP/stdout0" \
  && ok ".nvmrc (lts/*) et .npmrc générés, cp -n, git add" || ko ".nvmrc/.npmrc par défaut"
grep -q 'engines.node' "$TMP/err0" && ok "avis sans engines.node" || ko "avis sans engines.node"
mkdepot "$TMP/eng"; echo '{"engines":{"node":">=26"}}' > "$TMP/eng/package.json"; g -C "$TMP/eng" add -A; g -C "$TMP/eng" commit -q -m e
python3 "$G" --depot "$TMP/eng" --ref $SHA --sortie "$TMP/n1" >/dev/null 2>"$TMP/err"
[ "$(cat "$TMP/n1/.nvmrc")" = 26 ] && ! grep -qv '^genere-ci : CI de tests' "$TMP/err" && ok ".nvmrc = 26 depuis engines" || ko ".nvmrc depuis engines"
echo '{"engines":{"node":"^22.12.0"}}' > "$TMP/eng/package.json"
python3 "$G" --depot "$TMP/eng" --ref $SHA --sortie "$TMP/n1" >/dev/null 2>&1
[ "$(cat "$TMP/n1/.nvmrc")" = 22 ] && ok ".nvmrc = 22 depuis ^22.12.0" || ko ".nvmrc ^22.12.0"
# .nvmrc et .npmrc existants : ni lus, ni générés, ni copiés, restes supprimés
mkdepot "$TMP/ex" package.json; echo 20 > "$TMP/ex/.nvmrc"; echo '//registre:_authToken=SECRETFACTICE' > "$TMP/ex/.npmrc"
mkdir -p "$TMP/n2"; echo old > "$TMP/n2/.nvmrc"; echo old > "$TMP/n2/.npmrc"
python3 "$G" --depot "$TMP/ex" --ref $SHA --sortie "$TMP/n2" >"$TMP/stdout2" 2>"$TMP/err2"
[ ! -e "$TMP/n2/.nvmrc" ] && [ ! -e "$TMP/n2/.npmrc" ] && ! grep -q 'nvmrc\|npmrc' "$TMP/stdout2" && grep -q 'engine-strict=true' "$TMP/err2" && ! grep -q SECRETFACTICE "$TMP/err2" "$TMP/stdout2" \
  && ok ".nvmrc/.npmrc existants : ni générés ni copiés, avis, restes supprimés" || ko ".nvmrc/.npmrc existants"
# sans package.json ou sans tests : aucun des deux
mkdepot "$TMP/py" pyproject.toml
python3 "$G" --depot "$TMP/py" --ref $SHA --sortie "$TMP/n3" >/dev/null 2>&1
python3 "$G" --depot "$TMP/tout" --ref $SHA --sans-tests --sortie "$TMP/n4" >/dev/null 2>&1
[ ! -e "$TMP/n3/.nvmrc" ] && [ ! -e "$TMP/n3/.npmrc" ] && [ ! -e "$TMP/n4/.nvmrc" ] && ok "sans job node : pas de .nvmrc ni .npmrc" || ko "fichiers sans job node"

# sortie par défaut : status propre
python3 "$G" --depot "$TMP/tout" --ref $SHA >/dev/null 2>&1
[ -f "$TMP/tout/.git/kit-perso/kit-perso-deps.yml" ] && [ -z "$(g -C "$TMP/tout" status --porcelain)" ] && ok "sortie par défaut dans .git, status propre" || ko "sortie par défaut"

# ligne run du job deps, hors réseau : kit = dépôt du kit, pr = dépôt jetable
mkdir -p "$TMP/ci"; ln -s "$RACINE" "$TMP/ci/kit"
mkdepot "$TMP/ci/pr" README2
CMD=$(grep -m1 'run: python3 kit/hooks/verifie-manifestes.py' "$D" | sed 's/.*run: //')
( cd "$TMP/ci" && BASE=$(git -C pr rev-parse HEAD) && eval "$CMD" ) >/dev/null 2>&1 \
  && ok "ligne run du job deps sort 0" || ko "ligne run du job deps"

# textes de détection de la CI (livrer, specs)
L="$RACINE/skills/livrer/SKILL.md"; S="$RACINE/agents/specs.md"
for f in "$L" "$S"; do
  n=${f#"$RACINE"/}
  grep -q 'rules/branches/main' "$f" && grep -q 'branches/main/protection' "$f" && grep -q 'HTTP 404' "$f" && grep -q 'aucune CI' "$f" \
    && grep -q 'job deps du kit' "$f" && grep -q 'checks non obligatoires' "$f" && grep -q 'illisibles' "$f" \
    && ok "détection de la CI dans $n" || ko "détection de la CI dans $n"
done
grep -q 'CI :' "$S" && ok "specs : ligne CI :" || ko "specs : ligne CI :"
grep -q 'pas de CI configurée' "$L" && grep -q 'CI configurée mais pas déclenchée' "$L" && ok "livrer : deux messages de suivi" || ko "livrer : messages de suivi"
[ "$(grep -n 'Contrôle de la CI' "$L" | cut -d: -f1)" -lt "$(grep -n 'git push -u' "$L" | cut -d: -f1)" ] && ok "livrer : détection avant le push" || ko "livrer : ordre"

# skills draft et livrer : PR draft tant que non relue, prête ensuite
Dr="$RACINE/skills/draft/SKILL.md"
[ -f "$Dr" ] && grep -q '^name: draft$' "$Dr" && ! grep -q '^disable-model-invocation' "$Dr" \
  && grep -qF '`gh pr create --draft`' "$Dr" && ! grep -qF 'gh pr ready' "$Dr" && grep -qF 'gh pr view --json number,isDraft,state' "$Dr" \
  && grep -q 'PR déjà prête' "$Dr" && grep -q 'nouvelle branche nécessaire' "$Dr" && grep -qF 'ne réessaie pas sans `--draft`' "$Dr" \
  && grep -qF 'git grep -q ready_for_review origin/main' "$Dr" && ok "draft : draft et refus" || ko "draft : draft et refus"
FILTRE='select(.createdAt >= "<T0>" and .conclusion != "skipped")'
grep -qF 'gh pr ready <n>' "$L" && grep -qF 'gh pr edit <n> --body-file' "$L" && grep -qF 'T0=$(date -u +%Y-%m-%dT%H:%M:%SZ)' "$L" \
  && [ "$(grep -oF "$FILTRE" "$L" | wc -l)" -ge 3 ] && ! grep -F 'gh run list --branch' "$L" | grep -vqF "$FILTRE" \
  && ok "livrer : gh pr ready et boucle filtrée" || ko "livrer : gh pr ready et boucle filtrée"

# concurrency : dans tests seulement (le dossier $O a été vidé du fichier tests plus haut : régénération)
python3 "$G" --depot "$TMP/tout" --ref $SHA --sortie "$O" >/dev/null 2>&1
grep -q '^concurrency:' "$T" && grep -qF 'group: kit-perso-tests-${{ github.ref }}' "$T" && grep -q 'cancel-in-progress: true' "$T" && ! grep -q 'concurrency' "$D" \
  && ok "concurrency dans tests, absente de deps" || ko "concurrency"

# cache hébergé (défaut) : actions/cache épinglé, rust et npm (avec package-lock.json seulement)
PINCACHE='uses: actions/cache@[0-9a-f]{40} # v[0-9]'
sed -n '/^  rust:/,/^  node:/p' "$T" > "$TMP/rust.yml"
grep -qE "$PINCACHE" "$TMP/rust.yml" && grep -q '~/.cargo/registry/index' "$TMP/rust.yml" && grep -q '~/.cargo/git/db' "$TMP/rust.yml" && grep -q '^ *target$' "$TMP/rust.yml" \
  && grep -qF "key: cargo-\${{ runner.os }}-\${{ hashFiles('Cargo.lock') }}" "$TMP/rust.yml" && ! grep -q CARGO_TARGET_DIR "$TMP/rust.yml" \
  && [ "$(grep -n 'actions/cache' "$TMP/rust.yml" | head -1 | cut -d: -f1)" -lt "$(grep -n 'rustup' "$TMP/rust.yml" | head -1 | cut -d: -f1)" ] \
  && ! grep -qE 'actions/cache' "$TMP/node.yml" && grep -q 'runs-on: ubuntu-24.04' "$T" \
  && ok "cache hébergé : rust (npm absent sans package-lock.json)" || ko "cache hébergé rust"
mkdepot "$TMP/npm" package.json package-lock.json
python3 "$G" --depot "$TMP/npm" --ref $SHA --sortie "$TMP/on" >/dev/null 2>&1
sed -n '/^  node:/,$p' "$TMP/on/kit-perso-tests.yml" > "$TMP/npmjob.yml"
l_c=$(grep -n 'actions/cache' "$TMP/npmjob.yml" | head -1 | cut -d: -f1); l_v=$(grep -n 'verifie-runtime' "$TMP/npmjob.yml" | head -1 | cut -d: -f1); l_i=$(grep -n 'run: npm ci' "$TMP/npmjob.yml" | cut -d: -f1)
grep -qE "$PINCACHE" "$TMP/npmjob.yml" && grep -q 'path: ~/.npm' "$TMP/npmjob.yml" && grep -qF "key: npm-\${{ runner.os }}-\${{ hashFiles('package-lock.json') }}" "$TMP/npmjob.yml" \
  && grep -q 'package-manager-cache: false' "$TMP/npmjob.yml" && [ -n "$l_c" ] && [ "$l_c" -gt "$l_v" ] && [ "$l_c" -lt "$l_i" ] \
  && ok "cache hébergé : npm avec package-lock.json" || ko "cache hébergé npm"

# .kit-perso-ci : runs-on auto-hébergé, répertoire persistant
mkdepot "$TMP/cfg" Cargo.toml Cargo.lock package.json
printf '# commentaire\n\nruns-on self-hosted linux x64 homelab\n' > "$TMP/cfg/.kit-perso-ci"
python3 "$G" --depot "$TMP/cfg" --ref $SHA --sortie "$TMP/oc" >/dev/null 2>"$TMP/errc"
TC="$TMP/oc/kit-perso-tests.yml"
[ "$(grep -c '^    runs-on: \[self-hosted, linux, x64, homelab\]$' "$TC")" = 3 ] && ! grep -q 'actions/cache' "$TC" \
  && [ "$(grep -c 'CARGO_TARGET_DIR=$(dirname "$GITHUB_WORKSPACE")/kit-perso-target' "$TC")" = 1 ] \
  && sed -n '/^  rust:/,/^  node:/p' "$TC" | awk '/actions\/checkout/{c=NR} /CARGO_TARGET_DIR/{t=NR} /rustup/{r=NR} END{exit !(c && t>c && r>t)}' \
  && grep -q 'répertoire persistant' "$TMP/errc" && ok "runs-on auto-hébergé, répertoire persistant" || ko "runs-on auto-hébergé"
printf 'runs-on ubuntu-latest\n' > "$TMP/cfg/.kit-perso-ci"
python3 "$G" --depot "$TMP/cfg" --ref $SHA --sortie "$TMP/od" >/dev/null 2>"$TMP/errd"
grep -q '^    runs-on: ubuntu-latest$' "$TMP/od/kit-perso-tests.yml" && grep -q 'actions/cache' "$TMP/od/kit-perso-tests.yml" && ok "runs-on d'un seul label, cache hébergé" || ko "runs-on un label"

# deps suit runs-on (L5)
rm -f "$TMP/cfg/.kit-perso-ci"
python3 "$G" --depot "$TMP/cfg" --ref $SHA --sortie "$TMP/odd" >/dev/null 2>&1
DD="$TMP/oc/kit-perso-deps.yml"
[ "$(diff "$TMP/odd/kit-perso-deps.yml" "$DD" | grep -c '^[<>]')" = 2 ] && grep -q '^    runs-on: \[self-hosted, linux, x64, homelab\]$' "$DD" \
  && ! grep -q 'ubuntu-24.04\|__RUNS_ON__\|concurrency\|actions/cache' "$DD" && [ "$(grep -c 'persist-credentials: false' "$DD")" = 2 ] \
  && grep -q 'deps (pull_request_target) y tourne aussi' "$TMP/errc" && ok "deps : runner déclaré" || ko "deps : runner déclaré"
grep -q '^    runs-on: ubuntu-latest$' "$TMP/od/kit-perso-deps.yml" && ! grep -q 'y tourne aussi' "$TMP/errd" \
  && ok "deps : un seul label, sans avertissement" || ko "deps : un seul label, sans avertissement"
grep -q '^    runs-on: ubuntu-24.04$' "$TMP/odd/kit-perso-deps.yml" && ! grep -q '__RUNS_ON__' "$TMP/odd/kit-perso-deps.yml" && ok "deps : défaut ubuntu-24.04" || ko "deps : défaut ubuntu-24.04"
printf 'runs-on self-hosted linux\n' > "$TMP/cfg/.kit-perso-ci"
python3 "$G" --depot "$TMP/cfg" --ref $SHA --sans-tests --sortie "$TMP/ost" >/dev/null 2>&1; c=$?
[ "$c" = 0 ] && grep -q '^    runs-on: ubuntu-24.04$' "$TMP/ost/kit-perso-deps.yml" && [ ! -e "$TMP/ost/kit-perso-tests.yml" ] && ok "sans tests : deps sur ubuntu-24.04 malgré runs-on" || ko "sans tests : deps sur ubuntu-24.04 malgré runs-on"
printf 'runs-on a$b\n' > "$TMP/cfg/.kit-perso-ci"; rm -rf "$TMP/olab"
python3 "$G" --depot "$TMP/cfg" --ref $SHA --sortie "$TMP/olab" >/dev/null 2>&1; c=$?
[ "$c" = 2 ] && [ ! -e "$TMP/olab" ] && ok "refus .kit-perso-ci : label invalide (aucun workflow)" || ko "refus .kit-perso-ci : label invalide (aucun workflow)"
python3 - <<'PY' "$RACINE/README.md" && ok "README : deps suit runs-on" || ko "README : deps suit runs-on"
import sys,re
t=open(sys.argv[1],encoding="utf-8").read()
assert "reste sur `ubuntu-24.04`" not in t
m=[l for l in t.splitlines() if "deps" in l and "auto-hébergé" in l and "persist-credentials: false" in l]
assert m and any("dépôt privé" in l and "fork" in l for l in m)
PY
printf 'runs-on self-hosted linux x64 homelab\n' > "$TMP/cfg/.kit-perso-ci"

# refus .kit-perso-ci : sortie 2, rien d'écrit
refuse_cfg() { # $1 = libellé, $2 = contenu
  printf '%b' "$2" > "$TMP/cfg/.kit-perso-ci"; rm -rf "$TMP/oe"
  python3 "$G" --depot "$TMP/cfg" --ref $SHA --sortie "$TMP/oe" >/dev/null 2>"$TMP/erre"; local c=$?
  [ "$c" = 2 ] && [ ! -e "$TMP/oe" ] && grep -q '^genere-ci : .kit-perso-ci ligne [0-9]* : ' "$TMP/erre" && ok "refus .kit-perso-ci : $1" || ko "refus .kit-perso-ci : $1 (exit $c)"
}
refuse_cfg "directive inconnue" 'cache oui\n'
refuse_cfg "runs-on double" 'runs-on a\nruns-on b\n'
refuse_cfg "runs-on vide" 'runs-on\n'
refuse_cfg "label invalide" 'runs-on a$b\n'
refuse_cfg "motif invalide" 'chemins rust /abs/**\n'
refuse_cfg "chemins sans motif" 'chemins rust\n'
refuse_cfg "job non généré" 'chemins python x/**\n'
refuse_cfg "job en double" 'chemins rust a/**\nchemins rust b/**\n'
# --sans-tests ne lit pas la config
printf 'n importe quoi\n' > "$TMP/cfg/.kit-perso-ci"
python3 "$G" --depot "$TMP/cfg" --ref $SHA --sans-tests --sortie "$TMP/os" >/dev/null 2>&1; c=$?
[ "$c" = 0 ] && [ -f "$TMP/os/kit-perso-deps.yml" ] && [ ! -e "$TMP/os/kit-perso-tests.yml" ] && ok "sans tests : config non lue" || ko "sans tests : config lue"

# structure : sans config, rust seul, web seul, mixte filtré ; resume toujours dernier
nomsjobs() { sed -n '/^jobs:/,$p' "$1" | grep -E '^  [a-z]+:$' | tr -d ' :' | tr '\n' ' '; }
python3 "$G" --depot "$TMP/tout" --ref $SHA --sortie "$TMP/s0" >/dev/null 2>&1
S0="$TMP/s0/kit-perso-tests.yml"
[ "$(nomsjobs "$S0")" = "rust node python resume " ] && ! grep -qE '^    needs:|needs\.filtre' <(sed '/^  resume:/,$d' "$S0") && grep -q '^    if: ${{ !cancelled() && !github.event.pull_request.draft }}$' "$S0" \
  && grep -q '^    needs: \[rust, node, python\]$' "$S0" && ! grep -q '^  filtre:' "$S0" && ok "sans config : aucun filtre, resume présent" || ko "sans config : aucun filtre, resume présent"
mkdepot "$TMP/rs" Cargo.toml; mkdepot "$TMP/ws" package.json
python3 "$G" --depot "$TMP/rs" --ref $SHA --sortie "$TMP/s1" >/dev/null 2>&1; python3 "$G" --depot "$TMP/ws" --ref $SHA --sortie "$TMP/s2" >/dev/null 2>&1
[ "$(nomsjobs "$TMP/s1/kit-perso-tests.yml")" = "rust resume " ] && grep -q '^    needs: \[rust\]$' "$TMP/s1/kit-perso-tests.yml" && ok "structure rust seul" || ko "structure rust seul"
[ "$(nomsjobs "$TMP/s2/kit-perso-tests.yml")" = "node resume " ] && grep -q '^    needs: \[node\]$' "$TMP/s2/kit-perso-tests.yml" && ok "structure web seul" || ko "structure web seul"
printf 'chemins rust crates/** Cargo.toml\nchemins node ui/** package.json\n' > "$TMP/cfg/.kit-perso-ci"
python3 "$G" --depot "$TMP/cfg" --ref $SHA --sortie "$TMP/s3" >/dev/null 2>"$TMP/errs3"
S3="$TMP/s3/kit-perso-tests.yml"
[ "$(nomsjobs "$S3")" = "filtre rust node resume " ] \
  && grep -qF "          FILTRES: '{\"rust\": [\"crates/**\", \"Cargo.toml\"], \"node\": [\"ui/**\", \"package.json\"]}'" "$S3" \
  && [ "$(grep -c '^    needs: filtre$' "$S3")" = 2 ] && grep -qF "    if: \${{ !github.event.pull_request.draft && needs.filtre.outputs.rust == 'true' }}" "$S3" && grep -qF "    if: \${{ !github.event.pull_request.draft && needs.filtre.outputs.node == 'true' }}" "$S3" \
  && grep -q '^    needs: \[filtre, rust, node\]$' "$S3" && grep -q '^    if: ${{ !cancelled() && !github.event.pull_request.draft }}$' "$S3" && grep -q 'fetch-depth: 2' "$S3" \
  && grep -q 'filtre-chemins.py' "$S3" && grep -q 'filtres : rust (crates/\*\* Cargo.toml), node (ui/\*\* package.json)' "$TMP/errs3" \
  && ok "structure mixte filtrée" || ko "structure mixte filtrée"
sed -n '/^  resume:/,$p' "$S3" > "$TMP/resume.yml"
! grep -q 'uses:' "$TMP/resume.yml" && ! grep -q '\${{.*}}' <(grep 'run:' "$TMP/resume.yml") && ok "resume : sans checkout ni expression dans un run" || ko "resume : sécurité"
printf 'runs-on self-hosted a\nchemins node ui/**\n' > "$TMP/cfg/.kit-perso-ci"
python3 "$G" --depot "$TMP/cfg" --ref $SHA --sortie "$TMP/s4" >/dev/null 2>&1
S4="$TMP/s4/kit-perso-tests.yml"
[ "$(nomsjobs "$S4")" = "filtre rust node resume " ] && [ "$(grep -c '^    runs-on: \[self-hosted, a\]$' "$S4")" = 4 ] && ! grep -q 'needs: filtre' <(sed -n '/^  rust:/,/^  node:/p' "$S4") \
  && ok "filtre et resume sur le runner déclaré, job non filtré sans needs" || ko "runner de filtre et resume"

# draft : la CI générée saute les PR draft et se relance au passage en prête
TYPES='    types: [opened, synchronize, reopened, ready_for_review]'
suit() { grep -A1 "^  $1:\$" "$2" | tail -n 1; } # ligne qui suit l'événement
[ "$(suit pull_request_target "$TMP/s0/kit-perso-deps.yml")" = "$TYPES" ] && [ "$(suit pull_request "$S0")" = "$TYPES" ] \
  && ok "draft : types ready_for_review" || ko "draft : types ready_for_review"
python3 "$G" --depot "$TMP/tout" --ref $SHA --sans-tests --sortie "$TMP/s5" >/dev/null 2>&1
bad=0
for f in "$TMP/s0/kit-perso-deps.yml" "$S0" "$TMP/s3/kit-perso-deps.yml" "$S3" "$TMP/s5/kit-perso-deps.yml"; do
  n_j=$(nomsjobs "$f" | wc -w); n_if=$(grep -c '^    if: .*!github\.event\.pull_request\.draft' "$f")
  [ "$n_j" -gt 0 ] && [ "$n_j" = "$n_if" ] || bad=1
done
[ "$bad" = 0 ] && [ ! -e "$TMP/s5/kit-perso-tests.yml" ] && ok "draft : chaque job saute les drafts" || ko "draft : chaque job saute les drafts"
[ "$(sed -n '/^  resume:/,$p' "$S3" | grep '^    if:')" = '    if: ${{ !cancelled() && !github.event.pull_request.draft }}' ] \
  && ok "draft : resume garde !cancelled()" || ko "draft : resume garde !cancelled()"

# filtre-chemins.py : dépôt jetable avec commit de fusion (comme le checkout d'une PR : HEAD^1 = base)
F="$RACINE/skills/ci-projet/filtre-chemins.py"
FJ='{"rust":["crates/**","Cargo.toml"],"node":["ui/**","package.json"]}'
mkdepot "$TMP/fl" Cargo.toml
FB=$(g -C "$TMP/fl" rev-parse HEAD)
g -C "$TMP/fl" switch -q -c f1; mkdir -p "$TMP/fl/ui"; echo a > "$TMP/fl/ui/a.js"; g -C "$TMP/fl" add -A; g -C "$TMP/fl" commit -q -m ui
g -C "$TMP/fl" switch -q main; g -C "$TMP/fl" merge -q --no-ff f1 -m fusion-ui; FU=$(g -C "$TMP/fl" rev-parse HEAD)
g -C "$TMP/fl" switch -q -c f2 "$FB"; echo n > "$TMP/fl/NOTES"; g -C "$TMP/fl" add -A; g -C "$TMP/fl" commit -q -m notes
g -C "$TMP/fl" switch -q main; g -C "$TMP/fl" merge -q --no-ff f2 -m fusion-notes; FN=$(g -C "$TMP/fl" rev-parse HEAD)
g -C "$TMP/fl" switch -q -c f3 "$FN"; g -C "$TMP/fl" commit -q --allow-empty -m vide
filtre() { # $1 = commit à extraire, $2 = BASE, $3 = FILTRES ; résultat dans $TMP/fout (stdout du script dans $TMP/fmsg) ; code retour du script
  rm -f "$TMP/fout"; g -C "$TMP/fl" checkout -q --detach "$1"
  ( cd "$TMP/fl" && BASE=$2 FILTRES=$3 GITHUB_OUTPUT="$TMP/fout" python3 "$F" ) >"$TMP/fmsg" 2>&1
}
filtre "$FU" "$FB" "$FJ"; grep -qx 'node=true' "$TMP/fout" && grep -qx 'rust=false' "$TMP/fout" && grep -q 'rust : sauté' "$TMP/fmsg" \
  && ok "filtre : node seul saute rust" || ko "filtre : node seul"
filtre "$FN" "$FU" "$FJ"; grep -qx 'node=true' "$TMP/fout" && grep -qx 'rust=true' "$TMP/fout" && grep -q 'non classé NOTES' "$TMP/fmsg" \
  && ok "filtre : fichier non classé lance tout" || ko "filtre : fichier non classé"
filtre "$FU" "" "$FJ"; grep -qx 'node=true' "$TMP/fout" && grep -qx 'rust=true' "$TMP/fout" && ok "filtre : push lance tout" || ko "filtre : push"
filtre "$FU" "$FN" "$FJ"; grep -qx 'node=true' "$TMP/fout" && grep -qx 'rust=true' "$TMP/fout" && ok "filtre : base différente lance tout" || ko "filtre : base différente"
EMPTY=$(g -C "$TMP/fl" rev-parse f3); filtre "$EMPTY" "$FN" "$FJ"; grep -qx 'node=true' "$TMP/fout" && grep -qx 'rust=true' "$TMP/fout" && grep -q 'diff vide' "$TMP/fmsg" \
  && ok "filtre : diff vide lance tout" || ko "filtre : diff vide"
bad=0
for mauvais in '' 'pas du json' '[]' '{}' '{"rust":"x"}' '{"rust":[]}' '{"rust":[1]}'; do
  filtre "$FU" "$FB" "$mauvais"; c=$?
  [ "$c" = 2 ] && [ ! -s "$TMP/fout" ] && [ -f "$F" ] && grep -q 'filtre-chemins :' "$TMP/fmsg" || { ko "filtre : FILTRES invalide ($mauvais)"; bad=1; }
done
( cd "$TMP/fl" && env -u GITHUB_OUTPUT BASE=$FB FILTRES="$FJ" python3 "$F" ) >"$TMP/fmsg" 2>&1; [ $? = 2 ] && [ -f "$F" ] && grep -q 'filtre-chemins :' "$TMP/fmsg" && [ "$bad" = 0 ] && ok "filtre : FILTRES invalide refusé" || ko "filtre : GITHUB_OUTPUT absent"

exit $((ECHECS > 0))
