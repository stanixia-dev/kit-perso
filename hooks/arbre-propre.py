#!/usr/bin/env python3
"""Hook SubagentStop : relance une fois le codeur qui s'arrête avec un arbre git sale.
Silencieux (sortie 0) pour un autre agent, une relance déjà faite, hors dépôt ou en cas d'erreur."""
import json, subprocess, sys

MAX = 10

def main():
    data = json.load(sys.stdin)
    if data.get("agent_type") not in ("codeur", "kit-perso:codeur") or data.get("stop_hook_active"):
        return
    cwd = data.get("cwd")
    if not cwd:
        return
    # -z : chemins bruts, sans guillemets ni échappement
    r = subprocess.run(["git", "-C", cwd, "status", "--porcelain", "-z", "--untracked-files=all"],
                       capture_output=True, timeout=20)
    if r.returncode:
        return
    chemins, champs = [], iter(r.stdout.decode("utf-8", "replace").split("\0"))
    for champ in champs:
        if not champ:
            continue
        chemins.append(champ[3:])
        if "R" in champ[:2] or "C" in champ[:2]:
            next(champs, None)  # ancien nom d'un renommage ou d'une copie
    if not chemins:
        return
    liste = "\n".join(chemins[:MAX])
    if len(chemins) > MAX:
        liste += f"\n… et {len(chemins) - MAX} autres"
    print(json.dumps({"decision": "block", "reason":
        "Arbre git sale :\n" + liste + "\nCommite le travail vert du lot en cours (tests passés). "
        "Si tu t'arrêtes sur un échec, ne commite pas l'état rouge : laisse l'arbre tel quel et cite ces fichiers au rapport."},
        ensure_ascii=False))

try:
    main()
except Exception:
    pass
