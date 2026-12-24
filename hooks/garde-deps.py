#!/usr/bin/env python3
"""Hook PreToolUse (Bash) : bloque l'ajout d'un paquet (cargo, npm/pnpm/yarn, pip/uv) dont la licence
n'est pas permissive, qui a une faille OSV, qui est déprécié/yanked ou dont la dernière version a plus de 2 ans.
Sortie 2 + message sur stderr = commande refusée ; avertissements en JSON sur stdout ; fail-open hors réseau."""
import json, os, re, shlex, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from deps_communs import *

SAUTE = {
    "cargo": {"-F", "--features", "-p", "--package", "--rename", "--registry", "--manifest-path", "--target"},
    "npm": {"--registry", "--prefix", "-w", "--workspace", "--omit", "--include", "--tag", "--cache", "--userconfig",
            "--loglevel", "-C", "--dir", "--cwd", "-F", "--filter"},
    "pip": {"-r", "--requirement", "-e", "--editable", "-c", "--constraint", "-i", "--index-url",
            "--extra-index-url", "-f", "--find-links", "-t", "--target", "--prefix", "--group", "--optional",
            "--extra", "--index", "--default-index", "--package"},
}
class Illisible(Exception):
    """Commande qui semble ajouter un paquet mais ne peut pas être analysée : bloquée (pas de fail-open)."""

SHELLS = {"bash", "sh", "zsh", "dash", "ksh"}
AJOUT = re.compile(r"\b(cargo\s+add|(npm|pnpm|yarn)\s+(\S+\s+){0,4}?(install|i|add)|pip[\d.]*\s+install"
                   r"|uv\s+add|uv\s+pip\s+install|python[\d.]*\s+(\S+\s+)*?-m\s*pip\s+install)\b")
PROFONDEUR_MAX = 8
MOTS_CLES = {"{", "}", "!", "if", "then", "else", "elif", "do", "while", "until", "for", "case"}
OPT_VALEUR = {
    "timeout": {"-s", "-k", "--signal", "--kill-after"},
    "nice": {"-n", "--adjustment"},
    "sudo": {"-u", "-g", "-C", "-h", "-p", "-r", "-t", "-U", "-D", "-R", "-T", "--user", "--group", "--host",
             "--prompt", "--role", "--type", "--chdir"},
    "xargs": {"-I", "-n", "-P", "-L", "-s", "-d", "-E", "-a", "-J", "--max-args", "--max-procs", "--max-lines",
              "--delimiter", "--arg-file", "--eof"},
    "exec": {"-a"},
    "command": set(), "time": set(), "nohup": set(),
}
HEREDOC = re.compile(r"<<(-?)[ \t]*(?:'([^'\n]*)'|\"([^\"\n]*)\"|\\?([A-Za-z_]\w*))")
DEBUT_MOT = " \t\r\n;&|()<>"
RECEVEUR_SHELL = re.compile(r"(?<![\w.-])(bash|sh|zsh|dash|ksh|eval|source)(?![\w.-])")

def parcours(s, ouvrants=("$(",), quotes=True, commentaires=True, backticks=False):
    """Analyseur unique des guillemets, échappements et cadres ($( … ), "…") : génère (genre, i, j) avec s[i:j] pour
    esc (échappement), sq ('…'), com (commentaire), bq (`…`, j None si non fermé), ouvre/ferme (cadre $( … )),
    dq (guillemet double), d (caractère entre guillemets doubles) et c (caractère de code)."""
    frames, i, n = [["c", 0]], 0, len(s)
    while i < n:
        c, k = s[i], frames[-1][0]
        if c == "\\":
            yield "esc", i, min(i + 2, n)
            i += 2
        elif backticks and c == "`":
            j = i + 1
            while j < n and s[j] != "`":
                j += 2 if s[j] == "\\" else 1
            yield "bq", i, j + 1 if j < n else None
            i = j + 1
        elif k == "d" and c == '"':
            frames.pop()
            yield "dq", i, i + 1
            i += 1
        elif s.startswith(ouvrants, i):
            frames.append(["c", 0])
            yield "ouvre", i, i + 2
            i += 2
        elif k == "d":
            yield "d", i, i + 1
            i += 1
        elif quotes and c == "'":
            j = s.find("'", i + 1)
            j = n if j < 0 else j + 1
            yield "sq", i, j
            i = j
        elif commentaires and c == "#" and (i == 0 or s[i - 1] in DEBUT_MOT):
            j = s.find("\n", i)
            j = n if j < 0 else j
            yield "com", i, j
            i = j
        else:
            if quotes and c == '"':
                frames.append(["d", 0])
            elif c == "(":
                frames[-1][1] += 1
            elif c == ")":
                if frames[-1][1]:
                    frames[-1][1] -= 1
                elif len(frames) > 1:
                    frames.pop()
                    yield "ferme", i, i + 1
                    i += 1
                    continue
            yield ("dq" if c == '"' and quotes else "c"), i, i + 1
            i += 1

