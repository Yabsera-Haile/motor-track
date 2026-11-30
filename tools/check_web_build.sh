#!/usr/bin/env bash
# Checks a website build (app/build/web by default). Fails if it holds Reader
# or push code, loads anything from another site, tracks anyone, or carries a
# secret. CI runs it on every pull request that touches app/; tools/build_web.sh
# runs it after every build.
#
#   tools/check_web_build.sh [build dir] [the Supabase host the build talks to]
set -euo pipefail

dir=${1:-app/build/web}
supabase_host=${2:-}
fail() { echo "check_web_build: $*" >&2; exit 1; }

js=$dir/main.dart.js
boot=$dir/flutter_bootstrap.js
[ -f "$js" ] || fail "$js is missing: build the website first (tools/build_web.sh)"

# 1. No Reader and no push code: their channel names and database calls are
#    strings, so they survive minification.
for marker in motor_track/reader motor_track/push reader_ingest reader_sync enable_reader disable_reader \
              register_push send_test_push ingest_momo_payment ingest_reviewed_payment leave_this_phone \
              join_team fcm_token; do
  if grep -q -F "$marker" "$js"; then fail "the website contains Reader, push or phone-only code ($marker)"; fi
done

# 2. Everything from this site: CanvasKit, fonts, no service worker.
grep -q -F '"useLocalCanvasKit":true' "$boot" || fail "CanvasKit would come from a CDN (build with --no-web-resources-cdn)"
[ -f "$dir/canvaskit/canvaskit.wasm" ] || fail "canvaskit/canvaskit.wasm is not in the build"
grep -q -F 'fontFallbackBaseUrl: "assets/fonts/fallback/"' "$boot" \
  || fail "fallback fonts would come from Google Fonts (see app/web/flutter_bootstrap.js)"
for f in Roboto-Regular.ttf Roboto-Medium.ttf Roboto-Bold.ttf MaterialIcons-Regular.otf; do
  [ -f "$dir/assets/fonts/$f" ] || fail "the bundled font $f is missing"
done
if [ -s "$dir/flutter_service_worker.js" ]; then fail "a service worker was built (use --pwa-strategy=none)"; fi
if grep -qiE '<script[^>]+src="(https?:)?//' "$dir/index.html"; then fail "index.html loads a script from another site"; fi
if grep -qiE '<link[^>]+href="(https?:)?//' "$dir/index.html"; then fail "index.html loads a stylesheet or font from another site"; fi

# 3. No other site in the code. Allowed: Flutter's links to its docs, and its
#    built-in CDN defaults that the checks above switch off.
allowed='^(docs\.flutter\.dev|api\.flutter\.dev|flutter\.dev|pub\.dev|github\.com|fonts\.gstatic\.com|www\.gstatic\.com)$'
while read -r host; do
  [ -z "$host" ] && continue
  [[ "$host" =~ $allowed ]] && continue
  [ -n "$supabase_host" ] && [ "$host" = "$supabase_host" ] && continue
  fail "unexpected site in the build: $host"
done < <(grep -ohE 'https?://[a-zA-Z0-9.-]+' "$js" "$boot" "$dir/flutter.js" "$dir/index.html" | sed -E 's#^https?://##' | sort -u)

# 4. No analytics or tracking, no secrets.
if grep -qiE 'googletagmanager|google-analytics|gtag\(|sentry|segment\.io|mixpanel|hotjar|posthog|plausible|firebase' "$js"; then
  fail "the build contains analytics or tracking code"
fi
if grep -qE 'sb_secret_|service_role' "$js"; then fail "the build contains a secret key"; fi

# 5. The Netlify headers: the strict CSP with only our Supabase address, and the rest.
h=$dir/_headers
[ -f "$h" ] || fail "_headers is missing (app/web/_headers)"
if grep -q '__SUPABASE_' "$h"; then fail "_headers still has a placeholder (build with tools/build_web.sh)"; fi
csp=$(grep -m1 'Content-Security-Policy:' "$h" || true)
[ -n "$csp" ] || fail "_headers has no Content-Security-Policy"
for part in "default-src 'none'" "script-src 'self' 'wasm-unsafe-eval';" "frame-ancestors 'none'" "object-src 'none'" "base-uri 'self'"; do
  [[ "$csp" == *"$part"* ]] || fail "the CSP lacks: $part"
done
inline_scripts="script-src[^;]*'unsafe-inline'"
if [[ "$csp" == *"'unsafe-eval'"* ]] || [[ "$csp" =~ $inline_scripts ]]; then
  fail "the CSP allows inline scripts or eval"
fi
if [ -n "$supabase_host" ]; then
  [[ "$csp" == *"connect-src 'self' https://$supabase_host wss://$supabase_host;"* ]]     || fail "the CSP's connect-src isn't exactly this site and https/wss://$supabase_host"
fi
for header in 'Strict-Transport-Security: max-age=' 'X-Content-Type-Options: nosniff' 'Referrer-Policy: no-referrer'               'Permissions-Policy:' 'Cross-Origin-Opener-Policy: same-origin' 'X-Robots-Tag: noindex'; do
  grep -q -F "$header" "$h" || fail "_headers lacks $header"
done
for path in /index.html /flutter_bootstrap.js; do
  awk -v p="$path" '$0 == p {f=1; next} /^[^ ]/ {f=0} f && /Cache-Control: no-cache/ {ok=1} END {exit !ok}' "$h"     || fail "_headers doesn't set no-cache on $path"
done

echo "check_web_build: ok ($dir)"
