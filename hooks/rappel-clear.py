#!/usr/bin/env python3
"""Hook PostToolUse (Bash) : après un vrai `gh pr create` ou `gh pr ready`, rappelle de faire /clear.
Muet tant que la PR reste draft (`create --draft|-d`, `ready --undo`) et sur l'aide."""
import json, re, shlex, sys

data = json.load(sys.stdin)
cmd = (data.get("tool_input") or {}).get("command", "")

MUETS = {"create": {"--draft", "-d", "--help", "-h"}, "ready": {"--undo", "--help", "-h"}}

def lance_pr(cmd):
    for seg in re.split(r"\|\||&&|[;|\n]", cmd):
        try:
            t = shlex.split(seg)
        except ValueError:
            continue
        while t and (t[0].rsplit("/", 1)[-1] == "rtk" or t[0] in ("bypass", "proxy", "env") or re.match(r"^\w+=", t[0])):
            t = t[1:]
        if t[:2] == ["gh", "pr"] and len(t) > 2 and t[2] in MUETS and not MUETS[t[2]] & set(t[3:]):
            return True
    return False

if lance_pr(cmd):
    print(json.dumps({
        "systemMessage": "✅ PR livrée — tape /clear avant la prochaine tâche pour repartir d'un contexte vide.",
        "hookSpecificOutput": {
            "hookEventName": "PostToolUse",
            "additionalContext": "PR ouverte ou passée en prête : une fois la CI suivie, termine par le lien de la PR et rappelle à l'utilisateur de faire /clear. Ne commence pas d'autre tâche."
        }
    }, ensure_ascii=False))
