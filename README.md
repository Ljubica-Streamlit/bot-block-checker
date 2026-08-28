# Bot Block Checker

A single-file bash script that tests whether a website is blocking search engine crawlers and AI bots at the **CDN or WAF level**, the kind of blocking that never shows up in `robots.txt` and that you can't see from a normal browser.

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

A full run takes about 45 seconds. If any bot returns `429`, add 15 seconds per retested bot.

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

**2. Google Cloud Shell** (datacenter IP, what a crawler usually looks like). Free, needs no setup, and gives you a clean datacenter IP. Open [shell.cloud.google.com](https://shell.cloud.google.com) and paste the same two commands.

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

**Real crawlers do not come from generic cloud ranges.** Googlebot crawls from [Google's own published IP ranges](https://developers.google.com/search/docs/crawling-indexing/verifying-googlebot), not from Google Cloud customer ranges like Cloud Shell's. OpenAI publishes ranges for GPTBot and its other agents, and several other operators do the same. CDNs commonly allowlist those specific ranges through verified-bot features while blocking generic VPS and datacenter traffic outright.

So a site can block Cloud Shell and still serve real Googlebot without any problem, and that is a normal, defensible configuration rather than a misconfiguration.

That makes **✅ local / ❌ cloud** genuinely ambiguous. It tells you the site treats datacenter traffic differently. Whether that reaches real crawlers depends on whether the site allowlists verified bots, which this script cannot see. It's worth checking against your server logs or Search Console, but on its own it is not evidence that crawlers are blocked.

## Reading the output

The script runs in five stages.

**`[1/5] robots.txt`** fetches `robots.txt` and greps it for rules mentioning any of the 36 bots. This is the *declared* policy. Compare it against stages 3 and 4, which show the *enforced* policy. A bot allowed in `robots.txt` but returning 403 means someone added a CDN rule that nobody wrote down.

**`[2/5] Redirects`** resolves the URL first and reports the final destination. If you passed a URL that redirects, every subsequent test follows it. Check that the final URL is the page you actually meant to test.

**`[3/5] Bot tests`** is the main table, one row per bot, 1 second apart.

**`[4/5] 429 retests`** takes any bot that returned `429 Too Many Requests` and retests it alone, with 15-second cool-downs. This distinguishes a real block from the script simply having sent 36 rapid requests. **Trust the retest result over the first pass.**

**`[5/5] Server info`** shows `Server`, `X-Powered-By`, `CF-Ray`, and cache headers, to identify which CDN you're dealing with.

### Status flags

| Flag | Meaning | What to do |
|---|---|---|
| `✅ OK (baseline)` | The Chrome reference request. Every other row is measured against this. | Nothing. This is the control. |
| `✅ OK (same as Chrome)` | Byte-identical to Chrome. | Nothing. Bot is fully served. |
| `✅ OK (~same, ±N%)` | Within 10% of Chrome. Normal for pages with timestamps, nonces, or rotating content. | Nothing. |
| `⚠️ DIFFERENT (±N%)` | 10 to 50% different from Chrome. | Investigate. Could be legitimate variation, could be partial cloaking. Fetch it manually to compare. |
| `❌ VERY DIFFERENT (±N%)` | Over 50% different. | Strong cloaking signal. The bot is being served substantially different content than a browser. |
| `❌ BLOCKED (403 Forbidden)` | Hard block. | A WAF or CDN rule is rejecting this User-Agent. Deliberate. |
| `❌ BLOCKED (429 confirmed)` | Still 429 after an isolated retest with cool-down. | A real block dressed up as rate limiting, not a testing artifact. |
| `⏳ 429 — queued for retest` | Provisional. See stage 4. | Ignore this row and read the retest result instead. |
| `❌ CONNECTION FAILED` | Timeout or dropped connection. | Often a silent firewall drop, which is a block. Re-run to rule out a network blip. |
| `⚠️ CF CHALLENGE PAGE` | 200 OK, but the body is a Cloudflare interstitial. | Effectively a block, since crawlers can't solve JS challenges. Worse than a 403 because it looks like success in your logs. |
| `⚠️ CAPTCHA / ACCESS DENIED` | 200 OK with captcha or denial text in the body. | Same as above. Effectively blocked. |
| `⚠️ X-ROBOTS-TAG: NOINDEX` | Content served fine, but with a header telling the crawler not to index it. | Not a block, but the page won't be indexed. Frequently unintentional. |
| `⚠️ TINY BODY` | 200 OK with under 500 bytes. | Almost never a real page. Usually a stub, an error page, or a soft block. |
| `✅ HTTP 200 — no baseline` | The Chrome baseline failed, so no size comparison was possible. | See the warning box in the output. Fix the baseline first. |

## False positives

This script produces leads, not verdicts. Four things can make a site look like it's blocking a crawler when it isn't.

### 1. The User-Agent is claimed, not verified

The script sends a *claimed* User-Agent string. Real Googlebot also passes a reverse-DNS check, so a site doing proper bot verification will correctly block this script's fake "Googlebot" while happily serving the real one.

**This is correct behavior on their part.** A `❌ BLOCKED` row for Googlebot, Bingbot or Applebot is a reason to investigate, not a confirmed finding. Check Google Search Console's URL Inspection tool, or your server logs for verified crawler hits, before concluding anything.

The AI crawlers are less likely to be verified this way, so those rows tend to be more reliable.

### 2. You rate-limited yourself

Each run sends 36 requests. Two or three runs back to back against the same site and a WAF will start throttling your IP, after which everything looks blocked.

The 429 retest in stage 4 catches most of this, but not all. If results look dramatically worse than a previous run, wait fifteen minutes and try again before believing them.

### 3. Size comparison is a heuristic

Pages with rotating ads, personalization, A/B tests or timestamps vary between any two requests. The ±10% band absorbs most of this, but `⚠️ DIFFERENT` rows deserve a manual check before you call them cloaking.

### 4. Blocked locally but fine from Cloud Shell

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

## Bots tested (36)

**Search engines:** Googlebot Desktop, Googlebot Mobile, Googlebot-Image, Google-InspectionTool, GoogleOther, Bingbot, Applebot

**AI training and retrieval:** GPTBot, OAI-SearchBot, ChatGPT-User, ClaudeBot, Claude-User, anthropic-ai, claude-web, Google-Extended, Google-CloudVertexBot, GoogleAgent-Mariner, Applebot-Extended, PerplexityBot, Perplexity-User, MistralAI-User, MistralAI-Index, Meta-ExternalAgent, Meta-ExternalFetcher, Amazonbot, Bytespider, CCBot, DuckAssistBot, YouBot, Diffbot, cohere-ai, ChatGLM Spider, omgili, ImagesiftBot, Timpibot

**Control:** Chrome Desktop, the baseline every other row is compared against

Note the distinction between the *training* crawlers (GPTBot, ClaudeBot, Google-Extended) and the *live retrieval* agents (ChatGPT-User, Claude-User, Perplexity-User). Blocking the first group keeps you out of training data. Blocking the second keeps you out of live AI answers, which is usually not what people intend.

## Good practice

- **Test more than the homepage.** Blocking rules are often path-specific. A blog post or product page can behave completely differently from `/`.
- **Don't hammer sites you don't own.** 36 requests is polite. Repeated runs against someone else's site may get your IP rate-limited, which then produces the false positives described above.
- **Save both runs.** Pipe each through `tee` and compare the files rather than trying to hold two tables in your head.

## Troubleshooting

**Every row says `❌ HTTP 301`.** You're on an older copy. v3.3 follows redirects. Re-download.

**Every row says `❌ CONNECTION FAILED`.** No outbound network, or the host is unreachable. Check with `curl -I <your-url>`.

**`IP: unknown (no outbound IP lookup)`.** `ifconfig.me` is unreachable from your network. Harmless, and only the informational IP line is affected.

**`Permission denied`.** You skipped `chmod +x bot-block-checker.sh`.

**`No such file or directory` in Cloud Shell.** Cloud Shell is a separate machine. Run the `curl -sO` download command there first.

**`The token '&&' is not a valid statement separator`,** or **`'./bot-block-checker.sh' is not recognized`.** You're in PowerShell. See the Windows section above.

## Version history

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