RECEVEUR_INTERPRETE = re.compile(r"(?<![\w.-])(python[\d.]*|node|ruby|perl|php|deno|bun)(?![\w.-])")

def premier_heredoc(s, debut=0):
    """Match du premier `<<DELIM` (hors `<<<`) situé dans du code, pas dans une chaîne (sauf dans un $( … ))."""
    saut = 0
    for genre, i, _ in parcours(s, backticks=True):
        if genre == "c" and i >= saut and s.startswith("<<", i):
            if s.startswith("<<<", i):
                saut = i + 3
                continue
            m = HEREDOC.match(s, i)
            if m and i >= debut:
                return m
            saut = i + 2
    return None

def retire_heredocs(s, interpretes=None):
    """(commande sans corps de heredoc, [(corps, reçu par un shell, délimiteur cité)]).
    Un heredoc sans ligne délimiteur est laissé tel quel (donc analysé).
    `interpretes` (liste) reçoit (corps, [interpréteurs cités dans l'entête]) pour les heredocs qu'ils reçoivent."""
    extras, debut = [], 0
    while True:
        m = premier_heredoc(s, debut)
        if not m:
            return s, extras
        delim = next(g for g in m.group(2, 3, 4) if g is not None)
        cite = m.group(4) is None or s[m.start(4) - 1] == "\\"
        nl = s.find("\n", m.end())
        corps = None
        pos = nl + 1
        while nl >= 0 and pos <= len(s):
            fin = s.find("\n", pos)
            fin = len(s) if fin < 0 else fin
            ligne = s[pos:fin]
            if (ligne.lstrip("\t") if m.group(1) else ligne) == delim:
                corps = s[nl + 1:pos]
                break
            pos = fin + 1
        if corps is None:
            debut = m.end()
            continue
        entete = s[s.rfind("\n", 0, m.start()) + 1:m.start()] + s[m.end():nl]
        extras.append((corps, bool(RECEVEUR_SHELL.search(entete)), cite))
        if interpretes is not None and (noms := RECEVEUR_INTERPRETE.findall(entete)):
            interpretes.append((corps, noms))
        s = s[:m.start()] + s[m.end():nl] + s[fin:]
        debut = m.start()

def substitutions(s, apostrophes=True):
    """Corps des $( … ), <( … ), >( … ) et `…` hors apostrophes (ils s'exécutent aussi entre guillemets doubles)."""
    out, prof, debut = [], 0, 0
    for genre, i, j in parcours(s, ("$(", "<(", ">("), apostrophes, False, True):
        if genre == "bq":
            if j is None:
                raise Illisible("substitution `…` non fermée")
            if not prof:
                out.append(s[i + 1:j - 1])
        elif genre == "ouvre":
            debut = j if not prof else debut
            prof += 1
        elif genre == "ferme":
            prof -= 1
            if not prof:
                out.append(s[debut:i])
    if prof:
        raise Illisible("substitution $( … ) non fermée")
    return out

def sans_commentaires(s):
    """Retire les commentaires shell : hors apostrophes/guillemets et non échappé, un `#` en début de mot
    supprime jusqu'au `\\n` exclu. Les $( … ) (même entre guillemets doubles) sont du code : cadres empilés."""
    return "".join(s[i:j] for genre, i, j in parcours(s, backticks=True) if genre != "com")

