---
name: lots-paralleles
description: Lance en même temps les lots marqués « (parallèle) » d'une spec, un codeur par worktree dans la limite du budget CPU, puis les intègre sur claude/<sujet> par cherry-pick et nettoie. À utiliser quand la spec à implémenter a une vague de lots parallèles.
argument-hint: "<chemin de la spec>"
---

Implémente les lots de la spec : $ARGUMENTS

1. Refuse, explique pourquoi et arrête-toi si `git branch --show-current` ne commence pas par `claude/`, si `git status --porcelain` n'est pas vide, ou si la spec n'est pas commitée. Puis lance `python3 "${CLAUDE_SKILL_DIR}/plan-lots.py" <spec>` :
   - `rien` : rien à implémenter ;
   - `sequentiel L<n>` : flux habituel (codeur sur `claude/<sujet>`) ;
   - code 2 : affiche la raison et arrête-toi ;
   - `vague …`, `base <sha>`, `codeurs <K>`, `env …` : continue.
2. Pour chaque lot de la vague, lance un agent `kit-perso:codeur` avec `isolation: "worktree"`, au plus `K` à la fois (appels dans le même message ; le suivant quand l'un rend). Brief habituel, plus :
   - `Lots : L<n>`
   - `Branche : claude/<sujet>-L<n>`
   - `Base : <sha>` (le codeur part de ce commit, quel que soit celui du worktree à sa création)
   - `Env : <assignations des lignes env, {lot} remplacé par L<n>, séparées par des espaces>`

   Quand un codeur rend et que sa branche coche `- [x] L<n>` : si son `CARGO_TARGET_DIR` (`{lot}` remplacé) se termine par `/target/lot-L<n>`, fais `rm -rf` de ce dossier avant de lancer le codeur suivant. Un autre dossier, choisi par l'utilisateur, n'est jamais supprimé.
3. Intégration, sur `claude/<sujet>`, dans l'ordre des lots. N'intègre un lot que si `git show claude/<sujet>-L<n>:<spec>` montre `- [x] L<n>`. Commande : `git cherry-pick <base>..claude/<sujet>-L<n>` (historique linéaire, commits `(L<n>)` inchangés). Conflit : `git cherry-pick --abort`, lot à refaire ; ne résous jamais un conflit à la main.
4. Lance les tests du projet une fois sur `claude/<sujet>`, avec tout le budget (sans les variables `Env`). Rouges : arrête-toi et rapporte, sans corriger.
5. Lot à refaire (conflit) : un seul nouvel essai, codeur séquentiel sur `claude/<sujet>`. Lot en échec (codeur arrêté, case non cochée) : ne l'intègre pas, ne lance rien d'autre, rapporte.
6. Nettoie les lots intégrés : `git worktree remove <chemin>` (sans `--force` : un worktree sale est gardé et cité), `git branch -D` de `claude/<sujet>-L<n>` et de la branche créée par Claude Code (chemin et branche donnés par le résultat de l'agent, sinon `git worktree list`), puis `git worktree prune`. Les lots en échec gardent worktree et branche, cités au rapport (chemin, branche, raison), mais fais `rm -rf` du dossier `target/lot-L<n>` de chaque lot en échec (mêmes conditions qu'à l'étape 2 ; cargo recompilera à la reprise). Le rapport cite chaque dossier supprimé. Ne pousse jamais les branches de lot.
7. Lance `/kit-perso:draft`, puis reprends à l'étape 1 jusqu'à `rien` ou à la coupure (`> Coupure PR`) ; un seul `relecteur`, à la fin.

Interdit : `--force`, `gh pr merge`, pousser une branche de lot, tout push sur `main`.
