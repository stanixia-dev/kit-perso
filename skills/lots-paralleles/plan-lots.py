#!/usr/bin/env python3
"""Prochaine étape d'une spec à lots, sur stdout. Lecture seule, stdlib uniquement.
Usage : plan-lots.py <spec>
  « rien » (tous les lots cochés), « sequentiel L<n> », ou :
  « vague L2 L3 », « base <sha> », « codeurs <K> », « env <NOM=valeur> » (une par ligne).
  « {lot} » reste dans les valeurs « env » : le skill le remplace par L<n> pour chaque codeur.
Refus (code 2, raison sur stderr) : lots d'une vague qui partagent un chemin, chemin illisible, dernier lot
parallèle, config invalide.
Variables : KIT_PERSO_CODEURS (plafond de codeurs) ; pour les tests, KIT_PERSO_RAM_GIO et KIT_PERSO_DISQUE_GIO."""
import importlib.util, os, posixpath, re, shlex, shutil, subprocess, sys

sys.dont_write_bytecode = True
ICI = os.path.dirname(os.path.realpath(__file__))
LOT = re.compile(r"^- \[([ xX])\] L(\d+)\b(.*)$")
MARQUE = "(parallèle)"
CONFIG = ".kit-perso-lots"
GIO_PAR_LOT = 4  # compilation complète mesurée : 2,8 Go, plus la marge pour clippy

class Refus(Exception):
    pass

def git(*args):
    r = subprocess.run(["git", *args], capture_output=True, text=True)
    if r.returncode:
        raise Refus(f"git {args[0]} : {r.stderr.strip()}")
    return r.stdout.strip()

def lit_lots(texte):
    """Lots de la section « ## Lots » : {n, fait, parallele, coupure (avant le lot), fichiers}."""
    lots, dans_section, bloc, coupure, suite = [], False, False, False, False
    for ligne in texte.splitlines():
        if ligne.lstrip().startswith("```"):
            bloc = not bloc
            continue
        if bloc:
            continue
        if ligne.startswith("## "):
            dans_section = ligne.rstrip() == "## Lots"
            continue
        if not dans_section:
            continue
        m = LOT.match(ligne)
        if m:
            lots.append({"n": int(m.group(2)), "fait": m.group(1) != " ", "parallele": m.group(3).rstrip().endswith(MARQUE),
                         "coupure": coupure, "fichiers": ""})
            coupure = suite = False
        elif ligne.startswith("> Coupure PR"):
            coupure, suite = True, False
        elif lots:
            s = ligne.strip()
            if s.startswith("Fichiers :"):
                lots[-1]["fichiers"], suite = s.removeprefix("Fichiers :"), True
            elif suite and s and ligne[0].isspace() and not s.startswith("Fait quand"):
                lots[-1]["fichiers"] += " " + s
            else:
                suite = False
    return lots

def prochaine_vague(lots):
    restants = [l for l in lots if not l["fait"]]
    vague = restants[:1]
    if vague and vague[0]["parallele"]:
        for l in restants[1:]:
            # une coupure entre deux lots non cochés, lots cochés intermédiaires compris, arrête la vague
            entre = lots[lots.index(vague[-1]) + 1:lots.index(l) + 1]
            if not l["parallele"] or any(x["coupure"] for x in entre):
                break
            vague.append(l)
    return vague

def chemins(lot):
    texte = lot["fichiers"]
    trouves = re.findall(r"`([^`]*)`", texte)
    # hors backticks : seulement des commentaires entre parenthèses, « la spec » et des séparateurs
    reste = re.sub(r"\([^()]*\)", "", re.sub(r"`[^`]*`", "", texte))
    if not trouves or re.sub(r"\bla spec\b|\bet\b|[\s,;.+]", "", reste):
        raise Refus(f"L{lot['n']} : chaque chemin de « Fichiers : » doit être entre backticks ({texte.strip() or 'ligne vide'})")
    propres = []
    for c in trouves:
        if "*" in c:
            raise Refus(f"L{lot['n']} : joker interdit dans un lot parallèle : {c}")
        p = posixpath.normpath(c.strip())
        if p.startswith("/") or p.split("/")[0] == "..":
            raise Refus(f"L{lot['n']} : chemin hors du dépôt : {c}")
        propres.append(p)
    return propres

def verifie_disjoints(vague, spec):
    vus = []
    for lot in vague:
        siens = [p for p in chemins(lot) if p != spec]
        for p in siens:
            for n, q in vus:
                if p == q or "." in (p, q) or p.startswith(q + "/") or q.startswith(p + "/"):
                    raise Refus(f"L{n} et L{lot['n']} partagent un chemin : {q} / {p}")
        vus += [(lot["n"], p) for p in siens]

