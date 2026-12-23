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
FIN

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

# hooks.json
declare_hook() { # $1 = événement, $2 = script
  python3 -c 'import json,sys; d=json.load(open(sys.argv[1]))["hooks"]; assert any(sys.argv[3] in h["command"] and "${CLAUDE_PLUGIN_ROOT}" in h["command"] and "matcher" not in g for g in d[sys.argv[2]] for h in g["hooks"])' \
    "$RACINE/hooks/hooks.json" "$1" "$2" 2>/dev/null
}
declare_hook SubagentStart regles-agents.py && ok "hooks.json : SubagentStart" || ko "hooks.json : SubagentStart"

exit $((ECHECS > 0))
