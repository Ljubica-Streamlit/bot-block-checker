#!/bin/bash
# Bot Block Checker v3.5 — CDN & Server-Level Bot Detection
# Usage: ./bot-block-checker.sh https://www.example.com/
#
# Tests whether a site blocks search engine crawlers and AI bots at the
# CDN / server level by requesting the same URL with one User-Agent string
# per bot and comparing each response to a real Chrome request.
#
# A bot only gets a row if its operator publishes a User-Agent string.
# robots.txt control tokens (Google-Extended, Applebot-Extended,
# Googlebot-News) never issue an HTTP request, so sending them as a
# User-Agent would test nothing — they live in ROBOTS_ONLY and are
# checked in stage 1 instead.
#
# Run with --cache-bust to append a unique query string to every request.
# CDNs serve cached pages without consulting blocking rules, so a block
# enforced at the origin is invisible in a normal run. The CACHE column
# shows which responses came from cache and therefore tested nothing.
#
# Compatible with bash 3.2+ (macOS system bash) and Linux. No associative
# arrays, no GNU-only flags.

usage() {
  echo "Usage: $0 [--cache-bust] <URL>"
  echo ""
  echo "  --cache-bust   Append a unique query string to every request so each"
  echo "                 one is a cache MISS and reaches the origin. CDNs serve"
  echo "                 cached pages without consulting blocking rules, so an"
  echo "                 origin-level block is invisible in a normal run."
  echo "                 Slows the run (10s between requests) because cache-"
  echo "                 busted requests hit the origin and trip rate limits."
  echo ""
  echo "  Env: BBC_DELAY, BBC_COOLDOWN, BBC_CHROME_UA"
  exit 1
}

CACHE_BUST=0
URL=""
while [ $# -gt 0 ]; do
  case "$1" in
    --cache-bust) CACHE_BUST=1 ;;
    -h|--help)    usage ;;
    -*)           echo "Unknown option: $1" >&2; usage ;;
    *)            [ -n "$URL" ] && { echo "Unexpected argument: $1" >&2; usage; }
                  URL="$1" ;;
  esac
  shift
done
[ -n "$URL" ] || usage

# Cache-busted requests reach the origin every time, which is exactly the
# traffic pattern rate limiters punish. Space them out or the run measures
# the test rather than the site.
if [ "$CACHE_BUST" = "1" ]; then
  DELAY="${BBC_DELAY:-10}"
else
  DELAY="${BBC_DELAY:-1}"
fi

# Unique per run, so re-testing within the CDN's TTL can't reuse a key.
CB_RUN="$(date +%s)$$"

# $1 = url, $2 = a token unique within this run.
bust_url() {
  [ "$CACHE_BUST" = "1" ] || { printf '%s' "$1"; return; }
  case "$1" in
    *\?*) printf '%s&_cb=%s-%s' "$1" "$CB_RUN" "$2" ;;
    *)     printf '%s?_cb=%s-%s' "$1" "$CB_RUN" "$2" ;;
  esac
}

TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT

# Browser-realistic request headers. Sent with every request (bot and Chrome
# alike) so the ONLY variable between requests is the User-Agent string.
ACCEPT_HDR="text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8"
ACCEPT_LANG="en-US,en;q=0.9"

# With -L, curl writes EVERY redirect hop's headers into the header file.
# Attributing a hop's headers to the page that was finally served is wrong,
# so anything reading response headers goes through this.
final_headers() {
  tr -d '\r' < "$1" | awk '/^HTTP\//{buf=""} {buf = buf $0 "\n"} END{printf "%s", buf}'
}

# Did this response come from cache, or from the origin? A cached response
# is handed over without consulting blocking rules, so a row that says HIT
# has not tested whether the origin would have refused it.
#
# Sites often run two caching layers that answer independently: a CDN at the
# edge and the host's own page cache behind it. Cloudflare can report DYNAMIC
# (passed through) while WP Engine still serves from its own cache, so
# reporting only one layer would call that row an origin test when it wasn't.
# Both are shown as edge/origin when both are present.
_cache_norm() {
  case "$1" in
    *HIT*)     printf '%s' "HIT" ;;
    *MISS*)    printf '%s' "MISS" ;;
    *DYNAMIC*) printf '%s' "DYN" ;;
    *BYPASS*)  printf '%s' "BYP" ;;
    *EXPIRED*) printf '%s' "EXP" ;;
    *REVALID*) printf '%s' "REV" ;;
    *STALE*)   printf '%s' "STL" ;;
    "")        printf '%s' "" ;;
    *)         printf '%s' "?" ;;
  esac
}

