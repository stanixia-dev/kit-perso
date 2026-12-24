# CI du kit : sauter les PR draft

Statut : en cours
Tickets : #68

## Objectif

Les workflows du kit (`.github/workflows/tests.yml`, `deps.yml`) ne tournent plus sur les PR draft : ils se lancent au passage en prête (`ready_for_review`) et à chaque push d'une PR prête, comme la CI générée par `ci-projet`. Le test `tests/test_manifestes.sh` (cas « tests.yml : un seul type d'événement PR, sans if: ») est remplacé par un contrôle qui n'admet qu'une seule condition, la garde draft, dans les deux workflows.

## Hors périmètre

- `skills/ci-projet/` (`genere-ci.py`, `modele-*.yml`) : inchangé ; il sert de référence (même ligne `types`, même expression que `PAS_DRAFT`, `genere-ci.py:14`).
- `concurrency`, cache, `release.yml`.
- Modification de `.github/workflows/` par un agent : c'est l'utilisateur qui l'applique (voir plus bas).
- Réglage du ruleset : manuel, après fusion.

## Conception

**Pas de filtre draft au niveau `on:`.** GitHub Actions ne filtre pas les drafts par `types` (un push sur un draft émet `synchronize`) ; seule une condition de job le peut (à ma connaissance, non vérifié dans la doc GitHub). Un workflow « sans aucun `if:` » qui saute les drafts n'existe donc pas. Déplacer la garde dans un 3e fichier contournerait le test sans rien changer au risque.

**Design retenu : celui de `ci-projet`, appliqué au kit.**
- Un seul événement PR par workflow (déjà le cas) : `tests.yml` en `pull_request` (+ `push` sur `main`), `deps.yml` en `pull_request_target`.
- `types: [opened, synchronize, reopened, ready_for_review]` sur l'événement PR, ligne identique à `skills/ci-projet/modele-tests.yml:4`.
- Sur l'unique job de chaque workflow : `if: ${{ !github.event.pull_request.draft }}`. Sur `push` vers `main`, `github.event.pull_request` est absent, donc la condition est vraie : tout tourne.

**Pourquoi le check reste fiable.** Le risque que visait l'ancien test : un check du même nom sauté par un autre événement, compté réussi, satisfaisant un check obligatoire. Ici :
1. Chaque check (`hooks`, `deps`) ne vient que d'un événement PR : aucun doublon sauté.
2. La seule condition permise est la garde draft : un job n'est sauté (vert) que tant que la PR est draft, et GitHub refuse de fusionner une draft.
3. `ready_for_review` relance le job sur le même commit : le check repasse en attente, puis vert ou rouge ; c'est ce dernier résultat qui compte (README, « Check obligatoire sauté »).
4. Toute autre condition (`github.event_name`, étape conditionnelle, `if:` sur un 2e job) est refusée par le test : elle pourrait produire un vert sans vérification sur une PR prête.
5. Risque résiduel, inchangé : en `pull_request`, `tests.yml` vient de la PR, qui peut le réécrire (déjà vrai sans ce changement). Couvert par le relecteur (tout changement de `.github/workflows/` est bloquant, `agents/relecteur.md:25`) et le résumé du job `deps`. `deps.yml` est lu sur `main` (`pull_request_target`) : la PR ne peut pas le modifier.

**Checks à exiger (après fusion)** : Settings > Rules > Rulesets > New branch ruleset, cible `main`, Require status checks : `hooks` et `deps` (noms de jobs, affichés `tests / hooks` et `deps / deps`). Pas `release` (push seulement). Aujourd'hui aucun check n'est exigé sur `main` (rulesets : 0 ; protection classique : 404).

**Prise d'effet.** `tests.yml` modifié agit dès la PR (lu depuis la PR) ; `deps.yml` seulement après fusion (lu sur `main`).

### À appliquer par l'utilisateur

Avant L1, dans un terminal, sur un checkout de la branche `claude/ci-kit-draft` (à la racine) :

```
sed -n '/^```diff$/,/^```$/{/^```/d;p}' docs/specs/ci-kit-draft.md | git apply
git add .github/workflows/tests.yml .github/workflows/deps.yml
git commit -m "Saute les PR draft dans la CI du kit (#68)"
```

Ce commit seul fait échouer l'ancien cas `tests.yml : un seul type d'événement PR, sans if:` ; L1 le remplace.

```diff
--- a/.github/workflows/tests.yml
+++ b/.github/workflows/tests.yml
@@ -1,10 +1,13 @@
 name: tests
 on:
   pull_request:
+    types: [opened, synchronize, reopened, ready_for_review]
   push:
     branches: [main]
 permissions:
   contents: read
 jobs:
+  # Sauté sur une PR draft (non fusionnable) ; ready_for_review le relance sur le même commit.
   hooks:
+    if: ${{ !github.event.pull_request.draft }}
     runs-on: ubuntu-24.04
--- a/.github/workflows/deps.yml
+++ b/.github/workflows/deps.yml
@@ -1,10 +1,13 @@
 name: deps
 on:
   pull_request_target:
+    types: [opened, synchronize, reopened, ready_for_review]
 permissions:
   contents: read
 jobs:
   # pull_request_target exécute le workflow de main : la PR ne peut ni modifier ni retirer ce contrôle.
   # Aucun code de la PR n'est exécuté : ses manifestes sont lus comme données par git.
+  # Sauté sur une PR draft (non fusionnable) ; ready_for_review le relance sur le même commit.
   deps:
+    if: ${{ !github.event.pull_request.draft }}
     runs-on: ubuntu-24.04
```

## Fichiers

