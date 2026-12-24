#!/usr/bin/env python3
"""Hook SubagentStart et SessionStart : injecte les règles de regles-agents.md, puis celles du fichier
facultatif $CLAUDE_PLUGIN_DATA/regles-locales.md (agents du kit : sections `## commun` et `## <agent>` ;
session principale : section `## session`).
Ne fait que recopier du texte. Fail-open : toute erreur donne sortie 0 sans rien sur stdout."""
import json, os, sys

AGENTS = ("specs", "codeur", "relecteur", "relecteur-leger", "explorateur")

def sections(chemin, noms):
    """Texte des sections `## <nom>` demandées, dans l'ordre de `noms`."""
    lues, courante = {}, None
    with open(chemin, encoding="utf-8") as f:
        for ligne in f.read().splitlines():
            if ligne.startswith("## "):
                courante = ligne[3:].strip()
            elif courante in noms:
                lues.setdefault(courante, []).append(ligne)
    textes = ("\n".join(lues.get(n, [])).strip() for n in noms)
    return [t for t in textes if t]

def main():
    entree = json.load(sys.stdin)
    if entree.get("hook_event_name") == "SessionStart":
        evenement, noms = "SessionStart", ("session",)
    else:
        agent = entree.get("agent_type")
        nom = next((n for n in AGENTS if agent in (n, "kit-perso:" + n)), None)
        if nom is None:
            return
        evenement, noms = "SubagentStart", ("commun", nom)
    textes = sections(os.path.join(os.path.dirname(os.path.abspath(__file__)), "regles-agents.md"), noms)
    base = os.environ.get("CLAUDE_PLUGIN_DATA") or os.path.join("~", ".claude", "plugins", "data", "kit-perso")
    try:
        textes += sections(os.path.join(os.path.expanduser(base), "regles-locales.md"), noms)
    except FileNotFoundError:
        pass
    if textes:
        print(json.dumps({"hookSpecificOutput": {
            "hookEventName": evenement,
            "additionalContext": "Règles de l'utilisateur (kit-perso) :\n" + "\n".join(textes),
        }}, ensure_ascii=False))

try:
    main()
except Exception as e:
    print(f"regles-agents : règles non injectées ({type(e).__name__})", file=sys.stderr)
