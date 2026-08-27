#!/bin/bash
# Bot Block Checker v3.3 — CDN & Server-Level Bot Detection
# Usage: ./bot-block-checker.sh https://www.example.com/
#
# Tests whether a site blocks search engine crawlers and AI bots at the
# CDN / server level by requesting the same URL with 36 different
# User-Agent strings and comparing each response to a real Chrome request.
#
# Compatible with bash 3.2+ (macOS system bash) and Linux. No associative
# arrays, no GNU-only flags.

URL="${1:?Usage: $0 <URL>}"

TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT

# Browser-realistic request headers. Sent with every request (bot and Chrome
# alike) so the ONLY variable between requests is the User-Agent string.
ACCEPT_HDR="text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8"
ACCEPT_LANG="en-US,en;q=0.9"

BOTS=(
"Chrome Desktop|Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
"Googlebot Desktop|Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)"
"Googlebot Mobile|Mozilla/5.0 (Linux; Android 6.0.1; Nexus 5X Build/MMB29P) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.6099.199 Mobile Safari/537.36 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)"
"Googlebot-Image|Googlebot-Image/1.0"
"Google-Extended|Mozilla/5.0 (compatible; Google-Extended; +http://www.google.com/bot.html)"
"Google-InspectionTool|Mozilla/5.0 (compatible; Google-InspectionTool/1.0)"
"GoogleOther|Mozilla/5.0 (compatible; GoogleOther; +http://www.google.com/bot.html)"
"Google-CloudVertexBot|Mozilla/5.0 (compatible; Google-CloudVertexBot/1.0; +http://www.google.com/bot.html)"
"GoogleAgent-Mariner|Mozilla/5.0 (compatible; GoogleAgent-Mariner/1.0; +http://www.google.com/bot.html)"
"Bingbot|Mozilla/5.0 (compatible; bingbot/2.0; +http://www.bing.com/bingbot.htm)"
"Applebot|Mozilla/5.0 (Macintosh; Intel Mac OS X 10_10_1) AppleWebKit/600.2.5 (KHTML, like Gecko) Version/8.0.2 Safari/600.2.5 (Applebot/0.1; +http://www.apple.com/go/applebot)"
"Applebot-Extended|Mozilla/5.0 (Macintosh; Intel Mac OS X 10_10_1) AppleWebKit/600.2.5 (KHTML, like Gecko) Version/8.0.2 Safari/600.2.5 (Applebot-Extended/0.1; +http://www.apple.com/go/applebot)"
"GPTBot|Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko); compatible; GPTBot/1.3; +https://openai.com/gptbot"
"OAI-SearchBot|Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36; compatible; OAI-SearchBot/1.3; +https://openai.com/searchbot"
"ChatGPT-User|Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko); compatible; ChatGPT-User/1.0; +https://openai.com/bot"
"ClaudeBot|Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko; compatible; ClaudeBot/1.0; +claudebot@anthropic.com)"
"Claude-User|Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko; compatible; Claude-User/1.0; +claudebot@anthropic.com)"
"anthropic-ai|Mozilla/5.0 (compatible; anthropic-ai/1.0; +https://claudebot.anthropic.com)"
"claude-web|Mozilla/5.0 (compatible; claude-web/1.0; +https://claudebot.anthropic.com)"
"PerplexityBot|Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko; compatible; PerplexityBot/1.0; +https://docs.perplexity.ai/docs/perplexity-bot)"
"Perplexity-User|Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko; compatible; Perplexity-User/1.0; +https://docs.perplexity.ai/docs/perplexity-bot)"
"MistralAI-User|Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko; compatible; MistralAI-User/1.0; +https://docs.mistral.ai/robots)"
"MistralAI-Index|Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko; compatible; MistralAI-Index/1.0; +https://docs.mistral.ai/robots)"
"Meta-ExternalAgent|Mozilla/5.0 (compatible; Meta-ExternalAgent/1.0; +https://developers.facebook.com/docs/sharing/webmasters/crawler)"
"Meta-ExternalFetcher|Mozilla/5.0 (compatible; Meta-ExternalFetcher/1.0; +https://developers.facebook.com/docs/sharing/webmasters/crawler)"
"Amazonbot|Mozilla/5.0 (Macintosh; Intel Mac OS X 10_10_1) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/44.0.2403.157 Safari/537.36 Amazonbot/0.1 (Amazonbot; +https://developer.amazon.com/support/amazonbot)"
"Bytespider|Mozilla/5.0 (Linux; Android 5.0) AppleWebKit/537.36 (KHTML, like Gecko; compatible; Bytespider; spider-feedback@bytedance.com) Chrome/84.0.0.0 Mobile Safari/537.36"
"CCBot|CCBot/2.0 (https://commoncrawl.org/faq/)"
"DuckAssistBot|DuckAssistBot/1.1 (https://duckduckgo.com/duckassistbot)"
"YouBot|Mozilla/5.0 (compatible; YouBot/1.0; +https://about.you.com/youbot)"
"Diffbot|Mozilla/5.0 (compatible; Diffbot/1.0; +https://diffbot.com)"
"cohere-ai|Mozilla/5.0 (compatible; cohere-ai; +https://cohere.com/crawler)"
"ChatGLM Spider|Mozilla/5.0 (compatible; ChatGLM Spider/1.0; +https://zhipu.ai)"
"omgili|Mozilla/5.0 (compatible; omgili/0.5; +http://omgili.com/inc/crawler.html)"
"ImagesiftBot|Mozilla/5.0 (compatible; ImagesiftBot; +imagesift.com)"
"Timpibot|Mozilla/5.0 (compatible; Timpibot/0.9; +https://timpi.io)"
)

