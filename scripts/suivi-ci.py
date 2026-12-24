#!/usr/bin/env python3
"""Suit la CI du commit courant et ne rend qu'un résumé (25 lignes au plus). Autonome, stdlib uniquement.
Usage : suivi-ci.py <T0> (AAAA-MM-JJTHH:MM:SSZ : seuls comptent les runs créés depuis T0 et non sautés).
Codes : 0 verte, 1 rouge, 2 erreur, 3 aucun run, 4 runner en file, 5 toujours en cours.
Délais en secondes : KIT_PERSO_CI_PAUSE (20), KIT_PERSO_CI_ATTENTE (300, file), KIT_PERSO_CI_MAX (600)."""
import json, os, re, shlex, subprocess, sys, time

VERTES = ("success", "neutral")
ECHECS_GH = 3
LIGNES_MAX = 25
LIGNES_LOG = 20

def delai(nom, defaut):
    valeur = os.environ.get(nom, "")
    return int(valeur) if re.fullmatch(r"[0-9]+", valeur) else defaut

def net(texte):
    """Une ligne sans caractères de contrôle, bornée."""
    return re.sub(r"[\x00-\x1f\x7f-\x9f]", " ", str(texte))[:300]

def lance(*commande):
    """(code, stdout, stderr) ; une commande absente ou bloquée vaut un échec."""
    try:
        r = subprocess.run(commande, capture_output=True, text=True, errors="replace", timeout=60)
    except (OSError, subprocess.TimeoutExpired) as e:
        return 127, "", str(e)
    return r.returncode, r.stdout, r.stderr

def erreur(message):
    print(f"suivi-ci : {net(message)}", file=sys.stderr)
    sys.exit(2)

def t0_valide(t0):
    if not re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", t0, re.ASCII):
        return False
    try:
        time.strptime(t0, "%Y-%m-%dT%H:%M:%SZ")
    except ValueError:
        return False
    return True

def git(*args):
    code, sortie, err = lance("git", *args)
    if code or not sortie.strip():
        erreur((err.strip().splitlines() or ["pas de branche ou de commit courant"])[0])
    return sortie.strip()

def liste_runs(branche, commit, t0):
    """(runs retenus, None), ou (None, 1re ligne de l'erreur de gh)."""
    code, sortie, err = lance("gh", "run", "list", "--branch", branche, "--commit", commit,
                              "--json", "status,conclusion,name,databaseId,createdAt,url")
    if code == 0:
        try:
            return [r for r in json.loads(sortie)
                    if r["createdAt"] >= t0 and r["conclusion"] != "skipped"], None
        except (ValueError, TypeError, KeyError):
            err = "réponse illisible"
    return None, (err.strip().splitlines() or [f"code {code}"])[0]

def rouge(rouges):
    """Affiche les runs rouges et la fin du log du premier."""
    place = LIGNES_MAX - LIGNES_LOG
    montres = rouges if len(rouges) <= place else rouges[:place - 1]
    for r in montres:
        print(net(f"CI rouge : {r.get('name')} ({r.get('conclusion')}) {r.get('url')}"))
    if len(rouges) > len(montres):
        print(f"… et {len(rouges) - len(montres)} autres runs rouges")
    code, sortie, _ = lance("gh", "run", "view", str(rouges[0].get("databaseId")), "--log-failed")
    if code == 0:
        for ligne in sortie.rstrip().splitlines()[-LIGNES_LOG:]:
            print(net(ligne))
    return 1

def suit(t0):
    branche = git("branch", "--show-current")
    commit = git("rev-parse", "HEAD")
    pause = delai("KIT_PERSO_CI_PAUSE", 20)
    attente = delai("KIT_PERSO_CI_ATTENTE", 300)
    plafond = delai("KIT_PERSO_CI_MAX", 600)
    debut = time.monotonic()
    echecs = 0
    while True:
        runs, err = liste_runs(branche, commit, t0)
        if runs is None:
            echecs += 1
            if echecs >= ECHECS_GH:
                erreur(f"gh en échec : {err}")
            time.sleep(pause)
            continue
        echecs = 0
        ecoule = time.monotonic() - debut
        en_cours = [r for r in runs if r.get("status") != "completed"]
        rouges = [r for r in runs if r.get("status") == "completed" and r.get("conclusion") not in VERTES]
        if runs and not en_cours:
            if rouges:
                return rouge(rouges)
            print(net("CI verte : " + ", ".join(str(r.get("name")) for r in runs)))
            return 0
        en_file = en_cours and ecoule >= attente and all(r.get("status") == "queued" for r in en_cours)
        if en_file or ecoule >= plafond:
            break
        time.sleep(pause)
    if rouges:  # un échec déjà connu prime sur les runs non terminés
        return rouge(rouges)
    if not runs:
        message, code = f"CI : aucun run depuis {t0}", 3
    elif en_file:
        message, code = "CI : runner occupé ou hors ligne", 4
    else:
        message, code = f"CI : toujours en cours après {plafond} s", 5
    print(message)
    print(f"Revérifier : KIT_PERSO_CI_MAX=0 python3 {shlex.quote(os.path.abspath(__file__))} {t0}")
    return code

def main():
    if len(sys.argv) != 2 or not t0_valide(sys.argv[1]):
        print("usage : suivi-ci.py <T0 au format AAAA-MM-JJTHH:MM:SSZ>", file=sys.stderr)
        return 2
    return suit(sys.argv[1])

if __name__ == "__main__":
    sys.exit(main())
