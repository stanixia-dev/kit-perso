#!/usr/bin/env python3
"""Garde-secret : l'agent ne lit pas ~/.ssh, ~/.config/gh ni les .env, n'affiche et n'écrit aucun token, n'en commite aucun.
Modes : CLI (défaut), --empreintes (empreintes à jour), --exige (bancs exigés par le diff), --hook pre (PreToolUse), --hook post (PostToolUse / PostToolUseFailure), --hook stop (Stop), --ci (strict).
Le filtre de commandes est une aide ; les barrières sont le masquage de la sortie et le scan du résultat git.
Sortie 2 + message sur stderr = refus. Aucun message ne contient une valeur de secret."""
import argparse, fnmatch, glob, hashlib, importlib.util, json, math, os, re, stat, subprocess, sys, time
from collections import Counter
from datetime import date

DOSSIER = os.path.dirname(os.path.abspath(__file__))
EXCEPTIONS = ".garde-secret-exceptions"

# ---------- motifs ----------

FORTS = (("github", r"gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{60,}"),
         ("gitlab", r"glpat-[A-Za-z0-9_-]{20,}"), ("anthropic", r"sk-ant-[A-Za-z0-9_-]{32,}"),
         ("openai", r"sk-(?:proj|svcacct|admin)-[A-Za-z0-9_-]{32,}|sk-[A-Za-z0-9]{40,}"),
         ("aws", r"(?:AKIA|ASIA)[0-9A-Z]{16}(?![0-9A-Z])"), ("google", r"AIza[0-9A-Za-z_-]{35}"),
         ("slack", r"xox[abprs]-[0-9A-Za-z-]{20,}|hooks\.slack\.com/services/T[0-9A-Z]+/B[0-9A-Z]+/[0-9A-Za-z]{20,}"),
         ("stripe", r"[sr]k_live_[0-9A-Za-z]{20,}"), ("npm", r"npm_[A-Za-z0-9]{36}"), ("pypi", r"pypi-[A-Za-z0-9_-]{50,}"),
         ("cle-privee", r"-----BEGIN [A-Z ]*PRIVATE KEY(?: BLOCK)?-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY(?: BLOCK)?-----|\Z)"))
FAIBLES = (("jwt", r"eyJ[A-Za-z0-9_-]{10,2048}+\.eyJ[A-Za-z0-9_-]{10,2048}+\.[A-Za-z0-9_-]{10,2048}+"),
           ("url", r"[a-z][a-z0-9+.-]{0,30}://[^/\s:@'\"]+:(?P<v>[^/\s:@'\"]{8,})@"),
           ("affectation", r"(?i)(?:pass(?:word|wd|phrase)?|pwd|secret|token|api[_-]?key|access[_-]?key|auth[_-]?key)[\"']?\s*[:=]\s*[\"'](?P<v>[^\"'\s]{12,})[\"']"))

def compile_motifs(liste):
    out = []
    for nom, p in liste:
        flags = 0
        if p.startswith("(?i)"):  # un drapeau global doit rester en tête : il passe en argument
            p, flags = p[4:], re.I
        if nom != "cle-privee":
            p = r"(?<![A-Za-z0-9])(?:" + p + ")"
        out.append((nom, re.compile(p, flags)))
    return out

MOTIFS_FORTS, MOTIFS_FAIBLES = compile_motifs(FORTS), compile_motifs(FAIBLES)
FAUX_FAIBLE = re.compile(r"(?i)example|exemple|changeme|change_me|replace|your|xxx|dummy|fake|sample|placeholder|todo")
CHEMIN_DOC = re.compile(r"(^|/)(tests?|__tests__|specs?|fixtures?|docs?|examples?)/|\.(md|example|sample|template)$")

def entropie(v):
    n = len(v)
    return -sum(c / n * math.log2(c / n) for c in Counter(v).values()) if n else 0.0

def empreinte(v):
    return hashlib.sha256(v.encode("utf-8", "replace")).hexdigest()[:12]

def fort_ignore(v):
    return "EXAMPLE" in v or len(set(v)) < 6

def faible_ignore(v, chemin):
    return (bool(FAUX_FAIBLE.search(v)) or v[:1] in ("$", " ", "{", "<", "%") or entropie(v) < 3.0
            or bool(CHEMIN_DOC.search(chemin)))

def analyse(texte, chemin=""):
    """[(niveau, nom, valeur)] des secrets trouvés dans `texte` ; `chemin` écarte les faux positifs faibles de la doc."""
    out = []
    for niveau, motifs in (("fort", MOTIFS_FORTS), ("faible", MOTIFS_FAIBLES)):
        for nom, rx in motifs:
            for m in rx.finditer(texte):
                v = m.group("v") if "v" in rx.groupindex else m.group(0)
                if fort_ignore(v) if niveau == "fort" else faible_ignore(v, chemin):
                    continue
                out.append((niveau, nom, v))
    return out

# ---------- chemins ----------

PERSO = re.compile(r"(^|/)(\.ssh|\.gnupg|\.config/gh)(/|$)"
                   r"|(^|/)(\.aws/credentials|\.git-credentials|\.netrc|\.cargo/credentials(\.toml)?"
                   r"|\.docker/config\.json|\.claude/\.credentials\.json)$|^/proc/[^/]+/environ$")
ENV_NOM = re.compile(r"^(\.env(\..+)?|.+\.env|\.envrc)$")
ENV_EXEMPLE = re.compile(r"\.(example|sample|template|tmpl|dist|defaults?)$")
NOM_INTERDIT = re.compile(r"^(id_(rsa|dsa|ecdsa|ed25519)|\.netrc|\.git-credentials)$|\.(p12|pfx|jks|keystore)$")

def classe(chemin):
    """"perso" (clés, identifiants de l'utilisateur), "env" (fichier d'environnement) ou None."""
    if PERSO.search(chemin):
        return "perso"
    nom = chemin.rstrip("/").rsplit("/", 1)[-1]
    if ENV_NOM.match(nom) and not ENV_EXEMPLE.search(nom):
        return "env"
    # un joker de shell ne couvre un fichier caché que s'il commence par un point
    if nom.startswith(".") and any(c in nom for c in "*?") and (
            fnmatch.fnmatchcase(".env", nom) or fnmatch.fnmatchcase(".env.local", nom)):
        return "env"
    return None

def nom_interdit(chemin):
    return classe(chemin) == "env" or bool(NOM_INTERDIT.search(chemin.rsplit("/", 1)[-1]))

def developpe(t):
    home = os.path.expanduser("~")
    t = t.replace("${HOME}", home).replace("$HOME", home)
    return home + t[1:] if t == "~" or t.startswith("~/") else t

def classe_chemin(chemin, cwd):
    """Classe d'un chemin testé brut puis résolu (liens symboliques, relatif à cwd)."""
    brut = developpe(str(chemin))
    c = classe(brut)
    if c:
        return c
    return classe(os.path.realpath(brut if os.path.isabs(brut) else os.path.join(cwd or os.getcwd(), brut)))

# ---------- modules voisins (chargement paresseux) ----------

_modules = {}
def charge(fichier):
    if fichier not in _modules:
        spec = importlib.util.spec_from_file_location(fichier.removesuffix(".py").replace("-", "_"),
                                                      os.path.join(DOSSIER, fichier))
        m = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(m)
        _modules[fichier] = m
    return _modules[fichier]

def vm():
    return charge("verifie-manifestes.py")

