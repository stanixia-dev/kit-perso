---
name: draft
description: Sauvegarde la branche claude/<sujet> courante sur GitHub, la pousse et ouvre la PR en draft si elle n'existe pas, sans lancer la CI. À utiliser après chaque commit de spec ou de lot, sans relecture ; une fois la PR prête, c'est livrer qui pousse (relecture OK exigée).
argument-hint: "[chemin de la spec]"
---

Sauvegarde la branche courante dans une PR draft : $ARGUMENTS (chemin de la spec, facultatif). Pas de relecture ni de tests ici : les commits sont déjà verts et garde-secret scanne avant le push.

1. Refuse, explique pourquoi et arrête-toi si :
   - `git branch --show-current` ne commence pas par `claude/`, ou `git status --porcelain` n'est pas vide ;
   - `gh pr view --json number,isDraft,state` montre une PR `OPEN` non draft : « PR déjà prête : un push lancerait la CI ; relecture OK puis livrer » ;
   - la PR est `MERGED` ou `CLOSED` : « nouvelle branche nécessaire » ;
   - `gh pr view` échoue pour une autre raison que l'absence de PR (`no pull requests found`) : l'état est inconnu, cite stderr.
2. `git fetch -q origin main`. Si `git ls-tree --name-only origin/main .github/workflows/` liste des workflows et que `git grep -q ready_for_review origin/main -- .github/workflows` échoue, annonce puis continue : `CI : workflows sans saut des drafts : chaque push lance la CI (régénère avec /kit-perso:ci-projet)`.
3. `git push -u origin <branche>`.
4. Pas de PR : `gh pr create --draft`, avec un titre en français et un corps contenant les sections Quoi, Pourquoi, Spec (lien vers le chemin donné en argument) et, si la spec porte une ligne `Tickets : #a, #b`, Tickets (une ligne `Refs #a` par ticket). Termine le corps par la ligne d'attribution demandée par le contexte, si elle existe. PR draft déjà là : rien à faire, le push suffit.
   - En cas d'échec (PR draft non disponibles sur le plan du dépôt, droits…), ne réessaie pas sans `--draft` : la CI partirait. Cite stderr et arrête-toi sur « branche poussée sans PR » ; `livrer` ouvrira la PR plus tard.
5. Termine par le lien de la PR (ou « branche poussée sans PR ») et « draft, CI non lancée » (après le message `CI :` de l’étape 2, la CI a été lancée : ne dis pas le contraire). Pas de rappel `/clear` : le travail continue.

Interdit : `--force`, `gh pr merge`, passer la PR en prête (c'est le rôle de `livrer`), tout push sur `main`.
