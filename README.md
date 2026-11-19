# Bot Block Checker

A single-file bash script that tests whether a website is blocking search engine crawlers and AI bots at the **CDN or WAF level**, the kind of blocking that never shows up in `robots.txt` and that you can't see from a normal browser.

It requests the same URL 38 times with 38 different `User-Agent` strings, then compares every response against a real Chrome request. A `CACHE` column shows which responses came from CDN cache — because a cached page is served without consulting blocking rules, and therefore tests nothing. Anything that comes back with a different status code, a challenge page, a captcha, a `noindex` header, or a suspiciously different page size gets flagged.

```
  BOT                           HTTP         SIZE  STATUS
  ────────────────────────────  ──────  ─────────  ──────────────────────────────
  Chrome Desktop                200        84213b  ✅ OK (baseline)
  Googlebot Desktop             200        84213b  ✅ OK (same as Chrome)
  GPTBot                        403            9b  ❌ BLOCKED (403 Forbidden)
  ClaudeBot                     200          670b  ⚠️  CF CHALLENGE PAGE
  Claude-SearchBot              200        84213b  ✅ OK (same as Chrome)
  PerplexityBot                 429           17b  ⏳ 429 — queued for retest
  Bytespider                    200           15b  ⚠️  TINY BODY
  CCBot                         200         2746b  ❌ VERY DIFFERENT (-96%)
```

## Why this exists

`robots.txt` tells you what a site *asks* bots not to do. It tells you nothing about what the CDN actually does. Plenty of sites have a permissive `robots.txt` while Cloudflare, Akamai, or a WAF rule silently returns 403 to Googlebot, or serves GPTBot a challenge page instead of content.

If your pages aren't being indexed or aren't showing up in AI answers, this script tells you within a minute whether the site is blocking the crawler before it ever reads a line of HTML.

## Install & run

Two commands, from any terminal:

```bash
curl -sO https://raw.githubusercontent.com/Ljubica-Streamlit/bot-block-checker/main/bot-block-checker.sh && chmod +x bot-block-checker.sh
./bot-block-checker.sh https://www.example.com/
```

No dependencies beyond `curl`, `grep`, `sed` and `awk`, all present by default on macOS, Linux, and Google Cloud Shell. Works under both `bash` and `zsh`, and is compatible with the bash 3.2 that ships with macOS (no associative arrays, no GNU-only flags).

### Windows

This is a bash script, so **PowerShell and Command Prompt cannot run it.** PowerShell will fail on `&&` (unsupported before PowerShell 7), its `curl` is an alias for `Invoke-WebRequest` rather than real curl, and Windows has no `bash` or `chmod`. Pick one of these instead:

