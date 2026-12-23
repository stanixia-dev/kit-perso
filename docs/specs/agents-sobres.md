# Agents sobres : contexte minimal et règles imposées par hooks

Statut : en cours

## Objectif

Chaque agent du kit ne charge que ce dont il a besoin : modèle et effort inchangés, sans le CLAUDE.md global (`omitClaudeMd`), sans Skill, Agent ni outils MCP, avec un nombre de tours borné pour `explorateur`. Les règles du CLAUDE.md global utiles à un agent lui sont injectées par un hook `SubagentStart`. Deux règles écrites deviennent des hooks : le codeur ne s'arrête pas avec un arbre git sale (une relance), et la session alerte si le disque `/` dépasse un seuil.

## Hors périmètre

- Les hooks existants (`garde-*`, `verifie-*`, `rappel-clear`) : seul `hooks/hooks.json` change ; `.github/workflows/` n'est pas touché.
- Les champs ignorés pour un agent de plugin : `mcpServers`, `hooks`, `permissionMode` (ne pas les écrire).
- Modifier `~/.claude/CLAUDE.md` ou créer le fichier de règles locales : l'utilisateur le fait lui-même (annexes A et B).
- Les corps (prompts) des agents et le rapport final de chaque agent.

## Conception

**Frontmatter** (ajouts ; `model`, `effort`, `tools` inchangés) :

| Agent | model / effort | tools | disallowedTools | maxTurns | omitClaudeMd | Règles injectées |
|---|---|---|---|---|---|---|
| specs | opus / high | Read, Grep, Glob, Write, Bash | Skill, Agent, mcp__* | — | true | commun + specs |
| codeur | sonnet / medium | Read, Grep, Glob, Edit, Write, Bash | Skill, Agent, mcp__* | — | true | commun + codeur |
| relecteur | opus / high | Read, Grep, Glob, Bash | Skill, Agent, mcp__* | — | true | commun + relecteur |
| explorateur | haiku / low | Read, Grep, Glob, Bash | Skill, Agent, mcp__* | 20 | true | commun |

`disallowedTools` double la liste `tools`, déjà restrictive. C'est une sécurité de plus, et le seul levier pour tenter de retirer aussi du prompt les instructions des serveurs MCP (constat : l'agent `specs`, avec `tools` restreint, les reçoit encore). `maxTurns: 20` : un balayage qui dépasse 20 tours doit rendre ce qu'il a trouvé. Si `claude plugin validate --strict .` refuse un champ ou le joker `mcp__*`, s'arrêter et le signaler, sans contournement.

**Règles injectées** — `hooks/regles-agents.py` (événement `SubagentStart`, sans `matcher`) :
- Lit le JSON d'entrée ; `agent_type` doit valoir exactement `kit-perso:<nom>` ou `<nom>`, avec `<nom>` parmi `specs`, `codeur`, `relecteur`, `explorateur`. Sinon : rien sur stdout, sortie 0. Pas de `matcher` dans `hooks.json` : le script filtre lui-même, ce qui ne dépend pas du format exact (non vérifié) de `agent_type` pour un agent de plugin.
- Sources, dans l'ordre : `hooks/regles-agents.md` (kit, générique), puis le fichier facultatif `$CLAUDE_PLUGIN_DATA/regles-locales.md` (repli `~/.claude/plugins/data/kit-perso/regles-locales.md`, même convention que `verifie-runtime.py`). Dans chaque fichier, on lit les sections `## commun` et `## <nom>` ; le texte d'une section va jusqu'au titre `## ` suivant ; les autres sections sont ignorées.
- Sortie : `{"hookSpecificOutput": {"hookEventName": "SubagentStart", "additionalContext": "Règles de l'utilisateur (kit-perso) :\n<sections concaténées>"}}`. Rien à injecter : rien sur stdout.
- Fail-open : JSON illisible, fichier du kit absent ou erreur imprévue : message sur stderr, sortie 0, rien sur stdout.
- Contenu de `hooks/regles-agents.md` (générique : aucun nom de projet ni de machine, aucun chemin `/home/`) :
  - `commun` : un refus de hook (garde-git, garde-secret, garde-deps) ne se contourne pas (autre outil, script, sous-agent) : le citer au rapport ; ne pas lire `~/.ssh/`, `~/.config/gh/` ni les `.env`, n'afficher ni écrire aucun token ou mot de passe ; si un secret est nécessaire, demander au rapport où il doit être placé.
  - `codeur` : commits petits et atomiques, en français à l'impératif, terminés par les lignes d'attribution que Claude Code fournit dans ses rappels système s'il y en a ; tests et lint du projet avant chaque commit ; s'ils échouent, pas de commit, et le dire au rapport ; jamais de secret ni de `.env` commité, `.gitignore` vérifié avant le premier commit d'un projet ; rien hors périmètre (le signaler) ; aucune dépendance ajoutée sans la nommer au rapport avec sa raison ; avant une suppression hors du dépôt ou une action irréversible, s'arrêter et l'expliquer ; si `CLAUDE.md` existe à la racine du dépôt, le lire (conventions du projet).
  - `specs` : lire `CLAUDE.md` à la racine du dépôt s'il existe ; nommer toute dépendance proposée avec sa raison.
  - `relecteur` : lire `CLAUDE.md` à la racine du dépôt s'il existe (conventions à faire respecter).

