#!/usr/bin/env python3
"""Budget CPU commun à tout ce qui travaille en parallèle. Autonome, stdlib uniquement.
Usage : budget-cpu.py --taches N [--min-jobs M] [--detail]
Imprime « P J » : P tâches simultanées, J cœurs par tâche.
Budget : min(max(1, cœurs - 1), 8), ou KIT_PERSO_BUDGET_CPU (entier >= 1, ramené au nombre de cœurs).
Variable de test KIT_PERSO_NPROC : remplace le nombre de cœurs."""
import argparse, os, re, sys

PLAFOND = 8

def entier(valeur):
    """L'entier >= 1 écrit dans `valeur`, sinon None."""
    return int(valeur) if re.fullmatch(r"[0-9]+", valeur) and int(valeur) >= 1 else None

def coeurs():
    return entier(os.environ.get("KIT_PERSO_NPROC", "")) or len(os.sched_getaffinity(0))

def budget():
    c = coeurs()
    defaut = min(max(1, c - 1), PLAFOND)
    valeur = os.environ.get("KIT_PERSO_BUDGET_CPU")
    if not valeur:
        return defaut
    b = entier(valeur)
    if b is None:
        print(f"budget-cpu : budget invalide, {defaut} appliqué", file=sys.stderr)
        return defaut
    if b > c:
        print(f"budget-cpu : budget {b} ramené à {c} (nombre de cœurs)", file=sys.stderr)
        return c
    return b

def repartit(n, b, min_jobs=1):
    """(tâches simultanées, cœurs par tâche) pour n tâches sur un budget b."""
    p = max(1, min(n, b // min_jobs))
    return p, max(1, b // p)

def positif(valeur):
    n = entier(valeur)
    if n is None:
        raise argparse.ArgumentTypeError(f"entier >= 1 attendu : {valeur!r}")
    return n

def main():
    ap = argparse.ArgumentParser(prog="budget-cpu.py", description="Budget CPU : imprime « P J ».")
    ap.add_argument("--taches", type=positif, required=True)
    ap.add_argument("--min-jobs", type=positif, default=1)
    ap.add_argument("--detail", action="store_true")
    args = ap.parse_args()
    b = budget()
    if args.detail:
        print(f"nproc={coeurs()} budget={b}", file=sys.stderr)
    print(*repartit(args.taches, b, args.min_jobs))

if __name__ == "__main__":
    main()
