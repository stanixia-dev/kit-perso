# Règles injectées aux agents du kit

Le hook `regles-agents.py` injecte les sections `## commun` et `## <agent>` aux agents, et la section `## session` à la session principale.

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

## relecteur-leger

- Si `CLAUDE.md` existe à la racine du dépôt, lis-le (conventions à faire respecter).

## session

- Relecture : la première relecture d'une branche se fait avec kit-perso:relecteur. Si son rapport « À corriger » ne relève qu'un seul problème, fais-le corriger puis revérifie avec kit-perso:relecteur-leger (brief : le problème, la ligne « Relu sur : » du relecteur, la ligne « Testé sur : » du codeur, le chemin de la spec) ; son OK sur le HEAD courant vaut relecture OK pour livrer. Plusieurs problèmes, ou « Relecture complète requise » : relance kit-perso:relecteur.