def racine_de(dossier):
    top = vm().git(dossier or os.getcwd(), "rev-parse", "--show-toplevel")
    return top.strip() if top and top.strip() else None

# ---------- exceptions ----------

DIRECTIVES = ("script", "masque", "filtre", "depend", "exige")
# argument de filtre : `[a-z0-9-]+` sans tiret initial (jamais pris pour une option)
NOM_FILTRE = r"[a-z0-9][a-z0-9-]*"

def chemin_relatif_sur(c, glob=False):
    """Chemin relatif sans `..`, `.`, composant vide ni `/` initial ; caractères sûrs (glob : `*?[]` en plus)."""
    if not re.fullmatch(r"[A-Za-z0-9._/*?\[\]-]+" if glob else r"[A-Za-z0-9._/-]+", c):
        return False
    return all(x not in ("", ".", "..") for x in c.split("/"))

def directives(texte):
    """([(chemin, sha256|None)], [glob], {script: [glob]}, {script: [(n, chemin|None, sha256|None)]}, avertissements) :
    directives `script`, `masque`, `filtre` et `depend`."""
    scripts, masques, avert = [], [], []
    filtres, lignes, deps_l, deps = {}, [], [], {}
    for n, l in enumerate(texte.splitlines(), 1):
        p = l.split(None, 5 if l.split(None, 1)[:1] == ["depend"] else 4)
        if not p or p[0] not in DIRECTIVES:
            continue
        if p[0] == "depend":
            if len(p) < 2 or not chemin_relatif_sur(p[1]):
                avert.append(f"{EXCEPTIONS} ligne {n} ignorée (depend : script relatif invalide)")
                continue
            chemin = p[2] if len(p) > 2 and chemin_relatif_sur(p[2]) else None
            ok = chemin and len(p) >= 6 and re.fullmatch(r"[0-9a-f]{64}", p[3]) and re.fullmatch(r"\d{4}-\d{2}-\d{2}", p[4])
            if ok:
                try:
                    date.fromisoformat(p[4])
                except ValueError:
                    ok = False
            deps_l.append((n, p[1], chemin, p[3] if ok else None))
            continue
        if p[0] == "exige":  # lue par `exigences`, sans effet ici
            continue
        if p[0] == "script":
            if len(p) < 2 or not chemin_relatif_sur(p[1]):
                avert.append(f"{EXCEPTIONS} ligne {n} ignorée (script : chemin relatif invalide)")
                continue
            ok = len(p) >= 5 and re.fullmatch(r"[0-9a-f]{64}", p[2]) and re.fullmatch(r"\d{4}-\d{2}-\d{2}", p[3])
            if ok:
                try:
                    date.fromisoformat(p[3])
                except ValueError:
                    ok = False
            if not ok:
                avert.append(f"{EXCEPTIONS} ligne {n} : empreinte ou date invalide, exécution de {p[1]} refusée")
            scripts.append((p[1], p[2] if ok else None))
        elif p[0] == "filtre":
            ok = len(p) >= 5 and chemin_relatif_sur(p[2], True) and re.fullmatch(r"\d{4}-\d{2}-\d{2}", p[3])
            if ok:
                dernier = p[2].rsplit("/", 1)[-1]
                ok = dernier.count("*") == 1 and not re.search(r"[?\[\]]", dernier)
                try:
                    date.fromisoformat(p[3])
                except ValueError:
                    ok = False
            if ok:
                lignes.append((n, p[1], p[2]))
            else:
                avert.append(f"{EXCEPTIONS} ligne {n} ignorée (filtre : attendu script glob AAAA-MM-JJ raison)")
        else:
            ok = len(p) >= 4 and chemin_relatif_sur(p[1], True) and re.fullmatch(r"\d{4}-\d{2}-\d{2}", p[2])
            if ok:
                try:
                    date.fromisoformat(p[2])
                except ValueError:
                    ok = False
            if ok:
                masques.append(p[1])
            else:
                avert.append(f"{EXCEPTIONS} ligne {n} ignorée (masque : attendu glob AAAA-MM-JJ raison)")
    declares = {c for c, _ in scripts}
    for n, script, g in lignes:
        if script in declares:
            filtres.setdefault(script, []).append(g)
        else:
            avert.append(f"{EXCEPTIONS} ligne {n} ignorée (filtre : {script} n'est pas déclaré par `script`)")
    for n, script, chemin, sha in deps_l:
        if script not in declares:
            avert.append(f"{EXCEPTIONS} ligne {n} ignorée (depend : {script} n'est pas déclaré par `script`)")
            continue
        if sha is None:
            avert.append(f"{EXCEPTIONS} ligne {n} : dépendance mal déclarée, exécution de {script} refusée")
        deps.setdefault(script, []).append((n, chemin, sha))
    return scripts, masques, filtres, deps, avert

def exigences(texte, declares):
    """({script: [glob]}, avertissements) : directives `exige <script> <glob> AAAA-MM-JJ raison`."""
    res, avert = {}, []
    for n, l in enumerate(texte.splitlines(), 1):
        p = l.split(None, 4)
        if not p or p[0] != "exige":
            continue
        ok = len(p) >= 5 and chemin_relatif_sur(p[1]) and chemin_relatif_sur(p[2], True) \
            and re.fullmatch(r"\d{4}-\d{2}-\d{2}", p[3])
        if ok:
            try:
                date.fromisoformat(p[3])
            except ValueError:
                ok = False
        if not ok:
            avert.append(f"{EXCEPTIONS} ligne {n} ignorée (exige : attendu script glob AAAA-MM-JJ raison)")
        elif p[1] not in declares:
            avert.append(f"{EXCEPTIONS} ligne {n} ignorée (exige : {p[1]} n'est pas déclaré par `script`)")
        else:
            res.setdefault(p[1], []).append(p[2])
    return res, avert

MAX_FICHIERS = 1000

def empreinte_arbre(abs_):
    """(sha256, None) ou (None, motif) : empreinte d'un dossier (voir la spec), sans suivre les liens."""
    entrees = []
    erreur = []
    for dossier, dirs, fichiers in os.walk(abs_, followlinks=False, onerror=lambda e: erreur.append(e)):
        for nom in dirs + fichiers:
            try:
                mode = os.lstat(os.path.join(dossier, nom)).st_mode
            except OSError:
                return None, "absent"
            if stat.S_ISLNK(mode) or not (stat.S_ISREG(mode) or stat.S_ISDIR(mode)):
                return None, "lien ou fichier spécial"
        for nom in fichiers:
            chemin = os.path.join(dossier, nom)
            if len(entrees) >= MAX_FICHIERS:
                return None, f"plus de {MAX_FICHIERS} fichiers"
            try:
                with open(chemin, "rb") as f:
                    h = hashlib.sha256(f.read()).hexdigest()
            except OSError:
                return None, "absent"
            rel = os.path.relpath(chemin, abs_).replace(os.sep, "/")
            entrees.append(os.fsencode(rel) + b"\0" + h.encode() + b"\n")
    if erreur:
        return None, "absent"
    return hashlib.sha256(b"".join(sorted(entrees))).hexdigest(), None

def empreinte_chemin(abs_):
    """(sha256, None) ou (None, motif) : sha256 du contenu d'un fichier régulier, empreinte d'arbre d'un dossier."""
    try:
        mode = os.lstat(abs_).st_mode
    except OSError:
        return None, "absent"
    if stat.S_ISDIR(mode):
        return empreinte_arbre(abs_)
    if not stat.S_ISREG(mode):
        return None, "lien ou fichier spécial"
    try:
        with open(abs_, "rb") as f:
            return hashlib.sha256(f.read()).hexdigest(), None
    except OSError:
        return None, "absent"

