#!/usr/bin/env bash
# Checks the live website's response headers after a deploy.
#
#   tools/check_live_site.sh https://<site>.netlify.app <project-ref>.supabase.co
#
# Fails if the strict CSP (with only that Supabase address), HSTS, nosniff,
# no-referrer, Permissions-Policy, COOP, noindex or no-cache on index.html and
# flutter_bootstrap.js is missing, or if the app's files don't load.
set -euo pipefail

site=${1:?site address, e.g. https://example.netlify.app}
host=${2:?Supabase host, e.g. abcd.supabase.co}
site=${site%/}
fail() { echo "check_live_site: $*" >&2; exit 1; }
headers() { curl -fsS -o /dev/null -D - "$1" | tr -d '\r'; }
has() { grep -qi -- "$2" <<< "$1" || fail "$3"; }

root=$(headers "$site/") || fail "$site/ doesn't load"
csp=$(grep -i '^content-security-policy:' <<< "$root" || true)
[ -n "$csp" ] || fail "no Content-Security-Policy on $site/"
for part in "default-src 'none'" "script-src 'self' 'wasm-unsafe-eval';" "connect-src 'self' https://$host wss://$host;" \
            "frame-ancestors 'none'" "object-src 'none'" "base-uri 'self'"; do
  grep -qF -- "$part" <<< "$csp" || fail "the live CSP lacks: $part"
done
has "$root" '^strict-transport-security: max-age=' "no HSTS"
has "$root" '^x-content-type-options: nosniff' "no nosniff"
has "$root" '^referrer-policy: no-referrer' "no Referrer-Policy: no-referrer"
has "$root" '^permissions-policy: camera=()' "no Permissions-Policy"
has "$root" '^cross-origin-opener-policy: same-origin' "no COOP"
has "$root" '^x-robots-tag: noindex' "no X-Robots-Tag: noindex"
has "$root" '^cache-control: no-cache' "/ isn't no-cache"
has "$(headers "$site/index.html")" '^cache-control: no-cache' "index.html isn't no-cache"
has "$(headers "$site/flutter_bootstrap.js")" '^cache-control: no-cache' "flutter_bootstrap.js isn't no-cache"

for f in main.dart.js canvaskit/canvaskit.wasm assets/fonts/Roboto-Regular.ttf assets/FontManifest.json; do
  headers "$site/$f" > /dev/null || fail "$f doesn't load"
done
has "$(headers "$site/canvaskit/canvaskit.wasm")" '^content-type: application/wasm' "canvaskit.wasm isn't served as application/wasm"
if curl -fsS "$site/flutter_service_worker.js" 2>/dev/null | grep -q .; then fail "a service worker is being served"; fi

echo "check_live_site: ok ($site)"
echo "$csp"