def jetons(cmd):
    lex = shlex.shlex(cmd, posix=True, punctuation_chars=";&|()<>\n")
    lex.whitespace = " \t\r"
    lex.commenters = ""
    lex.whitespace_split = True
    return list(lex)

def separateur(t):
    return bool(t) and all(c in ";&|()\n" for c in t)

def redirection(t):
    return bool(t) and all(c in "<>&|;()\n" for c in t) and ("<" in t or ">" in t)

def decoupe(toks):
    """Segments de commande, chacun avec ses cibles de redirection de sortie : yield (segment, [cibles])."""
    seg, cibles = [], []
    i = 0
    while i < len(toks):
        t = toks[i]
        if redirection(t):
            if t[0] in ";|()\n" or t.startswith("&&"):  # `;>log`, `&&>log` : la redirection clôt aussi le segment
                if seg or cibles:
                    yield seg, cibles
                seg, cibles = [], []
            elif seg and seg[-1].isdigit():
                seg.pop()
            if ">" in t and i + 1 < len(toks):
                cibles.append(toks[i + 1])
            i += 2
            continue
        if separateur(t):
            if seg or cibles:
                yield seg, cibles
            seg, cibles = [], []
        else:
            seg.append(t)
        i += 1
    if seg or cibles:
        yield seg, cibles

# ---------- écritures vers les chemins protégés ----------

MOTIFS = (".claude/settings", ".claude/hooks", ".claude/plugins", ".github/workflows", ".garde-deps-exceptions",
          ".garde-secret-exceptions")
ECRIVAINS = {"cp", "mv", "rm", "ln", "install", "rsync", "dd", "truncate", "tee", "touch", "chmod", "chown", "patch",
             "tar", "unzip", "unlink", "rmdir", "sponge"}
INTERPRETES = re.compile(r"(python[\d.]*|node|ruby|perl|php|deno|bun)")
GIT_ECRIT = {"checkout", "restore", "rm", "mv", "apply", "am", "clean", "clone", "worktree", "init"}
GIT_OPT_VALEUR = {"-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path", "--config-env", "--attr-source",
                  "--super-prefix"}

def developpe(t):
    home = os.path.expanduser("~")
    t = t.replace("${HOME}", home).replace("$HOME", home)
    return home + t[1:] if t == "~" or t.startswith("~/") else t

def motif(t):
    """Vrai si `t` cite un chemin protégé (ou un dossier qui les contient : ~/.claude, .claude, .github)."""
    t = developpe(t)
    t = t if not t else os.path.normpath(t)  # `.github/./workflows`, `.github//workflows`, `a/../.github/workflows`
    if any(m in t for m in MOTIFS):
        return True
    n = t.rstrip("/")
    return n.rsplit("/", 1)[-1] in (".claude", ".github") and n != ""

# Exemption « lecture » : liste blanche stricte, python uniquement, formes `python [options sûres] -c "<code>"`,
# `python [options sûres] -m json.tool [options] [fichier]` et heredoc.
# Tout doute (construction inconnue, autre interpréteur, autre forme) : on garde le comportement bloquant.
IMPORTS_OK = r"(?:json|os|sys|re|tomllib)"
IMPORT_STMT = re.compile(rf"\bimport\s+{IMPORTS_OK}(?:\s*,\s*{IMPORTS_OK})*[ \t]*(?=;|\n|$)")
INTERDIT = re.compile(
    r"__|\bfrom\b|\bas\b|\bfile\s*=|\bPath\b|pathlib|\bexec|\beval|\bcompile|getattr|setattr|globals|locals|\bvars\b"
    r"|sys\s*\.\s*modules|subprocess|\bpty\b|system|spawn|link|write|\bdump\s*\(|builtins|importlib|\binput\b"
    r"|breakpoint|\bmode\s*=|\\|\bdel\b|\blambda\b|\bclass\b|\bdef\b|\bwith\b")
