#!/usr/bin/env python3
"""Hook Stop : alerte quand le contexte de la session dépasse un seuil (KIT_PERSO_SEUIL_CONTEXTE, tokens,
entier > 0, défaut 100000), puis tous les 50000 tokens. Lit la fin du transcript.
État : $CLAUDE_PLUGIN_DATA/contexte/<session_id> (dernier palier signalé).
Jamais bloquant : toujours sortie 0, fail-open."""
import json, os, re, sys, time

DEFAUT = 100000
PALIER = 50000
FIN = 4 * 1024 * 1024
PEREMPTION = 7 * 24 * 3600

def lire_seuil():
    valeur = os.environ.get("KIT_PERSO_SEUIL_CONTEXTE")
    if not valeur:
        return DEFAUT
    if re.fullmatch(r"[0-9]{1,12}", valeur) and int(valeur) > 0:
        return int(valeur)
    print(f"alerte-contexte : seuil invalide, {DEFAUT} appliqué", file=sys.stderr)
    return DEFAUT

def taille_contexte(chemin):
    """Tokens en contexte au dernier message de la session principale ; 0 après une compaction ;
    None si aucun message exploitable."""
    with open(chemin, "rb") as f:
        debut = max(0, f.seek(0, os.SEEK_END) - FIN)
        f.seek(debut)
        lignes = f.read().split(b"\n")
    if debut:
        lignes = lignes[1:]  # première ligne partielle
    for ligne in reversed(lignes):
        try:
            d = json.loads(ligne.decode("utf-8", "replace"))
        except ValueError:
            continue
        if not isinstance(d, dict):
            continue
        if d.get("type") == "system" and d.get("subtype") == "compact_boundary":
            return 0
        m = d.get("message")
        if d.get("type") != "assistant" or d.get("isSidechain") is True or not isinstance(m, dict):
            continue
        u = m.get("usage")
        if m.get("model") == "<synthetic>" or not isinstance(u, dict):
            continue
        return sum(u.get(c) or 0 for c in ("input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"))
    return None

def menage(dossier):
    limite = time.time() - PEREMPTION
    for e in os.scandir(dossier):
        try:
            if e.is_file() and e.stat().st_mtime < limite:
                os.remove(e.path)
        except OSError:
            pass

def main():
    entree = json.load(sys.stdin)
    session = entree.get("session_id")
    if not isinstance(session, str) or not re.fullmatch(r"[A-Za-z0-9_-]{1,100}", session):
        return
    seuil = lire_seuil()
    taille = taille_contexte(entree["transcript_path"])
    if taille is None:
        return
    base = os.environ.get("CLAUDE_PLUGIN_DATA") or os.path.join("~", ".claude", "plugins", "data", "kit-perso")
    dossier = os.path.join(os.path.expanduser(base), "contexte")
    etat = os.path.join(dossier, session)
    if taille < seuil:
        try:
            os.remove(etat)
        except FileNotFoundError:
            pass
        return
    palier = (taille - seuil) // PALIER
    try:
        with open(etat, encoding="utf-8") as f:
            signale = int(f.read())
    except (FileNotFoundError, ValueError):
        signale = -1
    if palier <= signale:
        return
    os.makedirs(dossier, exist_ok=True)
    with open(etat, "w", encoding="utf-8") as f:
        f.write(str(palier))
    menage(dossier)
    n = taille // 1000
    sortie = {"systemMessage": f"Contexte à {n} k tokens (seuil {seuil // 1000} k) : "
                               "/compact pour le résumer, ou /clear si la tâche est finie."}
    if entree.get("hook_event_name") == "UserPromptSubmit":
        sortie["hookSpecificOutput"] = {
            "hookEventName": "UserPromptSubmit",
            "additionalContext": f"Le contexte dépasse {n} k tokens : en fin de réponse, propose /compact ou /clear à l'utilisateur.",
        }
    print(json.dumps(sortie, ensure_ascii=False))

try:
    main()
except Exception as e:
    print(f"alerte-contexte : contexte non mesuré ({type(e).__name__})", file=sys.stderr)