BOT_COUNT=${#BOTS[@]}

echo ""
echo "════════════════════════════════════════════════════════════════"
echo "  Bot Block Checker v3.3 — $BOT_COUNT bots"
echo "  Target: $URL"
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
echo "[1/5] Checking robots.txt..."
echo ""

ROBOTS_STATUS=$(curl -sL -o "$TMPDIR/robots.txt" -w "%{http_code}" --max-time 10 \
  -A "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36" \
  "$DOMAIN/robots.txt")

if [ "$ROBOTS_STATUS" = "200" ]; then
  echo "  robots.txt found (HTTP $ROBOTS_STATUS)"
  AI_RULES=$(grep -iE "GPTBot|OAI-SearchBot|ClaudeBot|Claude-User|claude-web|anthropic-ai|ChatGPT|Bytespider|CCBot|Google-Extended|GoogleOther|Google-CloudVertexBot|GoogleAgent-Mariner|PerplexityBot|Perplexity-User|Applebot-Extended|Amazonbot|Meta-External|Anthropic|DuckAssistBot|YouBot|Diffbot|cohere|ImagesiftBot|Timpibot|MistralAI|ChatGLM|omgili" "$TMPDIR/robots.txt")
  if [ -n "$AI_RULES" ]; then
    echo "  AI bot rules found:"
    echo "$AI_RULES" | while IFS= read -r line; do echo "    $line"; done
  else
    echo "  No AI-specific bot rules in robots.txt"
  fi
else
  echo "  robots.txt returned HTTP $ROBOTS_STATUS"
fi
echo ""

# ─────────────────────────────────────────────────────────────────────
echo "[2/5] Resolving redirects..."
echo ""

REDIR=$(curl -sL -o /dev/null -w "%{num_redirects} %{url_effective}" --max-time 15 \
  -A "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36" \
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
echo "[3/5] Testing all bots (1s delay between requests)..."
echo ""

BASELINE_SIZE=0
BASELINE_OK=0
RETRY_QUEUE=""

printf "  %-22s  %-6s  %9s  %s\n" "BOT" "HTTP" "SIZE" "STATUS"
printf "  %-22s  %-6s  %9s  %s\n" "──────────────────────" "──────" "─────────" "──────────────────────────────"

for ENTRY in "${BOTS[@]}"; do
  BOT_NAME="${ENTRY%%|*}"
  UA="${ENTRY#*|}"
  SAFENAME=$(echo "$BOT_NAME" | tr ' /' '_-')
  OUTFILE="$TMPDIR/${SAFENAME}.html"
  HDRFILE="${OUTFILE}.headers"

  RESULT=$(curl -sL -D "$HDRFILE" -o "$OUTFILE" -w "%{http_code} %{size_download}" \
    -A "$UA" -H "Accept: $ACCEPT_HDR" -H "Accept-Language: $ACCEPT_LANG" \
    --max-time 15 "$URL" 2>/dev/null)
  CODE="${RESULT%% *}"
  SIZE="${RESULT##* }"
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
  elif grep -qiE "just a moment|cf-challenge|cf-turnstile|attention required" "$OUTFILE" 2>/dev/null; then
    FLAG="⚠️  CF CHALLENGE PAGE"
  elif grep -qiE "access denied|bot detected|please verify you are human|captcha" "$OUTFILE" 2>/dev/null; then
    FLAG="⚠️  CAPTCHA / ACCESS DENIED"
  elif [ -f "$HDRFILE" ] && grep -qi "x-robots-tag.*noindex" "$HDRFILE" 2>/dev/null; then
    FLAG="⚠️  X-ROBOTS-TAG: NOINDEX"
  elif [ "$SIZE" -lt 500 ]; then
    FLAG="⚠️  TINY BODY"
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
    case "$FLAG" in
      "✅"*) BASELINE_OK=1 ;;
      *)     BASELINE_OK=0 ;;
    esac
  fi

  printf "  %-22s  %-6s  %8sb  %s\n" "$BOT_NAME" "$CODE" "$SIZE" "$FLAG"
  sleep 1