OS_OK = re.compile(r"\bos\b(?!\s*\.\s*(?:path\s*\.|environ\b|getenv\b))")
SYS_OK = re.compile(r"\bsys\b(?!\s*\.\s*(?:argv|stdin|exit|version|platform)\b)")
# `with open(…) as f:` seul (parenthèses équilibrées) : `with a as f, open(…) as g:` ne correspond pas.
WITH_OPEN = re.compile(r"\bwith[ \t]+open\(((?:[^()\n]|\((?:[^()\n]|\([^()\n]*\))*\))*)\)[ \t]+as[ \t]+\w+[ \t]*:")
OPTIONS_SURES = {"-I", "-E", "-s", "-S", "-B", "-u", "-q"}
JSON_TOOL_OPTS = {"--sort-keys", "--no-ensure-ascii", "--json-lines", "--tab", "--no-indent", "--compact"}
OPEN_OK = re.compile(r"open\s*\(\s*(?:[^(),]|\([^()]*\))+?(?:,\s*['\"]rb?['\"]\s*)?\)")

def code_lecture_seule(code):
    code = WITH_OPEN.sub(r"open(\1);", code)  # l'`open` reste contrôlé par OPEN_OK
    # Non-ASCII : Python normalise les identifiants en NFKC (ｏｐｅｎ == open). `*` : dépaquetage qui cache le mode.
    if not code.isascii() or "*" in code or INTERDIT.search(code):
        return False
    reste = IMPORT_STMT.sub("", code)
    if re.search(r"\bimport\b", reste) or OS_OK.search(reste) or SYS_OK.search(reste):
        return False
    for m in re.finditer(r"\bopen\b", reste):
        if reste[:m.start()].rstrip().endswith(".") or not OPEN_OK.match(reste, m.start()):
            return False
    return True

def json_tool_lecture(args):
    """Vrai si les arguments de `json.tool` n'ont que des options connues et au plus un positionnel (le 2e est écrit)."""
    i, positionnels = 0, 0
    while i < len(args):
        a = args[i]
        if a == "--indent" and i + 1 < len(args) and args[i + 1].isdigit():
            i += 1
        elif a.startswith("-") and len(a) > 1:
            if a not in JSON_TOOL_OPTS:
                return False
        else:
            positionnels += 1
        i += 1
    return positionnels <= 1

def lecture_inline(base, args):
    """Vrai pour `python [options sûres] -c "<code>"` en lecture seule, ou `-m json.tool` sans fichier de sortie."""
    if not re.fullmatch(r"python[\d.]*", base):
        return False
    i = 0
    while i < len(args) and args[i] in OPTIONS_SURES:
        i += 1
    reste = args[i:]
    if reste[:2] == ["-m", "json.tool"]:
        return json_tool_lecture(reste[2:])
    return len(reste) == 2 and reste[0] == "-c" and code_lecture_seule(reste[1])

def ecriture_heredoc(corps, noms):
    """Le motif protégé cité par un heredoc reçu par un interpréteur, sauf python en lecture seule, sinon None."""
    cible = next((m for m in MOTIFS if m in developpe(corps)), None)
    if not cible or (all(n.startswith("python") for n in noms) and code_lecture_seule(corps)):
        return None
    return f"{cible} cité dans un heredoc {noms[0]}"

def sous_commande_git(args):
    i = 0
    while i < len(args) and args[i].startswith("-"):
        i += 2 if args[i] in GIT_OPT_VALEUR else 1
    return args[i] if i < len(args) else ""

def script_du_plugin(t):
    """Vrai pour un script réellement situé sous ~/.claude/plugins (`..` et liens résolus) et sans autre chemin protégé."""
    t = developpe(t)
    racine = os.path.realpath(os.path.join(os.path.expanduser("~"), ".claude", "plugins")) + os.sep
    return not t.startswith("-") and os.path.realpath(t).startswith(racine) and \
        not any(m in t for m in MOTIFS if m != ".claude/plugins")

SED_ECRIT = re.compile(r"[wW]\s*[^\s;}]*(?:\.claude|\.github|\.garde-)")
# Champs de `s` et regex d'adresse : un délimiteur échappé, ou placé dans un [crochet], ne ferme pas le champ.
# Chaque texte n'a qu'une lecture (`[^]`, `[]` et `[:classe:]` compris), sinon le retour arrière devient exponentiel.
def sed_motif(delim, classe):
    """Regex d'un champ de motif délimité par `delim` (regex) ; `classe` : nom de groupe, unique dans l'expression."""
    crochet = (r"\[(?:\^\]|\^(?!\])|\]|(?![\^\]]))(?:\[(?P<" + classe + r">[:.=])(?:(?!(?P=" + classe + r")\])[^\n])+(?P="
               + classe + r")\]|\\" + delim + r"|(?!\\" + delim + r"|\[[:.=])[^\]\n])*\]")
    return r"(?:\\[\s\S]|(?!" + delim + r")(?:" + crochet + r"|[^\\\n\[]))*"