def lit_config(racine_courante):
    """(codeurs ou None, {NOM: valeur}) du fichier facultatif .kit-perso-lots."""
    codeurs, env = None, {}
    try:
        with open(os.path.join(racine_courante, CONFIG), encoding="utf-8") as f:
            lignes = f.read().splitlines()
    except FileNotFoundError:
        return codeurs, env
    for brute in lignes:
        ligne = brute.strip()
        if not ligne or ligne.startswith("#"):
            continue
        c = re.fullmatch(r"codeurs\s+([0-9]+)", ligne)
        e = re.fullmatch(r"env\s+([A-Z_][A-Z0-9_]*)=(.*)", ligne)
        if c and codeurs is None and 1 <= int(c.group(1)) <= 16:
            codeurs = int(c.group(1))
        elif e:
            env[e.group(1)] = e.group(2)
        else:
            raise Refus(f"{CONFIG} : ligne refusée : {ligne}")
    return codeurs, env

def ram_gio():
    """RAM disponible en Gio, ou None si illisible."""
    test = os.environ.get("KIT_PERSO_RAM_GIO", "")
    if re.fullmatch(r"[0-9]+", test):
        return int(test)
    try:
        with open("/proc/meminfo", encoding="ascii") as f:
            return int(re.search(r"^MemAvailable:\s+(\d+) kB$", f.read(), re.M).group(1)) // 1048576
    except (OSError, AttributeError, ValueError):
        return None

def disque_gio(chemin):
    """Espace libre en Gio au premier dossier existant en remontant depuis chemin, ou None si illisible."""
    test = os.environ.get("KIT_PERSO_DISQUE_GIO", "")
    if re.fullmatch(r"[0-9]+", test):
        return int(test)
    while not os.path.isdir(chemin) and chemin != os.path.dirname(chemin):
        chemin = os.path.dirname(chemin)
    try:
        return shutil.disk_usage(chemin).free // 1073741824
    except OSError:
        return None

def plafond():
    valeur = os.environ.get("KIT_PERSO_CODEURS")
    if valeur:
        if not re.fullmatch(r"[0-9]+", valeur) or int(valeur) < 1:
            raise Refus(f"KIT_PERSO_CODEURS invalide : {valeur}")
        return int(valeur)
    ram = ram_gio()
    return 4 if ram is None else min(4, ram // 2)

def budget_cpu():
    s = importlib.util.spec_from_file_location("budget_cpu", os.path.join(ICI, "..", "..", "scripts", "budget-cpu.py"))
    m = importlib.util.module_from_spec(s)
    s.loader.exec_module(m)
    return m.budget()

def plan(chemin_spec):
    with open(chemin_spec, encoding="utf-8") as f:
        lots = lit_lots(f.read())
    if not lots:
        raise Refus("aucun lot sous « ## Lots »")
    vague = prochaine_vague(lots)
    if not vague:
        return ["rien"]
    if lots[-1]["parallele"]:
        raise Refus(f"L{lots[-1]['n']} : le dernier lot de la spec ne peut pas être parallèle (clôture et archivage)")
    if len(vague) == 1:
        return [f"sequentiel L{vague[0]['n']}"]
    courant = git("rev-parse", "--show-toplevel")
    verifie_disjoints(vague, os.path.relpath(os.path.realpath(chemin_spec), os.path.realpath(courant)))
    codeurs, surcharges = lit_config(courant)
    # le checkout principal, dont le target/ sert à tous les worktrees
    racine = os.path.dirname(git("rev-parse", "--path-format=absolute", "--git-common-dir"))
    env = {"KIT_PERSO_BUDGET_CPU": "{jobs}", "CARGO_BUILD_JOBS": "{jobs}", "RUST_TEST_THREADS": "{jobs}",
           "MAKEFLAGS": "-j{jobs}"}
    if os.path.isfile(os.path.join(racine, "Cargo.toml")):
        env["CARGO_TARGET_DIR"] = "{racine}/target/lot-{lot}"
    env.update(surcharges)
    b = budget_cpu()
    k = max(1, min(len(vague), b // 2, plafond()))
    if codeurs:
        k = min(k, codeurs)
    cible = env.get("CARGO_TARGET_DIR", "")
    if "{lot}" in cible:  # un dossier de compilation par codeur : le disque borne aussi leur nombre
        libre = disque_gio(os.path.join(courant, cible.replace("{racine}", racine).replace("{lot}", "")))
        if libre is not None:
            k = min(k, max(1, libre // GIO_PAR_LOT))
    jobs = str(max(1, b // k))
    return (["vague " + " ".join(f"L{l['n']}" for l in vague), "base " + git("rev-parse", "HEAD"), f"codeurs {k}"]
            + [f"env {nom}={shlex.quote(v.replace('{jobs}', jobs).replace('{racine}', racine))}" for nom, v in env.items()])

def main():
    if len(sys.argv) != 2:
        print("usage : plan-lots.py <spec>", file=sys.stderr)
        return 2
    try:
        print("\n".join(plan(sys.argv[1])))
    except (Refus, OSError, UnicodeDecodeError) as e:
        print(f"plan-lots : {e}", file=sys.stderr)
        return 2
    return 0

if __name__ == "__main__":
    sys.exit(main())