def racine_locale(cwd):
    """Premier dossier ancêtre de realpath(cwd) qui contient `.git` ; sans appeler git."""
    d = os.path.realpath(cwd or os.getcwd())
    while True:
        if os.path.exists(os.path.join(d, ".git")):
            return d
        parent = os.path.dirname(d)
        if parent == d:
            return None
        d = parent

def directives_du_depot(cwd):
    """(racine, scripts, masques, filtres, deps) du dépôt de cwd ; rien sans racine ni fichier."""
    racine = racine_locale(cwd)
    if not racine:
        return None, [], [], {}, {}
    try:
        with open(os.path.join(racine, EXCEPTIONS), encoding="utf-8") as f:
            scripts, masques, filtres, deps, _ = directives(f.read())
    except OSError:
        return racine, [], [], {}, {}
    return racine, scripts, masques, filtres, deps

def noms_filtre(racine, globs):
    """Noms admis : partie couverte par le `*` du dernier composant de chaque glob, pour les fichiers réguliers."""
    noms = set()
    for g in globs:
        pre, suf = g.rsplit("/", 1)[-1].split("*")
        for f in glob.glob(g, root_dir=racine):
            if not os.path.isfile(os.path.join(racine, f)):
                continue
            b = os.path.basename(f)
            nom = b[len(pre):len(b) - len(suf)]
            if re.fullmatch(NOM_FILTRE, nom):
                noms.add(nom)
    return sorted(noms)

def lit_exceptions(texte):
    """([(glob, empreinte|*, date, raison)], avertissements)."""
    res, avert = [], []
    for n, l in enumerate(texte.splitlines(), 1):
        l = l.strip()
        if not l or l.startswith("#"):
            continue
        p = l.split(None, 3)
        if p[0] in DIRECTIVES:
            continue
        try:
            if len(p) < 4 or not (p[1] == "*" or re.fullmatch(r"[0-9a-f]{12}", p[1])) \
                    or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", p[2]):
                raise ValueError
            date.fromisoformat(p[2])
        except ValueError:
            avert.append(f"{EXCEPTIONS} ligne {n} invalide (attendu : glob empreinte|* AAAA-MM-JJ raison)")
            continue
        res.append(tuple(p))
    return res, avert

def exceptions_du_depot(racine):
    try:
        with open(os.path.join(racine, EXCEPTIONS), encoding="utf-8") as f:
            return lit_exceptions(f.read())
    except OSError:
        return [], []

def couvre(exceptions, rel, emp=None):
    """Vrai si une exception couvre le chemin relatif `rel` (empreinte `emp`, ou `*` seul si emp est None)."""
    for g, e, *_ in exceptions or ():
        if (e == "*" or (emp and e == emp)) and (fnmatch.fnmatchcase(rel, g)
                                                 or ("/" not in g and fnmatch.fnmatchcase(rel.rsplit("/", 1)[-1], g))):
            return True
    return False

# ---------- scan git ----------

OPTS_DIFF = ("--text", "--no-color", "--no-ext-diff", "--no-textconv", "--no-renames", "--unified=0",
             "--src-prefix=a/", "--dst-prefix=b/")

def git(racine, *args):
    return vm().git(racine, "-c", "core.quotePath=false", *args)

def analyse_diff(texte, commit, trouv):
    """Ajoute à `trouv` les secrets des lignes ajoutées (`+`) d'un diff, fichier par fichier."""
    fichiers, chemin, entete, prec = {}, "", False, ""
    for l in texte.split("\n"):
        if l.startswith("diff --git "):
            entete, chemin = True, ""
        elif entete:
            if l.startswith("+++ ") and prec.startswith("--- "):
                chemin = l[4:].split("\t")[0]
                chemin = "" if chemin == "/dev/null" else chemin.removeprefix("b/")
            elif l.startswith("@@"):
                entete = False
        elif l.startswith("+"):
            fichiers.setdefault(chemin, []).append(l[1:])
        prec = l
    for chemin, lignes in fichiers.items():
        for niveau, nom, v in analyse("\n".join(lignes), chemin):
            trouv.append((chemin, commit, niveau, nom, empreinte(v)))

def scan(racine, base, cible, ci, budget=None):
    """(trouvailles, illisibles). Trouvaille = (chemin, commit, niveau, nom, empreinte). Les commits sont lus un par un."""
    v = vm()
    fin_budget = time.monotonic() + budget if budget else None
    trouv, illis = [], []
    def g(motif, *args):
        r = git(racine, *args)
        if r is None:
            illis.append(f"git {motif} a échoué")
        return r
    def noms(liste, commit):
        for n in liste:
            if n and nom_interdit(n):
                trouv.append((n, commit, "fort", "fichier-interdit", empreinte(n)))
    a_head = v.git(racine, "rev-parse", "--verify", "-q", "HEAD") is not None
    if cible or a_head:
        fin = cible or "HEAD"
        plage = fin if base == v.VIDE else f"{base}..{fin}"
        sortie = g("log", "log", "-p", *OPTS_DIFF, "--diff-merges=first-parent", "--format=%x00%H", plage)
        # un NUL peut figurer dans un contenu (--text) : on ne coupe que sur `\0<sha>\n` en début de ligne
        for bloc in re.split(r"(?<![^\n])\0(?=[0-9a-f]{40}\n)", sortie or ""):
            if fin_budget and time.monotonic() > fin_budget:
                illis.append("analyse des commits interrompue (budget de temps dépassé)")
                break
            h, _, diff = bloc.partition("\n")
            if h.strip():
                analyse_diff(diff, h.strip()[:8], trouv)
        liste = g("log --name-only", "log", "--name-only", "--format=", "-z", "--no-renames",
                  "--diff-merges=first-parent", "--diff-filter=d", plage)
        noms((liste or "").split("\0"), "historique")
    if not cible:
        ref = "HEAD" if a_head else v.VIDE
        analyse_diff(g("diff", "diff", *OPTS_DIFF, ref) or "", "copie", trouv)
        noms((g("diff --name-only", "diff", "--name-only", "-z", "--no-renames", "--diff-filter=d", ref) or "").split("\0"), "copie")
        nonsuivis = [n for n in (g("ls-files", "ls-files", "-z", "-o", "--exclude-standard") or "").split("\0") if n]
        noms(nonsuivis, "copie")
        for n in nonsuivis:
            if fin_budget and time.monotonic() > fin_budget:
                illis.append("analyse des fichiers non suivis interrompue (budget de temps dépassé)")
                break
            p = os.path.join(racine, n)
            try:
                if os.path.islink(p) or os.path.getsize(p) > 1 << 20:
                    continue
                with open(p, "rb") as f:
                    brut = f.read()
            except OSError:
                continue
            if b"\0" in brut[:8192]:
                continue
            for niveau, nom, val in analyse(brut.decode("utf-8", "replace"), n):
                trouv.append((n, "copie", niveau, nom, empreinte(val)))
    return list(dict.fromkeys(trouv)), illis

def sans_exceptions(trouv, exceptions):
    return [t for t in trouv if not couvre(exceptions, t[0], t[4])]

def ligne_trouvaille(t):
    return f"- {t[0] or '(sans chemin)'} [{t[1]}] : {t[3]} (empreinte {t[4]})"