- `.github/workflows/tests.yml`, `.github/workflows/deps.yml` — modifier — **par l'utilisateur seul**, patch ci-dessus.
- `tests/test_manifestes.sh` — modifier — remplace le cas de la ligne 219 par la fonction `garde_draft` (à créer) et ses cas positifs et négatifs.
- `README.md` — modifier — section « PR en draft » : paragraphe « CI du kit » ; section « Verrouillage » (l. 252) : noms de jobs `hooks` et `deps` pour le ruleset.
- `CHANGELOG.md` — modifier — section `## 3.17.2 — <date du jour>`.
- `.claude-plugin/plugin.json` — modifier — version `3.17.2` (le cas `doc : version` de `tests/test_agents.sh` exige l'accord avec le CHANGELOG).

## Étapes

1. Vérifier le préalable : `git grep -qF 'if: ${{ !github.event.pull_request.draft }}' HEAD -- .github/workflows/tests.yml .github/workflows/deps.yml` réussit pour les deux fichiers. Sinon, s'arrêter : « préalable utilisateur non appliqué ».
2. Dans `tests/test_manifestes.sh`, ajouter `garde_draft <fichier> <événement attendu> <événement interdit>` : réussit si et seulement si
   - une ligne vaut exactement `  <attendu>:` et aucune `  <interdit>:` ;
   - une ligne vaut exactement la ligne `types` de `skills/ci-projet/modele-tests.yml` (lue par `grep -m1 '^    types:'`, pas recopiée) ;
   - au moins une ligne correspond à `^[ -]*if:` (étapes `- if:` comprises) et toutes valent exactement `    if: ${{ !github.event.pull_request.draft }}`.
3. Remplacer le cas de la ligne 219 par `garde_draft` sur `tests.yml` (`pull_request`, interdit `pull_request_target`) et `deps.yml` (`pull_request_target`, interdit `pull_request`). Garder le cas de la ligne 218.
4. Ajouter les cas négatifs sur des copies modifiées par `sed` dans `$TMP` (jamais les originaux) : condition `github.event_name` ajoutée, étape `- if:` ajoutée, ligne `types` retirée, `  pull_request_target:` ajouté à `tests.yml`, `  pull_request:` ajouté à `deps.yml`. Chacun doit faire échouer `garde_draft`.
5. README et CHANGELOG (voir Fichiers), version `3.17.2`.

## Critères d'acceptation

- [x] `tests.yml` et `deps.yml` portent la garde draft et `ready_for_review`, un seul événement PR chacun — test : `bash tests/test_manifestes.sh`, cas `tests.yml : garde draft seule, pull_request seul` et `deps.yml : garde draft seule, pull_request_target seul`
- [x] (négatif) Une condition autre que la garde draft (job ou étape) est refusée — test : `bash tests/test_manifestes.sh`, cas `garde_draft refuse une autre condition`, `garde_draft refuse une étape conditionnelle` et `garde_draft refuse une condition entre guillemets ou espacée`
- [x] (négatif) Une ligne `types` sans `ready_for_review` ou un 2e événement PR est refusé — test : `bash tests/test_manifestes.sh`, cas `garde_draft refuse sans ready_for_review`, `garde_draft refuse deux événements PR` et `garde_draft refuse un 2e événement PR écrit en ligne`
- [x] (non-régression) `deps.yml` reste en `pull_request_target` — test : `bash tests/test_manifestes.sh`, cas `deps.yml déclenche deps en pull_request_target`
- [x] (non-régression) Les suites du kit passent, version et CHANGELOG d'accord — test : `bash tests/lance-suites.sh tests/test_*.sh`
- [x] (non-régression) La CI générée par `ci-projet` est inchangée — test : `bash tests/test_ci_projet.sh`
- [ ] Après fusion : un push sur une PR draft du kit donne `hooks` et `deps` « skipped » ; `gh pr ready` les lance sur le même commit ; un push sur `main` lance `hooks` — test : manuel (onglet Actions)
- [ ] Après fusion : `/kit-perso:draft` ne signale plus « workflows sans saut des drafts » sur ce dépôt — test : manuel (sortie de `draft` sur la PR suivante)

## Tests

```
bash tests/test_manifestes.sh
bash tests/lance-suites.sh tests/test_*.sh
```

## Questions ouvertes

1. Assouplir la règle « sans if: » en « seule la garde draft » (rédigée pour un workflow à deux événements, cf. `docs/specs/archives/pr-draft.md`, Hors périmètre) ? Sans cela, l'issue n'a pas de solution (aucun filtre draft dans `on:`). Recommandation : oui.

## Lots

- [x] L1 — Contrôle des workflows du kit par `garde_draft` (étapes 1-4)
  Fichiers : `tests/test_manifestes.sh`
  Fait quand : cas `garde_draft` positifs et négatifs verts — `bash tests/test_manifestes.sh`
- [x] L2 — Doc, CHANGELOG et version (étape 5)
  Fichiers : `README.md`, `CHANGELOG.md`, `.claude-plugin/plugin.json`
  Fait quand : toutes les suites vertes — `bash tests/lance-suites.sh tests/test_*.sh`

> Coupure PR

- [ ] L3 — Validation manuelle après fusion (critères « Après fusion »)
  Fichiers : `docs/specs/ci-kit-draft.md` (cocher les critères manuels, `Statut : livrée`, `git mv` vers `docs/specs/archives/`)
  Fait quand : l'utilisateur confirme dans l'onglet Actions qu'un push sur une PR draft du kit donne `hooks` et `deps` « skipped », que `gh pr ready` les lance sur le même commit, et que `/kit-perso:draft` ne signale plus « workflows sans saut des drafts »
