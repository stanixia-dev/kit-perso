# Flux « PR en draft » : sauvegarder tôt, lancer la CI à la relecture OK

Statut : en cours

## Objectif

La PR d'une branche `claude/<sujet>` est ouverte en draft dès son premier commit, puis chaque commit suivant (spec, lot) est poussé sans déclencher de CI. Après relecture OK, l'orchestrateur passe la PR en prête (`gh pr ready`), ce qui lance la CI, qu'il suit ; l'utilisateur fusionne. Buts : suivre l'avancement sur GitHub, sauvegarder le travail, ne pas occuper un runner auto-hébergé unique à chaque commit.

## Hors périmètre

- CI du kit lui-même (`.github/workflows/deps.yml`, `tests.yml`) : inchangée (modification interdite sans demande explicite). À proposer à l'utilisateur : ajouter `types: [opened, synchronize, reopened, ready_for_review]` et le saut des drafts, ce qui demande aussi d'assouplir le test `tests.yml : un seul type d'événement PR, sans if:` de `tests/test_manifestes.sh`.
- Régénérer la CI des projets existants : on le signale (CHANGELOG, README, skill `brouillon`), on ne le fait pas.
- `garde-git`, `garde-secret`, `garde-deps` : aucune modification. Aucune règle n'est assouplie.
- Le `~/.claude/CLAUDE.md` de l'utilisateur : texte proposé plus bas, non appliqué.

## Conception

**Découpe** : deux skills plutôt qu'une skill à deux modes, parce que leurs conditions diffèrent (le brouillon n'exige pas de relecture, `livrer` l'exige toujours). La garde « relecture OK » de `livrer` reste ainsi intacte et chaque description dit à l'orchestrateur quand lancer quoi.
- `brouillon` (nouvelle, invocable par le modèle) : push + PR draft si absente. Aucune CI ne doit partir.
- `livrer` (modifiée) : après relecture OK, push, corps complet, `gh pr ready` (ou `gh pr create` si pas de PR), suivi de la CI.

**Hooks vérifiés** (lecture de `hooks/garde-git.py`) : aucun hook ne lie le push à la relecture. Seule la skill `livrer` et le CLAUDE.md de l'utilisateur l'imposent. `garde-git` laisse passer `git push -u origin claude/x`, `gh pr create`, `gh pr edit`, `gh pr ready` et `gh pr view`, et refuse `gh pr merge`/`close`/`review --approve`, le push forcé et le push sur `main`. `garde-secret` scanne avant chaque `git push` et `gh pr create`, `--draft` compris : c'est le filet des pushs non relus, et il ne change pas. Un seul hook gêne : `rappel-clear` émet « PR créée… ne commence pas d'autre tâche » après tout `gh pr create`, donc après un draft, et même après `gh pr create --help` (constaté en préparant cette spec). Il doit se taire sur `--draft`/`-d`/`--help`/`-h` et parler après `gh pr ready` (sauf `--undo`). C'est un rappel, pas un garde-fou : rien n'est affaibli.

**Règle des pushs** : tant que la PR est draft, `brouillon` pousse sans relecture. Une fois la PR prête, tout push lance la CI, donc il passe par `livrer` (relecture OK exigée). `brouillon` refuse de pousser si la PR de la branche existe et n'est plus draft.