# Début d'une commande sed (début du script, `;`, `{`, `}` ou retour à la ligne) puis ses adresses éventuelles
# (`/re/` ou `\,re,`, drapeaux `I`/`M`)
SED_DEBUT = (r"(?:^|[;{}\n])(?:[\d$,~+!IM]|[^\S\n]|/" + sed_motif("/", "c1") + r"/|\\(?P<a>[^\\\n])"
             + sed_motif("(?P=a)", "c2") + r"(?P=a))*")
SED_E_CMD = re.compile(SED_DEBUT + r"e\s+(?P<cmd>\S[^\n]*)")
SED_E_SEUL = re.compile(SED_DEBUT + r"e[^\S\n]*(?=[;}\n#]|$)")  # `e` sans argument : exécute la ligne lue
SED_REMPL = r"(?:\\[\s\S]|(?!(?P=d))[^\\\n])*"
# Drapeau `e` après le délimiteur final, parmi les autres drapeaux (`w` exclu : le reste est un nom de fichier)
SED_S_E = re.compile(SED_DEBUT + r"s(?P<d>[^\\\n])" + sed_motif("(?P=d)", "c3") + r"(?P=d)" + SED_REMPL
                     + r"(?P=d)[gpiImM0-9 \t]*e")

def decoupe_sed(args):
    """([scripts], [fichiers et autres arguments]) d'un `sed` : scripts = valeurs de -e/--expression (préfixes admis),
    sinon premier argument non-option ; la valeur de -f/--file reste parmi les fichiers."""
    scripts, fich, i, opt = [], [], 0, False
    while i < len(args):
        a = args[i]
        genre, val, suite = None, None, 1
        if a.startswith("--") and len(a) > 2:
            nom, eq, val = a[2:].partition("=")
            genre = "e" if "expression".startswith(nom) else "f" if "file".startswith(nom) else None
            if genre and not eq:
                val, suite = (args[i + 1] if i + 1 < len(args) else ""), 2
        elif m := re.fullmatch(r"-[A-Za-hj-z]*([ef])", a):
            genre, val, suite = m.group(1), (args[i + 1] if i + 1 < len(args) else ""), 2
        elif m := re.fullmatch(r"-[A-Za-hj-z]*?([ef])(.+)", a):
            genre, val = m.group(1), m.group(2)
        if genre:
            opt = True
            (scripts if genre == "e" else fich).append(val)
        else:
            fich.append(a)
        i += suite
    if not opt:
        k = next((j for j, a in enumerate(fich) if not a.startswith("-")), None)
        if k is not None:
            scripts.append(fich.pop(k))
    return scripts, fich

def sans_script(args):
    """Arguments d'un `sed` sans son script, sauf s'il contient une commande d'écriture (`w`, `s///w`) vers un chemin protégé."""
    scripts, fich = decoupe_sed(args)
    return fich + [sc for sc in scripts if SED_ECRIT.search(sc)]

def ecriture_protegee(toks):
    """Le premier argument protégé d'un segment qui écrit (écrivain connu), sinon None."""
    base, args = toks[0].rsplit("/", 1)[-1], toks[1:]
    if base == "claude" and args[:1] == ["plugin"] and (
            args[1:2] in (["disable"], ["uninstall"]) or args[1:3] == ["marketplace", "remove"]):
        return " ".join(toks)
    if base == "git":
        ecrit = sous_commande_git(args) in GIT_ECRIT
    elif base == "sed":
        ecrit = any(a.startswith("--in-place") or re.match(r"^-[A-Za-z]*i", a) for a in args)
        if ecrit:
            args = sans_script(args)  # le script n'est pas une cible d'écriture, seuls les fichiers le sont
    elif base == "curl":
        ecrit = any(a.startswith("--output") or re.match(r"^-[A-Za-z]*o", a) for a in args)
    elif base == "wget":
        ecrit = any(a.startswith("--output-document") or re.match(r"^-[A-Za-z]*O", a) for a in args)
    elif base in ("awk", "gawk"):
        ecrit = "inplace" in args or any(a.startswith("-i") and "inplace" in a for a in args)
    elif base == "find":
        ecrit = any(a in ("-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprint0", "-fprintf", "-fls")
                    for a in args)
    else:
        ecrit = base in ECRIVAINS or bool(INTERPRETES.fullmatch(base))
        if ecrit and base not in ECRIVAINS and lecture_inline(base, args):
            ecrit = False
        elif ecrit and base not in ECRIVAINS and args and script_du_plugin(args[0]):
            args = args[1:]  # script du plugin installé : exécuté, pas écrit ; ses arguments restent contrôlés
    return next((a for a in args if motif(a)), None) if ecrit else None