**Arbre propre** — `hooks/arbre-propre.py` (événement `SubagentStop`, ajouté après les deux entrées existantes) :
- Agit seulement si `agent_type` vaut `kit-perso:codeur` ou `codeur`, et si `stop_hook_active` n'est pas vrai (une seule relance, pas de boucle).
- Lance `git -C <cwd> status --porcelain` (fichiers non suivis et non ignorés compris). Si ce n'est pas un dépôt, si git est absent ou en cas d'erreur : sortie 0, sans rien écrire.
- Arbre sale : `{"decision": "block", "reason": "…"}` sur stdout, sortie 0. La raison liste au plus 10 chemins (`… et N autres`) et dit : « Commite le travail vert du lot en cours (tests passés). Si tu t'arrêtes sur un échec, ne commite pas l'état rouge : laisse l'arbre tel quel et cite ces fichiers au rapport. »

**Alerte disque** — `hooks/alerte-disque.py` (événement `SessionStart`, sans `matcher`) :
- Taux = `ceil(100 × utilisé / (utilisé + libre))` sur `/` (`shutil.disk_usage`, comme `df`). Seuil : variable `KIT_PERSO_SEUIL_DISQUE` (entier 0-100, défaut 85 ; se règle dans le bloc `env` de `settings.json`) ; valeur invalide : avertissement `seuil invalide` sur stderr, et le défaut 85 s'applique.
- Taux > seuil : `{"systemMessage": "Disque / à <t> % (seuil <s> %) : proposer un nettoyage.", "hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": "Le disque / est à <t> % : préviens l'utilisateur et propose un nettoyage avant toute tâche lourde."}}`. Jamais bloquant, toujours sortie 0.
- Test : `KIT_PERSO_DISQUE_OCTETS="<utilisé> <libre>"` remplace la mesure réelle (même principe que `GARDE_DEPS_FIXTURES`).

**Sécurité** : les deux fichiers de règles sont hors d'atteinte de l'agent (cache du plugin et `~/.claude/plugins/data/` protégés par garde-deps) ; aucun hook n'exécute ce qu'il lit, il le recopie seulement.

## Fichiers

