#!/usr/bin/env python3
"""Hook SessionStart : alerte si le disque / dépasse un seuil (KIT_PERSO_SEUIL_DISQUE, entier 0-100, défaut 85).
Jamais bloquant : toujours sortie 0.
Variable de test KIT_PERSO_DISQUE_OCTETS="<utilisé> <libre>" : remplace la mesure réelle."""
import json, os, re, shutil, sys

DEFAUT = 85

def lire_seuil():
    valeur = os.environ.get("KIT_PERSO_SEUIL_DISQUE")
    if not valeur:
        return DEFAUT
    if re.fullmatch(r"[0-9]{1,3}", valeur) and int(valeur) <= 100:
        return int(valeur)
    print(f"alerte-disque : seuil invalide, {DEFAUT} appliqué", file=sys.stderr)
    return DEFAUT

def main():
    seuil = lire_seuil()
    test = os.environ.get("KIT_PERSO_DISQUE_OCTETS")
    if test:
        utilise, libre = (int(x) for x in test.split())
    else:
        d = shutil.disk_usage("/")
        utilise, libre = d.used, d.free
    taux = -(-100 * utilise // (utilise + libre))  # arrondi supérieur, comme df
    if taux > seuil:
        print(json.dumps({
            "systemMessage": f"Disque / à {taux} % (seuil {seuil} %) : proposer un nettoyage.",
            "hookSpecificOutput": {
                "hookEventName": "SessionStart",
                "additionalContext": f"Le disque / est à {taux} % : préviens l'utilisateur et propose un nettoyage avant toute tâche lourde.",
            },
        }, ensure_ascii=False))

try:
    main()
except Exception as e:
    print(f"alerte-disque : mesure impossible ({type(e).__name__})", file=sys.stderr)