# RFC 9211 Cache-Status, the standardised header. Netlify, Fastly and others
# use it instead of a vendor-specific one. Value looks like:
#   "Netlify Edge"; fwd=miss; fwd-status=200; stored
#   "CDN"; hit; ttl=120
# Whitespace has already been stripped and the value uppercased.
_cache_norm_rfc() {
  case "$1" in
    "")                             printf '%s' "" ;;
    *";HIT"*)                       printf '%s' "HIT" ;;
    *"FWD=MISS"*|*"FWD=URI-MISS"*)  printf '%s' "MISS" ;;
    *"FWD=STALE"*)                  printf '%s' "STL" ;;
    *"FWD=BYPASS"*|*"FWD=REQUEST"*) printf '%s' "BYP" ;;
    *)                              printf '%s' "?" ;;
  esac
}

_hdr_value() {   # $1 = header file, $2 = ERE alternation of header names
  final_headers "$1" | grep -iE "^($2):" | head -1 | cut -d: -f2- | tr -d ' ' | tr 'a-z' 'A-Z'
}

cache_status() {
  [ -f "$1" ] || { printf '%s' "-"; return; }
  EDGE=$(_cache_norm "$(_hdr_value "$1" "cf-cache-status|x-vercel-cache|x-nc|cdn-cache|x-akamai-cache-status|fastly-cache")")
  # Fall back to the standard header when no vendor-specific one is present.
  [ -z "$EDGE" ] && EDGE=$(_cache_norm_rfc "$(_hdr_value "$1" "cache-status")")
  ORIG=$(_cache_norm "$(_hdr_value "$1" "x-cache|x-cache-status|x-proxy-cache|x-drupal-cache|x-litespeed-cache")")
  if [ -n "$EDGE" ] && [ -n "$ORIG" ]; then
    printf '%s/%s' "$EDGE" "$ORIG"
  elif [ -n "$EDGE" ]; then
    printf '%s' "$EDGE"
  elif [ -n "$ORIG" ]; then
    printf '%s' "$ORIG"
  else
    AGE=$(final_headers "$1" | grep -i "^age:" | head -1 | cut -d: -f2- | tr -d ' ')
    case "$AGE" in
      ""|0)     printf '%s' "-" ;;
      *[!0-9]*) printf '%s' "-" ;;
      *)        printf '%s' "HIT" ;;
    esac
  fi
}

# Interstitials are small and announce themselves immediately — the message
# is in the <title> or the opening markup. A full article that merely
# mentions "captcha" somewhere in 98KB of HTML is not a block page, so both
# checks below require a small body AND a match near the top. Scanning whole
# documents produced false positives on every row of news and SEO sites,
# including the Chrome baseline, which then disabled all size comparisons.
CHALLENGE_MAX_BYTES=50000

is_challenge_page() {   # $1 = body file, $2 = size
  [ -f "$1" ] || return 1
  [ "$2" -lt "$CHALLENGE_MAX_BYTES" ] || return 1
  head -c 4096 "$1" 2>/dev/null \
    | grep -qiE "just a moment|cf-challenge|cf-turnstile|attention required|checking your browser|enable javascript and cookies"
}

is_denied_page() {      # $1 = body file, $2 = size
  [ -f "$1" ] || return 1
  [ "$2" -lt "$CHALLENGE_MAX_BYTES" ] || return 1
  head -c 4096 "$1" 2>/dev/null \
    | grep -qiE "access denied|bot detected|verify you are human|are you a robot|unusual traffic from|request unsuccessful|solve the captcha|complete the captcha"
}

# Some sites answer AI crawlers with a different FORMAT rather than blocking
# them — clean Markdown instead of a JavaScript-heavy HTML page, for example.
# That shows up as a huge size difference and would otherwise be reported as
# cloaking. Comparing the declared media type tells the two apart. It says
# what was served, not whether it is acceptable: a Markdown stub is still a
# stub, so the flag reports the observation and leaves the judgement open.
content_type() {
  [ -f "$1" ] || { printf '%s' ""; return; }
  final_headers "$1" | grep -i "^content-type:" | head -1 \
    | cut -d: -f2- | cut -d';' -f1 | tr -d ' \r' | tr 'A-Z' 'a-z'
}

# Chrome baseline. Held constant so local-vs-cloud runs differ only by IP.
# Chrome freezes the minor version at 0.0.0 — bumping = editing one number.
# Last updated: 2026-09 (Chrome 152). Override with BBC_CHROME_UA=...
CHROME_UA="${BBC_CHROME_UA:-Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/152.0.0.0 Safari/537.36}"

# robots.txt control tokens. These never issue an HTTP request and never
# appear in access logs, so they are checked in stage 1 and never sent as
# a User-Agent. They still control real crawler behaviour.
ROBOTS_ONLY=(
"Google-Extended|controls Gemini / Vertex AI training"
"Applebot-Extended|controls Apple Intelligence training"
"Googlebot-News|crawls using standard Googlebot UA strings"
)

