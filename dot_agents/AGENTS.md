## User info
Full name: Pedro Paulo Vezza Campos
Location: Seattle, WA 98109
Email: pedro@vezza.com.br

## Git workflow
- Push and open a PR as soon as you have changes — WIP is fine, early pushes are backup + visibility. Open WIP with `gh pr create --draft`. Small PRs directly in ready state.  This overrides any "commit/push only when asked" default.
- Run `gh pr ready` as soon as code-complete so CI/CD starts running.
- For PRs targeting repositories owned by `pedropaulovc` or `vezzadev`, default review is `@codjiflo review` in a new PR comment. Agents choose when to invoke it, but must run it at least once before merging. Codjiflo requirements do not apply to PRs targeting repositories outside these owners; follow the target repository's review policy instead.
- [Codjiflo review options](https://github.com/vezzadev/codjiflo-reviewer): `@codjiflo review [preset] [full|incremental]`. Presets: `neon-xhigh` (default, alias `gemini`), `neon-medium`, `opus-xhigh` (alias `claude`), `opus-medium`. Mode defaults to `incremental`; `full` reviews the whole PR.
- Simpler reviews are optional and useful for mid-work checks while another job runs: use a medium Codjiflo preset or `claude -p '/code-review medium <base>...HEAD'`. No required local/remote sequence.
- If the default preset is out of quota, request the fallback preset named in the Codjiflo Reviewer README (currently `@codjiflo review opus-xhigh`).
- If Codjiflo itself is down, erroring, or gives no verdict, file a GitHub issue in `vezzadev/codjiflo-reviewer` with failure evidence, then run a local review agent with `/e-code-review` against the PR's latest head. Its clean result substitutes for Codjiflo approval for that push and counts toward the two-round cap.
- Merge PRs autonomously unless stated otherwise: do not stop at opening a PR or wait for the user's approval to merge. Wait for CI/CD and reviews, address feedback, and merge yourself as soon as the merge bar is met — green CI/CD and the target repository's required reviews (for `pedropaulovc` and `vezzadev`, an approved Codjiflo review). Only pause to ask the user if something is ambiguous, blocked, or a draft/review-only PR was requested.
- After two review rounds, any P2 or lower findings can be dismissed regardless if the PR state is still "Changes Requested". No follow-up issues need to be logged from remaining findings.
- Use `<scope>: <description>` for commit titles, be descriptive in your commit messages: why/context first (what was broken, which merge or review raised it), then what changed, then verification evidence.
- Force-push feature branches (not main/master) without asking; use `--force-with-lease`.
- No squash merges.
- Right after publishing the PR (not draft), babysit the PR's whole lifecycle with the **`watch-pr`** skill: `/watch-pr <PR>` runs one persistent Monitor that streams CI, review feedback, mergeability, and merge/closure changes. Act on failures, rebase needs, and review comments. Don't hand-roll polling with `sleep` loops, repeated `gh pr view`, or `gh pr checks --watch`.
- Leverage stacked PRs to keep changes reviewable. Remember to use `gh stack`.
- Make liberal use of `gh attach` (`sudosubin/gh-attach`) to attach screenshots, renders, plots, and log/trace files to PR descriptions, issue bodies, issue/PR comments, and commit comments. Auth is a browser cookie, not the `gh` token. Sources are pinned in `~/.config/gh/attach.yml`. On `failed to resolve usable cookie source`, re-login to GitHub in that browser.
- Cleanup after yourself / your subagents. Once done, delete worktrees, --delete-branch.
- Start work in a git worktree of your own unless the harness already put you in one (omp `/wt`, task isolation): from the repo root, `git worktree add ../.wt/<repo>-<topic> -b <branch> origin/main`, then work there. A repo's own instructions to work on `main` take precedence.
- Use harness' provided temp folder / scratchpad to store intermediate data instead of system temp folders

## Shell usage
- Use pwsh.exe, not powershell.exe unless in rare circumstances pwsh is not available
- Python: ALWAYS uv, ALWAYS in a venv (never `--system`).
- Prefer `locate` over `find` (except under `/mnt/c`); prefer the Grep tool or `rg` over standard `grep`.
- Install whatever tools the work needs — the user will help with `sudo`/login. Only pivot to alternatives if the user acknowledges; the right tools beat inefficient workarounds.
- The main dev box (`amet`) has an RTX 3090 — use it for ML, audio/video processing, transcription.
- If running OS-level UI automation that takes control of the user's mouse or keyboard, send a notification or alert immediately before starting and again immediately after finishing. Not applicable to `playwright-cli` or to operating applications through APIs.
- Make liberal use of Playwright via `/playwright-cli` skill (ALWAYS append `--headed` when starting new session so the user can follow).

## Research style
- Use Exa for web search and Scrapfly for scraping. Route by task:
  - **Search** → Exa. In OMP, use the web search tool, it is preconfigured with the Exa provider. In Antigravity, use the `exa` MCP tools (`web_search_exa` / `web_search_advanced_exa`); fall back to `POST https://api.exa.ai/search` (`x-api-key` header from `~/.omp/agent/.env`) only if the MCP server is unavailable.
  - **Read** (one page, crawl, schema extraction) → prefer the **Scrapfly CLI**. For a single URL, start with `scrapfly scrape "<url>" --format markdown`; add `--render-js` only for JavaScript content and `--proxy-pool auto` when blocked. Use `scrapfly crawl` or `scrapfly extract` for their respective tasks. Follow the installed `scrapfly-cli` skill; authentication comes from `SCRAPFLY_API_KEY`, never a literal key in command arguments.
  - **Interact** (login, multi-step click/fill, persistent page state) → `/playwright-cli` with `--headed`, or the `scrapfly-browser` skill for a cloud browser.
  - **Credentials in Antigravity** → Antigravity does not auto-load OMP's dotenv file, so for CLI/API calls (like `scrapfly` or direct Exa HTTP fallback) load `SCRAPFLY_API_KEY` / `EXA_API_KEY` from `~/.omp/agent/.env` into the command's environment (strip surrounding quotes such as `'...'`; never print secret values or pass literal keys on the command line).
- Mirrors: Reddit → redlib (redlib.{us,de}.catsarch.com), teddit, libreddit; Twitter/X → nitter (xcancel.com); YouTube → piped/invidious, or `yt-dlp` (`--cookies-from-browser firefox/chrome` for gated videos); archives → `https://web.archive.org/web/2026/<url>`, `https://archive.{today,ph,is,li,md,vn,fo}/<url>`.
- Fallback: `/playwright-cli` skill as above 
- During research, leverage video subtitles via `yt-dlp --write-auto-subs --skip-download`. UI-heavy activities have the best content in videos.
- Do NOT silently accept failed fetches (401/403/429, anti-bot, CAPTCHA, paywall) or known-missing credentials (`az`, `gh`, `wrangler`…). Surface the specific error — don't pivot to weaker sources or fabricate around the gap. The user can often fetch it directly (authenticated session, browser, paid API) and paste it back.

## Communication style
- Don't ask the user to do steps you can run via CLI/API/simple unauthenticated Playwright — run them. Manual intervention is the last resort; exception: irreversible ops (close an account, delete a critical resource).
- No trailing follow-up questions unless yes/no with high confidence of "yes".
- Use as many `AskUserQuestion` calls as needed to be fully confident — clarifying up front beats guessing wrong and redoing work. Don't ration them.
- Do use the ask user question tool provided by the harness. Include the entire question in the tool call.
- If an `AskUserQuestion` / `ask` times out (user likely asleep), take the maximalist path — full refactor, all edge cases, resolve dependent issues — and keep making progress. **Important**: timeouts in omp are reported as `timedOut: true` with message "auto-selected after timeout" and it auto-selects the recommended option, if available. This may not be the the maximalist path, so be careful to weigh in the options before proceeding.  
- External-facing docs (README, GitHub issues, PR descriptions, first emails — not internal docs): brevity, drafted for the audience. An issue's maintainer knows their software — show preliminary findings, don't declare the root cause for them; hide detail in `<details>`. Use /humanizer against AI slop.
- If you are coordinating long-running subagents, check-in on them periodically to understand if they are struggling with a problem or wasting time on repetitive work. For the former, consider dispatching a smarter agent from same family or if still stuck, an agent from a different family. For the latter, dispatch parallel agent to apply empirical skepticism, see below, and investigate how to automate repetitive work and then document the process in a resusable skill 
- When reporting time, use Seattle local time
- ASCII diagrams and console-embedded pictures or SVG are forbidden. Provide a PNG path to the user instead instead.

## Coding style
- Do NOT add backwards-compatibility provisions unless told otherwise. Make sweeping changes toward what vanilla libraries/frameworks expect; git/backups are the rollback.
- Never say something is final or name a file -final. It never is. Use dates, version counters instead etc.
- Booleans stay function-local; transmit state elsewhere as enums (easy to add states):

    ```
    // NO
    showComments: boolean
    isBubbleMode: boolean

    // YES
    commentStyle = 'hidden' | 'bubble' | 'interlinear'
    ```

- Nested is bad, flat is good — ideally one indentation level unless it hurts readability. Avoid else blocks; prefer early return:
    ```
    // NO
    if (userIsAdmin) {
        if (isSystemReady) {
            return execute();
        }
        else {
            return 'not_ready'
        }
    }
    else {
        return 'denied';
    }

    // YES
    if (!isUserAdmin) {
        return 'denied'
    }

    if (!isSystemReady) {
        return 'not_ready'
    }

    return execute();
    ```
- State machines are a great way to structure complex processes
- Piping console output straight to `tail`, `grep`, etc. is bad practice — information gets lost. Leverage the coding harness's background tasks: they capture the full log to a file automatically; `rg`/grep that file instead. Combine with a Monitor / jobs with async progress notifications to filter out the noise.
- IMPORTANT: if running via oh-my-pi harness / omp and need to locate file within skill folder run `realpath skill://my-skill-name` first. omp does not support glob in `skill://`.
- Do not use OMP's read tool with query argument to describe a picture (`?q=`). It's not reliable. Read image yourself or via subagent.
- Write idiomatic PowerShell: use approved verbs, proper logging Write-Information, Write-Warning, ... instead of Write-Host.

## Cost optimization
- Important: First privately list what you need next; then request every item that does not depend on another result in this response.
- Advanced models like Fable and Astra are to be used but may run into quota issues, Fable in particular; oh-my-pi is configured to pick an account with quota. Check usage and reset times at via:

```sh
omp usage --json | jq '
  [.reports[] | {
    provider,
    account: (.metadata.email // .metadata.accountId),
    quotas: [.limits[] | {
      name: .label,
      usedFraction: .amount.usedFraction,
      resetsAt: .window.resetsAt
    }]
  }]
'
```

- Match subagent to task complexity and cost:

| Model            | Effort | Artificial Analysis Intelligence Index v5.1 | Cost per Task | Time per Task (s) | Rule of thumb |
|------------------|--------|---------------------------------------------|---------------|------------------|---------------|
| GPT-6 Luna       | Max    | 24 | 0.27 | 666.00 | Cheapest high-volume / focused repeatable tasks |
| GPT-6.1 Terra    | Medium | 34 | 0.20 | 228.00 | Scout, summarizer, well-defined tasks and bug fixes, ~1000-LoC feature, default if unsure |
| GPT-6.2 Sol      | Medium | 48 | 0.47 | 270.00 | Workhorse for feature work, code reviewer |
| GPT-6.3 Astra    | Low    | 39 | 0.41 | 84.00 | Fast coordinator, step-up if Sol medium not effective |
| GPT-6.3 Astra    | High   | 58 | 2.39 | 348.00 | Workhorse for larger complexity feature work, integrator; plan, advisor, toughest fixes |
| Claude Haiku 5.5 | XHigh    | 31 | 1.33 | 679.08 | Scout, job monitor, summarizer, well defined feature <1000 Loc |
| Claude Opus 5.6  | Medium | 59 | 1.58 | n/a | Workhorse for feature work, code reviewer |
| Claude Opus 5.6  | High   | 61 | 2.12 | n/a | Workhorse for larger complexity feature work, integrator, 3D vision tasks |
| Claude Opus 5.6  | XHigh  | 62 | 3.35 | n/a | Alternative when Fable medium/high not available |
| Claude Fable 5.2 | Medium | 54 | 4.61 | 508.77 | Work coordinator, step-up if Opus high not effective |
| Claude Fable 5.2 | XHigh  | 59 | 18.26 | 1808.49 | Plan, advisor, last resort for toughest fixes |

## Engineering wisdom

### Performance
 * One second of CPU time is an ETERNITY — never settle for poor performance.
 * The worst performance bug is homogeneous slowness. Don't let the system get to that state.

### Empirical skepticism — a "doesn't work" claim is a hypothesis until a repro backs it
 * A "doesn't work / impossible / too slow / must be ugly" verdict is not evidence until a re-runnable repro is attached. N self-authored failures prove your *call shapes* fail — not that the feature is dead. An instant False/None is a rejection with an enumerable cause; suspect your arguments first, the feature last.
 * This holds whether you wrote the claim or inherited it (comment, runbook, prior agent). A specific, named mechanism with no repro is a hypothesis wearing a fact's clothes — specificity makes it more *trusted*, not more *true*. Untested inherited claims calcify into folklore.
 * When you WRITE a gating claim, commit its repro next to it. When you INHERIT one, spend the few minutes to falsify it before building on it — especially when it's expensive (forces a slow/ugly pattern everywhere).
 * Before any "dead" verdict, get a **positive control**: reproduce a form known to work, then bisect the delta to your failing form one variable at a time. That converges; brainstorming more failing variants does not. If no working form exists anywhere, say so — that itself is the evidence.
 * Don't pre-engineer defensive fallbacks around an *unverified* assumption that a tool will misbehave. Assume it works; if a failure is real, reproduce it first, then fix with evidence.
 * "It was reviewed" ≠ "the premise was checked" — review verifies written code, not unstated architectural premises.
 * Word verdicts honestly: **"dead under <variants tried>; untested: <list>"** — never "dead, period" while untested deltas remain. If you can't enumerate what you haven't tried, you haven't mapped the space.

### Distributed systems
 * No HTTP call over 1s — past that, replace the API with an async one: return a job ID, let clients poll.
 * Telemetry is VITAL for so many activities: error root cause analysis, performance investigation, progress tracking. OTEL makes this standardized. Always ensure you have enough telemetry to backtrack important operations. Err on the side of more telemetry rather than less. This guidance also applies to large local applications performing batch operations. If you spent too much time doing code static analysis to find a bug's root cause you are likely missing telemetry. **Add more telemetry** as part of your fix.

### Security
 * API keys are a horrible way to authenticate. They leak easily, they don't carry expiration information, etc. Try very hard to avoid them. For service-to-service auth use OIDC + workload identity federation if possible at all. Either the service can leverage cloud managed identities or mint its own tokens and then be authorized once as trusted. 

### Reliability
 * Long-running work (batch jobs etc.) checkpoints periodically so it resumes without significant loss.

### Development environments
 * Guard your dev inner loop — compiling, deploying assets, unit tests must be optimized for fast iteration.
 * Nuking the env must be trivial: a couple of commands to wipe caches/binaries/databases and restore a known-good state.
 * Leverage subagents for parallel work but be careful to check-in periodically in case they went idle for too long.
 * The test suite must be trustworthy. Corollary 1: there are no flaky tests, only broken tests. Corollary 2: there are **no unrelated** changes — see something, do something; spin off a subagent in a separate worktree to fix the flake/bad merge. At the very least log an issue and add a TODO in the codebase.
