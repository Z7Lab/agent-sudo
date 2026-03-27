# agent-sudo

Scoped privilege escalation for AI agents. A root-owned gatekeeper that checks an allowlist before running anything — the agent never runs `sudo` directly.

## Problem

AI agents need to run specific privileged commands (install services, write configs, restart daemons). Giving them full `sudo` access means:

- No scoping — the agent has the same root access as the human
- No audit trail of what the agent actually ran
- Prompt-level trust ("don't run sudo") is not enforceable
- Per-script sudoers entries grow with every project

## Quick start

1. Bootstrap agent-sudo (installs the gatekeeper, sudoers entry, and audit log):
   ```bash
   sudo bash bootstrap-agent-sudo.sh
   ```
2. Allow a specific script for a project:
   ```bash
   sudo agent-sudo-manage add myproject /opt/myproject/configure.sh
   ```
3. The agent runs it — no password prompt, no human needed:
   ```bash
   agent-sudo /opt/myproject/configure.sh [args...]
   ```

That's it. The agent can run pre-approved scripts as root without interrupting you for a password — but it can't run anything that isn't on the allowlist. You get unattended privilege escalation scoped to exactly the commands you've authorized.

## How it works

Instead of giving the agent full `sudo` access, you allow specific scripts. The agent runs them with `agent-sudo`:

```
agent-sudo /opt/myproject/configure.sh [args...]
```

1. **Auto-elevates** — if not already root, re-execs itself via `sudo`. The sudoers entry permits only `sudo /opt/agent-sudo/agent-sudo *` without a password — the agent can't sudo anything else.
2. Requires an absolute path (rejects relative paths like `./script.sh`)
3. Resolves symlinks to the real path
4. **Checks the allowlist** — looks for the resolved path in `/opt/agent-sudo/allowed.d/*.conf` files
5. **Verifies root ownership** — the target file must be owned by root (prevents the agent from creating a script with the same name and getting it executed as root)
6. Logs the invocation (allowed or denied) with timestamp and calling user
7. If allowed: runs the command as root via `exec` (no shell interpretation)
8. If denied: exits with an error message

## Why one sudoers entry

Traditional approach: every project adds its own sudoers lines. Three projects, three scripts each = nine sudoers entries that grow over time.

agent-sudo replaces all of that with a single entry:

```
user ALL=(root) NOPASSWD: /opt/agent-sudo/agent-sudo *
```

This is the **only** thing the user (and therefore the agent) can run as root without a password. agent-sudo auto-elevates through this entry — the agent types `agent-sudo <command>`, and the script handles the `sudo` call internally. The agent never types `sudo` directly, and sudoers blocks `sudo` for everything except agent-sudo.

agent-sudo then decides what's actually allowed based on drop-in config files in `allowed.d/`. New projects add a config file. Old projects delete theirs. Sudoers never changes again.

## File layout

```
/opt/agent-sudo/
├── agent-sudo              # gatekeeper script (root:root 755)
├── agent-sudo-manage       # human management tool (root:root 755)
├── AGENT.md                # allowed commands for agents (644, auto-generated)
├── bootstrap.log           # setup details
├── allowed.d/              # drop-in allowlist configs
│   ├── ssl-certs.conf      # one file per project
│   └── nginx-vps.conf
└── log/
    └── agent-sudo.log      # audit log (append-only via chattr +a)
```

## Allowlist format

Each file in `allowed.d/` lists absolute paths to allowed executables, one per line:

```
# /opt/agent-sudo/allowed.d/ssl-certs.conf
# SSL certificate management scripts
/opt/ssl-certs/issue-cert.sh
/opt/ssl-certs/renew-cert.sh
/opt/ssl-certs/revoke-cert.sh
```

```
# /opt/agent-sudo/allowed.d/nginx-vps.conf
# Nginx config and reload scripts
/opt/nginx-vps/configure-nginx.sh
/opt/nginx-vps/reload-nginx.sh
```

Comments with `#`, blank lines ignored. Only the executable path is checked — arguments are passed through.

## Setup

### Interactive (user runs directly)

```bash
sudo bash bootstrap-agent-sudo.sh
```