# ---------- CLI et CI ----------

def lignes_exceptions(texte):
    return {l.strip() for l in texte.splitlines() if l.strip() and not l.strip().startswith("#")}

def resume_ci(blocs, avert, ajoutees):
    chemin = os.environ.get("GITHUB_STEP_SUMMARY")
    if not chemin:
        return
    def section(titre, items, code=False):
        if not items:
            return []
        return [f"### {titre}"] + [f"- `{i}`" if code else f"- {i}" for i in items] + [""]
    l = ["## garde-secret (contrôle des secrets)", "", "**Bloqué**" if blocs else "**Conforme**", ""]
    l += section("Blocages", blocs) + section("Avertissements", avert)
    l += section("Exceptions ajoutées (non appliquées tant qu'elles ne sont pas sur main)", ajoutees, True)
    with open(chemin, "a", encoding="utf-8") as f:
        f.write("\n".join(l) + "\n")

def empreintes(depot):
    """Mode `--empreintes` : affiche les lignes `script` et `depend` à jour, sans jamais écrire le fichier. Code 0 si tout est à jour."""
    racine = racine_locale(depot)
    try:
        with open(os.path.join(racine, EXCEPTIONS), encoding="utf-8") as f:
            texte = f.read()
    except (OSError, TypeError):
        print("aucune directive")
        return 0
    aujourdhui = date.today().isoformat()
    ecart, avec_dep, scripts = False, set(), []
    declares = {q[1] for q in (x.split(None, 2) for x in texte.splitlines()) if len(q) > 1 and q[0] == "script"}
    for n, l in enumerate(texte.splitlines(), 1):
        mot = l.split(None, 1)[:1]
        if mot not in (["script"], ["depend"]):
            continue
        dep = mot == ["depend"]
        p = l.split(None, 5 if dep else 4)
        i = 2 if dep else 1  # indice du chemin vérifié
        if dep and (len(p) < 3 or not chemin_relatif_sur(p[1]) or not chemin_relatif_sur(p[2])):
            print(f"ligne {n} : ligne mal formée")
            ecart = True
            continue
        if dep and p[1] not in declares:
            print(f"ligne {n} : script {p[1]} non déclaré par `script`, ligne ignorée")
            ecart = True
            continue
        if len(p) <= i or not chemin_relatif_sur(p[i]):
            continue
        if dep and chemin_relatif_sur(p[1]):
            avec_dep.add(p[1])
        if not dep:
            scripts.append(p[1])
        emp, motif = empreinte_chemin(os.path.join(racine, p[i]))
        if emp is None:
            print(f"ligne {n} : {p[i]} : {motif}")
            ecart = True
            continue
        debut = i + 1  # indice de l'empreinte
        ok = (len(p) > debut + 2 and p[debut] == emp and re.fullmatch(r"\d{4}-\d{2}-\d{2}", p[debut + 1]))
        if ok:
            try:
                date.fromisoformat(p[debut + 1])
            except ValueError:
                ok = False
        if not ok:
            raison = p[debut + 2] if len(p) > debut + 2 else "<raison>"
            tete = f"depend {p[1]} " if dep else "script "
            print(f"ligne {n} : {tete}{p[i]} {emp} {aujourdhui} {raison}")
            ecart = True
    for sc in scripts:
        if sc not in avec_dep:
            print(f"{sc} : aucune dépendance déclarée")
    if not ecart:
        print("empreintes à jour")
    return 1 if ecart else 0

def exige(depot, base):
    """Mode `--exige` : bancs exigés par les fichiers du diff base...HEAD. Code 0, ou 2 si git échoue."""
    v = vm()
    racine = racine_de(depot)
    if not racine:
        print(f"{depot} n'est pas un dépôt git", file=sys.stderr)
        return 2
    base = base or v.base_par_defaut(racine)
    r = subprocess.run(["git", "-C", racine, "diff", "--name-only", "-z", "--no-renames", f"{base}...HEAD"],
                       capture_output=True, text=True, errors="surrogateescape")
    if r.returncode != 0:
        print(f"git diff {base}...HEAD a échoué : {r.stderr.strip()}", file=sys.stderr)
        return 2
    fichiers = [f for f in r.stdout.split("\0") if f]
    try:
        with open(os.path.join(racine, EXCEPTIONS), encoding="utf-8") as f:
            texte = f.read()
    except FileNotFoundError:
        texte = ""
    except (OSError, UnicodeDecodeError) as e:
        print(f"{EXCEPTIONS} illisible : {e}", file=sys.stderr)
        return 2
    declares = {c for c, _ in directives(texte)[0]}
    globs, avert = exigences(texte, declares)
    for a in avert:
        print(f"⚠ {a}")
    lignes = []
    for script in sorted(globs):
        c = sorted(f for f in fichiers if any(fnmatch.fnmatchcase(f, g) for g in globs[script]))
        if c:
            lignes.append(f"exige {script} : {len(c)} fichier(s) ({', '.join(c[:3])}{', …' if len(c) > 3 else ''})")
    print("\n".join(lignes) if lignes else "aucun banc exigé")
    return 0

def commande(args):
    if args.exige:
        return exige(os.path.abspath(args.depot or os.getcwd()), args.base)
    if args.empreintes:
        return empreintes(os.path.abspath(args.depot or os.getcwd()))
    v = vm()
    depot = os.path.abspath(args.depot or os.getcwd())
    racine = racine_de(depot)
    if not racine:
        if args.ci:
            raise OSError(f"{depot} n'est pas un dépôt git")
        return 0
    base = args.base or v.base_par_defaut(racine)
    trouv, illis = scan(racine, base, args.cible, args.ci)
    avert, ajoutees = [], []
    if args.ci:  # exceptions lues dans la base seulement ; celles de la cible sont listées, non appliquées
        exceptions, avert = lit_exceptions(v.lire(racine, base, EXCEPTIONS))
        ajoutees = sorted(lignes_exceptions(v.lire(racine, args.cible, EXCEPTIONS))
                          - lignes_exceptions(v.lire(racine, base, EXCEPTIONS)))
    elif trouv:
        exceptions, avert = exceptions_du_depot(racine) if not args.cible else lit_exceptions(
            v.lire(racine, args.cible, EXCEPTIONS))
    else:
        exceptions = []
    trouv = sans_exceptions(trouv, exceptions)
    bloquants = [t for t in trouv if t[2] == "fort" or args.ci]
    faibles = [t for t in trouv if t not in bloquants]
    blocs = [ligne_trouvaille(t)[2:] for t in bloquants] + illis
    warns = avert + [ligne_trouvaille(t)[2:] for t in faibles]
    if args.ci:
        resume_ci(blocs, warns + [f"exception non appliquée tant qu'elle n'est pas sur main : {l}" for l in ajoutees],
                  ajoutees)
    if blocs:
        print("⛔ Bloqué par garde-secret :", file=sys.stderr)
        for b in blocs:
            print(f"- {b}", file=sys.stderr)
        return 2
    for w in warns:
        print(f"⚠ {w}")
    return 0

# ---------- hooks ----------

ECRITURE = {"Edit", "Write", "MultiEdit", "NotebookEdit"}
ACCES = "Demande à l'utilisateur où placer le secret, ou de te transmettre l'information utile autrement."

def refuse(msg):
    print(msg, file=sys.stderr)
    sys.exit(2)