def sans_options(args, valeur, tout=False):
    """`args` sans ses options (`valeur` : celles qui prennent un argument séparé). Par défaut, seules les options de
    tête sont retirées (jusqu'à `--` inclus) et le reste est rendu ; `tout` : les positionnels de toute la liste."""
    i, out = 0, []
    while i < len(args):
        a = args[i]
        if not a.startswith("-") or (len(a) == 1 and not tout):
            if not tout:
                break
            out.append(a)
            i += 1
        elif a == "--" and not tout:
            i += 1
            break
        else:
            i += 2 if a in valeur else 1
    return out if tout else args[i:]

def sans_prefixe(toks):
    """Saute mots-clés shell, affectations VAR=val, env (et ses options, dont -S) et préfixes courants."""
    while toks:
        t = toks[0]
        base = t.rsplit("/", 1)[-1]
        if t in MOTS_CLES:
            toks = toks[1:]
        elif base == "env":
            toks = toks[1:]
            while toks and (toks[0].startswith("-") or re.match(r"^\w+=", toks[0])):
                o = toks[0]
                if o in ("-S", "--split-string") and len(toks) > 1:
                    script, toks = toks[1], toks[2:]
                elif o.startswith("--split-string=") or (o.startswith("-S") and len(o) > 2):
                    script, toks = o.split("=", 1)[1] if o.startswith("--") else o[2:], toks[1:]
                else:
                    toks = toks[2:] if o in ("-u", "-C", "--unset", "--chdir") else toks[1:]
                    continue
                try:
                    toks = shlex.split(script) + toks
                except ValueError as e:
                    raise Illisible(f"env -S illisible ({e})")
                break
        elif base in OPT_VALEUR:
            toks = sans_options(toks[1:], OPT_VALEUR[base])
            if base == "timeout":
                toks = toks[1:]
        elif re.match(r"^\w+=", t) or base == "rtk" or (t in ("bypass", "proxy") and len(toks) > 1):
            toks = toks[1:]
        else:
            break
    return toks

def appel_shell(toks):
    """('c', script) pour `sh -c` / `bash -lc` / `eval`, ('stdin', None) si un shell lit son script sur stdin, sinon None."""
    base = toks[0].rsplit("/", 1)[-1]
    if base == "eval":
        return ("c", " ".join(toks[1:])) if len(toks) > 1 else None
    if base not in SHELLS:
        return None
    i, stdin = 1, False
    while i < len(toks) and toks[i][:1] in "-+" and len(toks[i]) > 1:
        t = toks[i]
        if not t.startswith("--") and "c" in t[1:]:
            j = i + 1
            if j < len(toks) and toks[j] == "--":
                j += 1
            return ("c", toks[j]) if j < len(toks) else None
        if not t.startswith("--") and "s" in t[1:]:
            stdin = True
        i += 2 if t in ("-o", "+o") else 1
    if stdin or i >= len(toks) or toks[i] == "-":
        return ("stdin", None)
    return None

def risque(cmd):
    """Vrai si une commande illisible semble ajouter un paquet ou toucher un chemin protégé."""
    return bool(AJOUT.search(cmd)) or any(m in developpe(cmd) for m in MOTIFS)

