#!/usr/bin/env bash
# Tests des agents sobres : frontmatter et hooks associés. Lancer depuis n'importe où.
set -u
RACINE=$(cd "$(dirname "$0")/.." && pwd)
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR
ECHECS=0
ok() { echo "OK    $1"; }
ko() { echo "ECHEC $1"; ECHECS=$((ECHECS + 1)); }
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"
export CLAUDE_PLUGIN_DATA="$HOME/.claude/plugins/data/kit-perso"
export PYTHONDONTWRITEBYTECODE=1

champ() { # $1 = agent, $2 = clé du frontmatter
  awk -v k="$2:" '/^---$/ { n++; if (n == 2) exit; next } n == 1 && index($0, k) == 1 { v = substr($0, length(k) + 1); sub(/^ */, "", v); print v }' "$RACINE/agents/$1.md"
}

# frontmatter
while IFS='|' read -r a modele effort outils tours; do
  [ "$(champ "$a" model)" = "$modele" ] && [ "$(champ "$a" effort)" = "$effort" ] && [ "$(champ "$a" tools)" = "$outils" ] \
    && ok "frontmatter : modèle inchangé $a" || ko "frontmatter : modèle inchangé $a"
  [ "$(champ "$a" omitClaudeMd)" = true ] && ok "frontmatter : omitClaudeMd $a" || ko "frontmatter : omitClaudeMd $a"
  [ "$(champ "$a" disallowedTools)" = "Skill, Agent, mcp__*" ] && ok "frontmatter : disallowedTools $a" || ko "frontmatter : disallowedTools $a"
  [ "$(champ "$a" maxTurns)" = "$tours" ] && ok "frontmatter : maxTurns $a" || ko "frontmatter : maxTurns $a"
  [ -z "$(champ "$a" mcpServers)$(champ "$a" hooks)$(champ "$a" permissionMode)" ] \
    && ok "frontmatter : champs ignorés absents $a" || ko "frontmatter : champs ignorés absents $a"
done <<'FIN'
specs|opus|high|Read, Grep, Glob, Write, Bash|
codeur|sonnet|medium|Read, Grep, Glob, Edit, Write, Bash|
relecteur|opus|high|Read, Grep, Glob, Bash|
explorateur|haiku|low|Read, Grep, Glob, Bash|20
relecteur-leger|sonnet|medium|Read, Grep, Glob, Bash|15
FIN
[ "$(champ relecteur-leger name)" = relecteur-leger ] \
  && [ "$(champ relecteur-leger description)" = "Revérifie un correctif unique après une relecture complète du relecteur qui n'a relevé qu'un problème. Lecture seule. Ne remplace pas la première relecture." ] \
  && ok "frontmatter : nom et description relecteur-leger" || ko "frontmatter : nom et description relecteur-leger"

# regles
REGLES="$RACINE/hooks/regles-agents.py"
regles() { # $1 = agent_type ; stderr dans $TMP/err
  printf '{"hook_event_name":"SubagentStart","agent_type":"%s"}' "$1" | python3 "$REGLES" 2>"$TMP/err"
}
contexte() { # extrait additionalContext ; échoue si la sortie n'est pas celle attendue
  python3 -c 'import json,sys; h=json.load(sys.stdin)["hookSpecificOutput"]; assert h["hookEventName"]=="SubagentStart"; c=h["additionalContext"]; assert c.startswith("Règles de l\x27utilisateur (kit-perso) :\n"); print(c)' 2>/dev/null
}
for t in kit-perso:codeur codeur; do
  c=$(regles "$t" | contexte)
  grep -q 'garde-secret' <<<"$c" && grep -q 'attribution' <<<"$c" && ok "regles : $t" || ko "regles : $t"
done
c=$(regles kit-perso:explorateur | contexte)
grep -q 'garde-secret' <<<"$c" && ! grep -q 'attribution' <<<"$c" && ok "regles : explorateur" || ko "regles : explorateur"
[ ! -e "$CLAUDE_PLUGIN_DATA/regles-locales.md" ] && c=$(regles kit-perso:relecteur | contexte) && [ -n "$c" ] && [ ! -s "$TMP/err" ] \
  && ok "regles : locales absentes relecteur" || ko "regles : locales absentes relecteur"