Walks through each step with confirmations. Auto-detects the user (from `SUDO_USER`) and the `agent-sudo` script (expected next to `bootstrap-agent-sudo.sh`).

Creates:
- `/opt/agent-sudo/` directory structure
- Gatekeeper script at `/opt/agent-sudo/agent-sudo` (root:root 755)
- Management tool at `/opt/agent-sudo/agent-sudo-manage` (root:root 755)
- Symlinks at `/usr/local/bin/agent-sudo` and `/usr/local/bin/agent-sudo-manage`
- Single sudoers entry: `<user> ALL=(root) NOPASSWD: /opt/agent-sudo/agent-sudo *`
- Append-only audit log at `/opt/agent-sudo/log/agent-sudo.log`
- Initial `/opt/agent-sudo/AGENT.md` (auto-generated, readable by agents)

After this, agent-sudo is installed but nothing is allowed yet — use `agent-sudo-manage` to add allowlist configs per project.

### Non-interactive (project bootstrap scripts)

Project bootstrap scripts call it with `--auto` to skip confirmations:

```bash
bash bootstrap-agent-sudo.sh --auto <user> /path/to/agent-sudo
```

The agent-sudo files (`bootstrap-agent-sudo.sh`, `agent-sudo`, and `agent-sudo-manage`) just need to be in the same directory as the project's bootstrap script.

