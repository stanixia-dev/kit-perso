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

exit $((ECHECS > 0))
