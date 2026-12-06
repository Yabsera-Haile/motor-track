#!/usr/bin/env python3
"""Stops real people's data from getting into the repo.

The repo is public. Driver and member names, MoMo names, phone numbers, plates
and FT Ids must never be in a file, a code comment, a test, a commit message or
a PR text. This script looks for them.

The list of what to look for is real data itself, so it is never committed: it
lives in .git/info/real-names (inside .git, so git can't pick it up) and is made
by tools/make_real_names.sh from the live database.

    check_real_names.py --staged          lines added in the staged changes, and new file names
    check_real_names.py --message FILE    a commit message
    check_real_names.py --range A..B      messages and added lines of the commits in a range
                                          (any `git rev-list` arguments)
    check_real_names.py --tree            every tracked file as it is now
    check_real_names.py --text            text on stdin (a PR title or body)

Exit 0 = nothing found, 1 = found something (each hit is printed), 2 = no list.
The hooks in .githooks run the first three (git config core.hooksPath .githooks).

List format, one entry per line, a kind, a tab, a value:
    word   NAME      a name or part of one; matched as a whole word, any case
    full   JEAN PAUL X  a whole name; matched even when one of its words is allowed
    plate  RN123A    a plate; matched with or without spaces or dashes
    phone  788123456 a phone number's last 9 digits; also matched as 0788…, 250788…, +250 788…
    digits 1234567890 an FT Id
    allow  NAME      a word not to report on its own (a common first name the made-up test
                     data also uses); a real person's full name is still reported
"""
import os
import re
import subprocess
import sys


def git(*args, input=None):
    return subprocess.run(
        ["git", *args], input=input, capture_output=True, check=True
    ).stdout.decode("utf-8", "replace")


def list_path():
    env = os.environ.get("MOTOR_TRACK_REAL_NAMES")
    if env:
        return env
    return git("rev-parse", "--git-path", "info/real-names").strip()


def load_patterns(path):
    words, fulls, plates, phones, digits, allow = set(), set(), set(), set(), set(), set()
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.rstrip("\n")
            if not line or line.startswith("#") or "\t" not in line:
                continue
            kind, value = line.split("\t", 1)
            value = value.strip()
            if kind == "word" and len(value) >= 3:
                words.add(value.lower())
            elif kind == "full" and " " in value:
                fulls.add(value.lower())
            elif kind == "plate" and len(value) >= 4:
                plates.add(re.sub(r"[\s-]", "", value.upper()))
            elif kind == "phone" and len(value) == 9:
                phones.add(value)
            elif kind == "digits" and len(value) >= 6:
                digits.add(value)
            elif kind == "allow":
                allow.add(value.lower())
    words -= allow
    pats = []
    if words:
        alt = "|".join(re.escape(w) for w in sorted(words, key=len, reverse=True))
        pats.append(("name", re.compile(r"(?<![A-Za-z])(?:%s)(?![A-Za-z])" % alt, re.I)))
    for f in sorted(fulls):
        body = r"\s+".join(re.escape(w) for w in f.split())
        pats.append(("name", re.compile(r"(?<![A-Za-z])%s(?![A-Za-z])" % body, re.I)))
    for p in sorted(plates):
        body = r"[\s-]?".join(re.escape(c) for c in p)
        pats.append(("plate", re.compile(r"(?<![A-Za-z0-9])%s(?![A-Za-z0-9])" % body, re.I)))
    for d in sorted(phones):
        body = r"[\s-]?".join(d)  # 788 123 456 or 788-123-456
        pats.append(("phone", re.compile(r"(?<!\d)(?:\+?250[\s-]?|0)?%s(?!\d)" % body)))
    for d in sorted(digits):
        pats.append(("number", re.compile(r"(?<!\d)%s(?!\d)" % d)))
    return pats


def scan(pats, where, text, hits, first=1):
    """Report each match as where:line, counting lines from `first`."""
    for n, line in enumerate(text.splitlines(), first):
        for kind, pat in pats:
            for m in pat.finditer(line):
                hits.append("%s:%d: %s '%s'" % (where, n, kind, m.group(0)))


def added_lines(diff, label, pats, hits):
    """Scan the + lines of a -U0 diff, labelled path:line in the new file."""
    path, line_no = None, 0
    for raw in diff.splitlines():
        if raw.startswith("+++ "):
            path = raw[6:] if raw.startswith("+++ b/") else None
            if path:
                scan(pats, "%s(file name)" % label, path, hits)
        elif raw.startswith("@@"):
            m = re.search(r"\+(\d+)", raw)
            line_no = int(m.group(1)) if m else 0
        elif raw.startswith("+") and path:
            scan(pats, label + path, raw[1:], hits, first=line_no)
            line_no += 1


def main(argv):
    if len(argv) < 2 or argv[1] not in ("--staged", "--message", "--range", "--tree", "--text"):
        print(__doc__, file=sys.stderr)
        return 2
    path = list_path()
    if not os.path.exists(path):
        print(
            "check_real_names: no list at %s\n"
            "  Make it with tools/make_real_names.sh (needs the live database).\n"
            "  No access to the live data? Create the file empty to turn the check off on this clone."
            % path,
            file=sys.stderr,
        )
        return 2
    pats = load_patterns(path)
    if not pats:
        return 0
    hits = []
    mode = argv[1]
    if mode == "--staged":
        added_lines(git("diff", "--cached", "-U0", "--no-color", "--no-ext-diff", "--text"), "", pats, hits)
    elif mode == "--message":
        with open(argv[2], encoding="utf-8", errors="replace") as f:
            msg = "\n".join(l for l in f.read().splitlines() if not l.startswith("#"))
        scan(pats, "commit message", msg, hits)
    elif mode == "--range":
        for sha in git("rev-list", *argv[2:]).split():
            short = sha[:7]
            scan(pats, "%s message" % short, git("log", "-1", "--format=%B", sha), hits)
            added_lines(
                git("show", "-U0", "--no-color", "--no-ext-diff", "--text", "--format=", "-m", "--first-parent", sha),
                "%s " % short, pats, hits,
            )
    elif mode == "--tree":
        for f in git("ls-files", "-z").split("\0"):
            if not f:
                continue
            scan(pats, "(file name)", f, hits)
            try:
                with open(f, "rb") as fh:
                    data = fh.read()
            except OSError:
                continue
            if b"\0" in data[:8000]:
                continue  # binary
            scan(pats, f, data.decode("utf-8", "replace"), hits)
    elif mode == "--text":
        scan(pats, "text", sys.stdin.read(), hits)
    if hits:
        print("Real data found (the repo is public; use made-up names, numbers and plates):", file=sys.stderr)
        for h in hits:
            print("  " + h, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv))
    except subprocess.CalledProcessError as e:
        print("check_real_names: `%s` failed: %s" % (" ".join(e.cmd), e.stderr.decode("utf-8", "replace").strip()), file=sys.stderr)
        sys.exit(2)
