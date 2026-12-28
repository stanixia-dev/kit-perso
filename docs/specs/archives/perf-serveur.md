# Performances du serveur : budget CPU, suites en parallèle, codeurs en worktrees

Statut : livrée
Tickets : #69

## Objectif

Adapter le kit à la machine qui le fait tourner : un seul « budget CPU », calculé à partir de `nproc` avec un plafond et une surcharge par configuration, borne tout ce qui travaille en parallèle. Il sert d'abord aux sous-suites de `tests/test_hooks.sh` (#69 : plus de 180 s sur un seul cœur), puis aux agents `codeur` lancés en même temps, chacun dans son worktree, sur les lots marqués parallèles d'une spec. Les hooks lancés à chaque appel d'outil perdent leur import réseau inutile.

## Hors périmètre

- La CI GitHub et `/kit-perso:ci-projet` (#47) ; `.github/workflows/` n'est pas touché.
- Le relecteur et ses règles (l'historique reste linéaire, voir Conception) ; ne pas relancer les tests déjà passés sur un SHA (#63).
- Fusionner les hooks en un seul processus, et sauter `verifie-manifestes` sur les commandes en lecture seule (spec séparée, voir Décisions).
- `node_modules` et autres dossiers non suivis partagés entre worktrees : chaque worktree installe les siens.
- Toute résolution manuelle d'un conflit : un lot en conflit est refait, jamais réparé à la main.

## Conception

**Mesures (2026-12-23, cette machine)** : `nproc` = 8 (VM, Xeon X5675 sans AVX), 7 Gio de RAM dont 6 disponibles, disque de 58 G (RAM portée à 16 Gio par l'utilisateur fin décembre 2026 : K reste à 3, limité par les cœurs, `B // 2`). À chaque appel Bash, 7 hooks Python : 105 à 219 ms chacun pour `ls` (somme ≈ 1,1 s de CPU ; `python3 -c pass` : 34 ms). `deps_communs.py:3` et `verifie-runtime.py:9` importent `urllib.request` au démarrage : 40 à 55 ms par hook (`python3 -X importtime`), pour 5 hooks par appel Bash, alors que le réseau ne sert qu'à l'examen d'un paquet.

**Budget CPU** — `scripts/budget-cpu.py` (CLI + fonctions importables) :
- `C` = `len(os.sched_getaffinity(0))` (même valeur que `nproc`) ; `KIT_PERSO_NPROC` le remplace (tests seulement).
- `B` (budget) = `KIT_PERSO_BUDGET_CPU` si c'est un entier ≥ 1 (ramené à `C` s'il dépasse, avec un avis sur stderr) ; sinon `min(max(1, C − 1), 8)`. Valeur invalide : `budget invalide` sur stderr, défaut appliqué. Un cœur reste à la session et au système ; plafond 8 : au-delà, disque et RAM limitent avant les cœurs. Ici : B = 7.
- `python3 scripts/budget-cpu.py --taches N [--min-jobs M]` imprime `P J` : `P = max(1, min(N, B // M))` tâches simultanées, `J = max(1, B // P)` cœurs par tâche. `--detail` ajoute une ligne `nproc=C budget=B` sur stderr. Argument invalide : code 2.
- Les variables se règlent dans le bloc `env` de `settings.json`, comme `KIT_PERSO_SEUIL_DISQUE`.

**Suites en parallèle** — `tests/lance-suites.sh <script>…` :
- Lance les scripts au plus `P` à la fois (`budget-cpu.py --taches <nombre>`), chacun vers son propre fichier temporaire, puis affiche les sorties dans l'ordre des arguments (pas dans l'ordre de fin) : seulement les lignes qui ne commencent pas par `OK`, préfixées par `<nom>: ` (`tests/test_ci_projet.sh` → `ci-projet`, comme aujourd'hui).
- Une suite échoue si son code est non nul (signal compris), si sa sortie contient une ligne `ECHEC` ou si le script est absent ; dans ce cas, ligne `ECHEC <script> (code <c>)`. Dernière ligne, toujours : `Bilan : <n> suites, <k> en échec, <P> en parallèle, <d> s`. Code de sortie : 1 si `k` > 0, sinon 0.
- `tests/test_hooks.sh` lance `lance-suites.sh` en arrière-plan avec `KIT_PERSO_BUDGET_CPU` = `B − 1` (au moins 1), exécute ses propres cas pendant ce temps, attend, puis affiche ses échecs puis la sortie des suites. Ses `ok` deviennent muets (compteur) ; il termine par `Bilan : <ok> OK, <ko> échecs` ; code 1 si ses cas ou les suites échouent. Le garde-fou `verifie_kit` est conservé.

**Lots parallèles dans une spec** :
- Marqueur `(parallèle)` à la fin de la 1re ligne d'un lot. Des lots non cochés consécutifs ainsi marqués, avant la prochaine `> Coupure PR`, forment une vague. Dans une vague, les listes `Fichiers :` sont disjointes (la spec exceptée, chaque lot n'y coche que sa propre ligne) ; les fichiers partagés (README, CHANGELOG, version, déclaration des hooks…) vont dans un lot séquentiel ultérieur. Le dernier lot de la spec n'est jamais parallèle (il porte la clôture et l'archivage).
- `skills/lots-paralleles/plan-lots.py <spec>` décrit seulement la prochaine étape, sur stdout :
  - `rien` (tous les lots cochés), ou `sequentiel L<n>` (prochain lot non marqué, ou vague d'un seul lot) : flux habituel ;
  - sinon `vague L2 L3 L4`, `base <sha de HEAD>`, `codeurs <K>`, `env <assignations>` (une par ligne, ordre fixe).
- Refus (code 2, raison sur stderr) : deux lots d'une vague qui partagent un chemin (égal, ou l'un dossier parent de l'autre), un chemin de lot parallèle sans backticks ou contenant `*`, le dernier lot marqué parallèle, une config invalide.
- `K = max(1, min(taille de la vague, B // 2, plafond))`, où plafond = `KIT_PERSO_CODEURS` s'il est défini, sinon `min(4, RAM disponible en Gio // 2)` (`MemAvailable` de `/proc/meminfo`, ignoré s'il est illisible ; `KIT_PERSO_RAM_GIO` le remplace pour les tests). Puis `codeurs <n>` de la config, s'il est plus petit. `J = max(1, B // K)`. Ici : K = 3, J = 2 (2 Gio par codeur : une compilation Rust à 2 tâches tient dans la RAM).
- `env` par défaut : `KIT_PERSO_BUDGET_CPU={jobs}`, `CARGO_BUILD_JOBS={jobs}`, `RUST_TEST_THREADS={jobs}`, `MAKEFLAGS=-j{jobs}`, et `CARGO_TARGET_DIR={racine}/target/lot-{lot}` (remplacé par target-par-lot (#79)) si `{racine}/Cargo.toml` existe. `{racine}` = le checkout principal (parent de `git rev-parse --path-format=absolute --git-common-dir`). Valeurs passées par `shlex.quote`.
- `CARGO_TARGET_DIR` : un dossier par lot, `{racine}/target/lot-L<n>` (remplacé par target-par-lot (#79)). Le dossier partagé d'origine faisait compiler un lot par-dessus les artefacts d'un autre.
- Config facultative du projet, `.kit-perso-lots` à la racine du checkout courant : lignes `# commentaire`, `codeurs <n>` (1-16, au plus une), `env <NOM>=<valeur>` (`NOM` en `[A-Z_][A-Z0-9_]*`, remplace la variable par défaut de même nom ; `{jobs}` et `{racine}` remplacés). Toute autre ligne : refus en citant la ligne. Rien de propre à un projet dans le kit.

**Procédure** — `skills/lots-paralleles/SKILL.md` (lancée par l'orchestrateur quand la spec a une vague, sans `disable-model-invocation` : seulement du git local sur ses propres branches, comme `draft`) :
1. Refuse hors branche `claude/<sujet>`, arbre sale, ou spec non commitée. Lance `plan-lots.py` ; `rien` ou `sequentiel` : flux habituel (codeur sur `claude/<sujet>`) ; code 2 : affiche la raison, arrête-toi.
2. Pour chaque lot de la vague, un `codeur` avec `isolation: "worktree"`, au plus `K` en même temps (appels dans le même message ; le suivant quand l'un rend). Brief habituel, plus : `Lots : L<n>`, `Branche : claude/<sujet>-L<n>`, `Base : <sha>`, `Env : <assignations séparées par des espaces>`. Le worktree part par défaut d'`origin/main` (réglage `worktree.baseRef` de Claude Code, non vérifié) : la ligne `Base` rend le résultat indépendant de ce réglage.
3. Intégration dans l'ordre des lots, sur `claude/<sujet>` : seulement les lots dont la branche coche `- [x] L<n>` dans la spec. `git cherry-pick <base>..claude/<sujet>-L<n>` (historique linéaire : commits `(L<n>)` inchangés, règles du relecteur intactes). Conflit : `git cherry-pick --abort`, lot à refaire.
4. Tests du projet une fois sur `claude/<sujet>` avec tout le budget. Rouges : arrête-toi et rapporte, sans corriger.
5. Lot à refaire (conflit) : un seul nouvel essai, codeur séquentiel sur `claude/<sujet>`. Lot en échec (codeur arrêté, case non cochée) : on n'intègre pas, on ne lance rien d'autre, on rapporte.
6. Nettoyage des lots intégrés : `git worktree remove <chemin>` (sans `--force` : un worktree sale est gardé et cité), `git branch -D` de `claude/<sujet>-L<n>` et de la branche créée par Claude Code (chemin et branche donnés par le résultat de l'agent), puis `git worktree prune`. Les lots en échec gardent worktree et branche, cités au rapport (chemin, branche, raison). Branches de lot jamais poussées.
7. `/kit-perso:draft`, puis retour à l'étape 1 jusqu'à `rien` ou à la coupure ; un seul `relecteur` à la fin.

**Codeur** (`agents/codeur.md`) : avec `Base : <sha>`, `git switch -c <Branche> <sha>` dans son worktree, seulement les lots de `Lots :`, sans toucher `main` ni `claude/<sujet>` ni faire de clôture. Avec `Env : …`, chaque commande de build ou de test est préfixée par `env <assignations>`.

## Fichiers

- `scripts/budget-cpu.py` — créer — budget CPU.
- `tests/lance-suites.sh` — créer — lanceur de suites en parallèle.
- `tests/test_perf.sh` — créer — cas ci-dessous (style `tests/test_agents.sh` : `ok`/`ko`, `mktemp -d`, dépôts git jetables).
- `tests/test_secrets.sh` — modifier — cas « motif jwt » mesuré en temps CPU (plafond 2,5 s), stable sous la charge parallèle.
- `tests/test_hooks.sh` — modifier — `lance-suites.sh` pour les 8 sous-suites (dont `test_perf.sh`), cas propres en parallèle, `ok` muets, bilan.
- `hooks/deps_communs.py`, `hooks/verifie-runtime.py` — modifier — `urllib.request` importé dans les fonctions réseau seulement.
- `skills/lots-paralleles/SKILL.md`, `skills/lots-paralleles/plan-lots.py` — créer — procédure et plan.
- `agents/codeur.md` — modifier — lignes `Base`, `Lots`, `Env` du brief.
- `agents/specs.md` — modifier — item Lots : marqueur `(parallèle)` et ses règles.
- `README.md` — modifier — intro et « Vérification » (6 skills), « Flux avec lots », nouvelle section `## Budget CPU et lots parallèles` (variables, `.kit-perso-lots`, limite cargo).
- `CHANGELOG.md`, `.claude-plugin/plugin.json` — modifier — 3.15.0.

## Étapes

1. `budget-cpu.py` et ses cas ; `test_perf.sh` appelé par `test_hooks.sh`.
2. `lance-suites.sh`, puis `test_hooks.sh` en parallèle ; noter au rapport la durée de `bash tests/test_hooks.sh` avant et après.
3. Import paresseux de `urllib.request` ; suites existantes vertes (les fixtures `GARDE_DEPS_FIXTURES` et `KIT_PERSO_NODE_INDEX` restent lues avant tout accès réseau).
4. `plan-lots.py` et `SKILL.md`.
5. Codeur, specs, README, CHANGELOG, version.
6. Validation manuelle sur un dépôt jetable (voir critère manuel).

## Critères d'acceptation

- [x] `KIT_PERSO_NPROC=8` : `--taches 7` donne `7 1`, `--taches 2 --min-jobs 2` donne `2 3` ; `KIT_PERSO_NPROC=1` : `1 1` ; `KIT_PERSO_NPROC=64` : budget 8 — test : `bash tests/test_perf.sh` (budget : défaut, mono-cœur, plafond)
- [x] `KIT_PERSO_BUDGET_CPU=3` avec 8 cœurs : `--taches 7` donne `3 1` ; `=20` : ramené à 8 avec avis — test : `bash tests/test_perf.sh` (budget : surcharge, surcharge ramenée)
- [x] (négatif) `KIT_PERSO_BUDGET_CPU=abc` ou `0` : `budget invalide` sur stderr, défaut appliqué ; `--taches x` : code 2 — test : `bash tests/test_perf.sh` (budget : invalide)
- [x] Suites factices (une verte, une avec `ECHEC`, une qui sort en 3 sans rien écrire) : seules les lignes d'échec, préfixées, dans l'ordre des arguments, puis `Bilan : 3 suites, 2 en échec` ; code 1 ; tout vert : seule la ligne `Bilan`, code 0 — test : `bash tests/test_perf.sh` (suites : échecs, tout vert)
- [x] (négatif) Script absent ou suite à code 0 avec une ligne `ECHEC` : comptés en échec, code 1 — test : `bash tests/test_perf.sh` (suites : absent, code menteur)
- [x] Deux suites de 2 s avec un budget de 2 finissent en moins de 3,5 s ; `KIT_PERSO_BUDGET_CPU=1` : même sortie hors durée — test : `bash tests/test_perf.sh` (suites : parallèle, séquentiel)
- [x] (non-régression) Toute la suite du kit passe, `test_hooks.sh` sort en 1 si une sous-suite échoue — test : `bash tests/test_hooks.sh`
- [x] Sur `ls`, `garde-deps.py`, `garde-secret.py --hook pre`, `verifie-runtime.py --hook pre`, `verifie-manifestes.py --hook post` n'importent pas `urllib.request` (`python3 -X importtime`) — test : `bash tests/test_perf.sh` (import : voie rapide)
- [x] Spec à vague L2-L3 aux fichiers disjoints : `vague L2 L3`, `base <HEAD>`, `codeurs` et `env` attendus (`KIT_PERSO_NPROC=8`, `KIT_PERSO_RAM_GIO=6` : `codeurs 2`, `CARGO_BUILD_JOBS=3`) ; lots cochés ignorés ; arrêt à `> Coupure PR` ; lot non marqué : `sequentiel L<n>` ; tout coché : `rien` — test : `bash tests/test_perf.sh` (plan : vague, cochés, coupure, séquentiel, rien)
- [x] `KIT_PERSO_RAM_GIO=2` : `codeurs 1` ; `KIT_PERSO_CODEURS=1` : `codeurs 1` ; `.kit-perso-lots` avec `codeurs 1` et `env PYTEST_ADDOPTS=-n{jobs}` : appliqués ; `Cargo.toml` à la racine : `CARGO_TARGET_DIR=<racine>/target/lot-{lot}` (remplacé par target-par-lot (#79)) — test : `bash tests/test_perf.sh` (plan : RAM, surcharge, config, cargo)
- [x] (négatif) Fichiers partagés (même chemin ou dossier parent), chemin avec `*`, dernier lot parallèle, ligne inconnue dans `.kit-perso-lots` : code 2 avec la raison — test : `bash tests/test_perf.sh` (plan : refus)
- [x] Deux branches parties de la même base, chacune cochant son lot dans la spec et modifiant ses propres fichiers, s'intègrent par `cherry-pick` sans conflit (non-régression : le cas ne vérifie que git) — test : `bash tests/test_perf.sh` (plan : intégration)
- [x] `agents/codeur.md` cite `Base :`, `Env :` et `Lots :` ; `agents/specs.md` cite `(parallèle)` ; `SKILL.md` cite `isolation: "worktree"`, `cherry-pick --abort`, `git worktree remove` ; README a la section `## Budget CPU et lots parallèles` et `KIT_PERSO_BUDGET_CPU` ; version 3.15.0 — test : `bash tests/test_perf.sh` (doc : agents, skill, README) et `bash tests/test_agents.sh` (doc : version)
- [x] Le plugin reste valide — test : `claude plugin validate --strict .`
- [ ] (abandonné le 2026-12-28, remplacé par #81) Sur un dépôt jetable à 3 lots (deux parallèles, un final), `/kit-perso:lots-paralleles` lance 2 codeurs en worktrees, intègre les deux lots, nettoie worktrees et branches (`git worktree list`, `git branch`), et un lot en échec forcé reste avec son worktree cité au rapport — test : manuel (session `claude --plugin-dir <dépôt>`)

## Tests

```
bash tests/test_perf.sh
bash tests/test_hooks.sh
claude plugin validate --strict .
```

## Décisions (validées par l'utilisateur le 2026-12-23)

1. `CARGO_TARGET_DIR` propre à chaque lot par défaut (remplacé par target-par-lot (#79)) ; un `.kit-perso-lots` peut le surcharger.
2. Plafonds gardés : budget 8, codeurs 4, 2 Gio de RAM par codeur.
3. Points chauds non retenus (`verifie-manifestes --hook post`, processus unique par événement) : spec séparée, hors de ce chantier.
4. Le runner auto-hébergé de #47 tourne sur un autre serveur : aucun ajustement du budget.

## Lots

- [x] L1 — Budget CPU (étape 1)
  Fichiers : `scripts/budget-cpu.py`, `tests/test_perf.sh`, `tests/test_hooks.sh`
  Fait quand : cas « budget : … » verts, suite complète verte — `bash tests/test_perf.sh && bash tests/test_hooks.sh`
- [x] L2 — Sous-suites de test_hooks.sh en parallèle, #69 (étape 2)
  Fichiers : `tests/lance-suites.sh`, `tests/test_hooks.sh`, `tests/test_perf.sh`, `tests/test_secrets.sh`
  Fait quand : cas « suites : … » verts, suite complète verte — `bash tests/test_perf.sh && bash tests/test_hooks.sh`
- [x] L3 — Import paresseux de urllib dans les hooks (étape 3)
  Fichiers : `hooks/deps_communs.py`, `hooks/verifie-runtime.py`, `tests/test_perf.sh`
  Fait quand : cas « import : … » verts, suite complète verte — `bash tests/test_perf.sh && bash tests/test_hooks.sh`
- [x] L4 — Plan des lots et skill lots-paralleles (étape 4)
  Fichiers : `skills/lots-paralleles/SKILL.md`, `skills/lots-paralleles/plan-lots.py`, `tests/test_perf.sh`
  Fait quand : cas « plan : … » verts, plugin valide — `bash tests/test_hooks.sh && claude plugin validate --strict .`
- [x] L5 — Agents, README, CHANGELOG, version 3.15.0 (étape 5)
  Fichiers : `agents/codeur.md`, `agents/specs.md`, `README.md`, `CHANGELOG.md`, `.claude-plugin/plugin.json`, `tests/test_perf.sh`
  Fait quand : cas « doc : … » verts, suite complète verte, plugin valide — `bash tests/test_hooks.sh && claude plugin validate --strict .`

> Coupure PR

- [ ] L6 — Validation manuelle en vraie session (étape 6) — abandonné le 2026-12-28, remplacé par #81
  Fichiers : la spec (critère manuel coché, `Statut : livrée`, `git mv` vers `docs/specs/archives/`)
  Fait quand : l'utilisateur confirme le critère manuel — `bash tests/test_hooks.sh`