done

echo ""

if [ "$BASELINE_OK" -eq 0 ]; then
  echo "  ╔══════════════════════════════════════════════════════════════╗"
  echo "  ║  ⚠️  WARNING: the Chrome baseline request did NOT succeed.    ║"
  echo "  ║  Size comparisons above are unavailable — only HTTP status   ║"
  echo "  ║  codes and page-content checks are meaningful in this run.   ║"
  echo "  ║  Your IP may be blocked outright, or the URL may be wrong.   ║"
  echo "  ╚══════════════════════════════════════════════════════════════╝"
  echo ""
fi

# ─────────────────────────────────────────────────────────────────────
if [ -n "$RETRY_QUEUE" ]; then
  echo "[4/5] Retesting 429 bots in isolation (15s cool-down each)..."
  echo ""
  echo "  Waiting 15s before first retest..."
  sleep 15

  OLDIFS="$IFS"
  IFS='|'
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

    SAFENAME=$(echo "$RNAME" | tr ' /' '_-')
    OUTFILE="$TMPDIR/${SAFENAME}_retry.html"
    HDRFILE="${OUTFILE}.headers"

    RESULT=$(curl -sL -D "$HDRFILE" -o "$OUTFILE" -w "%{http_code} %{size_download}" \
      -A "$RUA" -H "Accept: $ACCEPT_HDR" -H "Accept-Language: $ACCEPT_LANG" \
      --max-time 15 "$URL" 2>/dev/null)
    CODE="${RESULT%% *}"
    SIZE="${RESULT##* }"
    case "$SIZE" in *[!0-9]*) SIZE=0 ;; esac

    FLAG=""
    if [ "$CODE" = "429" ]; then
      FLAG="❌ BLOCKED (429 confirmed — real block, not rate limiting)"
    elif [ "$CODE" = "403" ]; then
      FLAG="❌ BLOCKED (403 on retest)"
    elif [ "$CODE" = "000" ]; then
      FLAG="❌ CONNECTION FAILED on retest"
    elif echo "$CODE" | grep -qvE "^2"; then
      FLAG="❌ HTTP $CODE on retest"
    elif grep -qiE "just a moment|cf-challenge|cf-turnstile|attention required" "$OUTFILE" 2>/dev/null; then
      FLAG="⚠️  CF CHALLENGE PAGE on retest"
    elif [ "$BASELINE_OK" -eq 1 ] && [ "$SIZE" -gt 0 ]; then
      DIFF=$(( (SIZE - BASELINE_SIZE) * 100 / BASELINE_SIZE ))
      ABS=${DIFF#-}
      if [ "$ABS" -lt 10 ]; then
        FLAG="✅ PASSED on retest (was rate limited, not blocked)"
      elif [ "$ABS" -lt 50 ]; then
        FLAG="⚠️  PASSED but different content (${DIFF}%)"
      else
        FLAG="❌ PASSED but very different content (${DIFF}%)"
      fi
    else
      FLAG="✅ PASSED on retest — HTTP $CODE ${SIZE}b"
    fi

    printf "  %-22s  %-6s  %8sb  %s\n" "$RNAME" "$CODE" "$SIZE" "$FLAG"
    sleep 15
  done
  IFS="$OLDIFS"
  echo ""
else
  echo "[4/5] No 429s detected — retest not needed"
  echo ""
fi

# ─────────────────────────────────────────────────────────────────────
echo "[5/5] Server info"
HDRFILE="$TMPDIR/Chrome_Desktop.html.headers"
if [ -f "$HDRFILE" ]; then
  # With -L the header file contains every redirect hop. Keep only the
  # final response's header block so hops aren't reported as duplicates.
  tr -d '\r' < "$HDRFILE" \
    | awk '/^HTTP\//{buf=""} {buf = buf $0 "\n"} END{printf "%s", buf}' \
    | grep -iE "^server:|^x-powered-by:|^cf-ray:|^x-cache|^x-cdn" \
    | while IFS= read -r line; do echo "  $line"; done
fi
echo ""
echo "════════════════════════════════════════════════════════════════"
echo "  Run from BOTH local machine and cloud VPS to detect"
echo "  IP-based vs UA-based blocking."
echo "════════════════════════════════════════════════════════════════"