def analyse(cmd, prof=0, ecritures=None):
    """[(registre, nom, version)] ajoutés par cmd, y compris dans les -c, sous-shells et substitutions.
    `ecritures` (liste) reçoit les chemins protégés visés par un écrivain ou une redirection."""
    if ecritures is None:
        ecritures = []
    if prof > PROFONDEUR_MAX:
        if risque(cmd):
            raise Illisible("imbrication trop profonde")
        return []
    out = []
    interpretes = []
    cmd, heredocs = retire_heredocs(cmd, interpretes)
    ecritures += [c for corps, noms in interpretes if (c := ecriture_heredoc(corps, noms))]
    cmd = sans_commentaires(cmd)
    try:
        corps = substitutions(cmd)
        for texte, shell, cite in heredocs:
            if shell:
                corps.append(texte)
            elif not cite:
                corps += substitutions(texte, apostrophes=False)
        segs = list(decoupe(jetons(cmd)))
    except (ValueError, Illisible) as e:
        if risque(cmd):
            raise Illisible(f"commande non analysable ({e}) qui semble ajouter un paquet ou toucher un chemin protégé")
        return []
    for c in corps:
        out += analyse(c, prof + 1, ecritures)
    for toks, cibles in segs:
        ecritures += [c for c in cibles if motif(c)]
        try:
            toks = sans_prefixe(toks)
        except Illisible:
            if risque(cmd):
                raise
            continue
        if not toks:
            continue
        out += paquets(toks)
        base = toks[0].rsplit("/", 1)[-1]
        for i, t in enumerate(toks):  # `find … -exec cmd … ;` (le `;` coupe le segment : `-exec` peut ouvrir un segment)
            if t in ("-exec", "-execdir", "-ok", "-okdir") and (i == 0 or base == "find"):
                sub = toks[i + 1:]
                sub = sub[:sub.index("+")] if "+" in sub else sub
                if sub:
                    out += analyse(shlex.join(sub), prof + 1, ecritures)
        if base == "sed":
            for sc in decoupe_sed(toks[1:])[0]:
                for m in SED_E_CMD.finditer(sc):  # commande `e` : exécute une commande shell
                    out += analyse(m.group("cmd"), prof + 1, ecritures)
                if (SED_S_E.search(sc) or SED_E_SEUL.search(sc)) and risque(cmd):
                    raise Illisible("sed `e` ou `s///e` exécute du shell non analysable")
        cible = ecriture_protegee(toks)
        if cible:
            ecritures.append(cible)
        sh = appel_shell(toks)
        if sh and sh[0] == "c":
            out += analyse(sh[1], prof + 1, ecritures)
        elif sh and AJOUT.search(cmd):
            raise Illisible("script passé à un shell par stdin, non analysable, dans une commande qui semble ajouter un paquet")
    return out

# ---------- extraction des paquets ----------

def module_python(toks):
    """[module, args…] de `python -m module args` ou `python -mmodule args` (options avant -m sautées), sinon None."""
    i = 1
    while i < len(toks):
        t = toks[i]
        if t == "-m":
            return toks[i + 1:]
        if t.startswith("-m"):
            return [t[2:]] + toks[i + 1:]
        if not t.startswith("-"):
            return None
        i += 2 if t in ("-X", "-W") else 1
    return None

def paquets(toks):
    """[(registre, nom, version exacte ou None)] ajoutés par la commande."""
    base = toks[0].rsplit("/", 1)[-1]
    sc = toks[1] if len(toks) > 1 else ""
    if base in ("npm", "pnpm", "yarn"):  # options globales avant la sous-commande
        toks = [toks[0]] + sans_options(toks[1:], SAUTE["npm"])
        sc = toks[1] if len(toks) > 1 else ""
    res = []
    if base == "cargo" and sc == "add":
        if any(a in ("--git", "--path") or a.startswith(("--git=", "--path=")) for a in toks):
            return []
        for t in sans_options(toks[2:], SAUTE["cargo"], True):
            if non_paquet(t):
                continue
            nom, _, spec = t.partition("@")
            res.append(("crates", nom, exacte(spec, SEMVER)))
    elif (base == "npm" and sc in ("install", "i", "add")) or (base in ("pnpm", "yarn") and sc == "add") \
            or (base == "yarn" and toks[1:3] == ["global", "add"]):
        for t in sans_options(toks[3:] if sc == "global" else toks[2:], SAUTE["npm"], True):
            if non_paquet(t) or ("/" in t and not t.startswith("@")):
                continue
            m = re.match(r"^(@[^/@]+/[^@]+|[^@/]+)(?:@(.*))?$", t)
            if m:
                res.append(("npm", m.group(1), exacte(m.group(2), SEMVER)))
    else:
        if re.fullmatch(r"pip[\d.]*", base) and sc == "install":
            args = toks[2:]
        elif re.fullmatch(r"python[\d.]*", base) and (mod := module_python(toks)) and mod[:2] == ["pip", "install"]:
            args = mod[2:]
        elif base == "uv" and toks[1:3] == ["pip", "install"]:
            args = toks[3:]
        elif base == "uv" and sc == "add":
            args = toks[2:]
        else:
            return []
        for t in sans_options(args, SAUTE["pip"], True):
            if non_paquet(t):
                continue
            r = pep508(t)
            if r:
                res.append(("pypi",) + r)
    return res

