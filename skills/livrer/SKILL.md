---
name: livrer
description: Pousse la branche claude/<sujet> courante, passe sa PR draft en prête (ou l'ouvre) avec un corps structuré, puis suit la CI. À utiliser seulement quand le relecteur (ou relecteur-leger pour un correctif unique) a rendu OK sur le HEAD courant (pas après un correctif non relu) ; l'orchestrateur la lance alors de lui-même.
argument-hint: "[chemin de la spec]"
---

Livre la branche courante : $ARGUMENTS (chemin de la spec, facultatif).

1. Invoquée sans demande de l'utilisateur et sans relecture OK du HEAD courant : arrête-toi et dis-le. « Relecture OK du HEAD courant » : rapport `OK` de `relecteur`, ou de `relecteur-leger` après une relecture complète qui ne relevait qu'un seul problème. Refuse aussi si `git branch --show-current` ne commence pas par `claude/` ou si `git status --porcelain` n'est pas vide. Explique pourquoi et arrête-toi.
2. Lance les tests/lint du projet ; s'ils échouent, arrête-toi et dis-le.
3. Banc exigé : lance `python3 "$S" --exige --base main`, où `S=$(ls ~/.claude/plugins/cache/kit-perso/kit-perso/*/hooks/garde-secret.py 2>/dev/null | sort -V | tail -1)` (dans le dépôt kit-perso : `hooks/garde-secret.py`).
   - `aucun banc exigé` (ou script introuvable) : pas de section Banc dans la PR.
   - Sinon, reprends les lignes `Banc :` du rapport de relecture OK sur le HEAD courant. Arrête-toi et dis « banc exigé sans résultat de relecture sur <HEAD> » si une ligne manque, si son SHA diffère de `git rev-parse HEAD` ou si elle est rouge (`M` > 0, ou code non nul sans comptes).
   - Sinon, retiens une ligne de totaux pour tous les scripts exigés : `Banc : <N> réussis / <M> échecs sur <sha court, 7 caractères>`. Ne cite pas le chemin du script : garde-secret refuse sa mention dans un heredoc.
4. Contrôle de la CI (lecture seule ; ne bloque pas : annonce clairement le résultat puis continue, sans demander) :
   - `git fetch -q origin main`, puis `W` = `git ls-tree --name-only origin/main .github/workflows/` filtré sur `*.yml|*.yaml`.
   - `D` : `git grep -q verifie-manifestes origin/main -- .github/workflows` (job `deps` du kit présent).
   - `R` (rulesets) : `gh api repos/{owner}/{repo}/rules/branches/main --jq '[.[] | select(.type == "required_status_checks")] | length'` ; échec avec `HTTP 403` et `Upgrade to GitHub Pro` sur stderr = plan gratuit (voir `G`) ; autre échec = inconnu.
   - `P` (protection classique) : `gh api repos/{owner}/{repo}/branches/main/protection --jq '.required_status_checks.checks | length'` ; échec avec `HTTP 404` sur stderr = 0 (pas de protection) ; échec avec `HTTP 403` et `Upgrade to GitHub Pro` = plan gratuit (voir `G`) ; autre échec = inconnu. Pas de `//` dans `--jq`.
   - `G` : `R` ou `P` a répondu 403 « Upgrade to GitHub Pro ». Ce n'est pas une erreur : la valeur concernée compte 0 (pas « inconnu »).
   - « Checks exigés » = `R` > 0 ou `P` > 0. Messages (préfixe `CI :`) :
     - `W` vide et aucun check exigé : « ce dépôt n'a aucune CI : rien ne vérifiera la PR. Lance /kit-perso:ci-projet. »
     - `W` non vide sans `D` : « workflows présents sans le job deps du kit (/kit-perso:ci-projet --sans-tests) »
     - `W` non vide sans check exigé : « checks non obligatoires sur main : Settings > Rules > Rulesets »
     - check exigé et `W` vide : « des checks sont exigés mais aucun workflow sur main : la PR restera bloquée »
     - `G` : « plan gratuit : checks obligatoires indisponibles » (remplace « checks non obligatoires sur main » ; ne produit pas « règles illisibles »)
     - `R` ou `P` inconnu (hors `G`) : « règles de main illisibles (droits ou réseau) »

   Répète ces messages dans le message final.
5. État de la PR : `gh pr view --json number,isDraft,state`. Trois cas : aucune PR ouverte (`no pull requests found`, `MERGED` ou `CLOSED`), PR draft, PR déjà prête. Autre échec : cite stderr et arrête-toi.
   Ce qui lance la CI dépend du cas : `gh pr ready` (draft), `gh pr create` (aucune PR), le push (déjà prête). Juste avant cette action, lance `T0=$(date -u +%Y-%m-%dT%H:%M:%SZ); echo "$T0"` et garde la valeur affichée.
6. `git push -u origin <branche>`.
7. Prépare un titre en français et un corps contenant les sections :
   - Quoi
   - Pourquoi
   - Comment tester
   - Banc, seulement si le contrôle 3 a retenu une ligne de totaux : cette ligne, après « Comment tester »
   - Spec (lien vers le chemin donné en argument ; s'il n'existe plus, vers `docs/specs/archives/<même nom>`)

   - Tickets, seulement si la spec porte une ligne `Tickets : #a, #b` : une ligne `Closes #a` par ticket si la spec est archivée (PR qui la termine), sinon `Refs #a`

   Termine le corps par la ligne d'attribution demandée par le contexte, si elle existe.
   Puis, selon l'étape 5 :
   - Aucune PR ouverte : `gh pr create` (non draft) avec ce titre et ce corps.
   - PR draft : écris le corps dans un fichier hors du dépôt, `gh pr edit <n> --body-file <fichier>`, puis `gh pr ready <n>`.
   - PR déjà prête : `gh pr edit <n> --body-file <fichier>` seul.
8. Suis la CI avec le script du kit, qui appelle l'API REST (pas la commande `gh pr checks` en mode suivi, incompatible avec un jeton à droits fins). Lance ceci en arrière-plan (`run_in_background`), en remplaçant `<T0>` par la valeur affichée à l'étape 5, recopiée littéralement (l'état du shell ne persiste pas d'un appel à l'autre) :
   ```
   K=$(ls ~/.claude/plugins/cache/kit-perso/kit-perso/*/scripts/suivi-ci.py 2>/dev/null | sort -V | tail -1); python3 "$K" <T0>
   ```
   Dans le dépôt kit-perso : `python3 scripts/suivi-ci.py <T0>`. Script introuvable : dis « suivi CI indisponible », donne le lien de la PR et passe à l'étape 9.
   Pendant l'attente, aucune commande (ni `sleep`, ni `git`, ni `gh`, ni lecture de la sortie) : attends la notification de fin, puis recopie le résumé. Le script ne compte que les runs créés depuis `T0` et non `skipped` (ceux sautés pendant la phase draft sont ignorés) et se borne à 10 min. Selon son code de sortie :
   - 0 : CI verte.
   - 1 : CI rouge (check en échec, lien et fin du log), sans corriger : l'utilisateur décide.
   - 2 : erreur ; cite son message et dis « suivi CI indisponible ».
   - 3, aucun run : si `W` était vide, dis « pas de CI configurée (/kit-perso:ci-projet) », et sinon « CI configurée mais pas déclenchée : vérifier `on:` du workflow, Actions activées (Settings > Actions), workflow présent sur main ».
   - 4 : dis « runner occupé ou hors ligne » et rends la main.
   - 5 : dis « CI toujours en cours après 10 min » et rends la main.

   Pour les codes 3, 4 et 5, recopie aussi la ligne `Revérifier :` du script.
9. Termine par l'état de la CI (avec les messages `CI :` du contrôle), le lien de la PR, un résumé en 3 lignes et le rappel de faire `/clear`. Ne commence pas d'autre tâche.

Interdit : `--force`, `gh pr merge`, tout push sur `main`.
