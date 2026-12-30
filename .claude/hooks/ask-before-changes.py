#!/usr/bin/env python3
"""PreToolUse hook: ask before a command changes git history, GitHub, AWS or a remote machine.

Asks before:
- git: commits, pushes, merges, rebases, resets and branch or remote changes
- gh: PRs, merges, secrets, variables, workflow runs (deploys) and any `gh api` write
- aws: anything that isn't a read (describe-, get-, list- ...), plus reads that return
  secrets or credentials
- ssh, scp, sftp, mosh, and rsync to another machine

Blocks `git worktree add`: work in the normal checkout (AGENTS.md).

Backs up the permissions rules in .claude/settings.json, which miss forms such as
`git -C dir push`, `aws --profile x ec2 ...` or `bash -c '...'`. When unsure it asks.
It also reads small local scripts the command runs (`bash x.sh`, `./x.sh`). Commands run
by a Makefile, a script it can't find, or an SDK (boto3 and so on) are not detected.
"""
import json
import os
import re
import shlex
import subprocess
import sys

# ---- git ---------------------------------------------------------------------------
ALWAYS = {
    # create commits or move the current branch
    "commit", "merge", "rebase", "cherry-pick", "revert", "am", "pull", "commit-tree",
    "filter-branch", "filter-repo", "fast-import", "subtree", "replace",
    # change refs or a remote
    "push", "send-pack", "http-push", "update-ref",
}
GLOBAL_WITH_VALUE = {"-C", "-c", "--git-dir", "--work-tree", "--namespace",
                     "--exec-path", "--config-env", "--super-prefix", "--attr-source"}
NO_WORKTREES = "git worktree add"
BRANCH_LIST_ONLY = {"-a", "-r", "-v", "-vv", "-l", "-i", "-q", "--all", "--remotes",
                    "--verbose", "--list", "--ignore-case", "--show-current", "--column",
                    "--no-column", "--color", "--no-color", "--no-abbrev"}
BRANCH_LIST_FILTER = {"-l", "--list", "--contains", "--no-contains", "--merged",
                      "--no-merged", "--points-at", "--sort", "--format"}

# ---- gh ----------------------------------------------------------------------------
GH_WRITES = {
    ("pr", "create"), ("pr", "merge"), ("pr", "update-branch"), ("pr", "revert"),
    ("repo", "sync"), ("repo", "delete"), ("repo", "edit"), ("repo", "rename"),
    ("repo", "archive"), ("release", "create"), ("release", "delete"), ("issue", "develop"),
    ("secret", "set"), ("secret", "delete"), ("variable", "set"), ("variable", "delete"),
    ("workflow", "run"), ("workflow", "enable"), ("workflow", "disable"),
    ("run", "rerun"), ("run", "cancel"), ("run", "delete"), ("cache", "delete"),
    ("ruleset", "create"), ("ruleset", "delete"), ("deploy-key", "add"),
    ("deploy-key", "delete"), ("ssh-key", "add"), ("ssh-key", "delete"),
}

# ---- aws ---------------------------------------------------------------------------
AWS_GLOBAL_WITH_VALUE = {"--profile", "--region", "--output", "--endpoint-url", "--query",
                         "--color", "--ca-bundle", "--cli-read-timeout",
                         "--cli-connect-timeout", "--cli-binary-format"}
AWS_READ = re.compile(r"^(describe|get|list|head|batch-get|search|lookup)-|^(wait|help|tail|filter-log-events)$")
AWS_SECRET_READS = {"get-secret-value", "batch-get-secret-value", "get-password-data",
                    "get-login-password", "get-session-token", "get-federation-token",
                    "get-role-credentials", "get-authorization-token"}
AWS_LOCAL_OK = {("configure", "list"), ("configure", "get"), ("configure", "list-profiles"),
                ("login", None), ("logout", None), ("sso", "login"), ("sso", "logout"),
                ("s3", "ls"), ("help", None)}

# ---- remote shells -----------------------------------------------------------------
REMOTE = {"ssh", "scp", "sftp", "mosh", "autossh"}

SHELLS = {"bash", "sh", "zsh", "dash", "ksh", "fish", "eval", "ssh", "su", "watch",
          "script", "wsl", "wsl.exe", "pwsh", "powershell", "xargs", "env", "sudo",
          "timeout", "nohup"}
