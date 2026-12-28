# claude-code-multi-account-statusline

Installs and configures [ccstatusline](https://github.com/sirmalloc/ccstatusline) for
[Claude Code](https://claude.com/product/claude-code), with a custom widget that shows
usage limits directly in the statusline — plus per-account shell aliases so you can run
several Claude Code accounts side by side (`claude-work`, `claude-personal`, etc.),
each with its own credentials and config.

Works over SSH, no browser required. macOS, Linux, and native Windows are all supported.

![Statusline example](images/statusline.png)

Using the **desktop app** instead of the terminal? See [Claude desktop app](#claude-desktop-app).

## What it does

- Installs Node.js if missing, resolves the real `claude` binary path.
- On macOS, installs a Nerd Font (Hack Nerd Font) if none is present — needed
  for the statusline's powerline separators to render correctly instead of as
  boxes with a "?". Not needed on Linux/Windows, whose terminals already
  cover the glyph.
- Lets you configure N accounts, each backed by its own `CLAUDE_CONFIG_DIR`
  (`~/.claude-<name>`), and adds a `claude-<name>` alias/function for each.
- Installs [ccstatusline](https://www.npmjs.com/package/ccstatusline) with a minimalist
  layout: model, context usage, a usage widget, session clock, and cwd.
- The usage widget shows:
  - **Pro/Max-style accounts**: `five_hour` / `seven_day` rate-limit windows, with time
    left until each resets.
  - **Enterprise-style accounts** (no rate-limit windows, dollar spend cap instead):
    `$used/$limit (%)`, with time left until the monthly reset.
- With several accounts, the widget starts with the account's name.
- The dot compares your usage with an even pace through the window: 🟢 below it,
  🟡 close to it, 🔴 above it (or past 90%).
- Re-running the installer offers repair (idempotent, no duplicate aliases, keeps your
  ccstatusline customizations), full reconfigure, or uninstall.

The figures come from Claude Code itself whenever it reports them. Only when it doesn't
(Enterprise spend caps, or before a session's first response) does the widget ask
Anthropic's usage API with your local credentials, at most every 5 minutes. Set
`CCS_USAGE_API=1` to always ask it, which adds the weekly Sonnet limit (`son`).

## Install

Runs straight from the network, nothing saved to disk.

### macOS / Linux

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/ArielRi/claude-code-multi-account-statusline/main/ccstatusline-install.sh)
```

`curl ... | bash` also runs it, but process substitution (`bash <(...)`) is used
instead because a plain pipe hands the script's own stdin to `bash`, breaking the
`read` prompts — `<(...)` keeps your terminal attached so the prompts still work.

### Windows (PowerShell 5.1 or 7+)

```powershell
iex (irm https://raw.githubusercontent.com/ArielRi/claude-code-multi-account-statusline/main/ccstatusline-install.ps1)
```

If script execution is blocked, run once: `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`

### Prefer to review the script first?

```bash
curl -fsSL https://raw.githubusercontent.com/ArielRi/claude-code-multi-account-statusline/main/ccstatusline-install.sh -o ccstatusline-install.sh
less ccstatusline-install.sh && bash ccstatusline-install.sh
```

```powershell
irm https://raw.githubusercontent.com/ArielRi/claude-code-multi-account-statusline/main/ccstatusline-install.ps1 -OutFile ccstatusline-install.ps1
notepad ccstatusline-install.ps1; .\ccstatusline-install.ps1
```

## Which account should I use?

```
$ claude-accounts
→ personal  🟢 5h:12%(⌛3h10m) | 🟢 7d:30%(⌛4d2h)
  work      🔴 5h:91%(⌛1h5m) | 🟡 7d:62%(⌛2d8h)

Most room: claude-personal (70% left in its tightest limit)
```

It asks Anthropic's usage API with each account's own login, at most every 5 minutes per
account. Logins are renewed only by Claude Code, so an account you haven't opened for a
while shows its last figures, or asks you to open it once. `--json` is for scripts.

## Adding and removing accounts

Run the installer again and pick "Add an account" or "Remove an account", or do it without
any questions:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/ArielRi/claude-code-multi-account-statusline/main/ccstatusline-install.sh) --accounts work,personal
bash <(curl -fsSL https://raw.githubusercontent.com/ArielRi/claude-code-multi-account-statusline/main/ccstatusline-install.sh) --remove work --yes
```

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/ArielRi/claude-code-multi-account-statusline/main/ccstatusline-install.ps1))) -Accounts work,personal
```

`--accounts` keeps the accounts you already have. `--remove` takes away the alias and the
statusline, never the account's folder, login or history. `default` means plain `~/.claude`.

## Claude desktop app

The desktop app doesn't draw ccstatusline, so this repository also has a plugin,
`usage-band`: a line above the prompt with context, the 5-hour and 7-day limits with the
same pace colors, session time and an estimated cost. It uses only what Claude Code
already knows: no credentials, no network.

In the app: **+** next to the prompt > **Plugins** > **Add marketplace** >
`ArielRi/claude-code-multi-account-statusline`, then add `usage-band`. Or from a shell:

```bash
claude plugin install usage-band --marketplace ArielRi/claude-code-multi-account-statusline
```

It loads in new sessions. Context is measured against the window that triggers compaction,
like the app's own meter. In the terminal it draws nothing, since ccstatusline is there.

**Remote Control**: install it on the machine that runs the session. The app offers plugins
nowhere to draw there, so the figures appear as a notice under each answer instead.

`/usage-band` prints the figures at any time; `/usage-band hide` and `/usage-band show`
turn the automatic display off and on.

## Shared CLAUDE.md & rules

With `CLAUDE_CONFIG_DIR` set, Claude Code no longer loads `~/.claude/CLAUDE.md` and
`~/.claude/rules`. The installer points every `~/.claude-<name>` profile back to them,
so `~/.claude` is the single source of user instructions. Credentials, `settings.json`,
MCPs and history stay per profile.

| | `CLAUDE.md` | `rules/` |
|---|---|---|
| macOS / Linux / WSL | symlink | symlink |
| Windows | file containing `@~/.claude/CLAUDE.md` | junction (no admin needed) |

An existing `CLAUDE.md` or `rules/` in a profile is renamed to `<name>.bak.<timestamp>`,
never deleted — merge what you need into `~/.claude`. Already have profiles? Re-run the
installer and choose "Repair". Check the result with `/memory` inside each profile.

For extra instructions in one profile only:

- **Windows**: add lines below the import in `~/.claude-<name>/CLAUDE.md`.
- **macOS / Linux**: replace the symlink with a file that starts with the import. Remove
  the symlink first, otherwise you'd be writing to the shared file:

  ```bash
  rm ~/.claude-work/CLAUDE.md
  printf '%s\n' '@~/.claude/CLAUDE.md' '' 'Only for work.' > ~/.claude-work/CLAUDE.md
  ```

Keep the import as the first line: that's how the installer knows to leave the file alone.

## Uninstall

Run the installer again and choose option 3, or pass `--uninstall`/`-Uninstall`. The flag needs a local copy of the script (see above to
fetch one) — a bare `iex`/process-substitution one-liner has nothing to attach the
flag to:

```bash
bash ccstatusline-install.sh --uninstall
```

```powershell
.\ccstatusline-install.ps1 -Uninstall
```

Removes the ccstatusline config, the `statusLine` entry from each account's
`settings.json`, the generated aliases, and the shared `CLAUDE.md`/`rules` links (never
`~/.claude` itself, backups, or a profile `CLAUDE.md` with extra lines). Account directories (`~/.claude-*`,
which hold your login credentials) are left untouched.

## Notes

- Only folders already set up by this installer count as accounts; other `~/.claude-*`
  folders are ignored. A `settings.json` that isn't valid JSON is reported, never replaced.
- The ccstatusline version is pinned in the installers. Re-run them to update.
- On macOS, per-account credentials are looked up directly in Keychain by the
  service Claude Code derives from each `CLAUDE_CONFIG_DIR` — no manual email
  matching needed.
- On Windows, aliases are written to both the Windows PowerShell 5.1 and
  PowerShell 7+ profile files, since most machines have both installed and
  either one might be what you open next.
- If the installer installed a Nerd Font on your Mac, set it as your
  terminal's font (Terminal.app: Settings > Profiles > Text; iTerm2:
  Settings > Profiles > Text) — installing the font file doesn't switch your
  terminal to use it automatically.

## Development

`ccs.js` is the widget and does the installers' JSON work on every platform.

```bash
node --test test/*.test.js                  # CCS_TEST_SHELL=pwsh tests the PowerShell installer
claude plugin test plugins/usage-band
```

---

# 🚀 Antigravity CLI Statusline (`agystatusline`)

Automatically installs and configures a custom 2-line Powerline statusline for **Antigravity CLI** (macOS, Linux, and Windows).

### macOS / Linux

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/ArielRi/claude-code-multi-account-statusline/main/AntigravityCLI/agystatusline.sh)
```

### Windows (PowerShell 5.1 or 7+)

```powershell
iex (irm https://raw.githubusercontent.com/ArielRi/claude-code-multi-account-statusline/main/AntigravityCLI/agystatusline.ps1)
```
