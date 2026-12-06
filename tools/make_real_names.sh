#!/usr/bin/env bash
# Makes the list tools/check_real_names.py looks for: every driver and member
# name, MoMo name, phone number, plate and FT Id in the live database.
#
#   tools/make_real_names.sh
#
# Reads the live project read-only (npx supabase db query --remote --read-only;
# needs `supabase link`). Writes .git/info/real-names, which is inside .git and
# so never committed. Prints only counts. Keeps any `allow` lines you added.
# Run it again now and then, so new drivers are covered.
set -euo pipefail

root=$(git rev-parse --show-toplevel)
cd "$root"
out=$(git rev-parse --git-path info/real-names)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/q.sql" <<'SQL'
select 'word' as kind, name as value from public.drivers
union select 'word', unnest(momo_usernames) from public.drivers
union select 'phone', phone from public.drivers
union select 'word', name from public.members
union select 'phone', momo_number from public.members
union select 'word', driver_name from public.vehicles
union select 'word', unnest(momo_usernames) from public.vehicles
union select 'phone', phone from public.vehicles
union select 'plate', plate from public.vehicles
union select 'word', sender_name from public.payments
union select 'phone', sender_phone from public.payments
union select 'digits', tx_id from public.payments
SQL

npx --yes supabase@3.0.0 db query --remote --read-only -o json -f "$tmp/q.sql" > "$tmp/rows.json" 2> "$tmp/err" \
  || { cat "$tmp/err" >&2; exit 1; }

py=python
"$py" -c "" 2>/dev/null || py=python3
"$py" - "$tmp/rows.json" "$out" <<'PY'
import json, re, sys, os
rows = json.load(open(sys.argv[1], encoding="utf-8"))["rows"]
out = sys.argv[2]
allow = []
if os.path.exists(out):
    allow = [l.rstrip("\n") for l in open(out, encoding="utf-8") if l.startswith("allow\t")]
entries = set()
# Masks and words in SMS names that aren't anyone's name.
skip = {"xxx", "xx", "mr", "mrs", "ms", "the", "and"}
for r in rows:
    kind, value = r["kind"], (r["value"] or "").strip()
    if not value:
        continue
    if kind == "word":
        ws = [w.lower() for w in re.findall(r"[A-Za-z][A-Za-z'-]+", value) if w.lower() not in skip]
        for w in ws:
            if len(w) >= 3:
                entries.add(("word", w))
        if len(ws) >= 2:
            entries.add(("full", " ".join(ws)))
    elif kind == "plate":
        entries.add(("plate", re.sub(r"[\s-]", "", value.upper())))
    elif kind == "phone":
        d = re.sub(r"\D", "", value)
        if len(d) >= 9:
            entries.add(("phone", d[-9:]))
    elif kind == "digits":  # FT Ids, whole
        d = re.sub(r"\D", "", value)
        if len(d) >= 6:
            entries.add(("digits", d))
with open(out, "w", encoding="utf-8", newline="\n") as f:
    f.write("# Real data to keep out of the repo. Made by tools/make_real_names.sh. Never commit or share.\n")
    for k, v in sorted(entries):
        f.write("%s\t%s\n" % (k, v))
    for l in allow:
        f.write(l + "\n")
counts = {}
for k, _ in entries:
    counts[k] = counts.get(k, 0) + 1
print("wrote %s: %s, %d allow" % (out, ", ".join("%d %s" % (n, k) for k, n in sorted(counts.items())), len(allow)))
PY