**Workflows générés par `ci-projet`** :
- `modele-tests.yml` : `pull_request:` reçoit `types: [opened, synchronize, reopened, ready_for_review]` (sans `types`, `ready_for_review` ne déclenche rien). `push: branches: [main]` ne change pas.
- `modele-deps.yml` : même `types` sous `pull_request_target:` et `if: ${{ !github.event.pull_request.draft }}` sur le job `deps`.
- `genere-ci.py` : chaque job de `kit-perso-tests.yml` porte la condition `!github.event.pull_request.draft`. Job simple : `if: ${{ !github.event.pull_request.draft }}`. Job filtré : `if: ${{ !github.event.pull_request.draft && needs.filtre.outputs.<nom> == 'true' }}`. `filtre` : `if: ${{ !github.event.pull_request.draft }}`. `resume` : `if: ${{ !cancelled() && !github.event.pull_request.draft }}`. Une constante unique sert pour toutes ces conditions.
- Sur `push` vers `main`, `github.event.pull_request` est absent : la condition vaut vrai et tout tourne. Un `if` au niveau du job est évalué par GitHub sans runner : une PR draft ne prend donc pas le runner.
- Check obligatoire sauté sur une PR draft : GitHub le compte réussi, mais une PR draft ne se fusionne pas. Le passage en prête relance `deps` et `resume` sur le même SHA (nouveau run, en attente tant qu'il tourne). À écrire au README.
- Projets existants : tant que leur CI n'est pas régénérée, chaque push d'un draft lance la CI complète (fonctionnel, mais le runner reste occupé).

**Suivi de la CI dans `livrer`** : des runs sautés, créés pendant la phase draft, peuvent exister sur le même commit, et la boucle actuelle (`--commit "$C"`, « tous terminés ») les prendrait pour un vert. On note donc `T0=$(date -u +%Y-%m-%dT%H:%M:%SZ)` juste avant l'action qui lance la CI : `gh pr ready` si la PR est draft, `gh pr create` s'il n'y a pas de PR, le push si la PR est déjà prête. La boucle ne garde ensuite que `[.[] | select(.createdAt >= "<T0>" and .conclusion != "skipped")]`. L'état du shell ne persiste pas d'un appel Bash à l'autre : la valeur de T0 est affichée, puis recopiée littéralement dans la commande de la boucle. Les messages actuels (aucun run, `queued` > 5 min, plafond de 10 min, rouge) et la commande de revérification, filtrée de la même façon, sont conservés.

**Points de design incertains (avec recommandation)** :
1. Plan GitHub : la doc de `gh pr ready --undo` dit « If supported by your plan ». Les PR draft sur un dépôt privé ne sont peut-être pas disponibles en plan gratuit (non vérifié). Recommandation : si `gh pr create --draft` échoue, ne pas réessayer sans `--draft` (la CI partirait), citer stderr et s'arrêter sur « branche poussée sans PR ». Un push de branche sans PR ne déclenche ni `pull_request` ni `pull_request_target` ; `livrer` ouvrira la PR plus tard.
2. Après le passage en prête, un correctif peut rester sur une PR prête (le push suivant passe par `livrer`) ou la repasser en draft (`gh pr ready --undo`). Recommandation : rester en prête, c'est plus simple, et `brouillon` refuse déjà ce cas.
3. Tests dans `brouillon` : le codeur ne commite que des lots verts et le brouillon n'est qu'une sauvegarde. Recommandation : ne pas relancer les tests et garder le scan `garde-secret`.
4. Filtre `createdAt >= T0` : il dépend de l'horloge locale. Si elle avance, les runs du passage en prête sont exclus : « aucun run » au bout de 10 min, un échec visible et sans faux vert. Course résiduelle : `livrer` pousse de nouveaux commits sur un draft et le run sauté est créé après T0. Elle est couverte par `.conclusion != "skipped"` si GitHub conclut `skipped` un run dont tous les jobs sont sautés (non vérifié). Recommandation : accepter. `brouillon` pousse après chaque commit, donc le push de `livrer` ne pousse en général rien.
5. `gh pr ready` avec un jeton à droits fins passe par GraphQL (non vérifié). Recommandation : un critère manuel sur un vrai dépôt.

## Fichiers

- `skills/brouillon/SKILL.md` — créer — skill décrite ci-dessus (étape 3).
- `skills/livrer/SKILL.md` — modifier — description, étapes 5-8 : état de la PR, `gh pr edit` + `gh pr ready`, T0, boucle filtrée.
- `skills/ci-projet/modele-tests.yml` — modifier — `types` sous `pull_request:`.
- `skills/ci-projet/modele-deps.yml` — modifier — `types` sous `pull_request_target:`, `if` draft sur `deps`.
- `skills/ci-projet/genere-ci.py` — modifier — condition draft sur `filtre`, les jobs de tests et `resume` ; docstring.
- `skills/ci-projet/SKILL.md` — modifier — étape 4 : PR draft sautées, projets existants à régénérer.
- `hooks/rappel-clear.py` — modifier — muet sur `--draft`/`-d`/`--help`/`-h`, actif après `gh pr ready` (hors `--undo`).
- `agents/codeur.md` — modifier — ligne « Ne pousse pas » : l'orchestrateur pousse en draft (`brouillon`), puis passe en prête après relecture (`livrer`).
- `agents/relecteur.md` — modifier — description : « avant push » devient « avant le passage en prête de la PR ».
- `README.md` — modifier — 5 skills (ligne Vérification), exception `brouillon` à la règle `disable-model-invocation`, section « PR en draft » (flux, check sauté sur draft, projets à régénérer), section CI des projets (`ready_for_review`), paragraphe Détection.
- `tests/test_ci_projet.sh` — modifier — cas des étapes 1 et 3.
- `tests/test_hooks.sh` — modifier — cas `rappel-clear` et `garde-git` de l'étape 2.
- `CHANGELOG.md`, `.claude-plugin/plugin.json` — modifier — 3.13.0.

## Étapes

1. `ci-projet` : modèles et `genere-ci.py` comme dans la Conception. Dans `tests/test_ci_projet.sh` : `draft : types ready_for_review` (les deux fichiers), `draft : chaque job saute les drafts` (nombre de jobs `^  [a-z]+:$` = nombre de lignes `if:` de job contenant `!github.event.pull_request.draft`, pour `tout`, la config filtrée et `--sans-tests`), `draft : resume garde !cancelled()`. Les tests existants (dont « un événement par workflow, sans if ») restent verts.
2. `rappel-clear.py` et ses tests dans `tests/test_hooks.sh` : muet sur `gh pr create --draft --fill`, `gh pr create -d`, `gh pr create --help`, `gh pr ready --undo 3` ; `/clear` après `gh pr ready 3` et `gh pr create --fill`. Ajout à la liste « garde-git laisse passer » : `gh pr create --draft --fill`, `gh pr ready 3`, `gh pr edit 3 --body-file f`, `gh pr view --json number,isDraft,state`, et la nouvelle boucle filtrée de `livrer`.
3. Skills. `brouillon` : (1) refus si la branche ne commence pas par `claude/` ou si `git status --porcelain` n'est pas vide ; `gh pr view --json number,isDraft,state` : PR `OPEN` non draft → refus « PR déjà prête : un push lancerait la CI ; relecture OK puis livrer », PR `MERGED`/`CLOSED` → refus « nouvelle branche nécessaire ». (2) `git fetch -q origin main` ; si des workflows existent sur `origin/main` et que `git grep -q ready_for_review origin/main -- .github/workflows` échoue : `CI : workflows sans saut des drafts : chaque push lance la CI (régénère avec /kit-perso:ci-projet)`. (3) `git push -u origin <branche>`. (4) Pas de PR : `gh pr create --draft`, titre en français, corps Quoi / Pourquoi / Spec / Tickets (`Refs #a`) + ligne d'attribution ; en cas d'échec, appliquer le point incertain 1. (5) Fin : lien de la PR (ou « branche poussée sans PR »), « draft, CI non lancée », pas de rappel `/clear`. Interdit : `--force`, `gh pr merge`, `gh pr ready`, tout push sur `main`. `livrer` : mêmes étapes 1-4 ; nouvelle étape « état de la PR » (`gh pr view`) avant le push ; étape 6 selon l'état (aucune PR : `gh pr create` non draft ; draft : `gh pr edit <n> --body-file` avec le corps complet, puis `gh pr ready <n>` ; prête : `gh pr edit` seul) ; T0 et boucle comme dans la Conception. Codeur, relecteur, README, `ci-projet/SKILL.md`. Tests de texte dans `tests/test_ci_projet.sh`.
4. `plugin.json` passe en 3.13.0. Entrée CHANGELOG `## 3.13.0 — <date>` : flux draft, skill `brouillon`, `rappel-clear`, et la mention « projets existants : relancer /kit-perso:ci-projet et recopier les workflows ».

## Critères d'acceptation

- [ ] Les deux workflows générés se déclenchent sur `ready_for_review` — test : `bash tests/test_ci_projet.sh`, cas `draft : types ready_for_review`
- [ ] Chaque job généré (deps, filtre, rust/node/python, resume) saute les PR draft, avec ou sans filtre et avec `--sans-tests` — test : `bash tests/test_ci_projet.sh`, cas `draft : chaque job saute les drafts`
- [ ] (négatif) `resume` ne tourne pas sur un draft même si `!cancelled()` est vrai (condition combinée) — test : `bash tests/test_ci_projet.sh`, cas `draft : resume garde !cancelled()`
- [ ] (non-régression) Un événement par workflow, aucun `github.event_name`, propriétés de sécurité inchangées — test : `bash tests/test_ci_projet.sh`, cas `un événement par workflow, sans if` et `propriétés de sécurité de kit-perso-*.yml`
- [ ] (négatif) `rappel-clear` reste muet après `gh pr create --draft`, `-d`, `--help` et `gh pr ready --undo` — test : `bash tests/test_hooks.sh`, cas `rappel-clear muet sur draft/help/undo`
- [ ] `rappel-clear` rappelle `/clear` après `gh pr ready <n>` — test : `bash tests/test_hooks.sh`, cas `rappel-clear après gh pr ready`
- [ ] (non-régression) `rappel-clear` rappelle `/clear` après `gh pr create --fill` — test : `bash tests/test_hooks.sh`, cas `rappel-clear après gh pr create`
- [ ] (non-régression) `garde-git` bloque toujours `gh pr merge`, `gh pr close` et le push sur `main`, et laisse passer les commandes de l'étape 2 — test : `bash tests/test_hooks.sh`
- [ ] `brouillon` existe, ouvre en `--draft` et ne contient pas `gh pr ready` ; (négatif) elle refuse une PR déjà prête et ne réessaie pas sans `--draft` — test : `bash tests/test_ci_projet.sh`, cas `brouillon : draft et refus`
- [ ] `livrer` passe la PR en prête et filtre la boucle sur `createdAt` et `skipped` ; la détection de la CI reste avant le push — test : `bash tests/test_ci_projet.sh`, cas `livrer : gh pr ready et boucle filtrée`, `livrer : détection avant le push`
- [ ] (non-régression) La version de `plugin.json` est celle de la première entrée du CHANGELOG, en 3.13.0 — test : `bash tests/test_agents.sh`
- [ ] Sur un dépôt réel avec la CI régénérée, un push sur une PR draft ne lance aucun job ; `gh pr ready` lance `deps` et les tests — test : manuel (onglet Actions, jobs « skipped » puis lancés)
- [ ] `gh pr create --draft` et `gh pr ready` fonctionnent avec le jeton de l'utilisateur — test : manuel (première livraison par le nouveau flux)

## Tests

```
bash tests/test_ci_projet.sh
bash tests/test_agents.sh
bash tests/test_hooks.sh   # lance aussi toutes les autres suites
```

## Questions ouvertes

- Nom de la nouvelle skill : `brouillon` (recommandé), ou autre ?
- Les dépôts privés concernés sont-ils sur un plan qui accepte les PR draft ? Sinon, le repli « branche poussée sans PR » s'appliquera à chaque fois.

## Proposition pour le CLAUDE.md de l'utilisateur

À proposer, ne pas appliquer. Dans le tableau, ligne Relecture, colonne « Quand » : « Avant le passage en prête de la PR ». Remplacer la puce « Pour livrer : … » par :

> - Pour sauvegarder : après chaque commit d'une branche `claude/<sujet>` (spec ou lot), lance toi-même la skill `kit-perso:brouillon`, sans me demander. Elle pousse la branche et ouvre la PR en draft au premier push, sans lancer la CI. Ce push n'exige pas de relecture.
> - Pour livrer : dès que la relecture est OK sur le HEAD, lance toi-même la skill `kit-perso:livrer`. Elle passe la PR en prête (`gh pr ready`), ce qui lance la CI, puis la suit. Une fois la PR prête, tout nouveau push attend une nouvelle relecture OK et passe par `livrer`. Si une skill est refusée (kit pas encore à jour), rappelle-moi de la lancer. Ne fais pas `git push`, `gh pr create` ni `gh pr ready` à la main.

Section « Fin de livraison », remplacer « Après `gh pr create` » par « Après `livrer` (PR passée en prête) ». Conséquence à connaître : la branche est poussée dès le premier commit, donc la règle « ne pas réécrire une branche poussée » s'applique dès ce moment (correctifs = nouveaux commits).

## Lots

- [ ] L1 — CI générée qui saute les drafts (étape 1)
  Fichiers : `skills/ci-projet/modele-tests.yml`, `skills/ci-projet/modele-deps.yml`, `skills/ci-projet/genere-ci.py`, `tests/test_ci_projet.sh`
  Fait quand : cas `draft : *` verts — `bash tests/test_ci_projet.sh`
- [ ] L2 — rappel-clear adapté au draft (étape 2)
  Fichiers : `hooks/rappel-clear.py`, `tests/test_hooks.sh`
  Fait quand : cas `rappel-clear *` et `garde-git laisse passer gh pr *` verts — `bash tests/test_hooks.sh`
- [ ] L3 — skills brouillon et livrer, agents, README (étape 3)
  Fichiers : `skills/brouillon/SKILL.md`, `skills/livrer/SKILL.md`, `skills/ci-projet/SKILL.md`, `agents/codeur.md`, `agents/relecteur.md`, `README.md`, `tests/test_ci_projet.sh`
  Fait quand : cas `brouillon : *` et `livrer : *` verts — `bash tests/test_ci_projet.sh`
- [ ] L4 — version 3.13.0 et CHANGELOG (étape 4)
  Fichiers : `.claude-plugin/plugin.json`, `CHANGELOG.md`
  Fait quand : version et CHANGELOG concordent, toutes suites vertes — `bash tests/test_hooks.sh`