# Bots requested in stage 3. Strings verified against operator docs
# 2026-09; Google's Chrome/W.X.Y.Z placeholder substituted with 152.
BOTS=(
# ── Control ──────────────────────────────────────────────────────────
"Chrome Desktop|$CHROME_UA"

# ── Search engines ───────────────────────────────────────────────────
"Googlebot Desktop|Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko; compatible; Googlebot/2.1; +http://www.google.com/bot.html) Chrome/152.0.0.0 Safari/537.36"
"Googlebot Mobile|Mozilla/5.0 (Linux; Android 6.0.1; Nexus 5X Build/MMB29P) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/152.0.0.0 Mobile Safari/537.36 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)"
"Googlebot-Image|Googlebot-Image/1.0"
"Googlebot-Video|Googlebot-Video/1.0"
"Google-InspectionTool|Mozilla/5.0 (compatible; Google-InspectionTool/1.0)"
"GoogleOther|Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko; compatible; GoogleOther) Chrome/152.0.0.0 Safari/537.36"
"GoogleOther-Image|GoogleOther-Image/1.0"
"Bingbot|Mozilla/5.0 (compatible; bingbot/2.0; +http://www.bing.com/bingbot.htm)"
"Applebot|Mozilla/5.0 (Macintosh; Intel Mac OS X 10_10_1) AppleWebKit/600.2.5 (KHTML, like Gecko) Version/8.0.2 Safari/600.2.5 (Applebot/0.1; +http://www.apple.com/go/applebot)"
"DuckAssistBot|DuckAssistBot/1.1 (https://duckduckgo.com/duckassistbot)"

# ── Google AI & agents ───────────────────────────────────────────────
"Google-CloudVertexBot|Google-CloudVertexBot"
"Google-Agent|Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko; compatible; Google-Agent; +https://developers.google.com/crawling/docs/crawlers-fetchers/google-agent) Chrome/152.0.0.0 Safari/537.36"
"Google-GeminiNotebook|Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/137.0.0.0 Safari/537.36 (compatible; Google-GeminiNotebook; +https://developers.google.com/crawling/docs/crawlers-fetchers/google-gemininotebook)"

# ── OpenAI ───────────────────────────────────────────────────────────
"GPTBot|Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko); compatible; GPTBot/1.4; +https://openai.com/gptbot"
"OAI-SearchBot|Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36; compatible; OAI-SearchBot/1.4; +https://openai.com/searchbot"
"ChatGPT-User|Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko); compatible; ChatGPT-User/1.0; +https://openai.com/bot"
"OAI-AdsBot|Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko); compatible; OAI-AdsBot/1.0; +https://openai.com/adsbot"

# ── Anthropic ────────────────────────────────────────────────────────
"ClaudeBot|Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko; compatible; ClaudeBot/1.0; +claudebot@anthropic.com)"
"Claude-User|Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko; compatible; Claude-User/1.0; +claudebot@anthropic.com)"
"Claude-SearchBot|Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko; compatible; Claude-SearchBot/1.0; +claudebot@anthropic.com)"

# ── Perplexity ───────────────────────────────────────────────────────
"PerplexityBot|Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko; compatible; PerplexityBot/1.0; +https://perplexity.ai/perplexitybot)"
"Perplexity-User|Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko; compatible; Perplexity-User/1.0; +https://perplexity.ai/perplexity-user)"

# ── Mistral ──────────────────────────────────────────────────────────
"MistralAI-Training|Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko; compatible; MistralAI-Training/1.0; +https://docs.mistral.ai/robots)"
"MistralAI-Index|Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko; compatible; MistralAI-Index/1.0; +https://docs.mistral.ai/robots)"
"MistralAI-User|Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko; compatible; MistralAI-User/1.0; +https://docs.mistral.ai/robots)"

# ── Meta ─────────────────────────────────────────────────────────────
"meta-externalagent|meta-externalagent/1.1 (+https://developers.facebook.com/docs/sharing/webmasters/crawler)"
"meta-externalfetcher|meta-externalfetcher/1.1 (+https://developers.facebook.com/docs/sharing/webmasters/crawler)"
"meta-webindexer|meta-webindexer/1.1 (+https://developers.facebook.com/docs/sharing/webmasters/crawler)"
"meta-externalads|meta-externalads/1.1 (+https://developers.facebook.com/docs/sharing/webmasters/crawler)"
"facebookexternalhit|facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)"

# ── Other AI crawlers ────────────────────────────────────────────────
"Amazonbot|Mozilla/5.0 (Macintosh; Intel Mac OS X 10_10_1) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/44.0.2403.157 Safari/537.36 Amazonbot/0.1 (Amazonbot; +https://developer.amazon.com/support/amazonbot)"
"CCBot|CCBot/2.0 (https://commoncrawl.org/faq/)"
"YouBot|Mozilla/5.0 (compatible; YouBot/1.0; +https://about.you.com/youbot)"
"Diffbot|Mozilla/5.0 (compatible; Diffbot/1.0; +https://diffbot.com)"
"ImagesiftBot|Mozilla/5.0 (compatible; ImagesiftBot; +imagesift.com)"
# No vendor documentation exists for the two below; strings are
# empirically attested from server logs rather than published.
"Bytespider|Mozilla/5.0 (Linux; Android 5.0) AppleWebKit/537.36 (KHTML, like Gecko; compatible; Bytespider; spider-feedback@bytedance.com) Chrome/84.0.0.0 Mobile Safari/537.36"
"cohere-training-data-crawler|cohere-training-data-crawler (+crawler@cohere.ai)"
)