def avertit(evenement, msg):
    print(json.dumps({"systemMessage": msg, "hookSpecificOutput": {
        "hookEventName": evenement, "additionalContext": msg}}, ensure_ascii=False))

def relatif(chemin, cwd, racine):
    p = os.path.realpath(chemin if os.path.isabs(chemin) else os.path.join(cwd, chemin))
    r = os.path.realpath(racine)
    return os.path.relpath(p, r) if p == r or p.startswith(r + os.sep) else None

def controle_chemin(chemin, cwd):
    """Refuse (exit 2) un chemin protégé, sauf fichier `env` couvert par un `*` de .garde-secret-exceptions à la racine."""
    c = classe_chemin(chemin, cwd)
    if not c:
        return
    if c == "env":
        racine = racine_de(cwd)
        rel = relatif(developpe(str(chemin)), cwd, racine) if racine else None
        if rel and couvre(exceptions_du_depot(racine)[0], rel):
            return
    refuse(f"⛔ Bloqué par garde-secret : accès à un fichier de secrets ({chemin}). {ACCES}")

def controle_contenu(textes, chemin, cwd):
    """Secrets dans un contenu écrit : fort non couvert = refus, faible = avertissement."""
    trouv = [(chemin, "écriture", n, nom, empreinte(v)) for t in textes for n, nom, v in analyse(t, chemin)]
    if not trouv:
        return
    racine = racine_de(cwd)
    if racine:
        rel = relatif(developpe(chemin), cwd, racine) if chemin else None
        if rel:
            trouv = [t for t in trouv if not couvre(exceptions_du_depot(racine)[0], rel, t[4])]
    forts = [t for t in trouv if t[2] == "fort"]
    if forts:
        refuse("⛔ Bloqué par garde-secret : secret dans le contenu à écrire.\n"
               + "\n".join(f"- {t[0]} : {t[3]} (empreinte {t[4]})" for t in forts) + f"\n{ACCES}")
    if trouv:
        avertit("PreToolUse", "⚠ garde-secret : valeur ressemblant à un secret dans le contenu écrit ("
                + ", ".join(f"{t[3]} {t[4]}" for t in trouv) + "). Si c'est réel, ne l'écris pas : " + ACCES)

# -- Bash --

SANS_CONTROLE = {"echo", "printf", "ls", "stat", "test", "[", "[[", "cd", "mkdir", "which", "type", "pwd", "gh"}
GIT_TESTE = {"add", "show", "diff", "log", "blame", "cat-file", "grep", "archive", "stash"}
MOTIF_PREMIER = {"grep", "egrep", "fgrep", "rg", "ag", "ack", "sed", "awk", "gawk"}
MOTIF_OPT_VALEUR = {"-A", "-B", "-C", "-m", "-d", "-D", "--max-count", "--context", "--include", "--exclude"}
MOTIF_OPT_EXPLICITE = {"-e", "-f", "--regexp", "--file", "--expression"}
CANDIDAT = re.compile(r"[~\w./*?$+{}-]+")

def candidats(texte):
    return CANDIDAT.findall(texte)

def chemin_protege(texte):
    return next((c for c in candidats(texte) if classe(developpe(c))), None)

def lectures_gh(args, valeurs=("-R", "--repo", "-h", "--hostname")):
    """Lectures possibles d'une ligne `gh` : liste de (mots, reste, pos0). `mots` = les 2 premiers jetons positionnels,
    `reste` = les autres jetons, `pos0` = indice du 1er mot dans `args`. Avant le 2e mot, une option sans `=` peut ou non
    consommer le jeton suivant (gh accepte `--body x`) : on énumère les deux (jusqu'à 6 options, au-delà aucune consommation) ;
    les options de `valeurs` consomment toujours."""
    res = []
    def rec(i, mots, reste, pos0, libres):
        while i < len(args):
            a = args[i]
            if a.startswith("-"):
                suite = i + 1 < len(args)
                if suite and a in valeurs:
                    reste = reste + [a, args[i + 1]]; i += 2; continue
                if suite and "=" not in a and len(mots) < 2 and libres < 6:
                    rec(i + 2, mots, reste + [a, args[i + 1]], pos0, libres + 1)  # l'option consomme le jeton suivant
                    libres += 1
                reste = reste + [a]
            elif len(mots) < 2:
                mots = mots + [a]
                pos0 = i if pos0 < 0 else pos0
            else:
                reste = reste + [a]
            i += 1
        res.append((mots, reste, pos0))
    rec(0, [], [], -1, 0)
    return res

def indice_git(gd, args):
    """Indice de la sous-commande git dans `args` (options globales et leurs valeurs sautées)."""
    i = 0
    while i < len(args) and args[i].startswith("-"):
        i += 2 if args[i] in gd.GIT_OPT_VALEUR else 1
    return i

def bash_chemins(cmd, ctx, prof=0):
    """Remplit ctx : "hits" (raisons de refus) et "scan" (git commit/push, gh pr create)."""
    gd = charge("garde-deps.py")
    def brut():
        c = chemin_protege(cmd)
        if c:
            ctx["hits"].append(c)
    if prof > gd.PROFONDEUR_MAX:
        return brut()
    cmd, heredocs = gd.retire_heredocs(cmd)
    cmd = gd.sans_commentaires(cmd)
    try:
        corps = gd.substitutions(cmd)
        for texte, shell, cite in heredocs:
            if shell:
                corps.append(texte)
            elif not cite:
                corps += gd.substitutions(texte, apostrophes=False)
        toks_tous = gd.jetons(cmd)
        segs = list(gd.decoupe(toks_tous))
    except (ValueError, gd.Illisible):
        return brut()
    for c in corps:
        bash_chemins(c, ctx, prof + 1)
    # cible de toute redirection (entrée ou sortie, hors heredoc et herestring) : toujours testée
    for i, t in enumerate(toks_tous[:-1]):
        suivant = toks_tous[i + 1]
        if gd.redirection(t) and "<<" not in t and not gd.separateur(suivant) and not gd.redirection(suivant):
            c = chemin_protege(suivant)
            if c:
                ctx["hits"].append(c)
    for toks, _ in segs:
        try:
            toks = gd.sans_prefixe(toks)
        except gd.Illisible:
            brut()
            continue
        if not toks:
            continue
        base, args = toks[0].rsplit("/", 1)[-1], toks[1:]
        sous = gd.sous_commande_git(args) if base == "git" else ""
        lects = [(m, r) for m, r, _ in lectures_gh(args)] if base == "gh" else []
        if (base == "gh" and any(m == ["auth", "token"] or (m == ["auth", "status"] and any(
                a in ("-t", "--show-token") for a in r)) for m, r in lects)) or (
                base == "git" and sous == "credential" and args[indice_git(gd, args) + 1:][:1] == ["fill"]):
            ctx["hits"].append("identifiants git/gh")
        if (base == "git" and sous in ("commit", "push")) or (base == "gh" and any(m == ["pr", "create"] for m, _ in lects)):
            ctx["scan"] = True
            if sous == "push" or base == "gh":
                ctx["livre"] = True
        for m, r in lects:
            if m in (["gist", "create"], ["gist", "edit"]):  # publie des fichiers
                for t in r:
                    c = chemin_protege(t)
                    if c:
                        ctx["hits"].append(c)
        if sous == "push" or base == "gh":
            # commande qui porte les identifiants : un argument qui désigne un fichier (lien compris) vers un chemin protégé
            for t in args:
                if t.startswith("--") and "=" in t:
                    vals = (t, t.split("=", 1)[1])
                elif t.startswith("-") and not t.startswith("--") and len(t) > 2:
                    vals = (t, t[2:], t[2:].lstrip("="))  # option courte collée : -Fl, -F=l
                else:
                    vals = (t,)
                for v in vals:
                    v = developpe(v)
                    r = os.path.realpath(v if os.path.isabs(v) else os.path.join(ctx.get("cwd") or os.getcwd(), v))
                    if os.path.exists(r) and classe(r):
                        ctx["hits"].append(t)
        sh = gd.appel_shell(toks)
        if sh and sh[0] == "c":
            bash_chemins(sh[1], ctx, prof + 1)
        if base in SANS_CONTROLE or (base == "git" and sous not in GIT_TESTE):
            continue
        a_tester = args
        if base in MOTIF_PREMIER and not MOTIF_OPT_EXPLICITE & set(args):
            i = 0
            while i < len(args) and args[i].startswith("-") and args[i] != "--":
                i += 2 if args[i] in MOTIF_OPT_VALEUR else 1
            a_tester = args[:i] + args[i + 1:]
        # interpréteur : le code inline (-c, -e, -r, -p…) cite des chemins au milieu d'un texte ; un script avec ses arguments, non
        interprete = bool(gd.INTERPRETES.fullmatch(base)) and (
            (base == "deno" and "eval" in args)
            or any(re.match(r"-[a-zA-Z]*[ceEpr]", t) or re.match(r"--(eval|print)\b", t) for t in args))  # -eCODE, --eval=CODE inclus
        for t in a_tester:
            if any(c.isspace() for c in t) and not interprete:
                # jeton à blanc (chemin avec espace, ou texte) : testé entier, s'il ressemble à un chemin
                if ("/" in t or os.path.lexists(os.path.join(ctx.get("cwd") or os.getcwd(), os.path.expanduser(t)))) \
                        and classe(developpe(t)):
                    ctx["hits"].append(t)
                continue
            c = chemin_protege(t)
            if c:
                ctx["hits"].append(c)

