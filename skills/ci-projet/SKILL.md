---
name: ci-projet
description: Génère les workflows CI kit-perso (job deps + tests par langage, deux fichiers) du projet courant, à copier et commiter par l'utilisateur. À utiliser quand un projet n'a pas de CI ou pas le job deps.
argument-hint: "[--sans-tests]"
disable-model-invocation: true
---

Génère le workflow CI du projet courant : $ARGUMENTS (`--sans-tests` facultatif).

1. Lance `python3 "${CLAUDE_SKILL_DIR}/genere-ci.py" $ARGUMENTS` depuis la racine du projet. Ajoute `--sans-tests` si `origin/main` a déjà des workflows (`git ls-tree --name-only origin/main .github/workflows/`). Si le script échoue sur `git ls-remote`, dis que kit-perso doit être public et joignable, et arrête-toi.
2. Montre les jobs générés (`kit-perso-deps.yml` et, s'il y a des tests, `kit-perso-tests.yml`, dans le dossier indiqué par la commande) et, avec le job `node`, `.nvmrc` et `.npmrc` générés (absents du projet seulement), le résumé de stderr (`runs-on`, mode de cache, filtres par job ou « aucun filtre », lus dans `.kit-perso-ci` à la racine du projet, facultatif, voir README « CI rapide »), ainsi que les autres avis de stderr (`engines.node` manquant, `.npmrc` existant à compléter par `engine-strict=true`), et demande à l'utilisateur de les relire : ce sont des emplacements par défaut.
3. Donne la commande imprimée par le script, à lancer **par l'utilisateur dans un terminal**, pas par toi.
4. Rappelle l'étape après la fusion : `deps` ne tourne qu'une fois les workflows sur main ; ensuite Settings > Rules > Rulesets > New branch ruleset, cible `main`, Require status checks : `deps` et `resume` (noms de jobs ; affichés `kit-perso-deps / deps`, `kit-perso-tests / resume` ; `resume` est toujours généré et vert si les jobs de tests sont verts ou sautés par le filtre). Deux workflows séparés : un job sauté (autre événement) compterait comme réussi. Les PR draft sont sautées (tous les jobs) : la CI part au passage en prête (`ready_for_review`). Mise à jour du kit : relancer ce skill et recopier ; un projet dont la CI date d'avant la 3.13.0 doit le faire, sinon chaque push d'un draft lance la CI.

Interdit : écrire dans `.github/`, copier les fichiers toi-même, `git push`.