BOT_COUNT=${#BOTS[@]}

echo ""
echo "════════════════════════════════════════════════════════════════"
echo "  Bot Block Checker v3.5 — $BOT_COUNT bots + ${#ROBOTS_ONLY[@]} robots.txt tokens"
echo "  Target: $URL"
if [ "$CACHE_BUST" = "1" ]; then
  echo "  Mode:   CACHE-BUST — unique query string per request, ${DELAY}s apart"
else
  echo "  Mode:   normal (as-served, cache included), ${DELAY}s apart"
fi
echo "  Date:   $(date '+%Y-%m-%d %H:%M:%S %Z')"
MYIP=$(curl -s --max-time 8 ifconfig.me 2>/dev/null)
case "$MYIP" in
  *[!0-9.:abcdefABCDEF]* | "") MYIP="unknown (no outbound IP lookup)" ;;
esac
echo "  IP:     $MYIP"
echo "════════════════════════════════════════════════════════════════"
echo ""

DOMAIN=$(echo "$URL" | sed 's|^\(https\?://[^/]*\).*|\1|')

# ─────────────────────────────────────────────────────────────────────
# Built from the arrays above so the stage 1 pattern can never drift out
# of sync with the bots actually tested.
ROBOTS_PATTERN=$(
  { for E in "${BOTS[@]}";        do echo "${E%%|*}"; done
    for E in "${ROBOTS_ONLY[@]}"; do echo "${E%%|*}"; done
  } | grep -v '^Chrome Desktop$' \
    | sed -E 's/ (Desktop|Mobile)$//' \
    | sort -u | paste -sd'|' -
)

echo "[1/5] Checking robots.txt..."
echo ""

ROBOTS_RESULT=$(curl -sL -o "$TMPDIR/robots.txt" -w "%{http_code} %{url_effective}" \
  --max-time 10 -A "$CHROME_UA" "$DOMAIN/robots.txt")
ROBOTS_STATUS="${ROBOTS_RESULT%% *}"
ROBOTS_FINAL="${ROBOTS_RESULT##* }"

# A 200 is not enough. Sites routinely redirect /robots.txt to the
# homepage, which curl -L follows and reports as 200 — the body is then
# HTML, the rule grep finds nothing, and the run silently claims the site
# declares no AI policy. Verify we actually landed on a robots.txt.
ROBOTS_OK=0
ROBOTS_WHY=""
if [ "$ROBOTS_STATUS" = "200" ]; then
  case "$ROBOTS_FINAL" in
    */robots.txt|*/robots.txt\?*) ROBOTS_OK=1 ;;
    *) ROBOTS_WHY="redirected to $ROBOTS_FINAL" ;;
  esac
  if [ "$ROBOTS_OK" = "1" ] \
     && head -c 1024 "$TMPDIR/robots.txt" | grep -qiE "<!doctype html|<html[ >]"; then
    ROBOTS_OK=0
    ROBOTS_WHY="served an HTML page, not a robots.txt file"
  fi
fi

if [ "$ROBOTS_OK" = "1" ]; then
  echo "  robots.txt found (HTTP $ROBOTS_STATUS)"
  AI_RULES=$(grep -iE "$ROBOTS_PATTERN" "$TMPDIR/robots.txt")
  if [ -n "$AI_RULES" ]; then
    echo "  robots.txt rules naming a crawler we test:"
    echo "$AI_RULES" | while IFS= read -r line; do echo "    $line"; done
  else
    echo "  No robots.txt rules name any crawler we test"
  fi

  CTRL_OUT=""
  for E in "${ROBOTS_ONLY[@]}"; do
    CNAME="${E%%|*}"
    CDESC="${E#*|}"
    if grep -qiE "^[[:space:]]*user-agent:[[:space:]]*${CNAME}[[:space:]]*$" "$TMPDIR/robots.txt"; then
      CTRL_OUT="${CTRL_OUT}    ${CNAME} — ${CDESC}"$'\n'
    fi
  done
  if [ -n "$CTRL_OUT" ]; then
    echo ""
    echo "  Control tokens present (robots.txt only — never send a request):"
    printf "%s" "$CTRL_OUT"
  fi
elif [ "$ROBOTS_STATUS" = "200" ]; then
  echo "  ⚠️  NO USABLE robots.txt — HTTP 200, but it $ROBOTS_WHY."
  echo "      Crawlers treat this as a site with no robots.txt rules at all."
  echo "      Worth confirming by hand before you act on it:"
  echo "        curl -sIL $DOMAIN/robots.txt"