def scan_depot(cwd, budget=None):
    """Scan du dépôt de cwd : (forts, faibles, illisibles) non couverts, ou vide hors dépôt / sur échec git."""
    racine = racine_de(cwd)
    if not racine:
        return [], [], []
    trouv, illis = scan(racine, vm().base_par_defaut(racine), None, False, budget)
    if trouv:
        trouv = sans_exceptions(trouv, exceptions_du_depot(racine)[0])
    return [t for t in trouv if t[2] == "fort"], [t for t in trouv if t[2] != "fort"], illis

HOTES_LOCAUX = {"127.0.0.1", "localhost", "[::1]"}

def hote_non_local(texte):
    """Libellé (jamais vide) de la première cible non locale d'une URL du texte, sinon None."""
    for m in re.finditer(r"([a-z][a-z0-9+.-]*)://([^/\s'\"]*)", texte, re.I):
        schema, auto = m.group(1).lower(), m.group(2)
        if not auto:
            if schema == "file":
                continue
            return "(hôte vide)"
        if "@" in auto:
            return auto
        if auto.startswith("["):
            fin = auto.find("]")
            hote, reste = (auto[:fin + 1], auto[fin + 1:]) if fin > 0 else (auto, "x")
            if reste and not re.fullmatch(r":\d*", reste):
                return auto
        else:
            hote = auto.split(":")[0]
        if hote.lower() not in HOTES_LOCAUX:
            return hote or auto
    return None

def hors_guillemets(s):
    """`s` où chaque segment '…' ou "…" est remplacé par un blanc ; None si un guillemet n'est pas fermé
    si un segment "…" contient $, ` ou \\ (substitution possible),
    ou si un segment est collé à un caractère non blanc (mot reconstitué)."""
    sortie, i = [], 0
    while i < len(s):
        q = s[i]
        if q in "'\"":
            j = s.find(q, i + 1)
            if j < 0 or (q == '"' and re.search(r"[$`\\]", s[i:j])):
                return None
            if (i > 0 and not s[i - 1].isspace()) or (j + 1 < len(s) and not s[j + 1].isspace()):
                return None
            sortie.append(" ")
            i = j + 1
        else:
            sortie.append(q)
            i += 1
    return "".join(sortie)

def aide_empreintes(racine):
    """Seconde ligne des refus d'empreinte : comment l'utilisateur obtient les lignes à jour."""
    return ("Demande à l'utilisateur de relire ces fichiers puis de mettre à jour les empreintes ; lignes à jour : "
            f"python3 {os.path.abspath(__file__)} --empreintes --depot {racine}")

def racines_worktrees(racine):
    """Racines des worktrees listées pour le dépôt de `racine` (non vérifiées : voir meme_depot) ; vide si git échoue."""
    sortie = git(racine, "worktree", "list", "--porcelain", "-z") or ""
    return {c.removeprefix("worktree ") for c in sortie.split("\0") if c.startswith("worktree ")}

def meme_depot(cible, racine):
    """Vrai si git, lancé depuis `cible`, la voit comme la racine d'un worktree du dépôt de `racine`. La liste de
    `git worktree list` vient de fichiers de `.git` que l'agent peut réécrire : elle ne suffit pas."""
    def chemin(dossier, *args):
        sortie = git(dossier, "rev-parse", "--path-format=absolute", *args)
        return os.path.realpath(sortie.removesuffix("\n")) if sortie else None
    commun = chemin(racine, "--git-common-dir")
    return (commun is not None and chemin(cible, "--git-common-dir") == commun
            and chemin(cible, "--show-toplevel") == os.path.realpath(cible))

