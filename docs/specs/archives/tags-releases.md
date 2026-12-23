# Tags et releases automatiques

Statut : livrée

## Objectif

À chaque push sur `main` (fusion de PR), un workflow lit la version de `.claude-plugin/plugin.json`, crée le tag `v<version>` s'il manque et publie une release GitHub dont le corps est la section `## X.Y.Z — AAAA-MM-JJ` de `CHANGELOG.md`. Un déclenchement manuel (`workflow_dispatch`, entrée `version`) rattrape les versions sans tag : au 2026-12-23, le dépôt n'a ni tag ni release (`git ls-remote --tags origin` vide, `gh api repos/{owner}/{repo}/releases` → 0).

## Hors périmètre

- Écriture de `.github/workflows/release.yml` par un agent : c'est l'utilisateur qui pose le fichier (garde-deps refuse ce chemin, `hooks/garde-deps.py:203`).
- Rattrapage automatique de toutes les anciennes versions (32 sections au CHANGELOG) : une version par lancement manuel.
- Tags annotés ou signés, assets attachés, préversions, déplacement ou suppression d'un tag existant.
- Modification de `tests.yml`, `deps.yml` ou des skills.

## Conception

**Commit tagué** : le premier commit de la lignée first-parent de `main` qui introduit `"version": "X.Y.Z"` dans `plugin.json`, soit le commit de fusion de la PR. Même règle au push et au rattrapage : le tag ne dépend pas du moment où le workflow tourne. Vérifié en local (git 2.47.3) : 3.12.0 → `524d869` (PR #65), 3.13.0 → `1bcdad0` (PR #66), 9.9.9 → vide.

**Idempotence** : release `vX.Y.Z` déjà présente → sortie 0 sans rien faire. Tag présent sans release → la release est créée sur ce tag, laissé tel quel (l'API ignore `target_commitish` quand le tag existe), ce qui répare un run interrompu. Le tag est créé par `gh release create --target <sha>` : aucun `git push`, donc aucun identifiant git persistant (`persist-credentials: false`).

**Échecs clairs** (`::error::`, sortie 1, rien de créé) : version hors `X.Y.Z`, section CHANGELOG absente ou vide, aucun commit de `main` n'introduit la version.

**« Latest »** : `--latest` seulement si la version publiée est celle de `plugin.json` sur `main`, sinon `--latest=false`. Sans ça, rattraper 3.12.0 après 3.14.0 la marquerait Latest, faute d'un défaut documenté pour `gh` (« automatic », non vérifié).

**Sécurité** : `contents: write` seul ; l'entrée `version` passe par `env` puis par une regex, jamais `${{ }}` dans `run` (injection) ; job limité à `refs/heads/main` (un dispatch lancé sur une autre branche ne publie rien) ; `concurrency` sans annulation, pour que deux fusions rapprochées ne se marchent pas dessus ; seul outil tiers : `actions/checkout`, épinglé au même SHA que `tests.yml`. `gh`, `git`, `awk` et `python3` sont préinstallés sur `ubuntu-24.04`.

**Règles du kit** : garde-git ne refuse que `gh release delete` (`hooks/garde-git.py:384`) ; le job `deps` liste le nouveau workflow sous « Fichiers à valider par l'utilisateur », sans bloquer (`hooks/verifie-manifestes.py:450-473`) ; aucun ruleset sur le dépôt (`gh api repos/{owner}/{repo}/rulesets` → `[]`), donc rien n'empêche la création de tags.

Fichier à poser par l'utilisateur, `.github/workflows/release.yml` :

```yaml
name: release
on:
  push:
    branches: [main]
  workflow_dispatch:
    inputs:
      version:
        description: "Version à publier (X.Y.Z) ; vide = version de plugin.json"
        required: false
        default: ""
permissions:
  contents: write
concurrency:
  group: release
  cancel-in-progress: false
jobs:
  release:
    if: github.ref == 'refs/heads/main'
    runs-on: ubuntu-24.04
    timeout-minutes: 5
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          fetch-depth: 0
          persist-credentials: false
      - name: Tag et release
        env:
          GH_TOKEN: ${{ github.token }}
          GH_REPO: ${{ github.repository }}
          DEMANDEE: ${{ inputs.version }}
        run: |
          set -euo pipefail
          courante=$(python3 -c 'import json; print(json.load(open(".claude-plugin/plugin.json"))["version"])')
          v=${DEMANDEE:-$courante}
          if ! [[ $v =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            echo "::error::version invalide : '$v' (attendu X.Y.Z)"; exit 1
          fi
          tag="v$v"
          if gh release view "$tag" >/dev/null 2>&1; then
            echo "release $tag déjà présente : rien à faire"; exit 0
          fi
          notes="$RUNNER_TEMP/notes.md"
          awk -v t="## $v — " 'index($0, t) == 1 { dedans = 1; next }
            dedans && /^## / { exit }
            dedans { print }' CHANGELOG.md > "$notes"
          if ! grep -q '[^[:space:]]' "$notes"; then
            echo "::error file=CHANGELOG.md::section « ## $v — AAAA-MM-JJ » absente ou vide"; exit 1
          fi
          cible=$(git log --first-parent --diff-merges=first-parent --no-patch --format=%H \
            -S"\"version\": \"$v\"" HEAD -- .claude-plugin/plugin.json | tail -n 1)
          if [[ -z $cible ]]; then
            echo "::error::aucun commit de main n'introduit la version $v dans plugin.json"; exit 1
          fi
          if [[ $v == "$courante" ]]; then latest=--latest; else latest=--latest=false; fi
          gh release create "$tag" --target "$cible" --title "$tag" --notes-file "$notes" "$latest"
          echo "release $tag publiée sur $cible"
```

Script simulé en local avec un `gh` factice : version vide → v3.13.0 sur `1bcdad0` `--latest` ; 3.12.0 → `524d869` `--latest=false` ; 9.9.9, `3.13`, `a;b` → sortie 1 avec le message attendu.

`tail -n 1` plutôt que `--reverse | head -1` : `head` fermerait le tube et `pipefail` ferait échouer l'étape (SIGPIPE).

## Fichiers

- `README.md` — modifier — section `## Tags et releases` après `## Mise à jour` : ce que fait le workflow, le commit tagué, le rattrapage (`gh workflow run release.yml -f version=X.Y.Z` ou onglet Actions), le contenu du workflow à copier depuis `docs/specs/archives/tags-releases.md`, et le rappel que l'agent ne l'écrit pas.
- `CHANGELOG.md` — modifier — entrée `## 3.14.0 — <date du jour>` : workflow `release` (tag et release à chaque fusion, rattrapage manuel), à poser par l'utilisateur.
- `.claude-plugin/plugin.json` — modifier — `version` 3.13.0 → 3.14.0 (MINEUR : ajout, règle du README « Mise à jour »).
- `docs/specs/tags-releases.md` — modifier puis déplacer dans `docs/specs/archives/` au dernier lot — statut `livrée`.
- `.github/workflows/release.yml` — créer — **par l'utilisateur uniquement**, contenu ci-dessus à l'identique.

## Étapes

1. Codeur : ajouter la section README (contenu listé dans Fichiers, commandes recopiées de cette spec). Vérifier : `grep -q '^## Tags et releases' README.md`.
2. Codeur : CHANGELOG 3.14.0 et `plugin.json` 3.14.0, sans toucher `.github/`. Vérifier : `claude plugin validate --strict .` et `bash tests/test_hooks.sh` verts.
3. Codeur : statut `livrée`, archiver la spec, critères manuels laissés décochés avec la mention « à vérifier par l'utilisateur après fusion ».
4. Utilisateur : ajouter `.github/workflows/release.yml` dans un commit sur `claude/tags-releases` avant la fusion, pour que la fusion publie elle-même v3.14.0.
5. Utilisateur, après fusion : vérifier v3.14.0, puis rattraper `gh workflow run release.yml -f version=3.12.0`, attendre le vert, puis `-f version=3.13.0` (critères ci-dessous).

## Critères d'acceptation

- [x] Le README documente le workflow, le rattrapage et la copie du fichier depuis l'archive de la spec — test : `grep -q '^## Tags et releases' README.md && grep -q 'gh workflow run release.yml' README.md`
- [x] Version 3.14.0 avec son entrée au CHANGELOG, plugin valide — test : `claude plugin validate --strict . && grep -q '^## 3.14.0 — ' CHANGELOG.md`
- [x] (non-régression) Les tests des hooks passent, `tests.yml` et `deps.yml` sont inchangés — test : `bash tests/test_hooks.sh && git diff --quiet origin/main -- .github/workflows/tests.yml .github/workflows/deps.yml`
- [ ] Après fusion, le run `release` est vert et la release `v3.14.0` existe, marquée Latest, sur le commit de fusion, avec la section 3.14.0 en corps — test : manuel (`gh release view v3.14.0` ; `git ls-remote --tags origin v3.14.0` = SHA de la fusion) — à vérifier par l'utilisateur après fusion
- [ ] Idempotence : relancer le run (Re-run, ou dispatch sans version) affiche « déjà présente », reste vert et ne crée rien — test : manuel (`gh release list` inchangé) — à vérifier par l'utilisateur après fusion
- [ ] Rattrapage : dispatch 3.12.0 puis 3.13.0 → tags sur `524d869…` et `1bcdad0…`, releases non Latest — test : manuel (`git ls-remote --tags origin` ; `gh release list`, Latest reste v3.14.0) — à vérifier par l'utilisateur après fusion
- [ ] (négatif) Dispatch `version=9.9.9` → run rouge « section « ## 9.9.9 — AAAA-MM-JJ » absente ou vide », aucun tag créé — test : manuel (`gh run view --log-failed` ; `git ls-remote --tags origin v9.9.9` vide) — à vérifier par l'utilisateur après fusion
- [ ] (négatif) Dispatch `version=3.13` → run rouge « version invalide » — test : manuel (`gh run view --log-failed`) — à vérifier par l'utilisateur après fusion
- [ ] (négatif) Dispatch depuis une autre branche (`--ref claude/tags-releases`) → job `skipped`, rien de publié — test : manuel (`gh run list --workflow release.yml`) — à vérifier par l'utilisateur après fusion

## Tests

```
bash tests/test_hooks.sh
claude plugin validate --strict .
grep -q '^## Tags et releases' README.md && grep -q 'gh workflow run release.yml' README.md
grep -q '^## 3.14.0 — ' CHANGELOG.md
git diff --quiet origin/main -- .github/workflows/tests.yml .github/workflows/deps.yml
```

## Questions ouvertes

- Rattraper aussi les versions antérieures à 3.12.0 (30 sections au CHANGELOG, une commande chacune) ? Par défaut : non, seulement 3.12.0 et 3.13.0.

## Lots

- [x] L1 — Documenter le workflow dans le README (étape 1)
  Fichiers : `README.md`
  Fait quand : section présente — `grep -q '^## Tags et releases' README.md && bash tests/test_hooks.sh`
- [x] L2 — Version 3.14.0, CHANGELOG, clôture et archivage de la spec (étapes 2-3)
  Fichiers : `CHANGELOG.md`, `.claude-plugin/plugin.json`, `docs/specs/archives/tags-releases.md`
  Fait quand : plugin valide et tests verts — `claude plugin validate --strict . && bash tests/test_hooks.sh`
