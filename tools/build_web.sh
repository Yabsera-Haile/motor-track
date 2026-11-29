#!/usr/bin/env bash
# Builds the managers' website into app/build/web, the only way it should be built.
#
#   tools/build_web.sh [env file]     default: app/env/web.json
#
# The env file holds exactly SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY (the
# publishable key is meant to be public; nothing else goes into the build).
# The website is lib/main_web.dart (managers only), with everything served
# from its own site: CanvasKit (--no-web-resources-cdn), bundled fonts, and no
# service worker (--pwa-strategy=none). tools/check_web_build.sh checks the result.
set -euo pipefail

die() { echo "build_web: $*" >&2; exit 1; }

root=$(git rev-parse --show-toplevel)
cd "$root"
env_file=${1:-app/env/web.json}
[ -f "$env_file" ] || die "$env_file is missing (copy app/env/example.json and fill in the URL and the publishable key)"
env_abs=$(cd "$(dirname "$env_file")" && pwd)/$(basename "$env_file")

# Only the URL and the publishable key, and never a secret key.
keys=$(python3 -c 'import json,sys; print(",".join(sorted(json.load(open(sys.argv[1])))))' "$env_abs" 2>/dev/null \
  || python -c 'import json,sys; print(",".join(sorted(json.load(open(sys.argv[1])))))' "$env_abs")
[ "$keys" = "SUPABASE_PUBLISHABLE_KEY,SUPABASE_URL" ] || die "$env_file must hold exactly SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY (it has: $keys)"
if grep -qE 'sb_secret_|service_role' "$env_abs"; then die "$env_file holds a secret key; use the publishable key"; fi
host=$(sed -nE 's#.*"SUPABASE_URL" *: *"https?://([^/"]+).*#\1#p' "$env_abs")

(cd app && flutter build web -t lib/main_web.dart --release --no-web-resources-cdn --pwa-strategy=none \
  --dart-define-from-file="$env_abs")

# The Netlify headers (app/web/_headers): our Supabase address in the CSP.
headers=app/build/web/_headers
[ -f "$headers" ] || die "the build has no _headers (app/web/_headers)"
sed -i.bak -e "s#__SUPABASE_ORIGIN__#https://$host#g" -e "s#__SUPABASE_WSS__#wss://$host#g" "$headers"
rm -f "$headers.bak"

tools/check_web_build.sh app/build/web "$host"