SEPARATOR = re.compile(r"^[;&|()<>\n]+$")
INTERESTING = re.compile(r"\b(git|gh|aws|ssh|scp|sftp|mosh|autossh|rsync)\b")


def base(tok):
    name = tok.lstrip("`$({").rstrip("`)}").replace("\\", "/").rsplit("/", 1)[-1]
    return name[:-4] if name.lower().endswith(".exe") else name


def tokens(text):
    lex = shlex.shlex(text.replace("\\\n", " ").replace("\n", " ; "),
                      posix=True, punctuation_chars=True)
    lex.whitespace_split = True
    lex.commenters = ""
    return list(lex)


def alias(name):
    try:
        return subprocess.run(["git", "config", "--get", f"alias.{name}"],
                              capture_output=True, text=True, timeout=3).stdout.strip()
    except Exception:
        return ""


def check_git(args, depth):
    i = 0
    while i < len(args) and args[i].startswith("-"):
        if args[i] == "-c" and i + 1 < len(args) and args[i + 1].lower().startswith("alias."):
            return "git with an inline alias"
        i += 2 if args[i] in GLOBAL_WITH_VALUE else 1
    if i >= len(args):
        return None
    sub, rest = args[i].rstrip("`)}"), args[i + 1:]
    flags = [a for a in rest if a.startswith("-")]
    names = [a for a in rest if not a.startswith("-")]

    if sub in ALWAYS:
        if sub == "replace" and (not rest or flags == ["-l"]):
            return None
        return f"git {sub}"
    if "$" in sub:
        return "git with a subcommand that can't be read"
    if sub == "branch":
        keys = {f.split("=")[0] for f in flags}
        if keys & BRANCH_LIST_FILTER and keys <= BRANCH_LIST_ONLY | BRANCH_LIST_FILTER:
            return None
        return None if not names and keys <= BRANCH_LIST_ONLY else "git branch (change)"
    if sub == "checkout":
        if any(re.match(r"^-[a-zA-Z]*[bB]", f) or f.startswith("--orphan") for f in flags):
            return "git checkout (creates a branch)"
    if sub == "switch":
        if any(re.match(r"^-[a-zA-Z]*[cC]", f) or f.startswith(("--create", "--force-create", "--orphan"))
               for f in flags):
            return "git switch (creates a branch)"
    if sub == "reset":
        head = rest[:rest.index("--")] if "--" in rest else rest
        moved = [a for a in head if a not in ("-q", "--quiet", "HEAD")]
        return "git reset" if moved else None
    if sub == "symbolic-ref":
        return "git symbolic-ref" if len(names) > 1 or {"-d", "--delete"} & set(flags) else None
    if sub == "fetch":
        if any(re.match(r"^\+?[^:/@][^:@]*:[^/]", n) for n in names):
            return "git fetch (updates a local branch)"
    if sub == "worktree" and names[:1] == ["add"]:
        return NO_WORKTREES
    if sub == "remote" and names[:1] and names[0] in {"set-url", "add", "rename", "remove", "rm", "set-head"}:
        return f"git remote {names[0]}"
    if depth < 5 and re.match(r"^[\w-]+$", sub):
        body = alias(sub)
        if body:
            why = scan(body[1:] if body.startswith("!") else "git " + body, depth + 1)
            return f"{why} (alias '{sub}')" if why else None
    return None


def check_gh(args):
    # Flags and their values may come before or between the subcommands, so look at every pair.
    words = [a for a in args if not a.startswith("-")]
    for i, first in enumerate(words[:3]):
        for second in words[i + 1:i + 4]:
            if (first, second) in GH_WRITES:
                return f"gh {first} {second}"
    if "api" in words[:2]:
        args = args[args.index("api"):]
    if args[:1] == ["api"]:
        text = " ".join(args)
        method = re.search(r"(?:-X|--method)[ =]?(\w+)", text)
        fields = re.search(r"(?:^| )(?:-f|-F|--field|--raw-field|--input)\b", text)
        if "graphql" in text:
            return "gh api graphql mutation" if "mutation" in text or "@" in text or "--input" in text else None
        if (method and method.group(1).upper() != "GET") or (fields and not method):
            return "gh api (write)"
    return None