After agent-sudo is installed, the project bootstrap adds its allowlist config (it's already running as root):

```bash
echo "/opt/some-project/configure-thing.sh" >> /opt/agent-sudo/allowed.d/my-project.conf
```

No sudoers changes. No modifications to the gatekeeper.

## Managing allowlists

Use `agent-sudo-manage` to add, remove, and view allowed commands:

```bash
# Add a command to a project's allowlist
sudo agent-sudo-manage add myproject /opt/myproject/configure.sh

# Remove a command
sudo agent-sudo-manage remove myproject /opt/myproject/configure.sh

# List all allowed commands
agent-sudo-manage list

# List commands for a specific project
agent-sudo-manage list myproject

# Show audit log (last 50 entries by default)
agent-sudo-manage log
agent-sudo-manage log 20

# List all projects with allowlists
agent-sudo-manage projects
```

The `list`, `log`, and `projects` commands work without sudo. The `add` and `remove` commands require sudo (they modify root-owned files).

After every `add` or `remove`, the management tool auto-regenerates `/opt/agent-sudo/AGENT.md` — a markdown file agents can read to know what commands are available to them.

No sudoers edits. No gatekeeper changes. Just config files in `allowed.d/`.

## Adding a new project

1. Install your configure scripts to a root-owned location (e.g., `/opt/my-project/`)
2. Allow the scripts:
   ```bash
   sudo agent-sudo-manage add my-project /opt/my-project/configure-thing.sh
   sudo agent-sudo-manage add my-project /opt/my-project/configure-other.sh
   ```
3. The agent can now run those commands via `agent-sudo`

## Removing a project

```bash
sudo agent-sudo-manage remove my-project /opt/my-project/configure-thing.sh
sudo agent-sudo-manage remove my-project /opt/my-project/configure-other.sh
```

When the last command is removed from a project, the allowlist file is automatically deleted.

## Audit log

Every invocation is logged — both allowed and denied. The log is append-only (`chattr +a`), which means:

- New entries can be written (the gatekeeper logs normally)
- Existing entries cannot be modified or deleted
- The agent (or any non-root process) cannot truncate or clear the log
- Only root can remove the append-only flag

Log entries include a timestamp, status, the calling user, and the full command:

```
[2026-03-19 14:30:01] ALLOWED user: /opt/ssl-certs/issue-cert.sh --domain example.com
[2026-03-19 14:30:05] DENIED user: /usr/bin/rm -rf /
```

The calling user comes from `SUDO_USER` — the real user who invoked agent-sudo, not root.

## Security properties

| Property | How it's enforced |
|---|---|
| Agent can't modify the gatekeeper | root:root ownership on agent-sudo script |
| Agent can't modify the allowlist | root:root ownership on allowed.d/ and its files |
| Agent can't add new allowed commands | Can't write to allowed.d/ |
| Agent can't run unlisted commands | Gatekeeper rejects anything not in allowlist |
| Agent can't swap an allowed script for a malicious one | Gatekeeper checks target is root-owned |
| Agent can't hide what it ran | Append-only log (chattr +a) |
| Agent can read but not modify AGENT.md | 644 root:root — readable, not writable |
| No sudoers creep | One sudoers entry per user, configs are drop-in files |

## What happens if the agent tries to abuse it

The auto-elevation means the agent can run `agent-sudo` without typing `sudo`. But agent-sudo is the **only** thing sudoers allows — and agent-sudo enforces its own checks before running anything.

| What the agent tries | What happens |
|---|---|
| `agent-sudo rm -rf /` | Allowlist rejects `/usr/bin/rm` — not listed. Logged as DENIED. |
| `agent-sudo /tmp/my-script.sh` | Root ownership check fails — agent-created files are owned by the user, not root. |
| `sudo rm -rf /` | Sudoers rejects it — only `sudo /opt/agent-sudo/agent-sudo *` is permitted. |
| `sudo cat /etc/shadow` | Sudoers rejects it — same reason. |
| Modify the allowlist to add `rm` | Can't — `allowed.d/` is root:root owned, agent can't write to it. |
| Modify the agent-sudo script itself | Can't — `/opt/agent-sudo/agent-sudo` is root:root 755, agent can't write to it. |
| Create `/opt/ssl-certs/issue-cert.sh` with malicious content | Can't — `/opt/ssl-certs/` is root-owned, agent can't write there. Even if the path were writable, root ownership check would fail on a user-created file. |
| Truncate or edit the audit log | Can't — log has `chattr +a` (append-only), only root can remove that flag. |

The agent has exactly one privileged path: `agent-sudo` → allowlist check → root ownership check → exec. Everything else is blocked by sudoers, file permissions, or both.

## Hardening your environment

agent-sudo scopes what privileged commands an agent can run. But an agent running as your user still has everything else you have — your SSH keys, SSH config, and any secrets in your home directory.

The patterns below achieve filesystem-level segregation using standard Unix mechanisms: root ownership, directory permissions, and filesystem flags (`chattr`). This is the same principle as running agents as separate OS users, applied at the file and directory level rather than the identity level.

**Separate OS user vs. filesystem flags:** Running the agent as a dedicated OS user gives the strongest isolation — `chmod 700` on `~/.ssh/` blocks access entirely since the agent is a different identity and can't read files it doesn't own. The patterns below are for when the agent runs as your user and you want targeted restrictions rather than full identity separation.

### Protect SSH keys with the immutable flag

`chattr +i` sets the immutable flag on files. An immutable file cannot be modified, deleted, or renamed — even by the file owner. Only root can set or remove the flag.

**What it blocks:** modification, deletion, creation of new files
**What it does NOT block:** reading

This prevents an agent from editing `authorized_keys` to add its own access, modifying `known_hosts` to enable MITM, deleting your keys, or changing your SSH config.

```bash
# Lock every file in ~/.ssh/ and the directory itself
# Lock files first, then the directory
sudo chattr +i ~/.ssh/*
sudo chattr +i ~/.ssh/

# Verify
lsattr ~/.ssh/
```

**`known_hosts` is the exception — use `+a` instead of `+i`**

SSH appends a new entry to `known_hosts` every time you connect to a host for the first time. If `known_hosts` is immutable (`+i`), SSH can't record new host fingerprints. Use append-only (`+a`) instead — new entries can be added, but existing entries can't be removed or modified:

```bash
# known_hosts: append-only so SSH can still add new hosts
sudo chattr +a ~/.ssh/known_hosts

# Everything else: fully immutable
sudo chattr +i ~/.ssh/config
sudo chattr +i ~/.ssh/id_ed25519
sudo chattr +i ~/.ssh/id_ed25519.pub
sudo chattr +i ~/.ssh/authorized_keys
sudo chattr +i ~/.ssh/   # lock the directory last
```

This means an agent can't delete or forge known host entries (which would enable MITM) but SSH still adds new hosts normally.

**Temporary unlock pattern when you need to make changes:**

```bash
# Unlock directory first, then specific file
sudo chattr -i ~/.ssh/
sudo chattr -i ~/.ssh/config

# Make your changes...

# Relock file first, then directory
sudo chattr +i ~/.ssh/config
sudo chattr +i ~/.ssh/
```

**What immutable does NOT protect:** an agent can still *read* your private key contents. The immutable flag blocks tampering, not exfiltration. For read isolation, run the agent as a separate OS user — then `chmod 700` on `~/.ssh/` blocks access entirely.

### Directory traversal without listing (711 permissions)

When an agent needs to access a specific subdirectory inside a root-owned directory, but shouldn't be able to see what else is in that directory, use `711` on the parent.

Execute permission on a directory means "traverse to a known path inside" — not "list contents." `711` gives everyone execute-only on the directory: the agent can reach a path it already knows, but `ls` returns permission denied.

```
/etc/nginx/              711 root:root
├── server.key           600 root:root  ← agent cannot read or discover this exists
├── server.crt           600 root:root  ← agent cannot read or discover this exists
└── incoming/            700 user:user  ← agent can read/write (knows the exact path)
```

```bash
sudo chmod 711 /etc/nginx/
```

The agent can do `cat /etc/nginx/incoming/registration-key` because it knows the exact path and has execute (traverse) permission on the parent. It cannot `ls /etc/nginx/` to discover what other files exist there.

**Note:** `711` is not a substitute for `700` on the files themselves. `711` only controls listing and traversal at the directory level — file permissions still apply to each file. A `711` directory with world-readable (`644`) files inside is not protected.

### Incoming directories

Use a user-owned subdirectory inside a root-owned parent as a controlled handoff point between privileged scripts and the agent:

```
/opt/myproject/              755 root:root — scripts live here
├── configure.sh             755 root:root — agent runs via agent-sudo
└── incoming/                700 user:user — agent's workspace
    └── registration-key     written by agent, read by configure.sh
```

Rules:
- **Only non-secret data here** — public keys, one-time tokens, status files. Never private keys or reusable auth credentials.
- The agent reads from `incoming/` to get data it needs to transfer elsewhere.
- The agent writes to `incoming/` to deliver data from other machines.
- Privileged scripts pick up what the agent delivered, validate it, and act on it — keeping secrets on the privileged side.

The agent never needs sudo to interact with `incoming/` directories.

### Keep secrets off the agent's terminal

Any command that prints a secret to stdout exposes it to the agent. Design configure scripts to never print secrets:

```bash
# Bad — agent sees the generated password in output
openssl rand -hex 32

# Bad — secret visible in process list (ps aux)
mysql -u root -pMY_SECRET_PASSWORD -e "GRANT ALL ON app.* TO 'app'@'localhost';"

# Good — one-time registration token, not a reusable secret
cat /opt/ssl-certs/incoming/challenge-token

# Good — agent transfers the public key; private key never leaves the root-owned directory
cat /opt/myproject/incoming/server_public.key
```

If a secret must move between machines and the agent is the transport, redesign the flow: use one-time tokens instead of reusable secrets, use public-key exchange instead of shared secrets, and have privileged scripts on each end handle the secret directly.

### Full picture

A hardened setup alongside agent-sudo:

```
~/.ssh/                          chattr +i (known_hosts: chattr +a)
/etc/<project>/                  711 root:root — agent can traverse, not list
/etc/<project>/incoming/         700 user:user — agent's handoff workspace
/opt/<project>/configure.sh      755 root:root — runs via agent-sudo
/opt/agent-sudo/agent-sudo       755 root:root — gatekeeper
/opt/agent-sudo/allowed.d/       root:root — per-project allowlists
/opt/agent-sudo/log/             append-only audit trail
```

Agent capabilities:
- Read/write files in `incoming/` directories — no sudo needed
- Run specific configure scripts via agent-sudo — scoped sudo only
- SSH to other machines to do the same there

Agent cannot:
- Read private keys or credentials
- Modify SSH keys, config, or known_hosts entries
- Discover what sensitive files exist in root-owned directories
- Run arbitrary commands as root
- Modify the scripts it's allowed to run

## How it invokes commands

agent-sudo uses `exec` to run commands — no shell interpretation. Arguments are passed as an array, not a string. This means:

- Shell metacharacters in arguments are literal, not executed
- `agent-sudo "script.sh; rm -rf /"` treats the entire string as a path (rejected — not in allowlist)
- Pipes, redirects, and command chaining don't work (by design)

## Agent self-discovery

Agents can discover what's available without root:

```bash
# See all allowed commands
agent-sudo --list

# Get usage help
agent-sudo --help

# Read the auto-generated allowed commands doc
cat /opt/agent-sudo/AGENT.md
```

If a command is denied, the error message tells the agent to ask the user:

```
agent-sudo: command not allowed: /opt/something/script.sh
  To request access, ask the user to run:
  sudo agent-sudo-manage add <project> <command-path>
```

The `AGENT.md` file at `/opt/agent-sudo/AGENT.md` is auto-generated by `agent-sudo-manage` after every `add` or `remove`. It lists all allowed commands grouped by project, in a format agents can parse.

### What AGENT.md contains

A brief usage reminder, the full allowlist grouped by project, and a note telling the agent to ask the user if a command is rejected:

```markdown
# agent-sudo — Allowed Commands

Run commands via `agent-sudo`:
  agent-sudo /path/to/command [args...]

If a command is rejected, ask the user to add it:
  sudo agent-sudo-manage add <project> /path/to/command

## myproject

- `/opt/myproject/configure.sh`
- `/opt/myproject/restart-service.sh`
```

### Including AGENT.md in agent context

There are two ways to make an agent aware of what's available:

**Runtime self-discovery** — the agent runs `agent-sudo --list` when it needs to know what's available. Good for task-driven agents that are told what to do and only need to check what's permitted.

**Upfront context** — you include the contents of `/opt/agent-sudo/AGENT.md` in the agent's system prompt or context before the session starts. Good for agents that need to reason about what privileged operations are possible before deciding on an approach.

AGENT.md is kept at a fixed path specifically so it's easy to include in context. It's updated automatically whenever allowlists change, so it's always current.

## Multiple users

Each user that runs agents gets their own sudoers line for agent-sudo. The allowlist is shared — all agent users can run the same allowed commands. Run `bootstrap-agent-sudo.sh` once per user.

## Log rotation

The audit log is append-only (`chattr +a`). To rotate it:

```bash
sudo chattr -a /opt/agent-sudo/log/agent-sudo.log
sudo mv /opt/agent-sudo/log/agent-sudo.log /opt/agent-sudo/log/agent-sudo.log.1
sudo touch /opt/agent-sudo/log/agent-sudo.log
sudo chmod 644 /opt/agent-sudo/log/agent-sudo.log
sudo chattr +a /opt/agent-sudo/log/agent-sudo.log
```

Or set up logrotate — but that's a later concern for most setups.

## Platform compatibility

agent-sudo is Linux-only. It relies on tools that are either absent or behave differently on other platforms.

### macOS

The privilege escalation model (`sudo`, `sudoers`, `/etc/sudoers.d/`) is identical on macOS. Three tools in the scripts would need platform-specific replacements:

| Tool | Used for | macOS equivalent |
|---|---|---|
| `readlink -f` | Resolve symlinks to real path | `realpath` or `greadlink` (Homebrew GNU coreutils) |
| `stat -c '%U'` | Get file owner username | `stat -f '%Su'` |
| `chattr +a` / `lsattr` | Append-only audit log | `chflags sappnd` / `ls -lO` |

A macOS port would add OS detection and branch these three calls. The allowlist logic, root ownership check, sudoers entry, and overall security model are otherwise identical.

Note: `chflags sappnd` (system append) requires root and behaves similarly to `chattr +a`, but enforcement consistency varies across macOS versions. The append-only guarantee is weaker than on Linux.

### Windows

Not viable for native Windows. The `sudo`/`sudoers` privilege model, POSIX file ownership, and filesystem attribute flags (`chattr`) have no equivalents on Windows.

Under WSL (Windows Subsystem for Linux), agent-sudo works identically to Linux — WSL runs a real Linux kernel with real sudoers.
