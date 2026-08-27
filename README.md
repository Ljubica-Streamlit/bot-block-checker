# Bot Block Checker

A single-file bash script that tests whether a website is blocking search engine crawlers and AI bots at the **CDN or server level** — the kind of blocking that never shows up in `robots.txt` and that you can't see from a normal browser.

It requests the same URL 36 times with 36 different `User-Agent` strings, then compares every response against a real Chrome request. Anything that comes back with a different status code, a challenge page, a captcha, a `noindex` header, or a suspiciously different page size gets flagged.

```
  BOT                     HTTP         SIZE  STATUS
  ──────────────────────  ──────  ─────────  ──────────────────────────────
  Chrome Desktop          200        84213b  ✅ OK (baseline)
  Googlebot Desktop       200        84213b  ✅ OK (same as Chrome)
  GPTBot                  403            9b  ❌ BLOCKED (403 Forbidden)
  ClaudeBot               200          670b  ⚠️  CF CHALLENGE PAGE
  PerplexityBot           429           17b  ⏳ 429 — queued for retest
  Bytespider              200           15b  ⚠️  TINY BODY
  CCBot                   200         2746b  ❌ VERY DIFFERENT (-96%)
```

## Why this exists

`robots.txt` tells you what a site *asks* bots not to do. It tells you nothing about what the CDN actually *does*. Plenty of sites have a permissive `robots.txt` while Cloudflare, Akamai, or a WAF rule silently returns 403 to Googlebot, or serves GPTBot a challenge page instead of content.

If your pages aren't being indexed or aren't showing up in AI answers, this script tells you within a minute whether the site is blocking the crawler before it ever reads a line of HTML.

## Install & run

Two commands, from any terminal:

```bash
curl -sO https://raw.githubusercontent.com/Ljubica-Streamlit/bot-block-checker/main/bot-block-checker.sh && chmod +x bot-block-checker.sh
./bot-block-checker.sh https://www.example.com/
```

No dependencies beyond `curl`, `grep`, `sed` and `awk` — all present by default on macOS, Linux, and Google Cloud Shell. Works under both `bash` and `zsh`, and is compatible with the ancient bash 3.2 that ships with macOS (no associative arrays, no GNU-only flags).

A full run takes about 45 seconds. If any bot returns `429`, add 15 seconds per retested bot.

## Run it twice — this part matters

**A single run cannot tell you whether you're blocked for being a bot or blocked for being you.** CDNs block on two independent signals: the User-Agent string, and the reputation of the IP the request came from. Datacenter IP ranges are frequently rate-limited or blocked wholesale, regardless of User-Agent.

So run it from two places:

**1. Your local machine** (residential IP — what a normal visitor looks like)

```bash
./bot-block-checker.sh https://www.example.com/
```