- **Google Cloud Shell.** Nothing to install. Open [shell.cloud.google.com](https://shell.cloud.google.com), sign in, and paste the two commands unchanged. Easiest option, and you get a datacenter IP for free (see the next section).
- **Git Bash.** If Git for Windows is installed, hit Start and open Git Bash. It's a real bash shell with curl bundled, so both commands run as written. Available from [git-scm.com](https://git-scm.com/download/win).
- **WSL.** Run `wsl --install` in an Administrator PowerShell, reboot, then open Ubuntu and run the commands there.

A full run takes about 50 seconds.

### Testing past the CDN cache

CDNs serve cached pages without consulting blocking rules, so a block enforced at your origin is invisible in a normal run — the crawler gets a clean 200 from the edge and you learn nothing. Newly published pages are most at risk, because a fresh page is always a cache miss and a cache miss is where refusals happen.

```bash
./bot-block-checker.sh --cache-bust https://www.example.com/
```

This appends a unique query string to every request so each one is a cache miss and reaches the origin. Requests are spaced 10 seconds apart rather than 1, because cache-busted traffic hits the origin every time and that is exactly what rate limiters punish — a burst would measure your test rather than your site. A full cache-bust run takes about 6 minutes. Override with `BBC_DELAY=20` if a host is still throttling you.

The two modes answer different questions. **Normal mode** measures what a crawler actually gets, cache included — the real-world answer. **Cache-bust mode** measures what your origin and edge rules actually do. A site can pass in one and fail in the other, and both results are true. If any bot returns `429`, add 15 seconds per retested bot.

To save the output instead of losing it in scrollback:

```bash
./bot-block-checker.sh https://www.example.com/ | tee botcheck-local.txt
```

## Run it twice. This part matters

**A single run cannot tell you whether you're blocked for being a bot or blocked for being you.** CDNs block on two independent signals: the User-Agent string, and the reputation of the IP the request came from. Datacenter IP ranges are frequently rate-limited or blocked wholesale, regardless of User-Agent.

So run it from two places:

**1. Your local machine** (residential IP, what a normal visitor looks like)

```bash
./bot-block-checker.sh https://www.example.com/
```

**2. Google Cloud Shell** (datacenter IP, closer to how a crawler arrives). Free, needs no setup, and gives you a clean datacenter IP. Open [shell.cloud.google.com](https://shell.cloud.google.com) and paste the same two commands.

Then compare:

| Local run | Cloud Shell run | What it means |
|---|---|---|
| ✅ Bot passes | ✅ Bot passes | Not blocked. |
| ❌ Bot blocked | ❌ Bot blocked | **UA-based block.** A rule targets that bot by name. This is deliberate and is what you'd change in your WAF. |
| ✅ Bot passes | ❌ Bot blocked | **The datacenter IP is treated differently.** Ambiguous on its own. See below. |
| ❌ Bot blocked | ✅ Bot passes | **Usually about your connection, not the site's bot policy.** See [False positives](#false-positives) below. |

The clearest finding is **❌ local / ❌ cloud**. Two unrelated IPs, the same User-Agent, the same block, points at a rule targeting that bot by name rather than at IP reputation. That's the row to investigate first.

### What the Cloud Shell run can and can't tell you

Cloud Shell is a **control**, not a crawler simulation. Its job is to change the IP while holding the User-Agent constant, so you can separate "blocked because of my User-Agent" from "blocked because of my IP." That is all it does, and it's worth being clear about the limit.

**Real crawlers do not come from generic cloud ranges.** Googlebot crawls from [Google's own published IP ranges](https://developers.google.com/crawling/docs/crawlers-fetchers/verify-google-requests), not from Google Cloud customer ranges like Cloud Shell's. OpenAI publishes ranges for GPTBot and its other agents, and several other operators do the same. CDNs commonly allowlist those specific ranges through verified-bot features while blocking generic VPS and datacenter traffic outright.

So a site can block Cloud Shell and still serve real Googlebot without any problem, and that is a normal, defensible configuration rather than a misconfiguration.

That makes **✅ local / ❌ cloud** genuinely ambiguous. It tells you the site treats datacenter traffic differently. Whether that reaches real crawlers depends on whether the site allowlists verified bots, which this script cannot see. It's worth checking against your CDN's security logs (on Cloudflare, Security Events), your server logs or Search Console, but on its own it is not evidence that crawlers are blocked.

## Reading the output

The script runs in five stages.

**`[1/5] robots.txt`** fetches `robots.txt` and greps it for rules mentioning any of the 38 bots, plus the three robots.txt control tokens described below. A 200 alone isn't trusted: if the request redirected somewhere that isn't a robots.txt, or came back as HTML, the script reports that the site has no usable robots.txt rather than reading the wrong file. This is the *declared* policy. Compare it against stages 3 and 4, which show the *enforced* policy. A bot allowed in `robots.txt` but returning 403 means someone added a CDN rule that nobody wrote down.

**`[2/5] Redirects`** resolves the URL first and reports the final destination. If you passed a URL that redirects, every subsequent test follows it. Check that the final URL is the page you actually meant to test.

**`[3/5] Bot tests`** is the main table, one row per bot. The `CACHE` column reports whether the CDN served that response from cache (`HIT`), fetched it from the origin (`MISS`), or declined to cache it (`DYN`, `BYPASS`). A `-` means no cache header was present. If most rows say `HIT`, the run has not tested your origin's rules and the script says so at the bottom of the table.

**`[4/5] 429 retests`** takes any bot that returned `429 Too Many Requests` and retests it **alongside a live Chrome control** — the same URL, from the same IP, seconds apart, with only the User-Agent differing. That comparison is what produces the verdict:

- **Chrome returns 200, the bot still 429s** → the block is User-Agent based. Same IP, same second, same headers. Conclusive.
- **Chrome also fails** → your IP is being rate-limited and the bot's result proves nothing. Wait and re-run.

A cool-down still runs before each retest, but it's deliberately short (10 seconds, `BBC_COOLDOWN=30` to lengthen it) because no fixed sleep can clear every limiter: nginx recovers in under a second, Cloudflare commonly uses 10- or 60-second windows, and AWS WAF evaluates over five minutes. Waiting long enough to be sure would take minutes. The control answers the question without the wait. **Trust the retest result over the first pass.**

**`[5/5] Infrastructure`** names the edge and the origin host from their response headers, then prints the headers it based that on:

```
  Edge / CDN:     Cloudflare
  Origin / host:  WP Engine
  Server:         cloudflare
```

This matters more than it looks. When you find a block, the next question is always *who removes it*, and the answer is often the host rather than the site owner — several managed platforms apply bot rules that never appear in the customer's own control panel. Knowing you're on WP Engine, Kinsta or Pantheon tells you where the ticket goes.

Recognised edges: Cloudflare, Fastly, Akamai, CloudFront, Sucuri, Imperva, Azure Front Door, BunnyCDN, KeyCDN, Google Cloud CDN. Recognised hosts: WP Engine, Kinsta, Pantheon, WordPress.com, SiteGround, LiteSpeed, Shopify, Squarespace, Wix, HubSpot, Netlify, Vercel.

These are heuristics based on vendor-specific headers. Plenty of setups strip them, and a CDN can remove origin headers on the way out — in which case the script says the host couldn't be identified rather than guessing.

If the Chrome baseline was refused, this stage reads a response that succeeded instead, and says which one. A block page carries the edge's headers but rarely the origin's, so identifying infrastructure from a 403 would name the CDN and miss the host behind it.

### Status flags

| Flag | Meaning | What to do |
|---|---|---|
| `✅ OK (baseline)` | The Chrome reference request. Every other row is measured against this. | Nothing. This is the control. |
| `✅ OK (same as Chrome)` | Byte-identical to Chrome. | Nothing. Bot is fully served. |
| `✅ OK (~same, ±N%)` | Within 10% of Chrome. Normal for pages with timestamps, nonces, or rotating content. | Nothing. |
| `⚠️ DIFFERENT (±N%)` | 10 to 50% different from Chrome. | Investigate. Could be legitimate variation, could be partial cloaking. Fetch it manually to compare. |
| `❌ VERY DIFFERENT (±N%)` | Over 50% different. | Strong cloaking signal. The bot is being served substantially different content than a browser. |
| `❌ BLOCKED (403 Forbidden)` | Hard block. | A WAF or CDN rule is rejecting this User-Agent. Deliberate. |
| `❌ BLOCKED — still 429 while Chrome got 200` | The bot 429s while a Chrome request from the same IP seconds earlier succeeded. | A real block dressed up as rate limiting. The User-Agent is the only thing that changed. |
| `⏳ THROTTLED — Chrome also got 429` | The control failed too, so your IP is rate-limited. | Nothing can be concluded about this bot. Wait fifteen minutes and re-run. |
| `✅ PASSED — was rate limiting, not a block` | Retest succeeded *and* reached the origin. | Nothing. Access verified. |
| `⚠️ PASSED on retest — but served from cache` | Retest succeeded, but the cache answered it. | The bot isn't hard-blocked, but origin access is unverified. Re-run with `--cache-bust`. |

### Cache column

| Value | Meaning |
|---|---|
| `MISS` | The request reached the origin. This row tested your actual rules. |
| `HIT` | Served from cache. Blocking rules were never consulted — this row tested nothing. |
| `DYN` / `BYP` | The cache declined to store this response, so the request passed through. Equivalent to `MISS` for our purposes. |
| `EXP` / `REV` / `STL` | Expired, revalidated or stale. The request reached the origin. |
| `-` | No cache header present. Either there's no cache in front, or it doesn't report status. Treat `200`s on these rows the way you'd treat `HIT` — you can't confirm the origin was reached if the response won't say. |

Cache status is read from `Cache-Status` (RFC 9211, used by Netlify and Fastly), the vendor headers `cf-cache-status`, `x-cache`, `x-vercel-cache`, `x-akamai-cache-status` and similar, and falls back to `Age` when none of those are present.

**Two values, like `DYN/HIT`, mean two caching layers answered separately** — the CDN at the edge and the host's own page cache behind it, in `edge/origin` order. This matters more than it looks. A site on Cloudflare in front of WP Engine routinely reports `cf-cache-status: DYNAMIC` — Cloudflare passed the request through — while WP Engine still serves it from its own cache without ever running the rules behind it. Reading only the CDN header would call that row an origin test when it wasn't.

If either layer says `HIT`, the row is counted as cached, because a hit at any layer means some rule downstream of it was never consulted.
| `⏳ 429 — queued for retest` | Provisional. See stage 4. | Ignore this row and read the retest result instead. |
| `❌ CONNECTION FAILED` | Timeout or dropped connection. | Often a silent firewall drop, which is a block. Re-run to rule out a network blip. |
| `⚠️ CF CHALLENGE PAGE` | 200 OK, but the body is a Cloudflare interstitial. | Effectively a block, since crawlers can't solve JS challenges. Worse than a 403 because it looks like success in your logs. |
| `⚠️ CAPTCHA / ACCESS DENIED` | 200 OK with captcha or denial text in the body. | Same as above. Effectively blocked. |
| `⚠️ X-ROBOTS-TAG: NOINDEX` | Content served fine, but with a header telling the crawler not to index it. | Not a block, but the page won't be indexed. Frequently unintentional. |
| `⚠️ TINY BODY` | 200 OK with under 500 bytes. | Almost never a real page. Usually a stub, an error page, or a soft block. |
| `📄 text/markdown, not text/html` | The bot was served a different media type than the browser. | Not a block — some sites answer AI crawlers with clean Markdown instead of a JavaScript-heavy page. **Inspect it.** A Markdown stub is still a stub; the flag reports the format difference, not that the content is equivalent. |
| `✅ HTTP 200 — no baseline` | The Chrome baseline failed, so no size comparison was possible. | See the warning box in the output. Fix the baseline first. |

## False positives

This script produces leads, not verdicts. Four things can make a site look like it's blocking a crawler when it isn't.

### 1. The User-Agent is claimed, not verified

The script sends a *claimed* User-Agent string. Real Googlebot also passes a reverse-DNS check, so a site doing proper bot verification will correctly block this script's fake "Googlebot" while happily serving the real one.

**This is correct behavior on their part.** A `❌ BLOCKED` row for Googlebot, Bingbot or Applebot is a reason to investigate, not a confirmed finding. Check Google Search Console's URL Inspection tool, your CDN's security logs (on Cloudflare, Security Events), or your server logs for verified crawler hits before concluding anything.

AI crawlers are increasingly verified the same way: several operators, including OpenAI and Perplexity, publish their IP ranges, and CDNs like Cloudflare check them as verified bots. Treat a blocked AI crawler row the same way, and confirm it before concluding anything.

### 2. You rate-limited yourself

Each run sends 38 requests. Two or three runs back to back against the same site and a WAF will start throttling your IP, after which everything looks blocked.

Stage 4 now detects this directly. Any bot that 429s is retested next to a live Chrome control, and if Chrome fails too the row is marked `⏳ THROTTLED` rather than blocked — the script tells you your IP is the problem instead of blaming the bot.

That only covers bots that returned 429, though. A WAF that throttles with 403s, or that degrades the whole run, still slips past. If results look dramatically worse than a previous run, wait fifteen minutes and try again before believing them.

### 3. You were reading the cache

This is the quiet one. A CDN hands over a cached page without ever consulting the rule that would have refused it, so a crawler blocked at your origin can still collect a clean 200 from the edge. Nothing in the run looks wrong.

The `CACHE` column is there to catch it. A column of `HIT` means the run measured your CDN's cache, not your server's rules, and the script prints a warning to that effect. Re-run with `--cache-bust` before concluding a bot has access.

Note that `--cache-bust` does not always work: some CDNs ignore unknown query strings when building the cache key, in which case busted requests still return `HIT`. The script detects that and says so rather than letting you draw a confident conclusion from a test that silently didn't happen.

### 4. Size comparison is a heuristic

Pages with rotating ads, personalization, A/B tests or timestamps vary between any two requests. The ±10% band absorbs most of this, but `⚠️ DIFFERENT` rows deserve a manual check before you call them cloaking.

### 5. Blocked locally but fine from Cloud Shell

This is the reverse of the pattern the script is looking for, and it usually says something about **your connection**, not the site's bot policy.

**First, check the Chrome Desktop baseline row.** If Chrome itself fails locally but passes from Cloud Shell, the finding has nothing to do with bots at all, and every row beneath it is just repeating that fact 35 more times.

Common causes, roughly in order of frequency:

- **Self-inflicted rate limiting.** See point 2 above. Clears up after a wait.
- **Geo-blocking.** Your residential IP has a country attached; Cloud Shell usually egresses from a US datacenter. Plenty of sites treat those differently. US regional news sites in particular still return 451 or a consent wall to EU traffic because of GDPR, and some retailers and streaming services block by country outright. That reads as "blocked" from one location and "fine" from another, with no crawler involved.
- **VPN or shared IP reputation.** If you're on a VPN, or behind CGNAT with a noisy neighbour, your address may sit in a range some WAF has flagged. A clean Google datacenter IP can genuinely look *better* than a flagged residential one.
- **IPv6 versus IPv4.** Home connections often prefer IPv6 while Cloud Shell goes out over IPv4, and WAF rules aren't always configured identically for both stacks.
- **Local security software.** A corporate proxy, antivirus doing TLS inspection, or custom DNS. These usually surface as `CONNECTION FAILED` rather than 403.
- **Cloud ranges being explicitly allowed.** Some sites allowlist known Google or AWS ranges so their own uptime monitors don't trip the WAF, while applying stricter rules to everything else.

To diagnose, in this order: does the Chrome baseline fail too, does it clear after waiting, and what IP does the script report at the top of each run.

### If the baseline fails entirely

If the Chrome Desktop request itself doesn't succeed, the script prints a warning box and disables all size comparisons. Status codes and body-content checks still work, but percentage diffs are meaningless. That usually means the URL is wrong, the site is down, or **your IP is blocked outright**. Fix that before interpreting anything else in the run.

## Bots tested (38)

**Search engines:** Googlebot Desktop, Googlebot Mobile, Googlebot-Image, Googlebot-Video, Google-InspectionTool, GoogleOther, GoogleOther-Image, Bingbot, Applebot, DuckAssistBot

**Google AI and agents:** Google-CloudVertexBot, Google-Agent, Google-GeminiNotebook

**OpenAI:** GPTBot, OAI-SearchBot, ChatGPT-User, OAI-AdsBot

**Anthropic:** ClaudeBot, Claude-User, Claude-SearchBot

**Perplexity:** PerplexityBot, Perplexity-User

**Mistral:** MistralAI-Training, MistralAI-Index, MistralAI-User

**Meta:** meta-externalagent, meta-externalfetcher, meta-webindexer, meta-externalads, facebookexternalhit

**Other AI crawlers:** Amazonbot, Bytespider, CCBot, cohere-training-data-crawler, YouBot, Diffbot, ImagesiftBot

**Control:** Chrome Desktop, the baseline every other row is compared against

Note the distinction between the *training* crawlers (GPTBot, ClaudeBot, MistralAI-Training) and the *live retrieval* agents (ChatGPT-User, Claude-User, Perplexity-User). Blocking the first group keeps you out of training data. Blocking the second keeps you out of live AI answers, which is usually not what people intend. `OAI-SearchBot` and `Claude-SearchBot` sit in between: they build the indexes those answers are drawn from.

### Checked in robots.txt, never requested (3)

`Google-Extended`, `Applebot-Extended` and `Googlebot-News` are **robots.txt control tokens, not crawlers.** They never issue an HTTP request and never appear in your access logs. Their operators say so plainly: Google-Extended "doesn't have a separate HTTP request user agent string," and "Applebot-Extended does not crawl webpages."

Sending them as a User-Agent would test a string nobody sends, so the script greps for them in stage 1 and keeps them out of the table:

```
  Control tokens present (robots.txt only — never send a request):
    Google-Extended — controls Gemini / Vertex AI training
```

They still matter, and that's why they're here. `Google-Extended` is how you opt out of Gemini and Vertex AI training; `Applebot-Extended` is the same for Apple Intelligence. A `Disallow` under either is frequently the entire reason a site isn't in AI answers.

### Why some bots you've heard of aren't here

A bot gets a row only if its operator publishes a User-Agent string. That rules out several well-known names. Brave states that its crawler "does not advertise a differentiated user agent." DeepSeek publishes no crawler identifier at all, so its requests are indistinguishable from browser traffic in your logs. Kagi, Exa, Firecrawl, Tavily and AI2 document robots.txt tokens without documenting what they actually send.

Testing an invented string proves nothing, so those are left out rather than guessed at.

Two entries bend the rule and are marked as such in the script: `Bytespider` and `cohere-training-data-crawler` have no vendor documentation, but their strings are stable and well attested in server logs.

## Good practice

- **Test more than the homepage.** Blocking rules are often path-specific. A blog post or product page can behave completely differently from `/`.
- **Don't hammer sites you don't own.** 38 requests is polite. Repeated runs against someone else's site may get your IP rate-limited, which then produces the false positives described above.
- **Save both runs.** Pipe each through `tee` and compare the files rather than trying to hold two tables in your head.

## Troubleshooting

**Every row says `❌ HTTP 301`.** You're on an older copy. v3.3 follows redirects. Re-download.

**Every row says `❌ CONNECTION FAILED`.** No outbound network, or the host is unreachable. Check with `curl -I <your-url>`.

**`IP: unknown (no outbound IP lookup)`.** `ifconfig.me` is unreachable from your network. Harmless, and only the informational IP line is affected.

**`Permission denied`.** You skipped `chmod +x bot-block-checker.sh`.

**`No such file or directory` in Cloud Shell.** Cloud Shell is a separate machine. Run the `curl -sO` download command there first.

**`The token '&&' is not a valid statement separator`,** or **`'./bot-block-checker.sh' is not recognized`.** You're in PowerShell. See the Windows section above.

## Version history

**v3.5**

- **New `--cache-bust` flag.** Appends a unique query string to every request so each one is a cache miss and reaches the origin. CDNs serve cached pages without consulting blocking rules, so an origin-level block is invisible in a normal run — the crawler gets a 200 from the edge and the test learns nothing.
- **New `CACHE` column in both modes.** Reports `HIT`, `MISS`, `DYN`, `BYP` and friends per request, read from `cf-cache-status`, `x-cache` and similar headers. When most responses come from cache, the script says so and points at `--cache-bust`. This appears in normal runs too, because that's the mode where you don't know to look.
- **Both caching layers are reported when a site has two.** A CDN and the host's own page cache answer independently: Cloudflare can report `DYNAMIC` while WP Engine serves the same request from its own cache. The column shows `edge/origin` (for example `DYN/HIT`) so a row isn't mistaken for an origin test when only the first layer was passed. A `HIT` at either layer counts the row as cached.
- **Cache-bust mode detects its own failure.** Some CDNs ignore unknown query strings in the cache key, which makes the flag a no-op. If busted requests still return `HIT`, the script reports that the results are no better than a normal run rather than letting them be read as an origin test.
- Requests are spaced 10 seconds apart in cache-bust mode (1 second normally), since cache-busted traffic reaches the origin every time and trips rate limits. Configurable with `BBC_DELAY`.
- **Fixed: challenge and captcha detection matched ordinary article text.** The checks grepped the entire response body, so any page containing "captcha" or "access denied" anywhere in its HTML — routine on news and SEO sites — was flagged as a block. It fired on the Chrome baseline too, which then disabled every size comparison in the run. Detection now requires a body small enough to plausibly be an interstitial (under 50KB) *and* a match in the opening 4KB, where a real challenge page always announces itself. Bare `captcha` was dropped as a trigger, since "protected by reCAPTCHA" appears in ordinary page footers.
- **Cache status now reads `Cache-Status`** (RFC 9211), the standardised header used by Netlify, Fastly and others. Previously only vendor-specific headers were recognised, so those sites fell through to the `Age` fallback and reported `-` where the real answer was `MISS`.
- **New `📄` flag for format variants.** Some sites answer AI crawlers with `text/markdown` instead of `text/html` — the full article in a few percent of the bytes, without the JavaScript payload a crawler can't execute. Byte size alone reported that as `VERY DIFFERENT`, indistinguishable from cloaking. The script now compares the declared `Content-Type` against the Chrome baseline and reports the format difference instead. It states what was served rather than judging it: a Markdown stub is still a stub, and an HTML stub is still flagged `VERY DIFFERENT` because its media type matches the baseline.
- **Stage 5 now names the edge and the origin host** instead of printing raw headers and leaving you to recognise them. A site is usually a CDN in front of a managed host, and the host is often where undocumented bot rules live — so identifying it tells you who has to remove a block. Twelve CDNs and twelve hosts are fingerprinted; unrecognised setups are reported as such rather than guessed at.
- The stage 4 retest and its Chrome control are cache-busted too, so a retest can't quietly pass by reading cache.
- **A retest answered from cache no longer reports a clean pass.** If the retested request came back `HIT`, it never reached the origin, so it proves a cached copy exists rather than that the bot has access. Those rows read `⚠️ PASSED on retest — but served from cache, origin not verified`, and the confident verdict is reserved for retests that actually reached the origin.
- Default behaviour is unchanged: without the flag, no query string is appended, spacing stays at 1 second, and the run takes about 50 seconds as before.

**v3.4**

- **429 retests now use a live Chrome control.** A retested bot is compared against a Chrome request from the same IP seconds apart, so a persistent 429 is reported as a User-Agent block only when Chrome succeeded in the same window. When the control fails too, the row reads `⏳ THROTTLED` instead — a verdict the script previously could not produce, and the exact false positive the "you rate-limited yourself" section warned about by hand.
- **Cool-down shortened to 10 seconds and made configurable** via `BBC_COOLDOWN`. No fixed sleep clears every rate limiter, so the wait no longer carries the verdict — the control does. The trailing `sleep` after the final retest is gone, which was pure dead time.
- **The retest now runs the same checks as the main table.** It was missing the captcha, `X-Robots-Tag` and tiny-body checks, so a bot that returned a 17-byte body on retest was reported as having passed.
- **Fixed: `X-Robots-Tag: noindex` was read from redirect hops.** With `curl -L`, every hop's headers land in the same file, so a `noindex` on an intermediate 301 was attributed to the page that was actually served. On a redirecting URL this flagged every row — including the Chrome baseline, which then disabled all size comparisons and printed the "your IP may be blocked" warning for a header that wasn't on the page. Header checks now read only the final response.
- **Fixed: a redirecting `robots.txt` was reported as found.** Sites routinely redirect `/robots.txt` to the homepage; `curl -L` follows it and returns HTTP 200, so the script reported "robots.txt found" and then grepped HTML for bot rules, silently concluding the site declared no AI policy. The script now verifies it landed on an actual robots.txt and says so plainly when it didn't:

  ```
  ⚠️  NO USABLE robots.txt — HTTP 200, but it redirected to https://example.com/.
      Crawlers treat this as a site with no robots.txt rules at all.
      Worth confirming by hand before you act on it:
        curl -sIL https://example.com/robots.txt
  ```

- Rebuilt the bot list against operator documentation (September 2026). 38 bots, up from 36.
- Split out robots.txt control tokens. `Google-Extended`, `Applebot-Extended` and `Googlebot-News` never issue an HTTP request, so testing them as User-Agents was meaningless — three rows that could never mean anything. They are now checked in stage 1 only.
- Removed `anthropic-ai` and `claude-web`, both deprecated and ineffective against current Claude traffic. Removed `omgili`, `Timpibot`, `ChatGLM Spider` and `cohere-ai`.
- Renamed `GoogleAgent-Mariner` to `Google-Agent`, which replaced it.
- Added `Claude-SearchBot`, `OAI-AdsBot`, `MistralAI-Training`, `meta-webindexer`, `meta-externalads`, `facebookexternalhit`, `Google-Agent`, `Google-GeminiNotebook`, `Googlebot-Video`, `GoogleOther-Image` and `cohere-training-data-crawler`.
- Corrected stale strings: GPTBot and OAI-SearchBot to `/1.4`, both Perplexity URLs, and Meta's agents to their actual lowercase form. Googlebot Desktop and GoogleOther now use Google's primary documented strings rather than the rare variants.
- The Chrome baseline is a single `CHROME_UA` constant at Chrome 152, used in all three places it was previously hardcoded, and overridable with `BBC_CHROME_UA=...` for anyone who needs a different control.
- Stage 1's robots.txt pattern is generated from the bot list rather than hand-maintained, so it can no longer drift out of sync with what the script actually tests.

**v3.3**

- Follow redirects (`curl -L`), and report the resolved final URL in a new stage. Previously, any URL that redirected caused all 36 rows to report `HTTP 301`, a full-run false positive.
- Guard against a failed Chrome baseline. Previously, if the baseline request was blocked, every subsequent row printed a blank status cell with no explanation. Now the script says so explicitly and disables size comparisons.
- Send realistic `Accept` and `Accept-Language` headers on every request, so the User-Agent is the only variable between them.
- Only report headers from the final response in stage 5, not from every redirect hop.
- Fall back cleanly when the outbound IP lookup fails.

**v3.2**

- 36 bots, 429 isolation retests, Cloudflare challenge and captcha detection.

## Author

Built by [Ljubica Popović](https://www.linkedin.com/in/ljubica-popovic-lp/). If you run this against something and find an interesting block, I'd like to hear about it. Issues and pull requests welcome.

## License

MIT. See [LICENSE](LICENSE).