- `agents/specs.md`, `agents/codeur.md`, `agents/relecteur.md`, `agents/explorateur.md` — modifier — frontmatter selon la table (corps inchangé).
- `hooks/regles-agents.py` — créer — hook SubagentStart.
- `hooks/regles-agents.md` — créer — règles génériques par agent.
- `hooks/arbre-propre.py` — créer — hook SubagentStop du codeur.
- `hooks/alerte-disque.py` — créer — hook SessionStart.
- `hooks/hooks.json` — modifier — entrées `SubagentStart`, `SessionStart`, 3e entrée `SubagentStop`.
- `tests/test_agents.sh` — créer — cas ci-dessous, style `tests/test_hooks.sh` (`ok`/`ko`, `ECHECS`, dossiers jetables `mktemp -d`, `CLAUDE_PLUGIN_DATA` toujours pointé sur un dossier jetable).
- `tests/test_hooks.sh` — modifier — appelle `tests/test_agents.sh` comme les autres suites (préfixe `agents: `).
- `README.md` — modifier — intro (liste des hooks), « Vérification » (7 types d'événements, dont SubagentStart et SessionStart), « Ajouter un élément > Agent » (champs `omitClaudeMd`, `disallowedTools`, règles dans `hooks/regles-agents.md`), nouvelle section `## Agents sobres` (table ci-dessus, règles injectées et fichier `regles-locales.md`, arbre propre, alerte disque et `KIT_PERSO_SEUIL_DISQUE`).
- `CHANGELOG.md` — modifier — entrée `3.11.0 — <date du jour>`.
- `.claude-plugin/plugin.json` — modifier — `3.10.0` → `3.11.0`.

## Étapes

1. Frontmatter des 4 agents selon la table ; `claude plugin validate --strict .` vert.
2. `tests/test_agents.sh` : cas frontmatter, appel depuis `tests/test_hooks.sh`.
3. README : section `## Agents sobres` (table) et puce « Agent » de « Ajouter un élément ».
4. Tests puis `hooks/regles-agents.py` et `hooks/regles-agents.md` ; entrée `SubagentStart` dans `hooks.json`.
5. README : règles injectées, `regles-locales.md` (sections `## commun` / `## <agent>`, créé par l'utilisateur).
6. Tests puis `hooks/arbre-propre.py` ; entrée `SubagentStop` ; README.
7. Tests puis `hooks/alerte-disque.py` ; entrée `SessionStart` ; README (intro, « Vérification »).
8. Version 3.11.0 et CHANGELOG.

## Critères d'acceptation

- [x] Les 4 agents ont `omitClaudeMd: true` et `disallowedTools` avec `Skill`, `Agent`, `mcp__*` ; `explorateur` a `maxTurns: 20` — test : `bash tests/test_agents.sh` (frontmatter : …)
- [x] (non-régression) Aucun agent n'a `mcpServers`, `hooks` ni `permissionMode`, et seul `explorateur` a `maxTurns` — test : `bash tests/test_agents.sh` (frontmatter : champs ignorés absents, maxTurns)
- [x] (non-régression) `model`, `effort` et `tools` des 4 agents inchangés — test : `bash tests/test_agents.sh` (frontmatter : modèle inchangé …)
- [x] Le plugin reste valide — test : `claude plugin validate --strict .`
- [x] `kit-perso:codeur` et `codeur` reçoivent `hookEventName` `SubagentStart` et un `additionalContext` avec une règle `commun` et la règle d'attribution ; `kit-perso:explorateur` reçoit `commun` sans règle `codeur` — test : `bash tests/test_agents.sh` (regles : codeur, codeur sans préfixe, explorateur)
- [x] Une section `## codeur` de `regles-locales.md` (dans `$CLAUDE_PLUGIN_DATA`) est ajoutée pour le codeur, pas pour le relecteur ; fichier absent : aucune erreur — test : `bash tests/test_agents.sh` (regles : locales codeur, locales absentes relecteur)
- [x] (négatif) `agent_type` `general-purpose` ou `autre:codeur`, ou JSON illisible : stdout vide, sortie 0 — test : `bash tests/test_agents.sh` (regles : agent étranger, JSON illisible)
- [x] `hooks/regles-agents.md` ne contient ni `/home/` ni nom de modèle (`opus`, `sonnet`, `haiku`) — test : `bash tests/test_agents.sh` (regles : fichier générique)
- [x] Codeur, arbre avec un fichier suivi modifié ou un fichier non suivi : `decision` `block`, raison citant le fichier ; 12 fichiers sales : 10 cités et `et 2 autres` — test : `bash tests/test_agents.sh` (arbre : modifié, non suivi, liste tronquée)
- [x] (négatif) Arbre propre, `stop_hook_active` vrai, agent `kit-perso:relecteur` ou `cwd` hors dépôt : stdout vide, sortie 0 — test : `bash tests/test_agents.sh` (arbre : propre, relance unique, autre agent, hors dépôt)
- [x] Disque simulé `851 149` (86 %) : `systemMessage` avec `86 %` et `additionalContext` `SessionStart` ; `85 15` : stdout vide ; `KIT_PERSO_SEUIL_DISQUE=90` avec `86 14` : stdout vide — test : `bash tests/test_agents.sh` (disque : au-dessus, au seuil, seuil réglé)
- [x] (négatif) `KIT_PERSO_SEUIL_DISQUE=abc` ou `150` : `seuil invalide` sur stderr, défaut 85 appliqué, sortie 0 — test : `bash tests/test_agents.sh` (disque : seuil invalide)
- [x] `hooks.json` est du JSON valide et déclare `regles-agents.py` (SubagentStart), `arbre-propre.py` (SubagentStop), `alerte-disque.py` (SessionStart) — test : `bash tests/test_agents.sh` (hooks.json : nouvelles entrées)
- [x] (non-régression) Toute la suite du kit passe, entrées existantes de `hooks.json` inchangées — test : `bash tests/test_hooks.sh`
- [x] Version 3.11.0 dans `plugin.json` et en tête du CHANGELOG ; README : section `## Agents sobres` et `KIT_PERSO_SEUIL_DISQUE` présents — test : `bash tests/test_agents.sh` (doc : version, README)
- [ ] Dans une vraie session (`claude --plugin-dir <dépôt>` sur la branche), un `kit-perso:codeur` à qui l'on demande de citer son contexte ne voit pas le CLAUDE.md global, n'a aucun outil `mcp__*` et reçoit ses règles injectées ; noter si les instructions des serveurs MCP, la mémoire et le `CLAUDE.md` du projet sont encore présents — test : manuel (réponse du codeur et transcript de l'agent)

## Tests

```
bash tests/test_agents.sh
bash tests/test_hooks.sh
claude plugin validate --strict .
```

## Décisions (validées par l'utilisateur le 2026-12-23)

1. Version : MINEUR, 3.11.0.
2. Garder la consigne « lis `CLAUDE.md` du projet » dans les règles injectées ; à revoir en L5 selon ce que montre la session réelle.
3. Les règles propres à la machine restent hors du kit, dans `regles-locales.md` (dossier de données du plugin).
4. Accepter la livraison même si `mcp__*` dans `disallowedTools` ne retire pas les instructions des serveurs MCP du prompt (le noter en L5).
5. Validation manuelle (L5) sur la branche, avant fusion.

## Lots

- [x] L1 — Frontmatter des agents, tests frontmatter, table README (étapes 1-3)
  Fichiers : `agents/specs.md`, `agents/codeur.md`, `agents/relecteur.md`, `agents/explorateur.md`, `tests/test_agents.sh`, `tests/test_hooks.sh`, `README.md`
  Fait quand : cas « frontmatter : … » verts, plugin valide — `bash tests/test_agents.sh && claude plugin validate --strict .`
- [x] L2 — Règles injectées au SubagentStart (étapes 4-5)
  Fichiers : `hooks/regles-agents.py`, `hooks/regles-agents.md`, `hooks/hooks.json`, `tests/test_agents.sh`, `README.md`
  Fait quand : cas « regles : … » verts, suite complète verte — `bash tests/test_agents.sh && bash tests/test_hooks.sh`
- [x] L3 — Arbre propre au SubagentStop du codeur (étape 6)
  Fichiers : `hooks/arbre-propre.py`, `hooks/hooks.json`, `tests/test_agents.sh`, `README.md`
  Fait quand : cas « arbre : … » verts, suite complète verte — `bash tests/test_agents.sh && bash tests/test_hooks.sh`
- [x] L4 — Alerte disque au SessionStart, version 3.11.0, CHANGELOG (étapes 7-8)
  Fichiers : `hooks/alerte-disque.py`, `hooks/hooks.json`, `tests/test_agents.sh`, `README.md`, `CHANGELOG.md`, `.claude-plugin/plugin.json`
  Fait quand : cas « disque : … », « hooks.json : … » et « doc : … » verts, suite complète verte, plugin valide — `bash tests/test_hooks.sh && claude plugin validate --strict .`

> Coupure PR

- [ ] L5 — Validation manuelle en vraie session (critère d'acceptation manuel)
  Fichiers : la spec (cocher le critère manuel, `Statut : livrée`, `git mv` vers `docs/specs/archives/`)
  Fait quand : l'utilisateur confirme que le codeur ne voit ni le CLAUDE.md global ni d'outil MCP, et qu'il reçoit ses règles

## Annexe A — CLAUDE.md global allégé (appliqué par l'utilisateur, jamais par un agent)

- Garder tels quels : « Langue », « Orchestration des agents », « Économie de tokens », « Prudence », « Système », « Conteneurs » (la session principale en a encore besoin).
- « Fin de livraison » : réduire la 1re puce à « Après `gh pr create` : lien de la PR + résumé en 3 lignes » (le rappel `/clear` et « pas d'autre tâche » viennent de `rappel-clear`) ; garder la 2e puce.
- « Git et GitHub » : garder la branche `claude/<sujet>` depuis `main` à jour, les commits atomiques avec tests avant commit, `livrer`, « C'est moi qui relis et fusionne », pas de secret commité. Remplacer la liste « Interdit » par : « Les interdits git/GitHub (push sur `main`, fusion, approbation, force, `--no-verify`, suppression distante, réglages, secrets et workflows) sont imposés par garde-git, garde-deps et `permissions.deny` : en cas de refus, explique ce que tu voulais faire. »
- « Secrets » : réduire à « Si un secret est nécessaire, demande-moi où il doit être placé » (lecture, affichage et commit sont imposés par garde-secret et `permissions.deny`).
- « Disque » : retirer la puce « Si `df -h /` dépasse 85 % … » (remplacée par le hook `alerte-disque`) ; garder le reste.

## Annexe B — `regles-locales.md` (créé par l'utilisateur dans le dossier de données du plugin)

- `## commun` : recopier de la section « Système » du CLAUDE.md global les puces utiles à tout agent (sudo, pare-feu, binaires sans AVX), en remplaçant « dis-moi » par « dis-le au rapport ».
- `## codeur` : recopier « Disque » (sauf l'alerte `df`) et « Conteneurs », en remplaçant « demande avant » par « arrête-toi et signale-le au rapport ».
- Chemin : `$CLAUDE_PLUGIN_DATA/regles-locales.md` (pour le trouver : `ls -d ~/.claude/plugins/data/kit-perso*`) ; ce dossier est protégé contre l'agent.