def controle_banc(cmd, cwd):
    """Vrai si la commande est l'invocation exacte d'un script de banc déclaré et intact ; refuse (exit 2) une commande
    qui le cite autrement ou dont une condition échoue ; None si aucun script déclaré n'est en cause."""
    racine, scripts, _, filtres, deps = directives_du_depot(cwd)
    if not scripts:
        return None
    r = os.path.realpath(racine)
    s = cmd.strip()
    base0 = cwd or os.getcwd()
    rb = r  # racine où le script s'exécute : r, ou celle d'un autre worktree du même dépôt
    # formes admises autour du script : `cd <racine|worktree> &&` devant ; `2>&1` et un seul `| tail|head|grep <args sûrs>` derrière
    avec_cd = False
    nl = "\n" in s or "\r" in s  # un saut de ligne enchaînerait une autre commande : aucune forme admise
    m = None if nl else re.match(r"cd\s+([^\s'\"`$;&|<>()\\]+)\s*&&\s*(.*)", s, re.S)
    if m:
        vers = os.path.join(base0, os.path.expanduser(m.group(1)))
        cible = os.path.realpath(vers)
        # le `cd` du shell résout `..` textuellement : la cible doit être la même des deux façons
        if os.path.realpath(os.path.normpath(vers)) == cible and (
                cible == r or (cible in racines_worktrees(r) and meme_depot(cible, r))):
            avec_cd, rb, s = True, cible, m.group(2)
    filtre, arg = None, None
    m = None if nl else re.fullmatch(
        rf"(\S+?)(?:[ \t]+({NOM_FILTRE}))?(\s+2>&1)?(?:\s*\|\s*((?:tail|head|grep)(?:\s+[^$`;&|<>\n]*)?))?\s*", s)
    if m and (m.group(2) or m.group(3) or m.group(4)):
        s, arg, filtre = m.group(1), m.group(2), m.group(4)
    for chemin, sha in scripts:
        abs_ = os.path.join(rb, chemin)
        if s not in (chemin, "./" + chemin):
            continue
        if not avec_cd and os.path.realpath(base0) != r:
            refuse(f"⛔ Bloqué par garde-secret : lance-le depuis la racine du dépôt ({chemin}).")
        if os.path.realpath(abs_) != abs_:
            refuse(f"⛔ Bloqué par garde-secret : script de banc ({chemin}) derrière un lien symbolique.")
        try:
            if not os.path.isfile(abs_):
                raise OSError
            with open(abs_, "rb") as f:
                contenu = f.read()
        except OSError:
            refuse(f"⛔ Bloqué par garde-secret : script de banc ({chemin}) illisible ou absent.")
        if sha is None or hashlib.sha256(contenu).hexdigest() != sha:
            refuse(f"⛔ Bloqué par garde-secret : script modifié depuis sa déclaration ({chemin}) : demande à "
                   "l'utilisateur de le relire et de mettre à jour l'empreinte.\n" + aide_empreintes(rb))
        hote = hote_non_local(contenu.decode("utf-8", "replace"))
        if hote:
            refuse(f"⛔ Bloqué par garde-secret : cible non locale ({hote}) dans {chemin}.")
        en_cause = []
        for n, dep, attendu in deps.get(chemin, []):
            if dep is None or attendu is None:
                refuse(f"⛔ Bloqué par garde-secret : dépendance mal déclarée (ligne {n} de {EXCEPTIONS}) : "
                       f"exécution de `{chemin}` refusée.")
            d_abs = os.path.join(rb, dep)
            if os.path.realpath(d_abs) != d_abs:
                refuse(f"⛔ Bloqué par garde-secret : dépendance `{dep}` derrière un lien symbolique.")
            emp, motif = empreinte_chemin(d_abs)
            if emp is None:
                en_cause.append(f"{dep} ({motif})")
            elif emp != attendu:
                en_cause.append(f"{dep} (modifié)")
        if en_cause:
            refuse(f"⛔ Bloqué par garde-secret : dépendance de {chemin} modifiée depuis sa déclaration : "
                   + ", ".join(en_cause) + ".\n" + aide_empreintes(rb))
        if arg is not None:
            if not filtres.get(chemin):
                refuse(f"⛔ Bloqué par garde-secret : script de banc ({chemin}) : aucune cible de filtre déclarée "
                       "(directive `filtre`) ; lance-le sans argument.")
            noms = noms_filtre(rb, filtres[chemin])
            if arg not in noms:
                refuse(f"⛔ Bloqué par garde-secret : cible de filtre inconnue ({arg}) pour {chemin} ; admises : "
                       + ", ".join(noms[:20]) + ".")
        return (filtre, rb) if filtre else True  # le filtre éventuel reste soumis aux contrôles de chemins (cwd = racine du script)
    base = cwd or os.getcwd()

    def cite(t):
        """Vrai si le texte cite un script déclaré (mot du nom, ou chemin résolu vers le script)."""
        sans_guil = t.replace("'", "").replace('"', "")
        cands = set()
        for c in candidats(t) + candidats(sans_guil):
            c = developpe(c)
            cibles = glob.glob(c, root_dir=base) if re.search(r"[*?\[]", c) else []
            for x in cibles + [c]:
                cands.add(os.path.realpath(os.path.join(base, x)))
        for chemin, _ in scripts:
            nom = re.escape(chemin.rsplit("/", 1)[-1])
            if re.search(rf"(?<![\w.-]){nom}(?![\w.-])", t + "\n" + sans_guil) or os.path.join(r, chemin) in cands:
                return chemin
        return None

    chemin = cite(cmd)
    if chemin:
        # mention tolérée : texte entre guillemets d'un `gh issue|pr create|edit|comment` ou d'un `git commit`
        h = hors_guillemets(cmd.strip())
        if (h is not None and re.match(r"(gh (issue|pr) (create|edit|comment)|git commit)( |$)", h)
                and not re.search(r"[;&|<>()$`\\#\n\r]", h) and not cite(h)):
            return None
        refuse(f"⛔ Bloqué par garde-secret : script de banc déclaré : lance-le tel quel, depuis la racine "
               f"({chemin}), ou après `cd <racine> &&`, avec au plus une cible de filtre déclarée `[<filtre>]`, "
               "`2>&1` et un seul `| tail|head|grep <args>` (sans $ ` ; & | > <) ; pour le lire, utilise l'outil Read.")
    return None

def pre(data):
    outil = data.get("tool_name") or "Bash"
    ti = data.get("tool_input") or {}
    cwd = data.get("cwd") or os.getcwd()
    if outil == "Read":
        controle_chemin(ti.get("file_path") or "", cwd)
    elif outil == "Grep":
        p = ti.get("path") or ""
        if p:
            controle_chemin(p, cwd)
            r = os.path.realpath(os.path.join(cwd, developpe(p)))
            home = os.path.realpath(os.path.expanduser("~"))
            if r in (home, os.path.join(home, ".config")):
                refuse(f"⛔ Bloqué par garde-secret : recherche dans {p}, qui contient des fichiers de secrets. {ACCES}")
        if ti.get("glob"):
            controle_chemin(ti["glob"], cwd)
    elif outil in ECRITURE:
        chemin = ti.get("file_path") or ti.get("notebook_path") or ""
        if chemin:
            cible = os.path.realpath(chemin if os.path.isabs(chemin) else os.path.join(cwd, chemin))
            for dossier in {cwd, os.path.dirname(cible)}:
                racine, scripts, _, _, _ = directives_du_depot(dossier) if os.path.isdir(dossier) else (None, [], [], {}, {})
                if racine and any(cible == os.path.join(os.path.realpath(racine), c) for c, _ in scripts):
                    refuse("⛔ Bloqué par garde-secret : script de banc épinglé : modification réservée à l'utilisateur.")
            controle_chemin(chemin, cwd)
        textes = [ti[k] for k in ("new_string", "content", "new_source") if isinstance(ti.get(k), str)]
        textes += [e["new_string"] for e in ti.get("edits") or [] if isinstance(e, dict) and isinstance(e.get("new_string"), str)]
        controle_contenu(textes, chemin, cwd)
    else:
        cmd = ti.get("command") or ""
        forts = [x for x in analyse(cmd) if x[0] == "fort"]
        if forts:
            refuse("⛔ Bloqué par garde-secret : secret dans le texte de la commande ("
                   + ", ".join(f"{n} {empreinte(v)}" for _, n, v in forts) + f"). {ACCES}")
        banc = controle_banc(cmd, cwd)
        if banc is True:
            return
        if banc:
            cmd, cwd = banc  # script admis : seul le filtre de lecture est encore analysé, depuis la racine
        ctx = {"hits": [], "scan": False, "livre": False, "cwd": cwd}
        bash_chemins(cmd, ctx)
        if ctx["hits"]:
            refuse(f"⛔ Bloqué par garde-secret : la commande touche un fichier ou une commande de secrets ({ctx['hits'][0]}). {ACCES}")
        if ctx["scan"]:
            forts, faibles, illis = scan_depot(cwd, float(os.environ.get("GARDE_SECRET_BUDGET", 10)))
            if forts:
                refuse("⛔ Bloqué par garde-secret : secret dans les modifications ou commits à livrer.\n"
                       + "\n".join(ligne_trouvaille(t) for t in forts)
                       + "\nCommits non poussés : retire le secret, puis `git reset --soft <base>` et recommite."
                       "\nDéjà poussé : préviens l'utilisateur, le secret est à révoquer.")
            if illis and ctx["livre"]:
                refuse("⛔ Bloqué par garde-secret : scan incomplet (" + " ; ".join(illis) + "), donc la livraison "
                       "(git push, gh pr create) est refusée. Réduis les fichiers non suivis (ou ajoute-les au .gitignore) "
                       "et relance, ou demande à l'utilisateur de livrer lui-même.")
            notes = [f"{t[0]} {t[3]} {t[4]}" for t in faibles] + illis
            if notes:
                avertit("PreToolUse", "⚠ garde-secret : scan incomplet ou valeur ressemblant à un secret dans le dépôt ("
                        + ", ".join(notes) + "). Stop et la CI refont le scan complet.")

