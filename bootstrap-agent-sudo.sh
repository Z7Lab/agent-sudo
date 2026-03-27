#!/bin/bash
# bootstrap-agent-sudo.sh — install agent-sudo on a machine
#
# Usage:
#   sudo bash bootstrap-agent-sudo.sh                          # Interactive
#   sudo bash bootstrap-agent-sudo.sh --auto <user> <source>   # Non-interactive (project bootstraps)
#
# Interactive mode: auto-detects user (from SUDO_USER) and source script (next to this file).
# --auto mode: takes user and source script as arguments, no confirmations.
#
# What it does:
#   1. Creates /opt/agent-sudo/ directory structure
#   2. Installs the agent-sudo gatekeeper script (root:root 755)
#   3. Creates symlink at /usr/local/bin/agent-sudo
#   4. Creates sudoers entry for the specified user
#   5. Sets up append-only audit log

set -e

INSTALL_DIR="/opt/agent-sudo"
SUDOERS_FILE="/etc/sudoers.d/agent-sudo"

# ── Colors and formatting ──
BOLD='\033[1m'
DIM='\033[2m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
RED='\033[0;31m'
CYAN='\033[0;36m'
RESET='\033[0m'

info()    { echo -e "  ${CYAN}▸${RESET} $1"; }
ok()      { echo -e "  ${GREEN}✓${RESET} $1"; }
warn()    { echo -e "  ${YELLOW}!${RESET} $1"; }
fail()    { echo -e "  ${RED}✗${RESET} $1"; }
skip()    { echo -e "  ${DIM}↷ $1${RESET}"; }
detail()  { echo -e "    ${DIM}$1${RESET}"; }

confirm() {
    local prompt="$1"
    local default="${2:-n}"
    if [ "$default" = "y" ]; then
        read -rp "$(echo -e "  ${BOLD}$prompt${RESET} [Y/n] ")" REPLY
        [[ ! "$REPLY" =~ ^[Nn]$ ]]
    else
        read -rp "$(echo -e "  ${BOLD}$prompt${RESET} [y/N] ")" REPLY
        [[ "$REPLY" =~ ^[Yy]$ ]]
    fi
}

# ── Validate ──

if [ "$EUID" -ne 0 ]; then
    echo -e "${RED}ERROR:${RESET} Run as root (sudo bash bootstrap-agent-sudo.sh)"
    exit 1
fi

# ── Determine mode ──

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
INTERACTIVE=true

