# Lots parallèles : un dossier de compilation cargo par lot

Statut : livrée
Tickets : #79

## Objectif

Dans une vague de lots parallèles, chaque codeur reçoit aujourd'hui le même `CARGO_TARGET_DIR` (`{racine}/target`, `skills/lots-paralleles/plan-lots.py:169`). Cargo donne le même nom d'artefact à un membre du workspace quel que soit le worktree : un lot compile donc par-dessus un autre (E0061 vu dans clippy). On isole chaque lot dans `{racine}/target/lot-L<n>`, on plafonne le nombre de codeurs selon le disque libre et on supprime le dossier d'un lot dès que son codeur l'a réussi.

## Hors périmètre

- Partager les dépendances déjà compilées entre lots (amorce, `sccache`) : chaque lot recompile tout.
- Le `CARGO_TARGET_DIR` de `scripts/contre-test.sh`, de la CI (`skills/ci-projet`) et des tests d'intégration de l'étape 4 du skill (sans `Env`).
- Nettoyer automatiquement les dossiers de lot laissés par une session interrompue (nettoyage manuel documenté).

## Conception

Faits vérifiés le 2026-12-27 (cargo 1.99.1, git 2.47.3, workspace jetable de 2 membres dans `/tmp`) :
- Deux copies du même workspace dans deux dossiers, même `CARGO_TARGET_DIR` : mêmes noms dans `target/debug/deps` (cause du ticket confirmée).
- `CARGO_TARGET_DIR` dans l'environnement prime sur `build.target-dir` d'un `.cargo/config.toml`. Cargo crée un `CARGO_TARGET_DIR` absent, dossiers parents compris.
- Amorce par liens durs (`cp -al` du target/ d'origine) : cargo réécrit sur place des fichiers partagés (`deps/*.d`, `invoked.timestamp` de `.fingerprint`). Résultat : une source modifiée dans l'origine passe pour `Fresh` après la compilation du lot. Cette amorce est donc dangereuse.
- `git worktree remove` sans `--force` supprime un `target/` ignoré par git.
- Taille : sur un workspace Rust réel, une compilation complète de la base (`target/contre-test`) occupe 2,8 Go (`du -sh`). Le `target/` d'un worktree réutilisé pendant des semaines occupe 31 Go, dont 11 Go d'`incremental`. Le surcoût de clippy (métadonnées `check`) n'a pas été mesuré.

Options comparées :
- (a) `{racine}/target/lot-L<n>`, retenue. La variable explicite prime sur une config cargo et sur un `CARGO_TARGET_DIR` hérité de la session. Les dossiers sont regroupés au même endroit, et le skill supprime chacun dès le retour de son codeur : au plus K dossiers en même temps. Les lots compilent vraiment en parallèle, car chaque dossier a son propre verrou cargo.
- (b) `target/` du worktree (ne pas poser la variable) : il est supprimé par `git worktree remove` sans code de nettoyage. En revanche, une config `build.target-dir` ou une variable héritée réunit de nouveau les lots sans rien signaler, et les dossiers restent jusqu'à l'étape 6, soit autant que de lots dans la vague.
- (c) Amorce copiée depuis `{racine}/target` : elle coûte la taille entière de ce dossier par lot (jusqu'à 31 Go mesurés), ce qui est impossible avec 10 Go libres. L'amorce par liens durs est rejetée (fraîcheur faussée, voir ci-dessus). Un reflink n'est pas possible : le disque est en ext4 (`df -T /`).

Coût disque : environ 3 à 4 Go par lot actif, estimé d'après les 2,8 Go mesurés plus une marge pour clippy (non mesurée). Le pic vaut K lots, avec K ≤ disque libre / 4 Gio, et ne dépasse donc jamais le disque libre. Avec 10 Go libres, K vaut au plus 2.

Règles :
- `plan-lots.py` : si `{racine}/Cargo.toml` existe, le défaut devient `CARGO_TARGET_DIR={racine}/target/lot-{lot}`. Le skill remplace `{lot}` par `L<n>` au lancement de chaque codeur, dans toutes les lignes `env`, ce qui permet aussi d'écrire `{lot}` dans `.kit-perso-lots`. Une ligne `env CARGO_TARGET_DIR=…` de `.kit-perso-lots` remplace toujours ce défaut (`env.update(surcharges)` inchangé).
- Plafond disque : si la valeur finale de `CARGO_TARGET_DIR` contient `{lot}`, alors `K = min(K, max(1, libre // 4))`, où `libre` est l'espace libre en Gio du premier dossier existant en remontant depuis cette valeur (avec `{lot}` retiré), via `shutil.disk_usage`. `KIT_PERSO_DISQUE_GIO` (entier) le remplace pour les tests. Si le disque est illisible (`OSError`), on n'applique pas de plafond. On choisit 4 Gio parce qu'une compilation complète mesurée prend 2,8 Go, plus la marge pour clippy.
- Skill : quand un codeur rend et que sa branche coche `- [x] L<n>`, et si son `CARGO_TARGET_DIR` (avec `{lot}` remplacé) se termine par `/target/lot-L<n>`, le skill fait `rm -rf` de ce dossier avant de lancer le codeur suivant. Un lot en échec garde son dossier pendant la vague, puis le skill en fait `rm -rf` à l'étape 6 (nettoyage), même si son worktree et sa branche sont gardés : cargo recompilera si l'on reprend le lot. Le rapport cite le dossier supprimé. Un dossier choisi par l'utilisateur hors de `target/lot-L<n>` n'est jamais supprimé.

## Fichiers

- `skills/lots-paralleles/plan-lots.py` — modifier — défaut `lot-{lot}`, `disque_gio()`, plafond disque, docstring (`{lot}`, `KIT_PERSO_DISQUE_GIO`).
- `tests/test_perf.sh` — modifier — `unset`/helper `plan` avec `KIT_PERSO_DISQUE_GIO`, cas `plan : cargo` (l. 170-171) mis à jour, nouveaux cas disque et surcharge, grep doc.
- `skills/lots-paralleles/SKILL.md` — modifier — étape 2 : `{lot}` remplacé dans `Env` ; suppression du dossier de lot au retour du codeur.
- `README.md` — modifier — l. 317 (`{lot}`), § « Limite cargo » (l. 319) remplacé par « Cargo : un dossier par lot ».
- `docs/specs/perf-serveur.md` — modifier — l. 40, 41, 89, 106 : nouvelle valeur et renvoi « remplacé par target-par-lot (#79) ».
- `CHANGELOG.md` — modifier — entrée 3.19.0.
- `.claude-plugin/plugin.json` — modifier — version 3.19.0 (MINEUR : `{lot}` et plafond disque ajoutés).

## Étapes

1. Dans `tests/test_perf.sh`, ajouter `KIT_PERSO_DISQUE_GIO` à l'`unset` (l. 7) et `KIT_PERSO_DISQUE_GIO=100` aux variables du helper `plan` (l. 134). Écrire les cas des critères 1 à 6 et vérifier qu'ils échouent.
2. `plan-lots.py` : construire `env` (défauts + surcharges) avant le calcul de `K`. Défaut cargo `{racine}/target/lot-{lot}`. Ajouter `disque_gio(valeur)` sur le modèle de `ram_gio()`, puis appliquer le plafond. `{lot}` reste littéral dans la sortie (après `shlex.quote`, la valeur est entre apostrophes). Les tests passent.
3. `SKILL.md` : à l'étape 2, écrire `Env : <assignations des lignes env, {lot} remplacé par L<n>, séparées par des espaces>` ; ajouter la règle de suppression (voir Conception) et la mention du dossier conservé au rapport (étape 6). Ajouter les greps doc dans `test_perf.sh`.
4. Mettre à jour README, `perf-serveur.md`, CHANGELOG et version. Le README cite le nettoyage manuel des restes : `rm -rf <racine>/target/lot-L*`.
5. Clôture : cocher les critères, passer à `Statut : livrée`, archiver la spec.

## Critères d'acceptation

- [x] Avec `Cargo.toml` à la racine et sans config, la sortie contient `env CARGO_TARGET_DIR='<racine>/target/lot-{lot}'` — test : `bash tests/test_perf.sh` (plan : cargo)
- [x] Avec `Cargo.toml` : `KIT_PERSO_DISQUE_GIO=8` donne `codeurs 2` et `KIT_PERSO_DISQUE_GIO=4` donne `codeurs 1` — test : `bash tests/test_perf.sh` (plan : disque)
- [x] (négatif) Avec `KIT_PERSO_DISQUE_GIO=0` et `Cargo.toml`, la sortie donne `codeurs 1`, jamais 0, sans refus — test : `bash tests/test_perf.sh` (plan : disque plein)
- [x] (non-régression) Sans `Cargo.toml`, `KIT_PERSO_DISQUE_GIO=0` ne change pas `K` et aucune ligne `CARGO_TARGET_DIR` n'apparaît — test : `bash tests/test_perf.sh` (plan : disque sans cargo)
- [x] (non-régression) `.kit-perso-lots` avec `env CARGO_TARGET_DIR={racine}/target` remet le dossier partagé et n'applique pas de plafond disque (`KIT_PERSO_DISQUE_GIO=0`, `codeurs 2`) — test : `bash tests/test_perf.sh` (plan : surcharge cargo)
- [x] `.kit-perso-lots` avec `env CARGO_TARGET_DIR=<dossier>/c-{lot}` : la valeur est conservée avec `{lot}`, et le plafond disque s'applique — test : `bash tests/test_perf.sh` (plan : surcharge cargo par lot)
- [x] `SKILL.md` cite `{lot}` et `target/lot-L<n>`, et le README cite `lot-{lot}` — test : `bash tests/test_perf.sh` (doc : skill, doc : README)
- [x] (non-régression) Toutes les suites du kit passent — test : `bash tests/test_hooks.sh`
- [ ] Sur un projet Rust, une vague de 2 lots crée `target/lot-L<a>` et `target/lot-L<b>`, et chaque dossier disparaît au retour de son codeur réussi — test : manuel (`ls <racine>/target` pendant et après `/kit-perso:lots-paralleles`)

## Tests

```
bash tests/test_perf.sh
bash tests/test_hooks.sh
claude plugin validate --strict .
```

## Questions ouvertes

Tranchées le 2026-12-27 :
- 4 Gio par lot non réglable dans `.kit-perso-lots` : `codeurs <n>` suffit pour abaisser `K`.
- `docs/specs/perf-serveur.md` : après la mise à jour de ses lignes 40, 41, 89 et 106, passer à `Statut : livrée` et la déplacer dans `docs/specs/archives/` (lot L2).
- Le dossier d'un lot en échec est lui aussi supprimé, à l'étape 6 (place disque).

## Lots

- [x] L1 — Dossier par lot et plafond disque dans le plan (étapes 1-2)
  Fichiers : `skills/lots-paralleles/plan-lots.py`, `tests/test_perf.sh`
  Fait quand : cas plan : cargo, disque, disque plein, surcharge cargo verts — `bash tests/test_perf.sh`
- [x] L2 — Skill, documentation, version et clôture (étapes 3-5)
  Fichiers : `skills/lots-paralleles/SKILL.md`, `tests/test_perf.sh`, `README.md`, `docs/specs/perf-serveur.md` (→ `docs/specs/archives/`), `CHANGELOG.md`, `.claude-plugin/plugin.json`
  Fait quand : greps doc verts (dont suppression du dossier d'un lot en échec à l'étape 6, et `perf-serveur.md` archivée en `Statut : livrée`) et suites vertes — `bash tests/test_hooks.sh`