else
  echo "  robots.txt returned HTTP $ROBOTS_STATUS"
fi
echo ""

# ─────────────────────────────────────────────────────────────────────
echo "[2/5] Resolving redirects..."
echo ""

REDIR=$(curl -sL -o /dev/null -w "%{num_redirects} %{url_effective}" --max-time 15 \
  -A "$CHROME_UA" \
  -H "Accept: $ACCEPT_HDR" -H "Accept-Language: $ACCEPT_LANG" \
  "$URL" 2>/dev/null)
NUM_REDIRECTS="${REDIR%% *}"
FINAL_URL="${REDIR##* }"

if [ "$NUM_REDIRECTS" != "0" ] && [ -n "$NUM_REDIRECTS" ]; then
  echo "  ⚠️  $NUM_REDIRECTS redirect(s) followed"
  echo "      Final URL: $FINAL_URL"
  echo "      All tests below follow redirects (curl -L)."
else
  echo "  No redirects — testing $URL directly"
fi
echo ""

# ─────────────────────────────────────────────────────────────────────
echo "[3/5] Testing all bots (${DELAY}s delay between requests)..."
echo ""

BASELINE_SIZE=0
BASELINE_OK=0
RETRY_QUEUE=""
OK_HDRFILE=""
OK_HDRNAME=""
HIT_COUNT=0
ROW_COUNT=0
IDX=0

printf "  %-28s  %-6s  %9s  %-9s  %s\n" "BOT" "HTTP" "SIZE" "CACHE" "STATUS"
printf "  %-28s  %-6s  %9s  %-9s  %s\n" "────────────────────────────" "──────" "─────────" "─────────" "──────────────────────────────"

for ENTRY in "${BOTS[@]}"; do
  BOT_NAME="${ENTRY%%|*}"
  UA="${ENTRY#*|}"
  SAFENAME=$(echo "$BOT_NAME" | tr ' /' '_-')
  OUTFILE="$TMPDIR/${SAFENAME}.html"
  HDRFILE="${OUTFILE}.headers"

  IDX=$((IDX + 1))
  REQ_URL=$(bust_url "$URL" "$IDX")

  RESULT=$(curl -sL -D "$HDRFILE" -o "$OUTFILE" -w "%{http_code} %{size_download}" \
    -A "$UA" -H "Accept: $ACCEPT_HDR" -H "Accept-Language: $ACCEPT_LANG" \
    --max-time 15 "$REQ_URL" 2>/dev/null)
  CODE="${RESULT%% *}"
  SIZE="${RESULT##* }"
  CACHE=$(cache_status "$HDRFILE")
  CTYPE=$(content_type "$HDRFILE")
  # Stage 5 reads infrastructure headers from a real response. A block page
  # carries the edge's headers but not the origin's, so keep the first 2xx.
  if [ -z "$OK_HDRFILE" ] && echo "$CODE" | grep -qE "^2"; then
    OK_HDRFILE="$HDRFILE"
    OK_HDRNAME="$BOT_NAME"
  fi
  ROW_COUNT=$((ROW_COUNT + 1))
  case "$CACHE" in *HIT*) HIT_COUNT=$((HIT_COUNT + 1)) ;; esac
  case "$SIZE" in *[!0-9]*) SIZE=0 ;; esac

  FLAG=""
  if [ "$CODE" = "429" ]; then
    FLAG="⏳ 429 — queued for retest"
    RETRY_QUEUE="$RETRY_QUEUE|$BOT_NAME"
  elif [ "$CODE" = "403" ]; then
    FLAG="❌ BLOCKED (403 Forbidden)"
  elif [ "$CODE" = "000" ]; then
    FLAG="❌ CONNECTION FAILED (timeout/dropped)"
  elif echo "$CODE" | grep -qvE "^2"; then
    FLAG="❌ HTTP $CODE"
  elif is_challenge_page "$OUTFILE" "$SIZE"; then
    FLAG="⚠️  CF CHALLENGE PAGE"
  elif is_denied_page "$OUTFILE" "$SIZE"; then
    FLAG="⚠️  CAPTCHA / ACCESS DENIED"
  elif [ -f "$HDRFILE" ] && final_headers "$HDRFILE" | grep -qi "x-robots-tag.*noindex"; then
    FLAG="⚠️  X-ROBOTS-TAG: NOINDEX"
  elif [ "$SIZE" -lt 500 ]; then
    FLAG="⚠️  TINY BODY"
  elif [ -n "$CTYPE" ] && [ -n "$BASELINE_CTYPE" ] && [ "$CTYPE" != "$BASELINE_CTYPE" ]; then
    if [ "$BASELINE_OK" -eq 1 ] && [ "$BASELINE_SIZE" -gt 0 ]; then
      DIFF=$(( (SIZE - BASELINE_SIZE) * 100 / BASELINE_SIZE ))
      FLAG="📄 $CTYPE, not $BASELINE_CTYPE (${DIFF}%) — inspect"
    else
      FLAG="📄 $CTYPE, not $BASELINE_CTYPE — inspect"
    fi
  elif [ "$BOT_NAME" = "Chrome Desktop" ]; then
    FLAG="✅ OK (baseline)"
  elif [ "$BASELINE_OK" -eq 0 ]; then
    FLAG="✅ HTTP $CODE — no baseline to compare"
  elif [ "$SIZE" -eq "$BASELINE_SIZE" ]; then
    FLAG="✅ OK (same as Chrome)"
  else
    DIFF=$(( (SIZE - BASELINE_SIZE) * 100 / BASELINE_SIZE ))
    ABS=${DIFF#-}
    if [ "$ABS" -lt 10 ]; then
      FLAG="✅ OK (~same, ${DIFF}%)"
    elif [ "$ABS" -lt 50 ]; then
      FLAG="⚠️  DIFFERENT (${DIFF}%)"
    else
      FLAG="❌ VERY DIFFERENT (${DIFF}%)"
    fi
  fi

  # Establish the baseline from the Chrome request — but only if Chrome
  # itself came back clean. If Chrome is blocked, every later row would
  # otherwise be compared against a size of 0.
  if [ "$BOT_NAME" = "Chrome Desktop" ]; then
    BASELINE_SIZE=$SIZE
    BASELINE_CTYPE="$CTYPE"
    case "$FLAG" in
      "✅"*) BASELINE_OK=1 ;;
      *)     BASELINE_OK=0 ;;
    esac
  fi

  printf "  %-28s  %-6s  %8sb  %-9s  %s\n" "$BOT_NAME" "$CODE" "$SIZE" "$CACHE" "$FLAG"
  sleep "$DELAY"