mkdir -p "$CLAUDE_PLUGIN_DATA"
printf '## commun\nLOCALE-COMMUNE\n\n## codeur\nLOCALE-CODEUR\n\n## autre\nLOCALE-AUTRE\n' > "$CLAUDE_PLUGIN_DATA/regles-locales.md"
c=$(regles kit-perso:codeur | contexte); r=$(regles kit-perso:relecteur | contexte)
grep -q 'LOCALE-CODEUR' <<<"$c" && grep -q 'LOCALE-COMMUNE' <<<"$c" && ! grep -q 'LOCALE-AUTRE' <<<"$c" \
  && grep -q 'LOCALE-COMMUNE' <<<"$r" && ! grep -q 'LOCALE-CODEUR' <<<"$r" && ok "regles : locales codeur" || ko "regles : locales codeur"
repli="$HOME/.claude/plugins/data/kit-perso"
c=$(env -u CLAUDE_PLUGIN_DATA bash -c 'printf "{\"agent_type\":\"codeur\"}" | python3 "$1"' _ "$REGLES" | contexte)
[ "$repli" = "$CLAUDE_PLUGIN_DATA" ] && grep -q 'LOCALE-CODEUR' <<<"$c" && ok "regles : repli sans CLAUDE_PLUGIN_DATA" || ko "regles : repli sans CLAUDE_PLUGIN_DATA"
rm "$CLAUDE_PLUGIN_DATA/regles-locales.md"
session() { # $1 = hook à lancer ; stderr dans $TMP/err
  echo '{"hook_event_name":"SessionStart","source":"startup"}' | python3 "$1" 2>"$TMP/err"
}
contexte_session() {
  python3 -c 'import json,sys; h=json.load(sys.stdin)["hookSpecificOutput"]; assert h["hookEventName"]=="SessionStart"; c=h["additionalContext"]; assert c.startswith("Règles de l\x27utilisateur (kit-perso) :\n"); print(c)' 2>/dev/null
}
c=$(session "$REGLES" | contexte_session)
grep -q 'kit-perso:relecteur-leger' <<<"$c" && grep -q 'Relu sur' <<<"$c" && ! grep -q 'garde-secret' <<<"$c" && [ ! -s "$TMP/err" ] \
  && ok "regles : session" || ko "regles : session"
printf '## commun\nLOCALE-COMMUNE\n\n## session\nLOCALE-SESSION\n' > "$CLAUDE_PLUGIN_DATA/regles-locales.md"
c=$(session "$REGLES" | contexte_session)
grep -q 'kit-perso:relecteur-leger' <<<"$c" && grep -q 'LOCALE-SESSION' <<<"$c" && ! grep -q 'LOCALE-COMMUNE' <<<"$c" \
  && ok "regles : session locale" || ko "regles : session locale"
printf '## relecteur-leger\nLOCALE-LEGER\n' > "$CLAUDE_PLUGIN_DATA/regles-locales.md"
for t in kit-perso:relecteur-leger relecteur-leger; do
  c=$(regles "$t" | contexte)
  grep -q 'garde-secret' <<<"$c" && grep -q 'conventions à faire respecter' <<<"$c" && grep -q 'LOCALE-LEGER' <<<"$c" \
    && ! grep -q 'attribution' <<<"$c" && ok "regles : relecteur-leger $t" || ko "regles : relecteur-leger $t"
done
rm "$CLAUDE_PLUGIN_DATA/regles-locales.md"
mkdir -p "$TMP/sans-session"; cp "$REGLES" "$TMP/sans-session/"
printf '## commun\nCOMMUN\n' > "$TMP/sans-session/regles-agents.md"
out=$(session "$TMP/sans-session/regles-agents.py"); rc=$?
[ "$rc" = 0 ] && [ -z "$out" ] && [ ! -s "$TMP/err" ] && ok "regles : session absente" || ko "regles : session absente"
for t in general-purpose autre:codeur; do
  out=$(regles "$t"); rc=$?
  [ "$rc" = 0 ] && [ -z "$out" ] && [ -f "$REGLES" ] && ok "regles : agent étranger $t" || ko "regles : agent étranger $t"
done
for entree in 'pas du json' '[1]'; do
  out=$(echo "$entree" | python3 "$REGLES" 2>"$TMP/err"); rc=$?
  [ "$rc" = 0 ] && [ -z "$out" ] && [ -s "$TMP/err" ] && ok "regles : JSON illisible $entree" || ko "regles : JSON illisible $entree"