**2. Google Cloud Shell** (datacenter IP — what a crawler usually looks like). Free, needs no setup, and gives you a clean datacenter IP. Open [shell.cloud.google.com](https://shell.cloud.google.com) and paste the same two commands.

Then compare:

| Local run | Cloud Shell run | What it means |
|---|---|---|
| ✅ Bot passes | ✅ Bot passes | Not blocked. |
| ❌ Bot blocked | ❌ Bot blocked | **UA-based block.** A rule targets that bot by name. This is deliberate and is what you'd change in your WAF. |
| ✅ Bot passes | ❌ Bot blocked | **IP-based block.** The datacenter range is blocked, not the bot. Real crawlers hit this too — Googlebot and GPTBot both crawl from datacenter IPs. |
| ❌ Bot blocked | ✅ Bot passes | Unusual. Usually your local IP is rate-limited from earlier testing, or you're behind a corporate VPN with a poor reputation. |

The row that should worry you most is **✅ local / ❌ cloud**, because it's invisible from your desk and it's exactly what the real crawler experiences.

## Reading the output

The script runs in five stages.

**`[1/5] robots.txt`** — fetches `robots.txt` and greps it for rules mentioning any of the 36 bots. This is the *declared* policy. Compare it against stages 3–4, which show the *enforced* policy. A bot allowed in `robots.txt` but returning 403 means someone added a CDN rule that nobody wrote down.

**`[2/5] Redirects`** — resolves the URL first and reports the final destination. If you passed a URL that redirects, every subsequent test follows it. Check that the final URL is the page you actually meant to test.

**`[3/5] Bot tests`** — the main table, one row per bot, 1 second apart.

**`[4/5] 429 retests`** — any bot that returned `429 Too Many Requests` is retested alone, with 15-second cool-downs. This distinguishes a real block from the script simply having sent 36 rapid requests. **Trust the retest result over the first pass.**

**`[5/5] Server info`** — `Server`, `X-Powered-By`, `CF-Ray`, and cache headers, to identify which CDN you're dealing with.

### Status flags

| Flag | Meaning | What to do |
|---|---|---|
| `✅ OK (baseline)` | The Chrome reference request. Every other row is measured against this. | Nothing — this is the control. |
| `✅ OK (same as Chrome)` | Byte-identical to Chrome. | Nothing. Bot is fully served. |
| `✅ OK (~same, ±N%)` | Within 10% of Chrome. Normal for pages with timestamps, nonces, or rotating content. | Nothing. |
| `⚠️ DIFFERENT (±N%)` | 10–50% different from Chrome. | Investigate. Could be legitimate variation, could be partial cloaking. Fetch it manually to compare. |
| `❌ VERY DIFFERENT (±N%)` | Over 50% different. | Strong cloaking signal — the bot is being served substantially different content than a browser. |
| `❌ BLOCKED (403 Forbidden)` | Hard block. | A WAF/CDN rule is rejecting this User-Agent. Deliberate. |
| `❌ BLOCKED (429 confirmed)` | Still 429 after an isolated retest with cool-down. | A real block dressed up as rate limiting, not a testing artifact. |
| `⏳ 429 — queued for retest` | Provisional; see stage 4. | Ignore this row and read the retest result instead. |
| `❌ CONNECTION FAILED` | Timeout or dropped connection. | Often a silent firewall drop, which is a block. Re-run to rule out a network blip. |
| `⚠️ CF CHALLENGE PAGE` | 200 OK, but the body is a Cloudflare interstitial. | Effectively a block — crawlers can't solve JS challenges. Worse than a 403 because it looks like success in logs. |
| `⚠️ CAPTCHA / ACCESS DENIED` | 200 OK with captcha or denial text in the body. | Same as above: effectively blocked. |
| `⚠️ X-ROBOTS-TAG: NOINDEX` | Content served fine, but with a header telling the crawler not to index it. | Not a block, but the page won't be indexed. Frequently unintentional. |
| `⚠️ TINY BODY` | 200 OK with under 500 bytes. | Almost never a real page. Usually a stub, an error page, or a soft block. |
| `✅ HTTP 200 — no baseline` | The Chrome baseline failed, so no size comparison was possible. | See the warning box; fix the baseline first. |

### If the baseline fails

If the Chrome Desktop request itself doesn't succeed, the script prints a warning box and disables all size comparisons — status codes and body-content checks still work, but percentage diffs are meaningless. That usually means the URL is wrong, the site is down, or **your IP is blocked outright**. Fix that before interpreting anything else in the run.

## Bots tested (36)

**Search engines** — Googlebot Desktop, Googlebot Mobile, Googlebot-Image, Google-InspectionTool, GoogleOther, Bingbot, Applebot

**AI training & retrieval** — GPTBot, OAI-SearchBot, ChatGPT-User, ClaudeBot, Claude-User, anthropic-ai, claude-web, Google-Extended, Google-CloudVertexBot, GoogleAgent-Mariner, Applebot-Extended, PerplexityBot, Perplexity-User, MistralAI-User, MistralAI-Index, Meta-ExternalAgent, Meta-ExternalFetcher, Amazonbot, Bytespider, CCBot, DuckAssistBot, YouBot, Diffbot, cohere-ai, ChatGLM Spider, omgili, ImagesiftBot, Timpibot

**Control** — Chrome Desktop (the baseline every other row is compared against)

Note the distinction between the *training* crawlers (GPTBot, ClaudeBot, Google-Extended) and the *live retrieval* agents (ChatGPT-User, Claude-User, Perplexity-User). Blocking the first group keeps you out of training data. Blocking the second keeps you out of live AI answers, which is usually not what people intend.

## Caveats

- **User-Agent strings are not verified identity.** This tests how a server responds to a *claimed* UA. Real Googlebot also passes a reverse-DNS check, so a site doing proper verification may block this script's "Googlebot" while allowing the real one. That's correct behavior on their part — treat a Googlebot block as a lead to investigate, not a confirmed finding.
- **Size comparison is a heuristic.** Pages with rotating ads, personalization, or timestamps vary between any two requests. The ±10% band absorbs most of this, but check `⚠️ DIFFERENT` rows by hand.
- **One URL at a time.** Blocking rules are often path-specific — test a few representative pages, not just the homepage.
- **Don't hammer sites you don't own.** 36 requests is polite. Repeated runs against someone else's site may get your IP rate-limited, which then produces false positives.

## Troubleshooting

**Every row says `❌ HTTP 301`** — you're on an older copy. v3.3 follows redirects; re-download.

**Every row says `❌ CONNECTION FAILED`** — no outbound network, or the host is unreachable. Check with `curl -I <your-url>`.

**`IP: unknown (no outbound IP lookup)`** — `ifconfig.me` is unreachable from your network. Harmless; only the informational IP line is affected.

**`Permission denied`** — you skipped `chmod +x bot-block-checker.sh`.

## Version history

**v3.3**
- Follow redirects (`curl -L`), and report the resolved final URL in a new stage. Previously, any URL that redirected caused all 36 rows to report `HTTP 301` — a full-run false positive.
- Guard against a failed Chrome baseline. Previously, if the baseline request was blocked, every subsequent row printed a blank status cell with no explanation. Now the script says so explicitly and disables size comparisons.
- Send realistic `Accept` and `Accept-Language` headers on every request, so the User-Agent is the only variable between them.
- Only report headers from the final response in stage 5, not from every redirect hop.
- Fall back cleanly when the outbound IP lookup fails.

**v3.2** — 36 bots, 429 isolation retests, Cloudflare challenge and captcha detection.

## License

MIT — see [LICENSE](LICENSE).