def check_aws(args):
    i, words = 0, []
    while i < len(args) and len(words) < 2:
        a = args[i]
        if a.startswith("-"):
            i += 1 if "=" in a or a not in AWS_GLOBAL_WITH_VALUE else 2
            continue
        words.append(a)
        i += 1
    if not words:
        return None  # aws --version and the like
    service, op = words[0], (words[1] if len(words) > 1 else None)
    if "$" in service or (op and "$" in op):
        return "aws command that can't be read"
    if (service, op) in AWS_LOCAL_OK or service in {"login", "logout", "help"}:
        return None
    if op is None:
        return f"aws {service}"
    if op in AWS_SECRET_READS or (op.startswith("get-parameter") and "--with-decryption" in args):
        return f"aws {service} {op} (returns a secret or credentials)"
    if "help" in args[i:] or AWS_READ.match(op):
        return None
    if service == "ec2-instance-connect":
        return f"aws {service} {op} (opens SSH access to an instance)"
    return f"aws {service} {op}"


def check_rsync(args):
    remote = [a for a in args if not a.startswith("-") and re.match(r"^([\w.@-]+:|rsync://)", a)]
    return "rsync to or from another machine" if remote else None


def script_text(seg, i):
    """Text of a local script the command runs (`bash x.sh`, `./x.sh`, `x.sh` after env=...)."""
    name = base(seg[i])
    if name in {"bash", "sh", "zsh", "dash", "ksh", "source", "."}:
        args = [a for a in seg[i + 1:] if not a.startswith("-")]
        path = args[0] if args else None
    elif i == 0 or all("=" in t for t in seg[:i]):
        path = seg[i] if "/" in seg[i] or seg[i].endswith(".sh") else None
    else:
        path = None
    if not path:
        return None
    path = os.path.expanduser(path)
    try:
        if os.path.isfile(path) and os.path.getsize(path) < 256_000:
            with open(path, errors="replace") as f:
                return f.read()
    except OSError:
        pass
    return None


def scan(text, depth=0):
    if depth > 5:
        return "deeply nested command"
    if not INTERESTING.search(text) and not re.search(r"\.sh\b|\b(ba|z|da|k)?sh\b|\./|\bsource\b", text):
        return None
    # Command substitutions run even inside double quotes.
    for inner in re.findall(r"\$\(([^()]*)\)", text) + re.findall(r"`([^`]*)`", text):
        why = scan(inner, depth + 1)
        if why:
            return why
    try:
        toks = tokens(text)
    except ValueError:  # unbalanced quotes, usually a heredoc body
        toks = re.findall(r"[;&|()<>]+|[^\s;&|()<>'\"]+", text.replace("\n", " ; "))
    segment, segments = [], []
    for t in toks + [";"]:
        if SEPARATOR.match(t):
            segments.append(segment)
            segment = []
        else:
            segment.append(t)
    nested = any(base(t) in SHELLS for t in toks)
    for seg in segments:
        for i, t in enumerate(seg):
            name = base(t)
            why = None
            if name == "git":
                why = check_git(seg[i + 1:], depth)
            elif name == "gh":
                why = check_gh(seg[i + 1:])
            elif name == "aws":
                why = check_aws(seg[i + 1:])
            elif name in REMOTE:
                why = f"{name} (runs on or copies to another machine)"
            elif name == "rsync":
                why = check_rsync(seg[i + 1:])
            elif re.match(r"^git-[a-z-]+$", name):
                why = check_git([name[4:]] + seg[i + 1:], depth)
            elif nested and re.search(r"\s", t):
                why = scan(t, depth + 1)
            if not why and depth < 3:
                body = script_text(seg, i)
                if body:
                    inner = scan(body, depth + 1)
                    why = f"{inner} (inside a script it runs)" if inner else None
            if why:
                return why
    return None


def decide(decision, reason):
    print(json.dumps({"hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": decision,
        "permissionDecisionReason": reason}}))


if __name__ == "__main__":
    try:
        why = scan(json.load(sys.stdin).get("tool_input", {}).get("command") or "")
        if why and why.startswith(NO_WORKTREES):
            decide("deny", "Project rule (AGENTS.md): no git worktrees. Work in the normal checkout and "
                           "switch branches there.")
        elif why:
            decide("ask", "Project rule (.claude/settings.json): approve before changes to git history, "
                          f"GitHub, AWS or a remote machine. Found: {why}")
    except Exception as e:
        decide("ask", f"The project permission hook failed ({type(e).__name__}), so please check this command yourself")
