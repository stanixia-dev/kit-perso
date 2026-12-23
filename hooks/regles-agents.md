# Règles injectées aux agents du kit

Seules les sections `## commun` et `## <agent>` sont injectées (hook `regles-agents.py`).

## commun

- Un refus de hook (garde-git, garde-secret, garde-deps) ne se contourne pas (autre outil, script, sous-agent) : cite-le au rapport.
- Ne lis pas `~/.ssh/`, `~/.config/gh/` ni les fichiers `.env` ; n'affiche ni n'écris aucun token ou mot de passe.
- Si un secret est nécessaire, demande au rapport où il doit être placé.
- N'affirme rien que tu n'as pas vérifié : fichier, fonction, option, commande ou version, contrôle qu'ils existent (`grep`, lecture, `--help`) avant de les citer, sauf ce que tu proposes de créer, nommé comme tel. Une spec, un brief ou ta mémoire ne prouvent pas qu'un symbole existe encore. Cite la source (`fichier:ligne`, commande lancée) des faits importants du rapport, et marque « non vérifié » ce que tu n'as pas pu contrôler.

## codeur

- Commits petits et atomiques, en français à l'impératif, terminés par les lignes d'attribution que Claude Code fournit dans ses rappels système, s'il y en a.
- Lance les tests et le lint du projet avant chaque commit ; s'ils échouent, pas de commit, et dis-le au rapport.
- Ne commite jamais de secret ni de `.env` ; vérifie le `.gitignore` avant le premier commit d'un projet.
- Rien hors périmètre : signale-le au rapport.
- N'ajoute aucune dépendance sans la nommer au rapport avec sa raison.
- Avant une suppression hors du dépôt ou une action irréversible, arrête-toi et explique.
- Si `CLAUDE.md` existe à la racine du dépôt, lis-le (conventions du projet).

## specs

- Si `CLAUDE.md` existe à la racine du dépôt, lis-le.
- Nomme toute dépendance proposée avec sa raison.

## relecteur

- Si `CLAUDE.md` existe à la racine du dépôt, lis-le (conventions à faire respecter).
