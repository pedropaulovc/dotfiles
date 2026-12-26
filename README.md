# dotfiles

Personal dotfiles managed with [chezmoi](https://chezmoi.io), seeded from live
**WSL** and **Windows** homes. `chezmoi apply` is a verified **noop** on both —
the source tree renders byte-identical to what's already installed on each OS.

## Managed files

| target                                      | source                                                            | applies on       |
| ------------------------------------------- | ----------------------------------------------------------------- | ---------------- |
| `~/.bashrc`                                 | `dot_bashrc`                                                      | WSL/Linux        |
| `~/.profile`                                | `dot_profile`                                                     | WSL/Linux        |
| `~/.inputrc`                                | `dot_inputrc`                                                     | WSL/Linux        |
| `~/.tmux.conf`                              | `dot_tmux.conf`                                                   | WSL/Linux        |
| `~/.config/nvtop/interface.ini`             | `private_dot_config/nvtop/interface.ini`                          | WSL/Linux        |
| `~/.config/hindsight/compose.yaml`           | `private_dot_config/private_hindsight/compose.yaml`                 | WSL/Linux        |
| `~/.config/systemd/user/solidworks-screens.service` | `private_dot_config/systemd/user/solidworks-screens.service` | WSL/Linux |
| `$PROFILE` (PowerShell 7)                   | `OneDrive/Documentos/PowerShell/Microsoft.PowerShell_profile.ps1` | Windows          |
| `~/.local/bin/thumbme.mjs`                  | `dot_local/private_bin/executable_thumbme.mjs`                    | both             |
| `~/.local/bin/thumbme` / `thumbme.cmd`      | `dot_local/private_bin/symlink_thumbme`, `thumbme.cmd`            | WSL/Linux, Win   |
| `~/.gitconfig`                              | `dot_gitconfig.tmpl`                                              | both (templated) |
| `~/.agents/AGENTS.md`                       | `dot_agents/AGENTS.md`                                            | both             |
| `~/.codex/AGENTS.md`                        | `dot_codex/AGENTS.md.tmpl`                                        | both             |
| `~/.gemini/AGENTS.md`                       | `dot_gemini/AGENTS.md.tmpl`                                       | both             |
| `~/.config/opencode/AGENTS.md`              | `private_dot_config/opencode/AGENTS.md.tmpl`                      | both             |
| `~/.config/opencode/tui.json`               | `private_dot_config/opencode/tui.json`                            | both             |
| `~/.config/opencode/plugins/statusline.tsx` | `private_dot_config/opencode/plugins/statusline.tsx`              | both             |
| `~/.claude/CLAUDE.md`                       | `dot_claude/CLAUDE.md.tmpl`                                       | both             |
| `~/.claude/settings.json`                   | `dot_claude/settings.json`                                        | both             |

Each OS ignores the other's files via a platform-branched `.chezmoiignore`, so
`apply` never creates a Linux dotfile on Windows or vice-versa. `.gitconfig` is
the one file whose content legitimately differs per OS (credential-helper path,
`autocrlf`, `hooksPath`), so it's a template that emits each platform's exact
bytes. `settings.json` has one canonical copy shared by both homes. `AGENTS.md`
is the canonical instruction file; chezmoi copies its contents to Codex's
`AGENTS.md`, Antigravity/Gemini's `~/.gemini/AGENTS.md`, opencode's global
`AGENTS.md`, and Claude Code's `CLAUDE.md` targets. `.gitattributes` pins all
files to LF so Windows clones stay byte-identical to the source (chezmoi apply
noop survives `core.autocrlf=true`).

## Platform detection (WSL vs Windows vs Linux)

`.chezmoi.toml.tmpl` computes a single `.platform` fact, available to every
template:

| running on     | `.chezmoi.os` | `.platform` |
| -------------- | ------------- | ----------- |
| native Windows | `windows`     | `windows`   |
| WSL            | `linux`       | `wsl`       |
| native Linux   | `linux`       | `linux`     |

WSL is separated from native Linux by looking for `microsoft` in the kernel
`osrelease`. Check it any time with:

```bash
chezmoi execute-template '{{ .platform }}'   # -> wsl on this box
```

Use it in any `.tmpl` file:

```
{{ if eq .platform "windows" }}$env:CACHE = "$env:LOCALAPPDATA\cache"
{{ else if eq .platform "wsl" }}export CACHE="$HOME/.cache"   # WSL-specific
{{ else }}export CACHE="$HOME/.cache"{{ end }}
```

## Scrapfly CLI

`chezmoi apply` installs Scrapfly CLI v1.0.0 to `~/.local/bin/scrapfly` on
Linux/WSL (amd64 or arm64), or `%USERPROFILE%\.local\bin\scrapfly.exe` on
Windows (amd64). Both locations are already on PATH. The paired `run_onchange`
hooks verify the release archive's SHA256 before extracting and installing it.
The version and checksums live in `.chezmoitemplates/scrapfly-cli.json`;
changing that manifest reruns the installer on the next apply.

Run `scrapfly --help` to list commands. The installer does not change credentials
or configuration; scraping uses the separately managed `SCRAPFLY_API_KEY`.

## SOLIDWORKS screens service

The user service runs `uv run python farm.py screens --no-browser --port 8766`
from `~/src/solidworks-pool` and restarts on failure. Requires the checkout,
its credentials, and `uv` installed at `~/.local/bin/uv`.

After applying the unit:

```bash
systemctl --user daemon-reload
systemctl --user enable --now solidworks-screens.service
journalctl --user -u solidworks-screens.service -f
```

Open `http://localhost:8766`. Enable user lingering with
`loginctl enable-linger "$USER"` to start without an interactive login.
On WSL, the distro must be running.

## thumbme

`thumbme` generates video contact sheets matching Pedro's `ThumbnailMe.ini` preset (6×6 grid, 1920px wide, 1px black gap, JPEG Q80, blank-frame skip 0.80, Century Gothic 12pt upper-left metadata header, 10pt lower-right timestamps with black shadow). It uses `ffprobe` + parallel keyframe-seeking `ffmpeg` extraction and ImageMagick (`magick` on IM7 / `convert` on IM6). Outputs default to `<stem>.jpg` next to each video; pass `-o`/`--out-dir` to redirect, or `thumbme --help` for all overrides.

## Secrets

**No secrets live in this repo.** Machine-local secrets (API keys, connection
strings) are sourced by `~/.bashrc` from an untracked file:

```bash
# ~/.bashrc
[ -f "$HOME/.config/shell/secrets.sh" ] && . "$HOME/.config/shell/secrets.sh"
```

`~/.config/shell/secrets.sh` is `chmod 600` and never added to chezmoi. On a
fresh machine it won't exist; the guard makes that a harmless no-op until you
recreate it.

OMP secrets are kept in the untracked `~/.omp/agent/.env`, Antigravity CLI (`agy`)
Hindsight settings are kept in the untracked `~/.hindsight/coding-agent.json`, and
`agy`'s global MCP config lives in the untracked `~/.gemini/config/mcp_config.json`. The
`run_onchange_after_hindsight-api-key` hook refreshes `HINDSIGHT_API_TOKEN` from the
Azure app setting, writes it into both `~/.omp/agent/.env` and `~/.hindsight/coding-agent.json`
(merged with `.chezmoitemplates/hindsight-coding-agent.json`), imports every
secret's latest value from `kv-chezmoi-wu2`, replacing `-` with `_` in names
(for example, `EXA-API-KEY` becomes `EXA_API_KEY`), and merges the `exa` MCP server
(`https://mcp.exa.ai/mcp?tools=web_search_exa,web_search_advanced_exa` with the
`x-api-key` header from `EXA-API-KEY`) into `~/.gemini/config/mcp_config.json`. Exa
provides web search; Scrapfly uses `SCRAPFLY_API_KEY` for scraping through the
installed skills. The hook replaces managed keys, preserves unrelated entries, and
leaves all three files unchanged if any fetch or validation fails.
The POSIX hook requires `az` and `jq` and enforces mode `600`; the Windows hook
requires `az` and applies a user-only ACL. Values must fit OMP's single-line
dotenv parser; the hooks reject values they cannot quote without changing.

`run_onchange_after_hindsight-coding-agents` then installs the latest
`@vectorize-io/hindsight-coding-agents` package configured in
`.chezmoitemplates/hindsight-coding-agent.json` for `antigravity-cli`, wiring `agy`'s
hooks (`~/.gemini/config/hooks.json`), MCP server (`~/.gemini/config/mcp_config.json`),
status line (`~/.gemini/antigravity-cli/settings.json`), and skill
(`~/.gemini/config/skills/hindsight-coding-agent/SKILL.md`). Like
`run_onchange_agy-plugins`, it hashes `dot_agents/dot_skill-lock.json` so it
refreshes automatically whenever managed agent skills update.

The hook runs when its source or tracked Hindsight settings change. Adding or
rotating vault secrets alone does not trigger it. To refresh manually on POSIX,
run `chezmoi execute-template --file "$(chezmoi source-path)/run_onchange_after_hindsight-api-key.sh.tmpl" | sh`.
In PowerShell, run
`chezmoi execute-template --file "$(chezmoi source-path)/run_onchange_after_hindsight-api-key.ps1.tmpl" | Out-String | Invoke-Expression`.

## Bootstrap

```bash
# Linux / WSL
sh -c "$(curl -fsLS get.chezmoi.io)" -- init --apply pedropaulovc/dotfiles
```

```powershell
# Windows PowerShell (separate home; run separately from WSL).
# The `--` hands the args to chezmoi; without it the installer swallows them.
iex "&{$(irm 'https://get.chezmoi.io/ps1')} -- init --apply pedropaulovc/dotfiles"
```

Prefer to preview before the first write? Drop `--apply`, then
`chezmoi diff` (should be empty), then `chezmoi apply`.

The WSL Linux home (`/home/pedro`) and the Windows home (`C:\Users\pedro`) are
separate. Run chezmoi once in each; the `.platform` branches keep each render
correct. Note the PowerShell profile path is OneDrive-redirected and
locale-specific (`OneDrive\Documentos\...`) on this machine — on a box without
that redirection, re-add `$PROFILE` so chezmoi learns the right target.

## Day-to-day

```bash
chezmoi edit ~/.bashrc      # edit the source
chezmoi diff                # preview pending changes (empty == in sync)
chezmoi apply               # install (idempotent)
chezmoi add ~/.somefile     # start managing a new file
chezmoi update              # git pull + apply
chezmoi re-add              # pull local edits back into the source
```

`pyu` runs `chezmoi update`, reloads the current shell profile (`~/.bashrc`
or `$PROFILE`), updates the pinned OMP dogfood binary, upgrades every
installed OMP marketplace plugin (`omp-plugin-upgrade`), and refreshes the
managed Antigravity CLI plugins (`agy-plugin-upgrade`).

`.chezmoitemplates/omp-plugins.yml` drives both the OMP and the Antigravity
CLI (`agy`) plugin syncs. `agy` cannot read the Claude-format
`marketplace.json`, so its sync clones the marketplace repo's `main` branch
once and installs each plugin from `plugins/<name>`, skipping `agy.exclude`.
`run_onchange_agy-plugins` also hashes `dot_agents/dot_skill-lock.json` so
`agy` plugins refresh automatically whenever managed agent skills update.

`yoh` and `pyoh` route Haiku 5.5 directly through Anthropic
(`anthropic/claude-haiku-5-5`) with xhigh thinking. The Fable (`yof`/`pyof`)
and Opus (`yoo`/`pyoo`) shortcuts use the same direct Haiku model as their
xhigh-effort scout (`anthropic/claude-haiku-5-5:xhigh`) in Bash and PowerShell.

The Codex-backed OMP shortcuts (`yos`, `yot`, `yol`, `yoa` and their pinned
`pyo` variants) use Terra 6.1 medium (`--smol openai-codex/gpt-6.1-terra:medium`),
Sol 6.2 medium (`--slow openai-codex/gpt-6.2-sol:medium`), and Astra 6.3 high
(`--plan openai-codex/gpt-6.3-astra:high`) in Bash and PowerShell. `yot` and
`pyot` select Terra 6.1 medium as their primary model; `yol`/`pyol` use Luna 6 max.
The named OMP subagents are `codex-gpt-6-2-sol-medium`,
`codex-gpt-6-1-terra-medium`, `codex-gpt-6-3-astra-high`,
`codex-gpt-6-3-astra-low`, and `codex-gpt-6-luna-max`.

`pyo-t` runs with the `~/.omp/agent/no-autolearn.yml` overlay: auto-learn is
off and previously learned skills are not loaded. The overlay replaces
`disabledProviders` from `config.yml`, so keep both lists in step.

`ya` and `yan` run Antigravity's `agy` with `--dangerously-skip-permissions` on Gemini 4 Neon (`gemini-4-neon`); `yac` uses Gemini 4 Carbon (`gemini-4-carbon`) and `yah` uses Gemini Helium (`gemini-helium`). `yanc`, `yacc`, and `yahc` add `--continue` to resume the latest conversation for the workspace; `ya` has no `*c` form because `yac` is Carbon. `ya-t`, `yant`, `yact`, and `yaht` take a project name first and run the same models in a temporary project under `~/src/tmp-<name>` (`C:\src\tmp-<name>` in PowerShell).

`git canonical add|sync|list|remove` manages canonical clones: ordinary writable clones with HEAD detached at `origin/<branch>` and no local branch. Agents start sessions there and branch off with linked worktrees (omp `/wt` and task isolation, `claude --worktree`, or plain `git worktree add ../.wt/<name>-<topic> -b <branch> origin/main`). A periodic sync fetches every 10 minutes, prunes stale worktrees, runs git maintenance, and moves the checkout to the new `origin/<branch>`. Local edits or commits in a canonical checkout are saved to `refs/canonical/rescued/<timestamp>` before the reset; ignored files (venvs, caches, `.env`) are kept. Each clone sets `core.filesRefLockTimeout`/`core.packedRefsTimeout` so concurrent fetches and pushes from many worktrees wait for ref locks instead of failing, and `maintenance.auto=false` so agent commands never start background gc. `git canonical remove` refuses while linked worktrees still keep their git data in the clone.

- **Windows**: `~/.local/bin/git-canonical` is a `sh` shim that git runs for `git canonical`; it calls `~/.local/bin/git-canonical.ps1` (PowerShell-style options such as `-Root`, `-Branch`). Clones live at `D:\src\<name>`; the per-user Scheduled Task `SyncGitCanonicalRepos` logs to `%LOCALAPPDATA%\git-canonical\sync.log`. `OMP_WORKTREE_DIR` points omp at `D:\src\.wt` so its copy-on-write worktree clones stay on the same Dev Drive.
- **Linux / WSL**: `~/.local/bin/git-canonical` is the script itself (options such as `--root`, `--branch`). Clones live at `~/src/<name>`; the `git-canonical-sync.timer` systemd user timer logs to `journalctl --user -u git-canonical-sync`.