done

echo ""

if [ "$BASELINE_OK" -eq 0 ]; then
  echo "  ╔══════════════════════════════════════════════════════════════╗"
  echo "  ║  ⚠️  WARNING: the Chrome baseline request did NOT succeed.    ║"
  echo "  ║  Size comparisons above are unavailable — only HTTP status   ║"
  echo "  ║  codes and page-content checks are meaningful in this run.   ║"
  echo "  ║  Your IP may be blocked outright, or the URL may be wrong.   ║"
  echo "  ╚══════════════════════════════════════════════════════════════╝"
  if [ "$CACHE_BUST" = "1" ]; then
    echo "  Note: this run appended a ?_cb= query string to every request."
    echo "  Some sites return an error for unknown query parameters. If a"
    echo "  normal run (without --cache-bust) succeeds, that is the cause"
    echo "  and the cache-bust results here should be discarded."
  fi
  echo ""
fi

# A cached response never consulted the origin's blocking rules, so a table
# full of HITs has not tested what it looks like it tested.
if [ "$ROW_COUNT" -gt 0 ] && [ $((HIT_COUNT * 2)) -gt "$ROW_COUNT" ]; then
  if [ "$CACHE_BUST" = "1" ]; then
    echo "  ⚠️  $HIT_COUNT of $ROW_COUNT responses were STILL served from cache."
    echo "      This CDN ignores unknown query strings in its cache key, so"
    echo "      --cache-bust did not work here. These results are the same as"
    echo "      a normal run; origin-level blocks remain untested."
  else
    echo "  ⚠️  $HIT_COUNT of $ROW_COUNT responses were served from CDN cache."
    echo "      A cached page is returned without consulting blocking rules, so"
    echo "      a block that only fires at the origin would not appear above."
    echo "      Re-test with --cache-bust to reach the origin on every request."
  fi
  echo ""
fi

# ─────────────────────────────────────────────────────────────────────
# A fixed sleep cannot clear every rate limiter: nginx recovers in under a
# second, Cloudflare commonly uses 10s or 60s windows, AWS WAF a 5-minute
# one. So the cool-down is kept short and the verdict comes from a control
# instead. Each 429'd bot is retested alongside a Chrome request from the
# same IP seconds apart, so the only variable is the User-Agent:
#   Chrome also fails  -> the IP is throttled, the bot result proves nothing
#   Chrome returns 200 -> the block is UA-based, conclusively
COOLDOWN="${BBC_COOLDOWN:-10}"