# -- post --

NOM_SECRET = re.compile(r"(?i)TOKEN|SECRET|PASSW|PASSPHRASE|API_?KEY|PRIVATE_?KEY|CREDENTIAL")

def valeurs_env(fichier, ajoute):
    """Passe à `ajoute(clé, valeur)` chaque affectation `CLE=valeur` du fichier (guillemets et commentaire de fin gérés)."""
    try:
        with open(fichier, encoding="utf-8", errors="replace") as f:
            lignes = f.read().splitlines()
    except OSError:
        return
    for l in lignes:
        m = re.match(r"\s*(?:export\s+)?([A-Za-z_]\w*)\s*=\s*(.*)$", l)
        if m:
            val = m.group(2).strip()
            if val[:1] in ("'", '"'):  # valeur citée : jusqu'à la guillemet fermante
                fin = val.find(val[0], 1)
                val = val[1:fin] if fin > 0 else val[1:]
            else:  # sinon, sans commentaire de fin de ligne
                val = re.split(r"\s+#", val, maxsplit=1)[0].strip()
            ajoute(m.group(1), val)

def valeurs_connues(cwd):
    vals = set()
    def ajoute(k, v):
        if NOM_SECRET.search(k) and len(v) >= 8 and not v.isdigit() and not v.startswith("/"):
            vals.add(v)
    for k, v in os.environ.items():
        ajoute(k, v)
    for nom in (".env", ".env.local"):
        valeurs_env(os.path.join(cwd, nom), ajoute)
    racine, _, masques, _, _ = directives_du_depot(cwd)
    if racine:
        racines = {racine}
        dot = os.path.join(racine, ".git")
        liste = os.path.join(dot, "worktrees")
        # `.git` dossier sans worktree lié : git n'est pas lancé (`.git` fichier : la racine est elle-même un worktree)
        if not os.path.isdir(dot) or (os.path.isdir(liste) and os.listdir(liste)):
            # un banc peut tourner dans un autre worktree : mêmes masques (ceux de `racine`), appliqués à chacun
            worktrees = {w for w in racines_worktrees(racine) if meme_depot(w, racine)}
            for w in worktrees:
                for nom in (".env", ".env.local"):
                    valeurs_env(os.path.join(w, nom), ajoute)
            racines |= worktrees
        for w in racines:
            for g in masques:
                for rel in glob.glob(g, root_dir=w):
                    f = os.path.join(w, rel)
                    if os.path.isfile(f):
                        valeurs_env(f, ajoute)
    return sorted(vals, key=len, reverse=True)

def masque_texte(s, connus, trouves):
    for nom, rx in MOTIFS_FORTS:
        def remplace(m, nom=nom):
            v = m.group(0)
            if fort_ignore(v):
                return v
            trouves.append((nom, empreinte(v)))
            return f"[masqué:{nom}:{empreinte(v)}]"
        s = rx.sub(remplace, s)
    for v in connus:
        if v in s:
            trouves.append(("valeur-connue", empreinte(v)))
            s = s.replace(v, f"[masqué:valeur-connue:{empreinte(v)}]")
    return s

def masque(obj, connus, trouves):
    if isinstance(obj, str):
        return masque_texte(obj, connus, trouves)
    if isinstance(obj, dict):
        return {k: masque(v, connus, trouves) for k, v in obj.items()}
    if isinstance(obj, list):
        return [masque(v, connus, trouves) for v in obj]
    return obj

def post(data):
    if data.get("hook_event_name") == "PostToolUseFailure":
        trouv = [(n, empreinte(v)) for niv, n, v in analyse(str(data.get("error") or "")) if niv == "fort"]
        if trouv:
            print(json.dumps({"systemMessage": msg_alerte(data, trouv), "hookSpecificOutput": {
                "hookEventName": "PostToolUseFailure", "additionalContext": msg_alerte(data, trouv)}}, ensure_ascii=False))
        return
    reponse = data.get("tool_response")
    if reponse is None:
        return
    trouves = []
    nouveau = masque(reponse, valeurs_connues(data.get("cwd") or os.getcwd()), trouves)
    if not trouves:
        return
    msg = msg_alerte(data, trouves)
    print(json.dumps({"systemMessage": msg, "hookSpecificOutput": {
        "hookEventName": "PostToolUse", "updatedToolOutput": nouveau, "additionalContext": msg}}, ensure_ascii=False))

def msg_alerte(data, trouves):
    return (f"⚠ garde-secret : secret ({', '.join(sorted({f'{n} {e}' for n, e in trouves}))}) dans la sortie de "
            f"{data.get('tool_name') or 'Bash'}, masqué ; s'il est réel, il est à révoquer.")

# -- stop --

def stop(data):
    forts, _, _ = scan_depot(data.get("cwd") or os.getcwd())
    if not forts:
        return
    if data.get("stop_hook_active"):
        print(json.dumps({"systemMessage": "⚠ garde-secret : secret encore présent dans le dépôt ("
                          + ", ".join(f"{t[0]} {t[3]} {t[4]}" for t in forts) + ")."}, ensure_ascii=False))
        return
    refuse("⛔ Bloqué par garde-secret : secret dans le dépôt.\n" + "\n".join(ligne_trouvaille(t) for t in forts)
           + "\nRetire-le (commits non poussés : `git reset --soft <base>` puis recommite) ; déjà poussé : "
           "préviens l'utilisateur, il est à révoquer.")

MODE = "cli"  # posé par main() : "ci", "pre", "post", "stop" ou "cli"

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--depot")
    ap.add_argument("--base")
    ap.add_argument("--cible")
    ap.add_argument("--hook", choices=("pre", "post", "stop"))
    ap.add_argument("--ci", action="store_true")
    ap.add_argument("--empreintes", action="store_true")
    ap.add_argument("--exige", action="store_true")
    args = ap.parse_args()
    global MODE
    MODE = "ci" if args.ci else (args.hook or "cli")
    if not args.hook:
        sys.exit(commande(args))
    data = json.load(sys.stdin)
    {"pre": pre, "post": post, "stop": stop}[args.hook](data)
    sys.exit(0)

if __name__ == "__main__":
    try:
        main()
    except SystemExit:
        raise
    except Exception:
        # pre (un échec est un bug ou une entrée anormale), ci et CLI : on bloque ; post et stop restent fail-open
        import traceback
        if MODE in ("pre", "ci", "cli"):
            print("⛔ garde-secret : erreur interne.\n" + traceback.format_exc(), file=sys.stderr)
            sys.exit(2)
        sys.exit(0)
