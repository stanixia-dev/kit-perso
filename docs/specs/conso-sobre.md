# Consommation sobre : alerte de contexte, relecture légère, suivi CI en un appel, garde-deps en lecture

Statut : en cours

## Objectif

Réduire les tokens dépensés dans tout projet qui utilise le kit (mesure sur 60 transcripts : session principale 43 %, relecteur 23 % avec 22 relectures pour 17 passages du codeur, suivi CI fait de tours `git`/`cd`/`sleep`). Quatre volets : une alerte quand le contexte de la session dépasse un seuil, un agent `relecteur-leger` pour revérifier un correctif unique, un script qui suit la CI de `livrer` et ne rend qu'un résumé, et la fin des refus de garde-deps sur des lectures de chemins protégés (sans rien relâcher pour les écritures).

## Hors périmètre

- `~/.claude/CLAUDE.md` et les réglages Claude de l'utilisateur (la règle de relecture passe par un hook ; ligne facultative en annexe A).
- `.github/workflows/` ; aucune dépendance nouvelle (Python 3 standard, `gh`, `git`).
- garde-deps : écrivains qui ne font que lire une source protégée (`cp ~/.claude/settings.json /tmp/x`, `tar c … ~/.claude/hooks`, `rsync`, `find <protégé> -exec cat`) : restent bloqués (copie de liens possible, doute) ; `python3 -c "<code>" <arguments>` reste bloqué (cas déjà testé) ; autres interpréteurs que Python en lecture ; script écrit puis exécuté (garde-deps n'est pas un bac à sable).
- Remplacer le relecteur complet : il reste obligatoire pour la première relecture d'une branche.

## Conception

**Alerte de contexte** — `hooks/alerte-contexte.py`, événement `Stop` (sans `matcher`). Choix de `Stop` plutôt que `UserPromptSubmit` : l'alerte s'affiche à la fin de la réponse, avant que l'utilisateur tape la suite ; à `UserPromptSubmit`, le prompt est déjà parti. `Stop` ne concerne que la session principale (les agents ont `SubagentStop`).
- Entrée : `transcript_path`, `session_id`, `hook_event_name` (champs communs à tous les hooks, doc `plugin-dev/skills/hook-development/SKILL.md` du marketplace officiel).
- Lecture : seulement les 4 Mio de fin du transcript (seek ; 1re ligne partielle ignorée). Dernière ligne `type == "assistant"` avec `message.usage`, en ignorant `isSidechain: true` et `message.model == "<synthetic>"`. Taille = `input_tokens + cache_creation_input_tokens + cache_read_input_tokens`. Les lignes d'un même `message.id` portent le même `usage` (constaté sur les transcripts locaux) : on prend la dernière, jamais de somme. Si une ligne `{"type": "system", "subtype": "compact_boundary"}` suit ce message : taille inconnue, traitée comme sous le seuil.
- Seuil : `KIT_PERSO_SEUIL_CONTEXTE` (entier > 0, en tokens, défaut 100000 ; même convention que `KIT_PERSO_SEUIL_DISQUE`). Invalide (`abc`, `0`, `-5`) : `alerte-contexte : seuil invalide, 100000 appliqué` sur stderr.
- Paliers : taille ≥ seuil → palier `p = (taille - seuil) // 50000`. État : fichier `$CLAUDE_PLUGIN_DATA/contexte/<session_id>` (repli `~/.claude/plugins/data/kit-perso`, comme `regles-agents.py`) contenant le dernier palier signalé. Alerte seulement si aucun état ou `p` > état ; puis écrit `p`. Taille < seuil : supprime l'état (nouvelle alerte si le contexte remonte après `/compact`). `session_id` hors `[A-Za-z0-9_-]{1,100}` : rien. À chaque écriture, supprime les fichiers d'état de plus de 7 jours.
- Sortie (sortie 0, jamais bloquant) : `{"systemMessage": "Contexte à <n> k tokens (seuil <s> k) : /compact pour le résumer, ou /clear si la tâche est finie."}` (`n`, `s` = division entière par 1000). Si `hook_event_name == "UserPromptSubmit"` (repli prévu si `Stop` n'affiche pas le message), ajoute `hookSpecificOutput` `{"hookEventName": "UserPromptSubmit", "additionalContext": "Le contexte dépasse <n> k tokens : en fin de réponse, propose /compact ou /clear à l'utilisateur."}`.
- Fail-open : JSON illisible, transcript absent ou illisible, erreur imprévue : message court sur stderr, rien sur stdout, sortie 0.

**Relecteur léger** — `agents/relecteur-leger.md`. Frontmatter : `name: relecteur-leger`, `model: sonnet`, `effort: medium` (un seul point, mais tests et contre-test à juger), `tools: Read, Grep, Glob, Bash`, `disallowedTools: Skill, Agent, mcp__*`, `omitClaudeMd: true`, `maxTurns: 15` ; `description` : « Revérifie un correctif unique après une relecture complète du relecteur qui n'a relevé qu'un problème. Lecture seule. Ne remplace pas la première relecture. » Corps (français, lecture seule) :
1. Brief attendu : le problème (`chemin:ligne — problème`), la ligne `Relu sur : <sha>` du relecteur, la ligne `Testé sur :` du codeur, le chemin de la spec. `<sha>` absent, inconnu ou non ancêtre de HEAD (`git merge-base --is-ancestor`) : verdict `Relecture complète requise`.
2. `git diff --stat <sha>..HEAD` : un fichier sans lien avec le problème (ni le fichier cité, ni son test, ni la spec si le problème la vise), ou un changement de `.garde-deps-exceptions`, `.garde-secret-exceptions`, `.github/workflows/` : `Relecture complète requise`. Spec à lots : chaque commit de `git log --oneline <sha>..HEAD` suffixé `(L<n>)`, sinon bloquant.
3. Le problème est corrigé et le diff n'introduit ni bug, ni faille, ni secret.
4. Tests : même règle « SHA testé » que `agents/relecteur.md` (relance sur HEAD si `Testé sur` manque ou diffère ; rouge = bloquant).
5. Diff touchant un fichier de test : contre-test comme le relecteur (même commande `C=…`) ; code 1 = bloquant.
6. `python3 "$S" --exige --base main` (`S` comme le relecteur) liste un banc : `Relecture complète requise`. `python3 "$S" --base main` code 2 : bloquant.
7. Rapport ≤ 6 lignes : verdict `OK` / `À corriger` / `Relecture complète requise`, `Relu sur : <sha court de HEAD>`, `Testé sur : <sha court>`, `Arrière-plan : aucun`, problèmes `chemin:ligne — problème — correction proposée`.
`agents/relecteur.md` : son rapport ajoute la ligne `Relu sur : <sha court>` (`git rev-parse --short HEAD`).

**Règle de relecture pour l'orchestrateur** — `hooks/regles-agents.py` gère aussi `SessionStart` : si `hook_event_name == "SessionStart"`, il injecte les sections `## session` de `hooks/regles-agents.md` puis de `regles-locales.md`, avec `hookEventName` `SessionStart` (même préfixe `Règles de l'utilisateur (kit-perso) :`). `relecteur-leger` rejoint `AGENTS` (sections `commun` + `relecteur-leger`). Texte exact de `## session` :
`- Relecture : la première relecture d'une branche se fait avec kit-perso:relecteur. Si son rapport « À corriger » ne relève qu'un seul problème, fais-le corriger puis revérifie avec kit-perso:relecteur-leger (brief : le problème, la ligne « Relu sur : » du relecteur, la ligne « Testé sur : » du codeur, le chemin de la spec) ; son OK sur le HEAD courant vaut relecture OK pour livrer. Plusieurs problèmes, ou « Relecture complète requise » : relance kit-perso:relecteur.`
Section `## relecteur-leger` : « Si `CLAUDE.md` existe à la racine du dépôt, lis-le (conventions à faire respecter). »

**Suivi CI** — `scripts/suivi-ci.py <T0>` (Python, appelle `git` et `gh` par `subprocess`). Garde la méthode actuelle de `livrer` (`gh run list` en REST : `gh pr checks --watch` existe, vérifié par `--help`, mais la skill le dit incompatible avec un jeton à droits fins).
- `T0` au format `AAAA-MM-JJTHH:MM:SSZ`, sinon usage sur stderr, code 2. Branche et commit : `git branch --show-current`, `git rev-parse HEAD` (échec : code 2).
- Boucle : `gh run list --branch B --commit C --json status,conclusion,name,databaseId,createdAt,url`, filtrée en Python (`createdAt >= T0`, `conclusion != "skipped"`). Pause `KIT_PERSO_CI_PAUSE` s (défaut 20), attente en file `KIT_PERSO_CI_ATTENTE` (300), plafond `KIT_PERSO_CI_MAX` (600). 3 échecs consécutifs de `gh` : 1re ligne de stderr, code 2.
- Sorties (stdout ≤ 25 lignes) : tous terminés et verts (`success`, `neutral`) → `CI verte : <noms>`, code 0. Un run d'une autre conclusion → une ligne `CI rouge : <nom> (<conclusion>) <url>` par run, puis les 20 dernières lignes de `gh run view <id> --log-failed` du premier, code 1. Aucun run au plafond → `CI : aucun run depuis <T0>`, code 3. Après l'attente en file, tous les non terminés `queued` → `CI : runner occupé ou hors ligne`, code 4. Plafond avec runs en cours → `CI : toujours en cours après <MAX> s`, code 5. Chaque sortie ≠ 0/1/2 finit par `Revérifier : KIT_PERSO_CI_MAX=0 python3 <chemin du script> <T0>`.

**garde-deps, lectures** (cause : `ecriture_protegee` traite tout interpréteur comme écrivain, `hooks/garde-deps.py:342`, et seule la forme exacte `python -c "<code>"` est exemptée, `lecture_inline` l. 250-253 ; `MOTIFS` l. 203 et `PROTEGES` de `hooks/deps_communs.py:11` ne sont pas en cause) :
- `lecture_inline` accepte, avant `-c`, des options sûres seules, chacune `-I`, `-E`, `-s`, `-S`, `-B`, `-u` ou `-q` ; toujours exactement 1 argument après `-c` (le code).
- Nouvelle forme admise : `python[\d.]* [options sûres] -m json.tool [--sort-keys|--no-ensure-ascii|--json-lines|--tab|--no-indent|--compact|--indent <n>]… [fichier]` : 0 ou 1 positionnel (le 2e serait le fichier de sortie).
- `code_lecture_seule` : avant les contrôles, remplace chaque `with open(<args>) as <ident>:` par `open(<args>);` (regex ancrée sur `with open(` … `) as \w+:` ; `with … as f, open(…) as g:` ne correspond pas et reste refusé). Les `open` restent soumis à `OPEN_OK`.
- Trou bouché : un heredoc reçu par un interpréteur (`(?<![\w.-])(python[\d.]*|node|ruby|perl|php|deno|bun)(?![\w.-])` dans l'entête, calculé dans `retire_heredocs`) dont le corps (après `developpe`) contient un motif de `MOTIFS` est une écriture protégée, sauf receveur Python et corps accepté par `code_lecture_seule`. Aujourd'hui `python3 - <<'E'` + `open('…/.claude/settings.json','w')` passe.
- Trou bouché : `find` écrit aussi avec `-fprint`, `-fprint0`, `-fprintf`, `-fls`.
- Refus d'une commande Bash : le message ajoute « Lecture seule admise : cat, jq, python3 -m json.tool <fichier>, python3 [-I] -c "<code>" sans écriture. » (évite les essais à l'aveugle).

## Fichiers

- `hooks/garde-deps.py` — modifier — formes de lecture, heredoc vers interpréteur, `find -fprint*`/`-fls`, message.
- `tests/test_hooks.sh` — modifier — cas garde-deps ; appelle `tests/test_contexte.sh` et `tests/test_suivi_ci.sh` dans `lance-suites.sh`.
- `hooks/alerte-contexte.py` — créer — hook Stop.
- `tests/test_contexte.sh` — créer — style `tests/test_agents.sh` (`ok`/`ko`, `mktemp -d`, `CLAUDE_PLUGIN_DATA` jetable, transcripts fabriqués).
- `scripts/suivi-ci.py` — créer — suivi CI.
- `tests/test_suivi_ci.sh` — créer — faux `gh` en tête de `PATH` (rejoue des JSON par appel), dépôt git jetable, délais à 0.
- `agents/relecteur-leger.md` — créer. `agents/relecteur.md` — modifier — ligne `Relu sur :`.
- `hooks/regles-agents.py`, `hooks/regles-agents.md` — modifier — `SessionStart`, sections `session` et `relecteur-leger`.
- `hooks/hooks.json` — modifier — 2e entrée `SessionStart` (`regles-agents.py`), entrée `Stop` (`alerte-contexte.py`, timeout 10).
- `tests/test_agents.sh` — modifier — frontmatter et règles du nouvel agent, `SessionStart`, doc.
- `skills/livrer/SKILL.md` — modifier — étape 1 (OK de `relecteur-leger` admis) et étape 8 (script).
- `tests/test_ci_projet.sh` — modifier — `livrer` suit la CI par script (plus de boucle filtrée).
- `README.md`, `CHANGELOG.md` (`3.18.0 — <date>`), `.claude-plugin/plugin.json` (`3.17.2` → `3.18.0`) — modifier.

## Étapes

1. Tests garde-deps (liste ci-dessous) puis `hooks/garde-deps.py` ; `bash tests/test_hooks.sh` vert.
2. `tests/test_contexte.sh` puis `hooks/alerte-contexte.py`.
3. `tests/test_suivi_ci.sh` puis `scripts/suivi-ci.py`.
4. `agents/relecteur-leger.md`, ligne `Relu sur :` du relecteur, `regles-agents.*`, entrée `SessionStart` ; tests dans `tests/test_agents.sh` ; `claude plugin validate --strict .`.
5. `livrer` étape 1 : « relecture OK du HEAD courant » = rapport `OK` de `relecteur`, ou de `relecteur-leger` après une relecture complète à un seul problème. Étape 8 : remplacer la boucle par `K=$(ls ~/.claude/plugins/cache/kit-perso/kit-perso/*/scripts/suivi-ci.py 2>/dev/null | sort -V | tail -1)` (dans le dépôt kit-perso : `scripts/suivi-ci.py`) puis `python3 "$K" <T0>` en `run_in_background` ; « pendant l'attente, aucune commande (ni `sleep`, ni `git`, ni `gh`, ni lecture de la sortie) : attends la notification de fin, puis recopie le résumé » ; codes 3/4/5 → messages actuels (code 3 selon `W`) ; script introuvable → « suivi CI indisponible » et lien de la PR. Garder `T0` (étape 5).
6. Entrée `Stop` dans `hooks.json`, suites dans `test_hooks.sh`, README (intro, `## Agents sobres` : ligne du tableau, alerte contexte et `KIT_PERSO_SEUIL_CONTEXTE`, relecture légère ; garde-deps : lectures admises ; `livrer` : script), version 3.18.0, CHANGELOG.

## Critères d'acceptation

- [x] Admis (code 0) : `python3 -I -c "import json; print(json.load(open('/home/u/.claude/settings.json')))"`, `python3 -m json.tool ~/.claude/settings.json`, `python3 -m json.tool --sort-keys --indent 2 ~/.claude/settings.json`, `python3 -c` multiligne avec `with open('/home/u/.claude/settings.json') as f: print(json.load(f))` — test : `bash tests/test_hooks.sh` (garde-deps laisse passer …)
- [x] (non-régression) Admis : `cat ~/.claude/settings.json`, `jq .env ~/.claude/settings.json`, `sed -n 1,5p ~/.claude/settings.json`, `python3 - <<'E'` + `print(1)`, `python3 - <<'E'` dont le corps lit `/home/u/.claude/settings.json` avec `json.load(open(…))` (passe aujourd'hui : corps non analysé, doit rester admis), le `python3 -c` `expanduser` déjà testé — test : `bash tests/test_hooks.sh` (garde-deps laisse passer …)
- [x] (négatif) Bloqués (code 2), passent aujourd'hui : `python3 - <<'E'` + `open('/home/u/.claude/settings.json','w').write('')`, `python3 <<'E'` + `os.remove(os.path.expanduser('~/.claude/settings.json'))`, `node <<'E'` + `writeFileSync('/home/u/.claude/settings.json','x')`, `find . -fprint ~/.claude/settings.json`, `find . -fls .garde-deps-exceptions`, `find . -fprintf .github/workflows/t.yml x` — test : `bash tests/test_hooks.sh` (garde-deps bloque …)
- [x] (négatif) (non-régression) Restent bloqués malgré les nouvelles formes : `python3 -m json.tool a.json ~/.claude/settings.json`, `python3 -X importtime -c "<lecture>"`, `python3 -I -c "open('/home/u/.claude/settings.json','w')"`, `python3 -c "with open('/home/u/.claude/settings.json','w') as f: f.write('x')"`, `with open(a) as f, open('/home/u/.claude/hooks/x','w') as g: pass` — test : `bash tests/test_hooks.sh` (garde-deps bloque …)
- [x] (non-régression) Toujours bloqués : tous les cas « garde-deps bloque » existants, plus `cp ~/.claude/settings.json /tmp/s.json`, `tar czf /tmp/h.tgz ~/.claude/hooks`, `find ~/.claude/plugins -exec cat {} +` — test : `bash tests/test_hooks.sh` (garde-deps bloque …)
- [x] Un refus Bash cite `json.tool` sur stderr — test : `bash tests/test_hooks.sh` (garde-deps : aide à la lecture)
- [x] Transcript dont le dernier usage vaut 111 000 : `systemMessage` avec `111 k` ; 2e appel identique : stdout vide ; usage 161 000 : nouvelle alerte ; 90 000 puis 120 000 : nouvelle alerte ; 100 000 : alerte ; 99 999 : vide — test : `bash tests/test_contexte.sh` (contexte : seuil, palier répété, palier suivant, retour sous le seuil, bornes)
- [x] Deux lignes de même `message.id` comptées une fois ; ligne `isSidechain` ou `<synthetic>` ignorée ; `compact_boundary` après le gros message : vide ; message utile précédé de 5 Mio de lignes : alerte — test : `bash tests/test_contexte.sh` (contexte : id dédupliqué, sidechain, synthétique, compact, gros transcript)
- [x] `KIT_PERSO_SEUIL_CONTEXTE=150000` avec 111 000 : vide ; `UserPromptSubmit` : `additionalContext` et `hookEventName` `UserPromptSubmit` — test : `bash tests/test_contexte.sh` (contexte : seuil réglé, UserPromptSubmit)
- [x] (négatif) Seuil `abc`, `0` ou `-5` : `seuil invalide` sur stderr, 100000 appliqué ; JSON illisible, transcript absent, `session_id` `../x` : stdout vide, sortie 0, aucun fichier hors `$CLAUDE_PLUGIN_DATA/contexte/` — test : `bash tests/test_contexte.sh` (contexte : seuil invalide, entrée illisible, transcript absent, session invalide)
- [x] `suivi-ci.py` : vert (code 0, ≤ 3 lignes), rouge et `cancelled` (code 1, nom, URL, ≤ 20 lignes de log), en cours puis vert (2 appels `gh`), run rouge antérieur à `T0` ignoré, aucun run (3), file `queued` (4), plafond (5) avec ligne `Revérifier :` — test : `bash tests/test_suivi_ci.sh` (suivi : vert, rouge, annulé, en cours, avant T0, aucun run, file, plafond)
- [x] (négatif) `T0` invalide, hors dépôt git, `gh` en échec 3 fois : code 2, message sur stderr — test : `bash tests/test_suivi_ci.sh` (suivi : T0 invalide, hors dépôt, gh en échec)
- [x] `relecteur-leger` : sonnet/medium, outils et `disallowedTools` comme le relecteur, `omitClaudeMd`, `maxTurns: 15`, consignes `Relecture complète requise` et `Arrière-plan : aucun` ; le relecteur demande `Relu sur : <sha court>` — test : `bash tests/test_agents.sh` (frontmatter : … relecteur-leger, rapport : relu sur)
- [x] `SessionStart` reçoit `hookEventName` `SessionStart` et le texte `kit-perso:relecteur-leger` ; une section `## session` de `regles-locales.md` est ajoutée ; `kit-perso:relecteur-leger` reçoit `commun` et sa section — test : `bash tests/test_agents.sh` (regles : session, session locale, relecteur-leger)
- [x] (négatif) (non-régression) `SessionStart` avec un `regles-agents.md` sans section `session` (hook copié dans un dossier jetable avec ce fichier) : stdout vide, sortie 0 — test : `bash tests/test_agents.sh` (regles : session absente)
- [x] (non-régression) `alerte-disque.py` toujours déclaré au `SessionStart`, règles des 4 agents inchangées — test : `bash tests/test_agents.sh`
- [x] `hooks.json` déclare `alerte-contexte.py` (Stop) et `regles-agents.py` (SessionStart) ; `livrer` cite `suivi-ci.py` et `relecteur-leger`, et ne contient plus `sleep 20` ; README cite `KIT_PERSO_SEUIL_CONTEXTE` et `relecteur-leger` ; version 3.18.0 en tête du CHANGELOG — test : `bash tests/test_agents.sh` (hooks.json : Stop, doc : livrer, doc : README, doc : version)
- [x] Plugin valide — test : `claude plugin validate --strict .`
- [x] (non-régression) Suite complète verte — test : `bash tests/test_hooks.sh`
- [ ] Vraie session (`claude --plugin-dir <dépôt>`) : avec `KIT_PERSO_SEUIL_CONTEXTE=20000`, le message d'alerte s'affiche après une réponse ; l'orchestrateur cite la règle de relecture ; `kit-perso:relecteur-leger` se lance — test : manuel (affichage du `systemMessage` au `Stop`, contexte de session, lancement de l'agent)

## Tests

```
bash tests/test_contexte.sh
bash tests/test_suivi_ci.sh
bash tests/test_agents.sh
bash tests/test_hooks.sh
claude plugin validate --strict .
```

## Questions ouvertes

1. Seuil 100 000 tokens et pas de 50 000 entre deux alertes : à confirmer.
2. Non vérifié dans la doc Claude Code : affichage à l'utilisateur d'un `systemMessage` renvoyé par un hook `Stop` ; transcript déjà écrit avec le dernier message quand `Stop` se déclenche ; fusion des `additionalContext` de deux hooks `SessionStart`. Si l'alerte ne s'affiche pas (L6), basculer l'entrée sur `UserPromptSubmit` (le script le gère déjà).
3. Le format du transcript (`message.usage`, `compact_boundary`, `isSidechain`, `<synthetic>`) n'est pas documenté : constaté sur les transcripts locaux, fail-open s'il change.
4. Version : MINEUR 3.18.0.

## Lots

- [x] L1 — garde-deps : lectures admises, trous heredoc et `find -fprint` (étape 1) (parallèle)
  Fichiers : `hooks/garde-deps.py`, `tests/test_hooks.sh`
  Fait quand : cas garde-deps verts, suite complète verte — `bash tests/test_hooks.sh`
- [x] L2 — Alerte de contexte (étape 2) (parallèle)
  Fichiers : `hooks/alerte-contexte.py`, `tests/test_contexte.sh`
  Fait quand : cas « contexte : … » verts — `bash tests/test_contexte.sh`
- [x] L3 — Script de suivi CI (étape 3) (parallèle)
  Fichiers : `scripts/suivi-ci.py`, `tests/test_suivi_ci.sh`
  Fait quand : cas « suivi : … » verts — `bash tests/test_suivi_ci.sh`
- [x] L4 — Relecteur léger et règle de session (étape 4) (parallèle)
  Fichiers : `agents/relecteur-leger.md`, `agents/relecteur.md`, `hooks/regles-agents.py`, `hooks/regles-agents.md`, `hooks/hooks.json`, `tests/test_agents.sh`
  Fait quand : cas frontmatter, regles et rapport verts, plugin valide — `bash tests/test_agents.sh && claude plugin validate --strict .`
- [x] L5 — Branchement : livrer, Stop, suites, README, version 3.18.0 (étapes 5-6)
  Fichiers : `skills/livrer/SKILL.md`, `hooks/hooks.json`, `tests/test_hooks.sh`, `tests/test_agents.sh`, `tests/test_ci_projet.sh`, `README.md`, `CHANGELOG.md`, `.claude-plugin/plugin.json`
  Fait quand : suite complète verte, plugin valide — `bash tests/test_hooks.sh && claude plugin validate --strict .`

> Coupure PR

- [ ] L6 — Validation manuelle en vraie session (critère manuel)
  Fichiers : la spec (cocher le critère manuel, `Statut : livrée`, `git mv` vers `docs/specs/archives/`) ; `hooks/hooks.json` si bascule sur `UserPromptSubmit`
  Fait quand : l'utilisateur confirme l'alerte affichée, la règle reçue et l'agent lancé — `bash tests/test_hooks.sh`

## Annexe A — ligne facultative pour `~/.claude/CLAUDE.md` (ajoutée par l'utilisateur, jamais par un agent)

Section « Orchestration des agents » : « Relecture : `relecteur` pour la première relecture d'une branche ; si son rapport ne relève qu'un seul problème, après correction, `relecteur-leger` suffit (son OK sur le HEAD courant vaut relecture OK pour `livrer`) ; sinon, ou s'il répond « Relecture complète requise », relance `relecteur`. » Inutile si le hook `SessionStart` injecte déjà la règle (doublon de tokens).