if [ "${1:-}" = "--auto" ]; then
    INTERACTIVE=false
    shift
    if [ $# -lt 2 ]; then
        echo "ERROR: --auto requires <user> and <source-script>" >&2
        echo "Usage: sudo bash bootstrap-agent-sudo.sh --auto <user> <source-script>" >&2
        exit 1
    fi
    TARGET_USER="$1"
    SOURCE_SCRIPT="$2"
else
    TARGET_USER="${SUDO_USER:-$(logname 2>/dev/null || echo "")}"
    SOURCE_SCRIPT="$SCRIPT_DIR/agent-sudo"
fi

if [ -z "$TARGET_USER" ] || [ "$TARGET_USER" = "root" ]; then
    echo -e "${RED}ERROR:${RESET} Cannot detect calling user. Run with: sudo bash bootstrap-agent-sudo.sh"
    exit 1
fi

if ! id "$TARGET_USER" &>/dev/null; then
    echo -e "${RED}ERROR:${RESET} User '$TARGET_USER' does not exist"
    exit 1
fi

if [ ! -f "$SOURCE_SCRIPT" ]; then
    echo -e "${RED}ERROR:${RESET} agent-sudo script not found: $SOURCE_SCRIPT"
    if [ "$INTERACTIVE" = true ]; then
        detail "Expected: $SCRIPT_DIR/agent-sudo"
        detail "Place the agent-sudo script next to this bootstrap script."
    fi
    exit 1
fi

# ── Parse arguments (interactive mode) ──

if [ "$INTERACTIVE" = true ]; then
    while [[ $# -gt 0 ]]; do
        case $1 in
            --help|-h)
                echo "Usage: sudo bash bootstrap-agent-sudo.sh"
                echo ""
                echo "Install agent-sudo — scoped privilege escalation for AI agents."
                echo "Each step shows what it will do and asks for confirmation."
                echo ""
                echo "Options:"
                echo "  --auto <user> <source>  Non-interactive (for project bootstrap scripts)"
                echo "  --help, -h              Show this help message"
                exit 0
                ;;
            *) echo -e "${RED}Unknown option:${RESET} $1 (use --help for usage)"; exit 1 ;;
        esac
    done
fi

# ══════════════════════════════════════════════════════════════════════

if [ "$INTERACTIVE" = true ]; then
    echo ""
    echo -e "${BOLD}╔══════════════════════════════════════════════╗${RESET}"
    echo -e "${BOLD}║     agent-sudo — Bootstrap Setup             ║${RESET}"
    echo -e "${BOLD}╚══════════════════════════════════════════════╝${RESET}"
    echo ""
    echo "  Scoped privilege escalation for AI agents."
    echo "  The agent runs commands through agent-sudo instead of sudo directly."
    echo "  agent-sudo checks an allowlist, verifies root ownership, and logs everything."
    echo ""
    echo -e "  User: ${BOLD}$TARGET_USER${RESET}"
    if [ -f "$INSTALL_DIR/agent-sudo" ]; then
        echo -e "  Status: ${GREEN}already installed${RESET}"
    else
        echo -e "  Status: ${YELLOW}not installed${RESET}"
    fi
    echo ""
fi

# ══════════════════════════════════════════════════════════════════════
# Step 1: Create directory structure
# ══════════════════════════════════════════════════════════════════════

if [ "$INTERACTIVE" = true ]; then
    echo -e "${BOLD}── Step 1: Directory Structure ──${RESET}"
    echo ""
    info "agent-sudo needs a directory for the gatekeeper script, allowlist configs, and logs."
    echo ""
fi

if [ -d "$INSTALL_DIR" ] && [ -d "$INSTALL_DIR/allowed.d" ] && [ -d "$INSTALL_DIR/log" ]; then
    if [ "$INTERACTIVE" = true ]; then
        ok "Directory structure already exists"
        detail "$INSTALL_DIR/"
        detail "$INSTALL_DIR/allowed.d/"
        detail "$INSTALL_DIR/log/"
        echo ""
    fi
else
    if [ "$INTERACTIVE" = true ]; then
        info "Will create:"
        detail "$INSTALL_DIR/              (755 root:root)"
        detail "$INSTALL_DIR/allowed.d/    (755 root:root)"
        detail "$INSTALL_DIR/log/          (755 root:root)"
        echo ""
        if ! confirm "Create directory structure?"; then
            fail "Directory structure is required. Exiting."
            exit 1
        fi
    fi
    mkdir -p "$INSTALL_DIR/allowed.d"
    mkdir -p "$INSTALL_DIR/log"
    chmod 755 "$INSTALL_DIR"
    chmod 755 "$INSTALL_DIR/allowed.d"
    chmod 755 "$INSTALL_DIR/log"
    if [ "$INTERACTIVE" = true ]; then
        ok "Created."
    fi
fi

# ══════════════════════════════════════════════════════════════════════
# Step 2: Install gatekeeper script
# ══════════════════════════════════════════════════════════════════════

if [ "$INTERACTIVE" = true ]; then
    echo ""
    echo -e "${BOLD}── Step 2: Gatekeeper Script ──${RESET}"
    echo ""
    info "The gatekeeper is the core of agent-sudo. It checks the allowlist,"
    info "verifies root ownership, logs the invocation, then runs the command."
    info "Root-owned — the agent can't modify it."
    echo ""
fi

if [ -f "$INSTALL_DIR/agent-sudo" ]; then
    if [ "$INTERACTIVE" = true ]; then
        ok "Gatekeeper already installed"
        detail "$INSTALL_DIR/agent-sudo"
        echo ""
        if confirm "Reinstall from source?"; then
            cp "$SOURCE_SCRIPT" "$INSTALL_DIR/agent-sudo"
            chmod 755 "$INSTALL_DIR/agent-sudo"
            chown root:root "$INSTALL_DIR/agent-sudo"
            ok "Reinstalled."
        else
            skip "Keeping existing"
        fi
    else
        cp "$SOURCE_SCRIPT" "$INSTALL_DIR/agent-sudo"
        chmod 755 "$INSTALL_DIR/agent-sudo"
        chown root:root "$INSTALL_DIR/agent-sudo"
    fi
else
    if [ "$INTERACTIVE" = true ]; then
        info "Will install:"
        detail "From: $SOURCE_SCRIPT"
        detail "To:   $INSTALL_DIR/agent-sudo  (755 root:root)"
        echo ""
        if ! confirm "Install gatekeeper?"; then
            fail "The gatekeeper is required. Exiting."
            exit 1
        fi
    fi
    cp "$SOURCE_SCRIPT" "$INSTALL_DIR/agent-sudo"
    chmod 755 "$INSTALL_DIR/agent-sudo"
    chown root:root "$INSTALL_DIR/agent-sudo"
    if [ "$INTERACTIVE" = true ]; then
        ok "Installed."
    fi
fi

# Install the manage script alongside the gatekeeper
MANAGE_SRC="$SCRIPT_DIR/agent-sudo-manage"
if [ -f "$MANAGE_SRC" ]; then
    cp "$MANAGE_SRC" "$INSTALL_DIR/agent-sudo-manage"
    chmod 755 "$INSTALL_DIR/agent-sudo-manage"
    chown root:root "$INSTALL_DIR/agent-sudo-manage"
    if [ "$INTERACTIVE" = true ]; then
        ok "Management script installed"
        detail "$INSTALL_DIR/agent-sudo-manage"
    fi
fi

# ══════════════════════════════════════════════════════════════════════
# Step 3: Symlinks
# ══════════════════════════════════════════════════════════════════════

if [ "$INTERACTIVE" = true ]; then
    echo ""
    echo -e "${BOLD}── Step 3: Symlinks ──${RESET}"
    echo ""
    info "Symlinks in /usr/local/bin/ so you can type 'agent-sudo' and 'agent-sudo-manage'"
    info "instead of the full paths."
    echo ""
fi

# agent-sudo symlink
if [ -L /usr/local/bin/agent-sudo ]; then
    if [ "$INTERACTIVE" = true ]; then
        ok "agent-sudo symlink exists"
        detail "/usr/local/bin/agent-sudo → $INSTALL_DIR/agent-sudo"
    fi
elif [ -f /usr/local/bin/agent-sudo ]; then
    if [ "$INTERACTIVE" = true ]; then
        warn "/usr/local/bin/agent-sudo exists but is not a symlink"
        if confirm "Replace with symlink?"; then
            rm -f /usr/local/bin/agent-sudo
            ln -s "$INSTALL_DIR/agent-sudo" /usr/local/bin/agent-sudo
            ok "Replaced with symlink."
        else
            skip "Keeping existing"
        fi
    else
        rm -f /usr/local/bin/agent-sudo
        ln -s "$INSTALL_DIR/agent-sudo" /usr/local/bin/agent-sudo
    fi
else
    if [ "$INTERACTIVE" = true ]; then
        info "Will create:"
        detail "/usr/local/bin/agent-sudo → $INSTALL_DIR/agent-sudo"
        detail "/usr/local/bin/agent-sudo-manage → $INSTALL_DIR/agent-sudo-manage"
        echo ""
        if ! confirm "Create symlinks?"; then
            skip "Skipped — use full paths instead"
        else
            ln -s "$INSTALL_DIR/agent-sudo" /usr/local/bin/agent-sudo
            ok "Created agent-sudo symlink."
        fi
    else
        ln -s "$INSTALL_DIR/agent-sudo" /usr/local/bin/agent-sudo
    fi
fi

# agent-sudo-manage symlink
if [ -f "$INSTALL_DIR/agent-sudo-manage" ]; then
    if [ -L /usr/local/bin/agent-sudo-manage ]; then
        if [ "$INTERACTIVE" = true ]; then
            ok "agent-sudo-manage symlink exists"
            detail "/usr/local/bin/agent-sudo-manage → $INSTALL_DIR/agent-sudo-manage"
        fi
    elif [ ! -f /usr/local/bin/agent-sudo-manage ]; then
        ln -s "$INSTALL_DIR/agent-sudo-manage" /usr/local/bin/agent-sudo-manage
        if [ "$INTERACTIVE" = true ]; then
            ok "Created agent-sudo-manage symlink."
        fi
    fi
fi

# ══════════════════════════════════════════════════════════════════════
# Step 4: Sudoers entry
# ══════════════════════════════════════════════════════════════════════

if [ "$INTERACTIVE" = true ]; then
    echo ""
    echo -e "${BOLD}── Step 4: Sudoers ──${RESET}"
    echo ""
    info "This is the only sudoers entry the agent needs — ever."
    info "It allows ${BOLD}$TARGET_USER${RESET} to run agent-sudo as root."
    info "New projects don't touch sudoers — they drop config files in allowed.d/."
    echo ""
fi

SUDOERS_LINE="$TARGET_USER ALL=(root) NOPASSWD: $INSTALL_DIR/agent-sudo *"

if [ -f "$SUDOERS_FILE" ] && grep -qF "$TARGET_USER" "$SUDOERS_FILE"; then
    if [ "$INTERACTIVE" = true ]; then
        ok "Sudoers entry already exists for $TARGET_USER"
        detail "$SUDOERS_FILE"
        echo ""
        if confirm "Recreate sudoers entry?"; then
            grep -vF "$TARGET_USER" "$SUDOERS_FILE" > "${SUDOERS_FILE}.tmp" || true
            echo "$SUDOERS_LINE" >> "${SUDOERS_FILE}.tmp"
            mv "${SUDOERS_FILE}.tmp" "$SUDOERS_FILE"
            chmod 440 "$SUDOERS_FILE"
            if visudo -cf "$SUDOERS_FILE" &>/dev/null; then
                ok "Sudoers entry recreated."
            else
                rm -f "$SUDOERS_FILE"
                fail "Invalid sudoers file — removed. Please report this."
                exit 1
            fi
        else
            skip "Keeping existing"
        fi
    else
        # Non-interactive: update silently
        grep -vF "$TARGET_USER" "$SUDOERS_FILE" > "${SUDOERS_FILE}.tmp" || true
        echo "$SUDOERS_LINE" >> "${SUDOERS_FILE}.tmp"
        mv "${SUDOERS_FILE}.tmp" "$SUDOERS_FILE"
        chmod 440 "$SUDOERS_FILE"
        if ! visudo -cf "$SUDOERS_FILE" &>/dev/null; then
            rm -f "$SUDOERS_FILE"
            echo "ERROR: invalid sudoers file — removed. Please report this." >&2
            exit 1
        fi
    fi
else
    if [ "$INTERACTIVE" = true ]; then
        info "Will add to $SUDOERS_FILE:"
        detail "$SUDOERS_LINE"
        echo ""
        if ! confirm "Create sudoers entry?"; then
            fail "The sudoers entry is required for the agent. Exiting."
            exit 1
        fi
    fi
    if [ -f "$SUDOERS_FILE" ]; then
        echo "$SUDOERS_LINE" >> "$SUDOERS_FILE"
    else
        echo "$SUDOERS_LINE" > "$SUDOERS_FILE"
    fi
    chmod 440 "$SUDOERS_FILE"
    if visudo -cf "$SUDOERS_FILE" &>/dev/null; then
        if [ "$INTERACTIVE" = true ]; then
            ok "Sudoers entry created."
        fi
    else
        rm -f "$SUDOERS_FILE"
        if [ "$INTERACTIVE" = true ]; then
            fail "Invalid sudoers file — removed. Please report this."
        else
            echo "ERROR: invalid sudoers file — removed. Please report this." >&2
        fi
        exit 1
    fi
fi

# ══════════════════════════════════════════════════════════════════════
# Step 5: Audit log
# ══════════════════════════════════════════════════════════════════════

if [ "$INTERACTIVE" = true ]; then
    echo ""
    echo -e "${BOLD}── Step 5: Audit Log ──${RESET}"
    echo ""
    info "Every invocation (allowed and denied) is logged."
    info "The log is append-only — the agent can't modify or delete entries."
    echo ""
fi

LOG_FILE="$INSTALL_DIR/log/agent-sudo.log"

if [ -f "$LOG_FILE" ]; then
    LOG_ATTRS=$(lsattr "$LOG_FILE" 2>/dev/null || true)
    if echo "$LOG_ATTRS" | grep -q 'a'; then
        if [ "$INTERACTIVE" = true ]; then
            ok "Audit log exists and is append-only"
            detail "$LOG_FILE"
            echo ""
        fi
    else
        if [ "$INTERACTIVE" = true ]; then
            ok "Audit log exists"
            warn "Not append-only — the agent could clear it"
            if confirm "Set append-only flag?"; then
                chattr +a "$LOG_FILE" 2>/dev/null || true
                ok "Append-only flag set."
            else
                skip "Leaving as-is"
            fi
        else
            chattr +a "$LOG_FILE" 2>/dev/null || true
        fi
    fi
else
    if [ "$INTERACTIVE" = true ]; then
        info "Will create:"
        detail "$LOG_FILE  (644 root:root, append-only)"
        echo ""
        if ! confirm "Create audit log?"; then
            skip "Skipped — invocations won't be logged"
        else
            touch "$LOG_FILE"
            chmod 644 "$LOG_FILE"
            chattr +a "$LOG_FILE" 2>/dev/null || true
            ok "Created."
        fi
    else
        touch "$LOG_FILE"
        chmod 644 "$LOG_FILE"
        chattr +a "$LOG_FILE" 2>/dev/null || true
    fi
fi

# ══════════════════════════════════════════════════════════════════════
# Write log
# ══════════════════════════════════════════════════════════════════════

# ── Generate initial AGENT.md ──

AGENT_MD="$INSTALL_DIR/AGENT.md"
if [ -f "$INSTALL_DIR/agent-sudo-manage" ]; then
    # Generate initial AGENT.md (agent-sudo-manage will maintain it after this)
    {
        echo "# agent-sudo — Allowed Commands"
        echo ""
        echo "This file is auto-generated by \`agent-sudo-manage\`. Do not edit manually."
        echo ""
        echo "Run commands via \`agent-sudo\`:"
        echo ""
        echo "\`\`\`"
        echo "agent-sudo /path/to/command [args...]"
        echo "\`\`\`"
        echo ""
        echo "If a command is rejected, ask the user to add it:"
        echo ""
        echo "\`\`\`"
        echo "sudo agent-sudo-manage add <project> /path/to/command"
        echo "\`\`\`"
        echo ""
        echo "Use \`agent-sudo --list\` to see this list, or \`agent-sudo --help\` for usage."
        echo ""
        echo "No commands are currently allowed."
        echo ""
        echo "---"
        echo ""
        echo "Generated: $(date '+%Y-%m-%d %H:%M:%S')"
    } > "$AGENT_MD"
    chmod 644 "$AGENT_MD"
    if [ "$INTERACTIVE" = true ]; then
        ok "Generated $AGENT_MD"
    fi
else
    # No manage script — create a minimal AGENT.md
    {
        echo "# agent-sudo — Allowed Commands"
        echo ""
        echo "No commands are currently allowed."
        echo ""
        echo "Run \`agent-sudo --list\` to check, or \`agent-sudo --help\` for usage."
    } > "$AGENT_MD"
    chmod 644 "$AGENT_MD"
fi

# ── Write bootstrap log ──

BOOTSTRAP_LOG="$INSTALL_DIR/bootstrap.log"
{
    echo "Bootstrap: agent-sudo"
    echo "Date:      $(date '+%Y-%m-%d %H:%M:%S')"
    echo "User:      $TARGET_USER"
    echo "Hostname:  $(hostname)"
    echo ""
    echo "Files created/modified:"
    echo "  $INSTALL_DIR/agent-sudo              gatekeeper script (755 root:root)"
    echo "  $INSTALL_DIR/agent-sudo-manage       management script (755 root:root)"
    echo "  $INSTALL_DIR/AGENT.md                allowed commands for agents (644 root:root)"
    echo "  $INSTALL_DIR/allowed.d/              allowlist configs (root:root)"
    echo "  $INSTALL_DIR/log/agent-sudo.log      audit log (append-only)"
    echo "  /usr/local/bin/agent-sudo            symlink"
    echo "  /usr/local/bin/agent-sudo-manage     symlink"
    echo "  $SUDOERS_FILE              sudoers entry"
    echo ""
    echo "Sudoers rule:"
    echo "  $TARGET_USER ALL=(root) NOPASSWD: $INSTALL_DIR/agent-sudo *"
    echo ""
    echo "Manage allowlists:"
    echo "  sudo agent-sudo-manage add <project> /path/to/command"
    echo "  sudo agent-sudo-manage remove <project> /path/to/command"
    echo "  agent-sudo-manage list"
    echo "  agent-sudo-manage log"
    echo "  agent-sudo-manage projects"
    echo ""
    echo "Agent usage:"
    echo "  agent-sudo /path/to/allowed/command [args...]"
    echo "  agent-sudo --list"
    echo "  agent-sudo --help"
} > "$BOOTSTRAP_LOG"
chmod 644 "$BOOTSTRAP_LOG"

# ══════════════════════════════════════════════════════════════════════
# Summary
# ══════════════════════════════════════════════════════════════════════

if [ "$INTERACTIVE" = true ]; then
    echo ""
    echo -e "${BOLD}╔══════════════════════════════════════════════╗${RESET}"
    echo -e "${BOLD}║           agent-sudo — Installed             ║${RESET}"
    echo -e "${BOLD}╚══════════════════════════════════════════════╝${RESET}"
    echo ""
    echo -e "  ${BOLD}Files:${RESET}"
    detail "$INSTALL_DIR/agent-sudo              gatekeeper (755 root:root)"
    detail "$INSTALL_DIR/agent-sudo-manage       management tool (755 root:root)"
    detail "$INSTALL_DIR/AGENT.md                allowed commands (644, auto-generated)"
    detail "$INSTALL_DIR/allowed.d/              allowlist configs (root:root)"
    detail "$INSTALL_DIR/log/agent-sudo.log      audit log (append-only)"
    detail "/usr/local/bin/agent-sudo            symlink"
    detail "/usr/local/bin/agent-sudo-manage     symlink"
    detail "$SUDOERS_FILE              sudoers entry"
    echo ""
    echo -e "  ${BOLD}Log:${RESET} $BOOTSTRAP_LOG"
    echo ""
    echo -e "  ${BOLD}Manage allowlists:${RESET}"
    detail "sudo agent-sudo-manage add <project> /path/to/command"
    detail "sudo agent-sudo-manage remove <project> /path/to/command"
    detail "agent-sudo-manage list"
    detail "agent-sudo-manage log"
    echo ""
    echo -e "  ${BOLD}Agent runs:${RESET}"
    detail "agent-sudo /path/to/allowed/command [args...]"
    detail "agent-sudo --list    (see allowed commands)"
    detail "agent-sudo --help    (usage)"
    echo ""
    info "No commands are allowed yet — add allowlist configs per project."
    echo ""
else
    echo "agent-sudo installed: $INSTALL_DIR/agent-sudo"
    echo "manage: $INSTALL_DIR/agent-sudo-manage"
    echo "agent_md: $AGENT_MD"
    echo "symlink: /usr/local/bin/agent-sudo"
    echo "symlink: /usr/local/bin/agent-sudo-manage"
    echo "sudoers: $TARGET_USER via $SUDOERS_FILE"
    echo "log: $LOG_FILE (append-only)"
    echo "bootstrap_log: $BOOTSTRAP_LOG"
fi
