#!/usr/bin/env bash
# Tests de alerte-contexte.py, sur transcripts fabriqués. Lancer depuis n'importe où.
set -u
RACINE=$(cd "$(dirname "$0")/.." && pwd)
H="$RACINE/hooks/alerte-contexte.py"
ECHECS=0
ok() { echo "OK    $1"; }
ko() { echo "ECHEC $1"; ECHECS=$((ECHECS + 1)); }
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"
export CLAUDE_PLUGIN_DATA="$HOME/.claude/plugins/data/kit-perso"
export PYTHONDONTWRITEBYTECODE=1
unset KIT_PERSO_SEUIL_CONTEXTE
ETAT="$CLAUDE_PLUGIN_DATA/contexte"
T="$TMP/transcript.jsonl"

msg() { # $1 = taille, $2 = id, $3 = modèle, $4 = isSidechain : une ligne assistant
  printf '{"type":"assistant","isSidechain":%s,"message":{"id":"%s","model":"%s","usage":{"input_tokens":%s,"cache_creation_input_tokens":1000,"cache_read_input_tokens":%s,"output_tokens":500}}}\n' \
    "${4:-false}" "${2:-m1}" "${3:-modele}" 10 "$(($1 - 1010))"
}
compact() { echo '{"type":"system","subtype":"compact_boundary"}'; }
hook() { # $1 = session_id, $2 = événement, $3 = transcript ; stderr dans $TMP/err
  printf '{"session_id":"%s","hook_event_name":"%s","transcript_path":"%s"}' "$1" "${2:-Stop}" "${3:-$T}" \
    | python3 "$H" 2>"$TMP/err"
}
message() { python3 -c 'import json,sys; print(json.load(sys.stdin)["systemMessage"])' 2>/dev/null; }
alerte() { # $1 = nom, $2 = k attendu, $3 = session
  local out rc; out=$(hook "$3"); rc=$?
  [ "$rc" = 0 ] && [ "$(message <<<"$out")" = "Contexte à $2 k tokens (seuil ${4:-100} k) : /compact pour le résumer, ou /clear si la tâche est finie." ] \
    && ok "contexte : $1" || ko "contexte : $1"
}
muet() { # $1 = nom, puis arguments de hook
  local nom=$1 out rc; shift
  out=$(hook "$@"); rc=$?
  [ -f "$H" ] && [ "$rc" = 0 ] && [ -z "$out" ] && ok "contexte : $nom" || ko "contexte : $nom"
}

msg 111000 > "$T"
alerte "seuil" 111 s1
muet "palier répété" s1
msg 149999 > "$T"; muet "même palier" s1
msg 161000 > "$T"; alerte "palier suivant" 161 s1
msg 111000 > "$T"; muet "redescente au-dessus du seuil" s1
msg 90000 > "$T"; muet "sous le seuil" s1
[ ! -e "$ETAT/s1" ] && ok "contexte : état supprimé sous le seuil" || ko "contexte : état supprimé sous le seuil"
msg 120000 > "$T"; alerte "retour sous le seuil" 120 s1
msg 100000 > "$T"; alerte "bornes 100000" 100 b1
msg 99999 > "$T"; muet "bornes 99999" b2

{ msg 60000 m1; msg 60000 m1; } > "$T"; muet "id dédupliqué" d1
{ msg 111000 m1; msg 111000 m1; } > "$T"; alerte "id dédupliqué au-dessus" 111 d2
{ msg 111000; msg 500000 m2 modele true; } > "$T"; alerte "sidechain" 111 c1
{ msg 111000; msg 2000 m2 '<synthetic>'; } > "$T"; alerte "synthétique" 111 c2
{ msg 111000; compact; } > "$T"; muet "compact" c3
{ msg 111000; compact; msg 130000 m2; } > "$T"; alerte "message après compact" 130 c4
python3 -c 'l="{\"type\":\"user\",\"x\":\"" + "a" * 1000 + "\"}\n"; print(l * 5200, end="")' > "$T"
msg 111000 >> "$T"
[ "$(stat -c %s "$T")" -gt 5000000 ] && alerte "gros transcript" 111 g1 || ko "contexte : gros transcript"
{ msg 111000; echo 'ligne illisible'; echo '[1]'; printf '{"type":"assistant","message":'; } > "$T"
alerte "lignes illisibles ignorées" 111 g2

msg 111000 > "$T"
export KIT_PERSO_SEUIL_CONTEXTE=150000; muet "seuil réglé" r1
export KIT_PERSO_SEUIL_CONTEXTE=20000; alerte "seuil réglé plus bas" 111 r2 20
unset KIT_PERSO_SEUIL_CONTEXTE
out=$(hook u1 UserPromptSubmit)
python3 -c 'import json,sys; d=json.load(sys.stdin); h=d["hookSpecificOutput"]; assert d["systemMessage"].startswith("Contexte à 111 k"); assert h["hookEventName"]=="UserPromptSubmit"; assert h["additionalContext"]=="Le contexte dépasse 111 k tokens : en fin de réponse, propose /compact ou /clear à l\x27utilisateur."' <<<"$out" 2>/dev/null \
  && ok "contexte : UserPromptSubmit" || ko "contexte : UserPromptSubmit"
out=$(hook u2)
[ -n "$out" ] && ! grep -q hookSpecificOutput <<<"$out" && ok "contexte : Stop sans hookSpecificOutput" || ko "contexte : Stop sans hookSpecificOutput"

i=0
for v in abc 0 -5; do
  i=$((i + 1))
  export KIT_PERSO_SEUIL_CONTEXTE=$v
  alerte "seuil invalide $v" 111 "i$i"
  grep -q 'alerte-contexte : seuil invalide, 100000 appliqué' "$TMP/err" && ok "contexte : seuil invalide message $v" || ko "contexte : seuil invalide message $v"
done
unset KIT_PERSO_SEUIL_CONTEXTE

liste() { find "$TMP" -type f ! -name err | sort; }
avant=$(liste)
for entree in 'pas du json' '[1]' '{}'; do
  out=$(echo "$entree" | python3 "$H" 2>"$TMP/err"); rc=$?
  [ "$rc" = 0 ] && [ -z "$out" ] && [ -f "$H" ] && ok "contexte : entrée illisible $entree" || ko "contexte : entrée illisible $entree"
done
muet "transcript absent" a1 Stop "$TMP/absent"
[ -s "$TMP/err" ] && ok "contexte : transcript absent message" || ko "contexte : transcript absent message"
for s in '../x' '' "$(printf 'a%.0s' $(seq 101))"; do
  muet "session invalide ${s:0:10}" "$s"
done
[ "$(liste)" = "$avant" ] && ok "contexte : aucun fichier écrit" || ko "contexte : aucun fichier écrit"

touch -d '8 days ago' "$ETAT/vieux"; touch -d '6 days ago' "$ETAT/recent"
alerte "écriture avec ménage" 111 m1
[ ! -e "$ETAT/vieux" ] && [ -e "$ETAT/recent" ] && ok "contexte : états de plus de 7 jours supprimés" || ko "contexte : états de plus de 7 jours supprimés"
env -u CLAUDE_PLUGIN_DATA bash -c 'printf "{\"session_id\":\"repli\",\"transcript_path\":\"%s\"}" "$2" | python3 "$1"' _ "$H" "$T" >/dev/null 2>&1
[ -f "$ETAT/repli" ] && ok "contexte : repli sans CLAUDE_PLUGIN_DATA" || ko "contexte : repli sans CLAUDE_PLUGIN_DATA"

echo "Échecs : $ECHECS"
exit $((ECHECS > 0))