done
cp "$REGLES" "$TMP/regles-agents.py" 2>/dev/null
out=$(echo '{"agent_type":"codeur"}' | python3 "$TMP/regles-agents.py" 2>"$TMP/err"); rc=$?
[ "$rc" = 0 ] && [ -z "$out" ] && [ -s "$TMP/err" ] && ok "regles : fichier du kit absent" || ko "regles : fichier du kit absent"
[ -f "$RACINE/hooks/regles-agents.md" ] && ! grep -qiE '/home/|opus|sonnet|haiku' "$RACINE/hooks/regles-agents.md" \
  && ok "regles : fichier générique" || ko "regles : fichier générique"

# arbre
ARBRE="$RACINE/hooks/arbre-propre.py"
DEPOT="$TMP/depot"; HORS="$TMP/hors"; mkdir -p "$DEPOT" "$HORS"
git -C "$DEPOT" init -q
echo a > "$DEPOT/suivi.txt"; echo '*.log' > "$DEPOT/.gitignore"
git -C "$DEPOT" add -A; git -C "$DEPOT" -c user.name=t -c user.email=t@t commit -qm init
arbre() { # $1 = agent_type, $2 = cwd, $3 = stop_hook_active
  printf '{"hook_event_name":"SubagentStop","agent_type":"%s","cwd":"%s","stop_hook_active":%s}' "$1" "$2" "${3:-false}" \
    | python3 "$ARBRE" 2>/dev/null
}
raison() { python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["decision"]=="block"; print(d["reason"])' 2>/dev/null; }
muet() { # nom, puis arguments d'arbre
  local nom=$1 out rc; shift
  out=$(arbre "$@"); rc=$?
  [ -f "$ARBRE" ] && [ "$rc" = 0 ] && [ -z "$out" ] && ok "arbre : $nom" || ko "arbre : $nom"
}
touch "$DEPOT/ignore.log"
muet propre kit-perso:codeur "$DEPOT"
echo b >> "$DEPOT/suivi.txt"
r=$(arbre kit-perso:codeur "$DEPOT" | raison)
grep -q 'suivi.txt' <<<"$r" && grep -q 'ne commite pas' <<<"$r" && ok "arbre : modifié" || ko "arbre : modifié"
muet "relance unique" kit-perso:codeur "$DEPOT" true
muet "autre agent" kit-perso:relecteur "$DEPOT"
muet "hors dépôt" kit-perso:codeur "$HORS"
git -C "$DEPOT" checkout -q suivi.txt
mkdir "$DEPOT/sous"; echo n > "$DEPOT/sous/nouveau é.txt"
r=$(arbre codeur "$DEPOT" | raison)
grep -q 'sous/nouveau é.txt' <<<"$r" && ok "arbre : non suivi" || ko "arbre : non suivi"
rm -r "$DEPOT/sous"
for i in 01 02 03 04 05 06 07 08 09 10 11 12; do touch "$DEPOT/f$i"; done
r=$(arbre kit-perso:codeur "$DEPOT" | raison)
[ "$(grep -oE '\bf[0-9]{2}\b' <<<"$r" | wc -l)" = 10 ] && grep -q 'et 2 autres' <<<"$r" && ok "arbre : liste tronquée" || ko "arbre : liste tronquée"

# disque
DISQUE="$RACINE/hooks/alerte-disque.py"
disque() { # $1 = "utilisé libre", $2 = seuil (facultatif) ; stderr dans $TMP/err
  env -u KIT_PERSO_SEUIL_DISQUE ${2+KIT_PERSO_SEUIL_DISQUE="$2"} KIT_PERSO_DISQUE_OCTETS="$1" python3 "$DISQUE" </dev/null 2>"$TMP/err"
}
alerte() { # $1 = taux, $2 = seuil ; lit la sortie du hook
  python3 -c 'import json,sys; d=json.load(sys.stdin); h=d["hookSpecificOutput"]; assert h["hookEventName"]=="SessionStart" and sys.argv[1]+" %" in h["additionalContext"]; assert sys.argv[1]+" %" in d["systemMessage"] and "seuil "+sys.argv[2]+" %" in d["systemMessage"]' "$1" "$2" 2>/dev/null
}
disque '851 149' | alerte 86 85 && ok "disque : au-dessus" || ko "disque : au-dessus"
out=$(disque '85 15'); rc=$?
[ -f "$DISQUE" ] && [ "$rc" = 0 ] && [ -z "$out" ] && ok "disque : au seuil" || ko "disque : au seuil"
out=$(disque '86 14' 90); rc=$?
[ -f "$DISQUE" ] && [ "$rc" = 0 ] && [ -z "$out" ] && disque '91 9' 90 | alerte 91 90 && ok "disque : seuil réglé" || ko "disque : seuil réglé"
for v in abc 150 -1; do
  out=$(disque '86 14' "$v"); rc=$?
  [ "$rc" = 0 ] && alerte 86 85 <<<"$out" && grep -q 'seuil invalide' "$TMP/err" && ok "disque : seuil invalide $v" || ko "disque : seuil invalide $v"
done
out=$(disque 'n importe quoi'); rc=$?
[ -f "$DISQUE" ] && [ "$rc" = 0 ] && [ -z "$out" ] && ok "disque : mesure impossible" || ko "disque : mesure impossible"
env -u KIT_PERSO_DISQUE_OCTETS python3 "$DISQUE" </dev/null >/dev/null 2>"$TMP/err" && [ ! -s "$TMP/err" ] \
  && ok "disque : mesure réelle" || ko "disque : mesure réelle"

# hooks.json
declare_hook() { # $1 = événement, $2 = script
  python3 -c 'import json,sys; d=json.load(open(sys.argv[1]))["hooks"]; assert any(sys.argv[3] in h["command"] and "${CLAUDE_PLUGIN_ROOT}" in h["command"] and "matcher" not in g for g in d[sys.argv[2]] for h in g["hooks"])' \
    "$RACINE/hooks/hooks.json" "$1" "$2" 2>/dev/null
}
declare_hook SubagentStart regles-agents.py && ok "hooks.json : SubagentStart" || ko "hooks.json : SubagentStart"
declare_hook SubagentStop arbre-propre.py && ok "hooks.json : SubagentStop" || ko "hooks.json : SubagentStop"
declare_hook SessionStart alerte-disque.py && ok "hooks.json : SessionStart" || ko "hooks.json : SessionStart"
declare_hook SessionStart regles-agents.py && ok "hooks.json : SessionStart règles" || ko "hooks.json : SessionStart règles"
declare_hook Stop alerte-contexte.py && ok "hooks.json : Stop" || ko "hooks.json : Stop"

# rapport des agents (#62)
consigne() { grep -qF -- "$2" "$RACINE/agents/$1.md"; } # $1 = agent, $2 = texte exact
for a in codeur relecteur relecteur-leger; do
  consigne "$a" 'tâches lancées en arrière-plan' && consigne "$a" 'TaskStop' && consigne "$a" '`Arrière-plan : aucun`' \
    && ok "rapport : arrière-plan $a" || ko "rapport : arrière-plan $a"
done

# SHA testé (#63)
consigne codeur '`Testé sur : <sha court>`' && consigne codeur 'git rev-parse --short HEAD' \
  && ok "rapport : SHA testé codeur" || ko "rapport : SHA testé codeur"
consigne relecteur '`Testé sur : <sha court>`' && consigne relecteur 'tests non relancés sur' \
  && ok "rapport : SHA testé relecteur" || ko "rapport : SHA testé relecteur"

# relecture légère
consigne relecteur '`Relu sur : <sha court>`' && consigne relecteur 'git rev-parse --short HEAD' \
  && ok "rapport : relu sur relecteur" || ko "rapport : relu sur relecteur"
consigne relecteur-leger '`Relu sur : <sha court de HEAD>`' && consigne relecteur-leger '`Testé sur : <sha court>`' \
  && consigne relecteur-leger 'Relecture complète requise' && consigne relecteur-leger 'git merge-base --is-ancestor' \
  && ok "rapport : relu sur relecteur-leger" || ko "rapport : relu sur relecteur-leger"

# doc
V=$(sed -n 's/.*"version": "\([0-9.]*\)".*/\1/p' "$RACINE/.claude-plugin/plugin.json")
[ -n "$V" ] && grep -m1 '^## ' "$RACINE/CHANGELOG.md" | grep -qF "## $V — " && grep -q '^## 3\.18\.0 — ' "$RACINE/CHANGELOG.md" \
  && ok "doc : version" || ko "doc : version"
R="$RACINE/README.md"
grep -q '^## Agents sobres' "$R" && grep -q 'KIT_PERSO_SEUIL_DISQUE' "$R" && grep -q 'KIT_PERSO_SEUIL_CONTEXTE' "$R" \
  && grep -q '^| relecteur-leger |' "$R" && grep -qF 'suivi-ci.py' "$R" && ok "doc : README" || ko "doc : README"
L="$RACINE/skills/livrer/SKILL.md"
grep -qF 'suivi-ci.py' "$L" && grep -qF 'relecteur-leger' "$L" && ! grep -qF 'sleep 20' "$L" && ok "doc : livrer" || ko "doc : livrer"

exit $((ECHECS > 0))
