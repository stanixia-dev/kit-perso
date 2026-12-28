# Changelog

## 3.19.0 — 2026-12-27

- Lots parallèles : chaque lot d'un projet Rust compile dans son propre dossier `target/lot-L<n>` au lieu du `target/` partagé, où un lot compilait par-dessus un autre ; la skill supprime ce dossier après le lot (#79).
- `.kit-perso-lots` : `{lot}` utilisable dans les lignes `env` ; quand `CARGO_TARGET_DIR` le contient, le nombre de codeurs est plafonné à un par 4 Gio de disque libre (#79).

## 3.18.0 — 2026-12-24

- Alerte de contexte : au `Stop`, `hooks/alerte-contexte.py` signale un contexte au-dessus de 100 000 tokens (`KIT_PERSO_SEUIL_CONTEXTE`), puis tous les 50 000.
- Agent `relecteur-leger` pour revérifier un correctif unique ; le relecteur ajoute `Relu sur : <sha>` ; la règle de relecture est donnée à la session principale au `SessionStart` ; `livrer` admet son OK.
- `livrer` suit la CI avec `scripts/suivi-ci.py` (un appel en arrière-plan, résumé court) au lieu d'une boucle shell.
- `garde-deps` : lectures de chemins protégés admises (`python3 -I -c`, `python3 -m json.tool`, `with open(…) as f`) ; désormais refusés : heredoc vers un interpréteur qui cite un chemin protégé (hors Python en lecture seule), `find -fprint`, `-fprint0`, `-fprintf`, `-fls` vers un chemin protégé.

## 3.17.2 — 2026-12-24

- CI du kit : `tests.yml` et `deps.yml` sautent les PR draft et se lancent au passage en prête (`ready_for_review`) ; la garde draft est la seule condition admise dans ces workflows (#68).

## 3.17.1 — 2026-12-23

- Contre-test : les liens de workspace npm des `node_modules` visent les paquets du clone, liens absolus vers un fichier compris ; un lien relatif de `.bin` sortant du dépôt reste résolu, et les caches d'outils (`.cache`, `.vite`, `.vite-temp`, `.vitest`) d'un `node_modules` recréé dans le clone ne sont plus liés à l'origine (#61).

## 3.17.0 — 2026-12-23

- `garde-secret` : un script de banc déclaré peut aussi être lancé par `cd <worktree> && <script>` dans un autre worktree du même dépôt, si le script et ses dépendances de ce worktree ont les empreintes déclarées dans le `.garde-secret-exceptions` de la racine de la session ; les cibles de filtre sont celles du worktree ; la liste de `git worktree list` n'est pas crue sur parole, chaque worktree est vérifié par `git rev-parse` (#59).
- `garde-secret` : les valeurs des fichiers `masque` et `.env` de chaque worktree du dépôt sont aussi masquées dans les sorties (#59).
- `garde-secret` : `cd <racine> && <script>` est refusé quand un `..` après un lien symbolique mènerait le shell dans un autre dossier que celui contrôlé (#59).

## 3.16.1 — 2026-12-23

- Corrige le faux positif « sed s///e » de `garde-deps` : les délimiteurs échappés et les commandes enchaînées sont pris en compte, et le drapeau `e` est aussi détecté après une adresse ou une espace (#60).
- `garde-deps` : un `sed` qui répète des crochets (`[[:space:]]`) n'emballe plus l'analyse au point de dépasser le délai du hook ; la commande `e` sans argument et les adresses `\,re,`, `/re/I`, `/re/M` ou à crochets ne contournent plus la détection (#60).

## 3.16.0 — 2026-12-23

- Rapports des agents : `codeur` et `relecteur` ne rendent le leur qu'une fois leurs tâches d'arrière-plan terminées ou arrêtées (ligne `Arrière-plan : aucun`, #62).
- SHA testé : le `codeur` rapporte `Testé sur : <sha court>` ; le `relecteur` le compare au HEAD et relance les tests s'il manque ou diffère (mineur ; bloquant s'il ne peut pas les relancer) (#63).

## 3.15.0 — 2026-12-23

- Budget CPU commun (`scripts/budget-cpu.py`, variable `KIT_PERSO_BUDGET_CPU`) : les sous-suites de `tests/test_hooks.sh` tournent en parallèle (#69), ses cas réussis sont muets et il finit par un bilan.
- Lots parallèles : marqueur `(parallèle)` dans les specs, skill `/kit-perso:lots-paralleles` (un codeur par worktree, intégration par cherry-pick), réglages `KIT_PERSO_CODEURS` et `.kit-perso-lots`.
- Hooks : `urllib.request` n'est plus importé que pour interroger le réseau (40 à 55 ms de moins par hook concerné).

## 3.14.0 — 2026-12-23

- Tags et releases automatiques : un workflow `release` crée le tag `v<version>` et publie la release GitHub (section du CHANGELOG) à chaque fusion sur `main`, avec rattrapage manuel d'une version par lancement. README : section « Tags et releases ».
- Le fichier `.github/workflows/release.yml` est posé par l'utilisateur, jamais écrit par un agent (contenu de référence dans `docs/specs/archives/tags-releases.md`).

## 3.13.0 — 2026-12-23

- Flux « PR en draft » : nouvelle skill `/kit-perso:draft` (pousse après chaque commit et ouvre la PR en draft, sans CI ni relecture) ; `livrer` passe la PR en prête (`gh pr ready`) après relecture OK et ne suit que les runs créés depuis, hors `skipped`. ci-projet : les workflows se déclenchent sur `ready_for_review` et tous leurs jobs sautent les PR draft. `rappel-clear` : muet sur `gh pr create --draft`, `gh pr ready --undo` et l'aide, actif après `gh pr ready`.
- Projets existants : relancer /kit-perso:ci-projet et recopier les workflows, sinon chaque push d'un draft lance la CI.

## 3.12.0 — 2026-12-23

- regles-agents : nouvelle règle commune aux 4 agents, ne rien affirmer sans l'avoir vérifié (existence d'un fichier, symbole, commande ou version contrôlée avant de le citer, sauf ce qui est proposé à la création), sources citées au rapport, non vérifié marqué comme tel.

## 3.11.0 — 2026-12-23

- Agents sobres : les 4 agents ne chargent plus le CLAUDE.md global (`omitClaudeMd`) ni Skill, Agent ou outils MCP (`disallowedTools`) ; `explorateur` est borné à 20 tours. Nouveaux hooks : `regles-agents` (SubagentStart, règles par agent, complétables par `regles-locales.md`), `arbre-propre` (SubagentStop, relance une fois le codeur à l'arbre sale) et `alerte-disque` (SessionStart, seuil `KIT_PERSO_SEUIL_DISQUE`, défaut 85). README : section « Agents sobres ».

## 3.10.0 — 2026-11-27

- ci-projet : le job `deps` de `kit-perso-deps.yml` suit la ligne `runs-on` de `.kit-perso-ci` (défaut `ubuntu-24.04` ; inchangé avec `--sans-tests`) ; avertissement stderr en mode auto-hébergé. README : puce « `deps` sur runner auto-hébergé » (#47).

## 3.9.0 — 2026-11-26

- ci-projet : fichier facultatif `.kit-perso-ci` (`runs-on`, `chemins <job> <motif>…`), cache Cargo et npm (`actions/cache` épinglé sur runner hébergé, répertoire persistant `CARGO_TARGET_DIR` sur runner auto-hébergé), job `filtre` fail-safe (`filtre-chemins.py`), job `resume` toujours généré (checks à exiger : `deps` + `resume`) et `concurrency` dans `kit-perso-tests.yml`. README : section « CI rapide » et 2e runner (#47).

## 3.8.0 — 2026-11-26

- Mémoire durable : règle à coller dans `~/.claude/CLAUDE.md` (README, section « Mémoire ») et skill `/kit-perso:archiver-memoire`, qui copie `memory/` dans `historique/<date>-memoire/`, signale les lignes d'index de plus de 150 caractères et les fichiers de plus de 3 Ko, et propose une réécriture au durable après accord (#45).

## 3.7.0 — 2026-11-26

- Banc exigé : directive `exige <script> <glob> <date> <raison>` de `.garde-secret-exceptions` et option `garde-secret.py --exige` ; si le diff touche un glob déclaré, le relecteur bloque tant que la suite n'a pas tourné verte sur le HEAD (ligne `Banc :` du codeur ou relancement), `livrer` ajoute une section Banc à la PR. Sans directive, rien ne change (#43).

## 3.6.2 — 2026-11-26

- `codeur` : chaque commit contient le correctif et son test (`git show --stat` avant de rendre) ; le rapport donne le SHA du HEAD testé et le temps passé en boucles tests/banc. README : section « Brief du codeur » (la ligne `Autorisations` vaut avec ou sans lots) et nettoyage manuel du cache du plugin (#48).

## 3.6.1 — 2026-11-26

- Brief : ligne facultative `Autorisations : <autorisation explicite, date>` reportée par l'orchestrateur ; `codeur` s'arrête et le signale au rapport si une action est refusée malgré une autorisation listée, sans contournement (#44).

## 3.6.0 — 2026-11-26

- garde-secret : directive `depend <script> <chemin> <sha256> <date> <raison>` ; l'empreinte des fichiers et dossiers dont dépend un script de banc est contrôlée à chaque lancement (refus nommant les fichiers modifiés), et `--empreintes` affiche les lignes à jour sans écrire le fichier (#33).

## 3.5.1 — 2026-11-26

- `contre-test.sh` : la base Rust se compile dans `$R/target/contre-test` (sauf `CARGO_TARGET_DIR` déjà défini) au lieu du `target/` partagé, dont les artefacts plus récents que les sources faisaient échouer `cargo test` sur la branche (#40) ; les `node_modules` non suivis des sous-dossiers (workspaces npm) sont liés dans le clone, en plus de celui de la racine (#41).

## 3.5.0 — 2026-11-26

- garde-secret : directive `filtre <script> <glob> <date> <raison>` ; un script de banc déclaré accepte un argument, une cible `[a-z0-9-]` tirée des fichiers qui correspondent au glob, pour itérer sur une seule cible. Citer le nom du script dans le texte entre guillemets d'un `gh issue|pr create|edit|comment` ou d'un `git commit` n'est plus refusé. `codeur` : itère sur une cible, suite complète une fois avant de rendre (#42).

## 3.4.2 — 2026-11-26

- `livrer` : suivi de la CI via `gh run list --json` (REST, compatible jeton fin) au lieu de `gh pr checks --watch`, par une boucle `until` en arrière-plan ; le 403 « Upgrade to GitHub Pro » des rulesets/protection est reconnu (« plan gratuit : checks obligatoires indisponibles ») ; un run `queued` depuis plus de 5 min (mesuré par la boucle, filtrée sur le commit) est signalé, tout comme le plafond de 10 min atteint ; toute conclusion hors `success`/`skipped`/`neutral` est rouge (« runner occupé ou hors ligne ») avec la commande de revérification (#46).

## 3.4.1 — 2026-11-10

- `livrer` : n'est plus réservée à l'utilisateur (`disable-model-invocation` retiré). L'orchestrateur la lance de lui-même dès que la relecture est OK ; la fusion de la PR reste à l'utilisateur.

## 3.4.0 — 2026-11-10

- Contre-tests : nouveau `scripts/contre-test.sh` (rejoue les tests nouveaux de la branche sur la merge-base, clone jetable, codes 0 rouge / 1 vert / 2 erreur / 3 aucun test). Les agents `specs` (marqueurs `— test :`, `(négatif)`, `(non-régression)`, `(fumée)`), `codeur` (tests d'abord) et `relecteur` (contre-test, correspondance critère-test) appliquent la règle.

## 3.3.1 — 2026-11-09

- garde-secret : un script de banc déclaré peut aussi être lancé après `cd <racine> &&` (de n'importe quel dossier), suivi de `2>&1` et/ou d'un seul filtre de lecture `tail`, `head` ou `grep` (arguments sans `$`, backtick, `;`, `&`, `|`, `<`, `>`). Mêmes vérifications qu'avant (empreinte, lien symbolique, hôte non local, racine) ; le message de refus indique la forme admise.
- garde-git : `gh api` n'est contrôlé que s'il est en position de commande ; son texte dans un heredoc, un argument entre guillemets ou un commentaire n'est plus bloqué. Commande non analysable (heredoc mal formé, `$'`, `${`, eval, `bash -c`, `sh -c`) : contrôle inchangé.

## 3.3.0 — 2026-11-05

- Runtime Node contrôlé : nouveau `verifie-runtime.py` (refuse un Node plus ancien que la dernière version de sécurité de sa branche, index nodejs.org, cache, `--ci` fail-closed) et hook PreToolUse Bash local (fail-open). `/kit-perso:ci-projet` : le job `node` utilise `actions/setup-node` sur `.nvmrc` (`check-latest`), impose `engines` et lance le contrôle ; génération de `.nvmrc` et `.npmrc` s'ils sont absents (#34).

## 3.2.0 — 2026-11-04

- garde-secret : directives `script` et `masque` dans `.garde-secret-exceptions`. Un script de banc local déclaré avec son `sha256` peut être lancé tel quel par l'agent (sans argument, depuis la racine, sans lien symbolique, URL locales seulement) ; toute autre mention en Bash et toute écriture du script sont refusées ; les valeurs des fichiers `masque` sont masquées dans les sorties. Durcissements : écriture du script refusée même depuis un `cwd` hors du dépôt, autorités d'URL vides ou `[::1]` suivi d'autre chose que `:port` refusées, mentions du script entre guillemets ou par joker refusées (#31).

## 3.1.4 — 2026-11-04

- garde-deps : la licence OFL-1.1 (polices libres : Google Fonts, Fontsource), ses variantes `OFL-1.1-RFN` / `OFL-1.1-no-RFN` et le classifieur PyPI correspondant sont acceptés ; README et relecteur mis à jour (#26).
- verifie-manifestes : les dépendances vers un paquet d'un workspace npm (spec `*`, `""`, `x` ou version exacte du membre, hors alias `npm:`, avec `workspaces` à la racine) ne sont plus cherchées sur le registre ni bloquées en `--ci`, à condition que le `package-lock.json` de la racine prouve le lien (`link: true`, `resolved` vers le dossier du membre, aucune copie non liée). Sans lockfile, la vérification reste normale (#27).

## 3.1.3 — 2026-11-03

- garde-deps : le script de `sed -i` (valeur de `-e`/`--expression` ou de leurs préfixes et formes collées, sinon premier argument non-option) n'est plus pris pour une cible d'écriture ; `-f`/`--file` fournit le script, aucun argument n'est alors retiré. Le script reste une cible s'il contient une commande `w` ou `s///w` vers un chemin protégé, et une commande `e` (`1e cmd`) est analysée comme du shell. `sed -i … <chemin protégé>` reste bloqué. `perl -i` reste traité comme avant (son script peut écrire n'importe où).
- garde-deps : une apostrophe entre guillemets doubles (`echo "it's $(npm i x)"`) ne masque plus la substitution qui suit ; un `#` dans des backticks ne masque plus la suite ; `find -exec`/`-execdir`/`-ok`/`-okdir` (y compris après un premier `-exec … \;`) font analyser la commande lancée comme une commande complète (paquets, écritures protégées, `sh -c`).
- garde-deps : un seul analyseur de guillemets et de substitutions (`parcours()`) pour heredocs, substitutions et commentaires ; `saute_options` et `arguments` fusionnées (`sans_options`).

## 3.1.2 — 2026-11-03

- garde-git et garde-secret : les options `gh` placées avant ou entre les sous-commandes (`gh -R o/r pr merge`, `gh pr -R o/r merge`, `gh pr --body x merge`) ne contournent plus les règles (`merge`, `approve`, `api`, `issue`, `auth token`, `pr create`).
- garde-git : `-c`, `--config-env` et `--exec-path` devant `git push` sont bloqués, ainsi que `-c alias.*` pour toute sous-commande ; options globales à valeur (`--namespace`…) reconnues.
- garde-git : `git push --all` / `--branches`, refspec `*`, `HEAD`/`@` sur main, abréviations d'options longues (`--del`, `--mirr`, `--ex=`…) et groupes d'options courtes (`-ud`) sont bloqués.
- garde-secret : un chemin contenant un blanc (`cat "mon dossier/.env"`) est contrôlé ; le CLI (utilisé par le relecteur) est fail-closed : une erreur interne ou un fichier illisible sort en 2, jamais en 0 silencieux.
- verifie-manifestes : une erreur interne en CLI sort en 2 avec la trace, au lieu de « conforme ».
- deps_communs : une réponse de registre mal formée donne « vérification impossible » au lieu de laisser passer.
- garde-deps : `.github/./workflows` et `.github//workflows` sont traités comme `.github/workflows`.
- README : le check à rendre obligatoire est `deps / deps` (et non plus `tests / deps`) ; résidus `sandbox` retirés des tests.
- Correctif : commandes déjà interdites par les règles, détection complétée. Résiduels : `git config alias.x …` puis `git x`, `-C`/`--git-dir` vers un dépôt dont la config exécute du code.

## 3.1.1 — 2026-11-03

- `ci-projet` : la consigne « Require status checks » ne liste plus `pull_request`, `push` ni `contents`, seulement `deps` et les jobs de tests réels (#22).
- garde-deps : `python3 <script du plugin installé>` n'est plus bloqué comme une écriture ; les arguments suivants (et les redirections) vers un chemin protégé le restent ; le script doit résoudre (`realpath`) sous `~/.claude/plugins/` (#21).
- garde-deps bloque `git clone`, `git worktree add` et `git init` vers un chemin protégé.
- La CI du kit est séparée en deux workflows, `deps` et `tests`, un événement chacun (#20).

## 3.1.0 — 2026-11-03

- Skill `ci-projet` : génère hors de `.github/` le workflow CI kit-perso d'un projet (job `deps` fail-closed avec kit public à SHA figé, jobs de tests rust/node/python selon les manifestes) ; l'utilisateur le copie et le commite (#16).
- `livrer` et l'agent `specs` signalent un dépôt sans CI, sans le job `deps` ou à checks non obligatoires, et distinguent « pas de CI configurée » de « CI configurée mais pas déclenchée » (#17).
- Mineur : ajout d'un skill ; `livrer` ne bloque pas davantage.

## 3.0.1 — 2026-11-03

- garde-git détecte `gh` et `git push` derrière `timeout`, `nice`, `xargs`, `sudo`, `stdbuf`, `env`, `command`, `eval`, `bash -c`, un sous-shell `( )`, `$( )` ou des backticks, ainsi que derrière `exec -a`, `setsid`, `ionice`, `doas`, `chrt`, `taskset`, `flock`, `unbuffer`, `watch` et `find -exec` ; une affectation devant `eval`/`bash -c` reste refusée ; un shell alimenté par l'entrée standard (pipe, heredoc, `<<<`) avec `gh` ou `git push` est bloqué ; le corps des heredocs est analysé ligne à ligne (`$( )` et backticks y restent littéraux si le délimiteur est entre guillemets), `\x` et les commentaires `#` sont ignorés. Règle simple pour les exécuteurs de chaîne (`eval`, `bash|sh|zsh|dash|ksh -c`/`-s`/stdin, `busybox sh`, `watch`, `flock -c`, `find -exec sh -c`, `xargs sh`) : le texte brut de la commande entière est bloqué s'il contient le mot `gh` ou `git push` ; faux positifs admis (ex. `bash -c 'echo gh'` est bloqué).

Limites : la détection n'est pas étanche face à l'obfuscation (`${x}h`, `base64 -d | bash`, `source /dev/stdin`, `. <(…)`, une apostrophe ouverte dans `"$( … )"`, autres interpréteurs que bash/sh/zsh/dash/ksh via busybox). C'est un garde-fou contre les erreurs de l'IA, pas une frontière de sécurité.

## 3.0.0 — 2026-11-03

- `gh api` en liste blanche : lecture libre, écriture limitée aux milestones (`POST …/milestones`, `PATCH …/milestones/<n>`) ; fichiers locaux, hôtes autres que github.com et mutations GraphQL bloqués.
- `gh issue edit --milestone` / `--remove-milestone` admis (tout autre champ bloqué).
- `-R/--repo` admis sur `gh issue create|comment|edit` vers les dépôts `stanixia-dev/*`.
- Retrait du bac à sable : fragment `config/bac-a-sable.json` et sonde supprimés.
- Majeur : garde-secret contrôle les fichiers de tout `gh`.

## 2.0.0 — 2026-11-02

- Agents specs, codeur, relecteur : `> Coupure PR` libre et insérée par le codeur, lockfiles et config listés dans les lots, fichier imprévu ajouté au lot (#9, #10).
- Un lot peut compter plusieurs commits, tous suffixés `(L<n>)` ; le relecteur contrôle l'union de leurs fichiers (#11).
- Specs : item Conception facultatif (limite 200 lignes), ligne `Tickets` (#12).
- Statut de spec limité à `en cours` et `livrée` ; le relecteur bloque toute autre valeur (#13).
- Skill `ticket` (ouvre ou commente un ticket au format standard) ; `livrer` ajoute `Closes`/`Refs` au corps de PR.
- Majeur : garde-git bloque les sous-commandes de `gh issue` hors lecture, création et commentaire ; `gh issue create|comment` exclus du bac à sable.

## 1.0.1 — 2026-11-02

- Hook garde-deps : seul `python[3] -c "<code>"` (rien après le code) en lecture seule stricte (liste blanche : imports json, os, sys, re, tomllib ; `os.path`, `os.environ`, `os.getenv` ; `open` sans mode ou en `r`/`rb`) n'est plus bloqué comme écriture ; les autres interpréteurs et toute autre forme restent bloqués. Tout code non ASCII (identifiants Unicode pleine chasse) ou contenant `*` (dépaquetage) est refusé.

## 1.0.0 — 2026-11-02

- Fragment de réglages `config/bac-a-sable.json` (bac à sable Bash strict, exclusions étroites pour `git push` et quelques `gh`), à fusionner par l'utilisateur ; sonde `tests/sonde-bac-a-sable.sh`.
- Hook garde-git : bloque `git push --receive-pack|--exec` et toute affectation de variable devant `git push` ou `gh` (commandes exclues du bac à sable).
- Hook garde-secret : résout les arguments de fichier des commandes exclues et refuse ceux qui mènent à un chemin protégé.
- Majeur : les hooks bloquent davantage. README : section « Bac à sable ».

## 0.4.0 — 2026-10-30

- Hook garde-secret : refuse l'accès de l'agent à `~/.ssh`, `~/.config/gh` et aux `.env`, les secrets dans le contenu écrit ou les commandes, `gh auth token` et `git credential fill`.
- Masquage des secrets dans la sortie des outils (PostToolUse, `updatedToolOutput`) et alerte sur les erreurs (PostToolUseFailure).
- Scan du dépôt, commit par commit, avant `git commit`/`push`/`gh pr create`, à l'arrêt (Stop, SubagentStop) et en CI via le job `deps` (`verifie-manifestes.py --ci` enchaîne `garde-secret.py --ci`).
- Fichier `.garde-secret-exceptions`, protégé contre les écritures de l'agent ; le relecteur contrôle les secrets et ces exceptions.
- README : section « Contrôle des secrets » et règles `deny` supplémentaires (13).

## 0.3.0 — 2026-10-29

- Hook garde-deps : bloque l'ajout d'un paquet à licence non permissive, faille OSV, déprécié/yanked ou inactif depuis plus de 2 ans.
- Contrôle des dépendances des manifestes du diff par le relecteur.
- CI `tests.yml` lançant `tests/test_hooks.sh`, suivie par `livrer`.
- Contrôle par résultat des manifestes et lockfiles (`verifie-manifestes.py`, PostToolUse, Stop, SubagentStop), failles transitives signalées via OSV.
- Job CI `deps` en `pull_request_target` (mode `--ci` strict) que la PR ne peut pas modifier.
- Fichier `.garde-deps-exceptions` : exceptions décidées par l'utilisateur, seules celles de `main` comptent en CI.
- Protection des réglages Claude, hooks, plugins, workflows CI et `.garde-deps-exceptions` contre les écritures de l'agent ; correctifs du parseur Bash de garde-deps ; section « Verrouillage » du README.

## 0.2.0 — 2026-10-29

- Gestion de lots : section facultative `## Lots` dans les specs, un commit par lot, relecture lot par lot.
- Clôture et archivage des specs : ligne `Statut : en cours` → `Statut : livrée`, critères cochés et déplacement dans `docs/specs/archives/` au dernier commit.

## 0.1.0 — 2026-10-29

- Premier jalon : 4 agents (specs, codeur, relecteur, explorateur), hooks garde-git et rappel-clear, skill livrer.
