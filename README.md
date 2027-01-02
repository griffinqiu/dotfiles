# Griffin's dotfiles

[简体中文](README.zh-CN.md)

A focused, managed development environment for Apple Silicon macOS and headless
x86_64 Linux, covering terminal tools, editors, multiplexers, language runtimes,
and AI agent configuration.

The workflow has two entry points: `dotfiles-bootstrap` changes the environment;
`dotfiles-doctor` inspects it without making changes.

## Quick start

Requirements:

- An Apple Silicon Mac (`arm64`) with [Homebrew](https://brew.sh/) installed
  in advance, or an x86_64 Linux host with `apt` (Debian, Ubuntu) or `dnf`
  (Fedora) and `sudo` rights. Intel Macs and ARM Linux are not supported.
- Working Git, GitHub SSH access, and a network connection.

```sh
git clone git@github.com:griffinqiu/dotfiles.git ~/dotfiles && cd ~/dotfiles && ./bin/dotfiles-bootstrap
./bin/dotfiles-doctor
```

Bootstrap does not install Homebrew or run Doctor automatically. Initial package,
runtime, and plugin installation requires network access.

On Linux, switch the login shell to zsh once with `chsh -s "$(command -v zsh)"`;
Bootstrap reminds you when it is not, but never changes it itself.

## A new computer

`bin/dotfiles-first-step` comes before all of this: it takes a computer from its
first login to one that can be managed over ssh, and asks for the password once.
It sets the proxy, ssh and its key, Tailscale, the host name, and everything
Bootstrap would later need `sudo` for. It runs from one pasted line, without a
checkout; `dotfiles-first-step --help` prints that line. It supports
Apple-silicon macOS and x86_64 Linux with `apt`. Running it again continues
where it stopped.

`--name` is the name in the tailnet. `--computer-name` gives the computer itself
another one, which may have capitals.

On macOS, `--screen-sharing` also turns on Screen Sharing. Letting others
control the Mac takes one more click in System Settings, which it describes.

`--awake-on-power` keeps a MacBook awake while it is on its power adapter, also
with the lid closed; on battery it sleeps as usual. Other computers ignore it.
It installs the daemon `dotfiles.awake-on-power`, and `--help` shows how to undo
it.

`--rosetta` installs Rosetta on an Apple-silicon Mac, so that no window asks for
it later. Using it accepts Apple's Rosetta software license agreement.

## Proxy

```sh
dotfiles-proxy http://host:port   # or: off
```

This covers shells (and so Git, Homebrew, and agents started in them), `apt`,
Docker with its builds and containers, OrbStack, and the Tailscale daemon.
localhost, private addresses, and the tailnet stay direct. Git over ssh does not
use an HTTP proxy; use HTTPS remotes where there is no direct way out. A changed
value restarts the Docker and Tailscale daemons; running programs keep their old
setting.

On Linux, builds and new containers get the proxy from `~/.docker/config.json`,
where everything else stays as it is. They reach each other by name through the
proxy too, so add such names to `proxies.default.noProxy` there. A proxy on
localhost is not given to them, because they cannot reach it. OrbStack passes
its own proxy on to containers. Its list of direct hosts is completed, never
shortened; `dotfiles-proxy --direct-hosts` does only that, for a Mac whose proxy
is set elsewhere.

Once it has run, even with `off`, the local-proxy aliases in `aliases` step
aside. On a machine where it never ran, nothing changes. The part that needs
root runs without a password through a sudoers rule, which
`dotfiles-first-step` or `dotfiles-proxy --install` sets up: the program
`/etc/dotfiles/dotfiles-proxy-system` and the rule
`/etc/sudoers.d/dotfiles-proxy`. Both are refused if anyone but root could
replace the program.

## Bootstrap

With no options, Bootstrap runs the following components in order:

| Component | Responsibility |
|---|---|
| `packages` | Install missing items from the core `Brewfile` (macOS) or `Linuxfile` (Linux) without upgrading existing packages; install missing pinned Git dependencies; install Claude Code, Codex, and Antigravity CLI (and Mise on Linux) with their official installers when missing |
| `links` | Safely migrate protected paths, create or refresh links through RCM/`rcup`, then prune links whose source this checkout no longer has |
| `runtimes` | Install exact versions from `config/mise/config.toml` and `config/mise/mise.lock` |
| `plugins` | Restore Neovim plugins from the lockfile and install missing tmux plugins |

`Brewfile` is the standard Homebrew Bundle manifest. MacVim and Neovim are
mandatory core dependencies. `Brewfile.optional` is a separate opt-in inventory
and never replaces the core manifest.

## Linux

Linux is supported as a headless, SSH-reached development host; GUI
applications (Ghostty, Kitty, Hammerspoon, MacVim, fonts) stay macOS-only.

| Layer | Linux source |
|---|---|
| System packages | `Linuxfile` / `Linuxfile.optional`: one row per package, the `apt` name then the `dnf` name (`-` skips one), installed by `bin/dotfiles-linux-packages` through `sudo` |
| CLI tools the distributions ship too old or not at all | Neovim, fzf, fd, gh, glab, lazygit, uv, bun, stylua, shfmt, diff-so-fancy, Herdr, Bootmux, and 1Password CLI are pinned in `config/mise/config.toml` with `os = ["linux"]` and locked for `linux-x64` |
| Mise itself | The official installer, into `~/.local/bin/mise` |

`bin/dotfiles-linux-packages check` reports missing packages without changing
anything; `install` also generates the `en_US.UTF-8` locale the shell expects.
macOS-only shell settings — the Keychain credential helper and the Oh My Zsh
`macos` plugin — turn themselves off on Linux. The proxy aliases apply on both
platforms, which run their proxy on the same local ports.

Bootstrap is a plain `sh` script and does not see those aliases. Where
claude.ai, chatgpt.com, antigravity.google, or GitHub need the proxy, pass it
explicitly; curl, Mise, and Git all honor it:

```sh
https_proxy=http://127.0.0.1:6152 http_proxy=http://127.0.0.1:6152 ./bin/dotfiles-bootstrap
```

After changing a pinned tool, refresh both platforms in the lockfile:

```sh
MISE_GLOBAL_CONFIG_FILE=~/dotfiles/config/mise/config.toml \
  MISE_GLOBAL_CONFIG_ROOT=~/dotfiles/config/mise mise lock -g
```

| Option | Effect |
|---|---|
| No option | Run `packages → links → runtimes → plugins` |
| `--only COMPONENTS` | Run a comma-separated subset of `packages`, `links`, `runtimes`, and `plugins` |
| `--optional` | Install `Brewfile.optional` or `Linuxfile.optional` when `packages` is selected; with `--check`, include it in Doctor |
| `--upgrade` | Upgrade selected packages and/or plugin sets; it does not change `links` or `runtimes` |

Selected components do not implicitly run their prerequisites. The legacy
`dotfiles-bootstrap --check` form remains a compatibility alias; prefer
`dotfiles-doctor`. It cannot be combined with `--only` or `--upgrade`. Doctor
also accepts `--optional` and `--quiet`.

## Editors and plugins

| Scope | Default behavior | With `--upgrade` |
|---|---|---|
| MacVim | Installed by `packages` with a lean scratch configuration; gruvbox loads as a pinned Vim package, so there is still no plugin manager | Upgraded through Homebrew when `packages` is selected |
| Neovim | `plugins` runs Lazy restore from `lazy-lock.json` | Runs Lazy sync and updates the lockfile |
| tmux | `plugins` runs TPM `install_plugins` | Installs missing plugins, then runs `update_plugins all` |

Oh My Zsh, `zsh-autosuggestions`, `zsh-syntax-highlighting`, TPM, and the
gruvbox colorscheme are pinned Git dependencies managed by `packages`. Existing clean checkouts are
aligned only when `--upgrade` is explicit.

## Links and local overrides

The `links` component invokes RCM/`rcup`. If `~/dotfiles-local` exists, it
is passed before this repository and takes precedence for overlapping paths.
Use the same relative path there to replace a managed file completely.

After linking, RCM runs `hooks/post-up`. The hook only creates
`~/.cache/nvim/tags`; it is local, idempotent, network-free, and does not
install or upgrade software.

Explicit local override files:

- `~/.zshrc.local`
- `~/.zshenv.local`
- `~/.tmux.conf.local`

Keep secrets, machine-specific tokens, and local-service configuration outside
the main repository.

## Herdr image paste over Mosh

`bin/herdr-mosh HOST [HERDR_ARGUMENTS...]` runs `/opt/homebrew/bin/herdr` on a
remote Mac through Mosh. Option-V reads a PNG image from the local macOS
clipboard, uploads it through a separate non-interactive SSH connection, and
pastes its remote path without pressing Enter. Empty bracketed paste signals
from the terminal use the same bridge. Text pastes and Ctrl-V pass through.

The existing plain-Mosh `herdr-macmini-mosh` alias is upgraded when a new shell
loads `zshrc`; custom alias definitions are preserved. Reconnect through that
entrypoint to activate the wrapper in an existing session.

Images are limited to 20 MiB and retained in private
`/tmp/herdr-mosh-image.*/image.png` files on the remote Mac so agents can read
them later. Remove these directories when the images are no longer needed.
The local clipboard is unchanged. Image transfer requires working SSH even
when the Mosh connection is still active.

## Claude Code and Codex

Instructions are edited in `AGENTS.md` files and skills in Claude paths; the
other tool reaches each through a relative symbolic link.

| Scope | Canonical source | Reference |
|---|---|---|
| Repository instructions | `AGENTS.md` | `CLAUDE.md → AGENTS.md` |
| Global personal instructions | `codex/AGENTS.md` | `claude/CLAUDE.md → ../codex/AGENTS.md` |
| Neovim instructions | `config/nvim/AGENTS.md` | `config/nvim/CLAUDE.md → AGENTS.md` |
| Skills available to every project | `claude/skills/*` | Relative aliases under `agents/skills/*` |
| Skills private to this repository | `.claude/skills/*` | Relative aliases under `.agents/skills/*` |

Pi reads the same global instructions through
`pi/agent/AGENTS.md → ../../codex/AGENTS.md` and discovers skills from
`~/.agents/skills` on its own. Its shareable settings, `pi/agent/settings.json`
and `pi/agent/mcp.json`, are linked into `~/.pi/agent`; credentials, sessions,
and tool-installed extensions stay local. Pi itself is pinned in the Mise
configuration.

RCM publishes the global layer into `~/.claude`, `~/.codex`, and `~/.agents`;
the dotted layer remains repository-local. `dotfiles-theme` is
repository-local, while `claude/skills/gitlab-mr*` intentionally remains
Claude-only.

## Safety and verification

- Agent and Mise conflicts are detected before package changes when `links` is
  selected.
- Known regular-file migrations are preserved as `.pre-dotfiles` backups.
- Retired links are removed only when they point exactly into this checkout.
  RCM creates links but never reclaims them, so deleting a tracked file leaves a
  dangling link behind; the `links` component removes those, and
  `bin/dotfiles-prune-links [--dry-run]` does the same on demand. Live links and
  dangling links pointing outside the checkout are never touched.
- Dirty or invalid pinned Git checkouts stop the run instead of being overwritten.
- Bootstrap never runs `brew bundle cleanup`, uninstalls software, or rolls back
  earlier components after a later failure.

Doctor checks the platform, commands, Homebrew or Linux package state, selected RCM links, Mise
configuration and lockfile, pinned Git dependencies, Agent aliases, and selected
configuration syntax. It does not repair the environment or claim to validate
plugin trees and every editor link.

Run the repository test suite with `./test/run`.

## Updating

```sh
git -C ~/dotfiles pull --ff-only && ~/dotfiles/bin/dotfiles-bootstrap
```

The default update reruns all managed components without proactively upgrading
Homebrew packages or drifted pinned Git checkouts. Add `--upgrade` only when an
upgrade is intended.