def tous_paquets(cmd, ecritures=None):
    return list(dict.fromkeys(analyse(cmd, ecritures=ecritures)))

def exceptions_du_depot(cwd):
    """Lit `.garde-deps-exceptions` dans le dossier contenant `.git` le plus proche de cwd (sinon rien)."""
    d = os.path.abspath(cwd or os.getcwd())
    while True:
        if os.path.exists(os.path.join(d, ".git")):
            try:
                with open(os.path.join(d, ".garde-deps-exceptions"), encoding="utf-8") as f:
                    return lit_exceptions(f.read())
            except OSError:
                return [], []
        if os.path.dirname(d) == d:
            return [], []
        d = os.path.dirname(d)

ECRITURE_FICHIER = {"Edit", "Write", "MultiEdit", "NotebookEdit"}

AIDE_LECTURE = 'Lecture seule admise : cat, jq, python3 -m json.tool <fichier>, python3 [-I] -c "<code>" sans écriture.'

def refuse_protege(chemin, aide=""):
    print(f"⛔ Bloqué par garde-deps : écriture vers un chemin protégé ({chemin}) : réglages Claude, hooks, plugins, "
          "workflows CI, .garde-deps-exceptions et .garde-secret-exceptions.\nDemande à l'utilisateur de faire cette modification lui-même."
          + (f"\n{aide}" if aide else ""), file=sys.stderr)
    sys.exit(2)

def main():
    data = json.load(sys.stdin)
    ti = data.get("tool_input") or {}
    if data.get("tool_name", "Bash") in ECRITURE_FICHIER:
        chemin = ti.get("file_path") or ti.get("notebook_path") or ""
        if chemin and protege(chemin, data.get("cwd")):
            refuse_protege(chemin)
        sys.exit(0)
    cmd = ti.get("command", "")
    ecritures = []
    try:
        pqs = tous_paquets(cmd, ecritures)
    except Illisible as e:
        print(f"⛔ Bloqué par garde-deps : {e}.\nReformule la commande plus simplement (une commande par appel, "
              "sans imbrication) ou demande à l'utilisateur d'ajouter lui-même le paquet.", file=sys.stderr)
        sys.exit(2)
    if ecritures:
        refuse_protege(ecritures[0], AIDE_LECTURE)
    if not pqs:
        sys.exit(0)
    exceptions, avert = exceptions_du_depot(data.get("cwd"))
    blocs = []
    for registre, nom, exact in pqs:
        examine(registre, nom, exact, blocs, avert, exceptions=exceptions)
    if blocs:
        print("⛔ Bloqué par garde-deps :", file=sys.stderr)
        for b in blocs:
            print(f"- {b}", file=sys.stderr)
        print("Propose une alternative, ou demande à l'utilisateur d'ajouter lui-même ce paquet s'il l'accepte.",
              file=sys.stderr)
        sys.exit(2)
    if avert:
        msg = "⚠ garde-deps : " + " ; ".join(avert)
        print(json.dumps({"systemMessage": msg, "hookSpecificOutput": {
            "hookEventName": "PreToolUse", "additionalContext": msg}}, ensure_ascii=False))
    sys.exit(0)

if __name__ == "__main__":
    try:
        main()
    except Exception:
        sys.exit(0)