if [ -n "$RETRY_QUEUE" ]; then
  echo "[4/5] Retesting 429 bots against a live Chrome control (${COOLDOWN}s cool-down)..."
  echo ""
  echo "  Waiting ${COOLDOWN}s before first retest..."
  sleep "$COOLDOWN"

  OLDIFS="$IFS"
  IFS='|'
  FIRST=1
  RIDX=0
  for RNAME in $RETRY_QUEUE; do
    [ -z "$RNAME" ] && continue
    RUA=""
    for ENTRY in "${BOTS[@]}"; do
      ENAME="${ENTRY%%|*}"
      if [ "$ENAME" = "$RNAME" ]; then
        RUA="${ENTRY#*|}"
        break
      fi
    done
    [ -z "$RUA" ] && continue

    # Space out retests, but never sleep after the last one.
    [ "$FIRST" = "0" ] && sleep "$COOLDOWN"
    FIRST=0

    SAFENAME=$(echo "$RNAME" | tr ' /' '_-')
    OUTFILE="$TMPDIR/${SAFENAME}_retry.html"
    HDRFILE="${OUTFILE}.headers"

    RIDX=$((RIDX + 1))

    # Control first: Chrome from this IP, in this window. Cache-busted too
    # when the flag is set, or the control would read cache while the bot
    # reaches the origin and the comparison would be meaningless.
    CTRL_CODE=$(curl -sL -o /dev/null -w "%{http_code}" \
      -A "$CHROME_UA" -H "Accept: $ACCEPT_HDR" -H "Accept-Language: $ACCEPT_LANG" \
      --max-time 15 "$(bust_url "$URL" "c$RIDX")" 2>/dev/null)

    RESULT=$(curl -sL -D "$HDRFILE" -o "$OUTFILE" -w "%{http_code} %{size_download}" \
      -A "$RUA" -H "Accept: $ACCEPT_HDR" -H "Accept-Language: $ACCEPT_LANG" \
      --max-time 15 "$(bust_url "$URL" "r$RIDX")" 2>/dev/null)
    CODE="${RESULT%% *}"
    SIZE="${RESULT##* }"
    CACHE=$(cache_status "$HDRFILE")
    case "$SIZE" in *[!0-9]*) SIZE=0 ;; esac

    # A retest that was answered from cache never reached the origin, so a
    # pass proves a cached copy exists — not that the bot has access.
    case "$CACHE" in
      *HIT*) PASS_NOTE="but served from cache, origin not verified" ;;
      *)     PASS_NOTE="" ;;
    esac

    FLAG=""
    if echo "$CTRL_CODE" | grep -qvE "^2"; then
      # The control failed too — nothing about this bot can be concluded.
      FLAG="⏳ THROTTLED — Chrome also got $CTRL_CODE; your IP is limited, re-run later"
    elif [ "$CODE" = "429" ]; then
      FLAG="❌ BLOCKED — still 429 while Chrome got $CTRL_CODE"
    elif [ "$CODE" = "403" ]; then
      FLAG="❌ BLOCKED — 403 while Chrome got $CTRL_CODE"
    elif [ "$CODE" = "000" ]; then
      FLAG="❌ CONNECTION FAILED on retest"
    elif echo "$CODE" | grep -qvE "^2"; then
      FLAG="❌ HTTP $CODE while Chrome got $CTRL_CODE"
    elif is_challenge_page "$OUTFILE" "$SIZE"; then
      FLAG="⚠️  CF CHALLENGE PAGE on retest"
    elif is_denied_page "$OUTFILE" "$SIZE"; then
      FLAG="⚠️  CAPTCHA / ACCESS DENIED on retest"
    elif [ -f "$HDRFILE" ] && final_headers "$HDRFILE" | grep -qi "x-robots-tag.*noindex"; then
      FLAG="⚠️  X-ROBOTS-TAG: NOINDEX on retest"
    elif [ "$SIZE" -lt 500 ]; then
      FLAG="⚠️  TINY BODY on retest"
    elif [ "$BASELINE_OK" -eq 1 ] && [ "$SIZE" -gt 0 ]; then
      DIFF=$(( (SIZE - BASELINE_SIZE) * 100 / BASELINE_SIZE ))
      ABS=${DIFF#-}
      if [ "$ABS" -lt 10 ]; then
        if [ -n "$PASS_NOTE" ]; then
          FLAG="⚠️  PASSED on retest — $PASS_NOTE"
        else
          FLAG="✅ PASSED — was rate limiting, not a block"
        fi
      elif [ "$ABS" -lt 50 ]; then
        FLAG="⚠️  PASSED but different content (${DIFF}%)"
      else
        FLAG="⚠️  PASSED but very different content (${DIFF}%)"
      fi
    elif [ -n "$PASS_NOTE" ]; then
      FLAG="⚠️  PASSED on retest — $PASS_NOTE"
    else
      FLAG="✅ PASSED on retest — HTTP $CODE ${SIZE}b"
    fi

    printf "  %-28s  %-6s  %8sb  %-9s  %s\n" "$RNAME" "$CODE" "$SIZE" "$CACHE" "$FLAG"
  done
  IFS="$OLDIFS"
  echo ""
else
  echo "[4/5] No 429s detected — retest not needed"
  echo ""
fi

# ─────────────────────────────────────────────────────────────────────
# Header fingerprints. A site is usually two things: an edge (CDN or WAF)
# and an origin host behind it. Naming the origin matters because
# platform-level bot rules often live there, invisible in the site owner's
# own control panel — so it tells you who actually has to remove a block.
# Format: "Label|ERE matched against the final response headers"
EDGE_FINGERPRINTS=(
"Cloudflare|^cf-ray:|^server:[[:space:]]*cloudflare"
"Fastly|^x-served-by:[[:space:]]*cache-|^x-fastly-|^fastly-"
"Akamai|^x-akamai-|^akamai-|^server:[[:space:]]*akamaighost"
"CloudFront|^x-amz-cf-id:"
"Sucuri|^x-sucuri-"
"Imperva / Incapsula|^x-iinfo:|^x-cdn:[[:space:]]*incapsula"
"Azure Front Door|^x-azure-ref:"
"BunnyCDN|^server:[[:space:]]*bunnycdn"
"KeyCDN|^server:[[:space:]]*keycdn"
"Google Cloud CDN|^via:[[:space:]]*1[.]1 google"
)

ORIGIN_FINGERPRINTS=(
"WP Engine|^x-cacheable:|^x-cache-group:|^x-wpe-|^x-powered-by:[[:space:]]*wp engine"
"Kinsta|^x-kinsta-cache:"
"Pantheon|^x-pantheon-"
"WordPress.com / Automattic|^x-ac:"
"SiteGround|^host-header:"
"LiteSpeed|^x-litespeed-cache:|^server:[[:space:]]*litespeed"
"Shopify|^x-shopid:|^x-shardid:"
"Squarespace|^x-contextid:"
"Wix|^x-wix-"
"HubSpot|^x-hs-"
"Netlify|^server:[[:space:]]*netlify|^x-nf-request-id:"
"Vercel|^server:[[:space:]]*vercel|^x-vercel-id:"
)

# Derived from the fingerprint patterns above, so every header the script
# can recognise is also a header it will show you.
INFRA_HDR_PATTERN="^server:|^x-powered-by:|^via:|^x-cache|^cache-status:"
for FP in "${EDGE_FINGERPRINTS[@]}" "${ORIGIN_FINGERPRINTS[@]}"; do
  INFRA_HDR_PATTERN="$INFRA_HDR_PATTERN|${FP#*|}"
done

echo "[5/5] Infrastructure"
echo ""
HDRFILE="$TMPDIR/Chrome_Desktop.html.headers"
INFRA_SRC=""
if [ "$BASELINE_OK" -eq 0 ] && [ -n "$OK_HDRFILE" ]; then
  # The baseline was refused; its headers describe a block page, not the
  # site. Read a response that actually came back instead.
  HDRFILE="$OK_HDRFILE"
  INFRA_SRC="$OK_HDRNAME"
fi
if [ ! -f "$HDRFILE" ]; then
  echo "  No usable response to inspect — every request was refused."
else
  EDGE_FOUND=""
  for FP in "${EDGE_FINGERPRINTS[@]}"; do
    FLABEL="${FP%%|*}"
    FPAT="${FP#*|}"
    if final_headers "$HDRFILE" | grep -qiE "$FPAT"; then
      EDGE_FOUND="${EDGE_FOUND}${EDGE_FOUND:+, }$FLABEL"
    fi
  done

  ORIGIN_FOUND=""
  for FP in "${ORIGIN_FINGERPRINTS[@]}"; do
    FLABEL="${FP%%|*}"
    FPAT="${FP#*|}"
    if final_headers "$HDRFILE" | grep -qiE "$FPAT"; then
      ORIGIN_FOUND="${ORIGIN_FOUND}${ORIGIN_FOUND:+, }$FLABEL"
    fi
  done

  SERVER_HDR=$(final_headers "$HDRFILE" | grep -iE "^server:[[:space:]]*[^[:space:]]" \
                | head -1 | cut -d: -f2- | sed 's/^ *//;s/ *$//')

  printf "  %-15s %s\n" "Edge / CDN:"    "${EDGE_FOUND:-not identified}"
  printf "  %-15s %s\n" "Origin / host:" "${ORIGIN_FOUND:-not identified}"
  [ -n "$SERVER_HDR" ] && printf "  %-15s %s\n" "Server:" "$SERVER_HDR"

  if [ -z "$ORIGIN_FOUND" ]; then
    echo ""
    echo "  The origin host could not be identified from response headers."
    echo "  Many hosts strip them, and a CDN can remove them on the way out."
  fi

  [ -n "$INFRA_SRC" ] && echo "  (read from the $INFRA_SRC response — the Chrome baseline was refused)"

  echo ""
  echo "  Headers:"
  final_headers "$HDRFILE" \
    | grep -iE "$INFRA_HDR_PATTERN" \
    | grep -E ":[[:space:]]*[^[:space:]]" \
    | while IFS= read -r line; do echo "    $line"; done
fi
echo ""
echo "════════════════════════════════════════════════════════════════"
echo "  Run from BOTH local machine and cloud VPS to detect"
echo "  IP-based vs UA-based blocking."
echo "════════════════════════════════════════════════════════════════"
