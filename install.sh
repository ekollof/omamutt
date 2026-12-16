#!/usr/bin/env bash
# install.sh — install omamutt: NeoMutt dependencies + config deployment.
#
#   ./install.sh                     install/update packages + config + sync timer
#   ./install.sh --dry-run           print everything, change nothing
#   ./install.sh --no-packages       config only (e.g. in a sandbox/fake $HOME)
#   ./install.sh --keep-config       never overwrite differing config files
#                                    (default: back them up, then update — see below)
#   ./install.sh --skip-migrate      don't auto-adopt unmanaged legacy accounts
#   ./install.sh --migrate           adopt existing hand-written accounts into
#                                    mutt-account registries. This also happens
#                                    automatically when unmanaged accounts are
#                                    found; with registries present, managed
#                                    config is simply re-rendered instead.
#   ./install.sh --skip-pass-setup   don't run the guided pass/GPG setup
#                                    (mutt-account setup-pass does it on demand)
#   ./install.sh --skip-symlink      don't symlink mutt-account into ~/.local/bin
#   ./install.sh --skip-systemd      don't install/enable the mbsync timer
#   ./install.sh --yes               never prompt
#
# Re-running updates the running config. Any existing file that differs from
# the shipped template is first backed up to <file>.bak.<timestamp> next to
# it, then replaced. Afterwards the account config is reconciled:
# `mutt-account regenerate` re-renders all managed sections from the
# registries, or — if there are no registries yet but hand-written
# accounts/<id>.muttrc files exist — `mutt-account migrate` adopts them
# (backing up everything it rewrites to ~/.config/mutt/backups/<timestamp>/).
# --keep-config restores the old never-overwrite behaviour; --force-config
# is accepted for compatibility (backup+replace is now the default).
# Re-running is safe and idempotent when nothing changed.
#
# Targets (all under $HOME / XDG_CONFIG_HOME, so it is sandbox-testable):
#   packages      via pacman -S --needed (Arch/Omarchy)
#   ~/.config/mutt/**            from config/mutt/ (+ bin/mutt-account, add-account)
#   ~/.config/systemd/user/      mbsync.service + mbsync.timer (every 5 min)
#   ~/.msmtprc / ~/.mbsyncrc     skeletons only if missing (msmtprc 0600)
#   ~/.config/notmuch/default/config   skeleton only if no notmuch config exists
#   ~/.cache/mutt/bodies (headers is neomutt's cache file), ~/Mail

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
MUTT_DIR="$CONFIG_HOME/mutt"
TS="$(date +%Y%m%d-%H%M%S)"

DRY_RUN=no
ASSUME_YES=no
NO_PACKAGES=no
SKIP_SYSTEMD=no
SKIP_PASS_SETUP=no
SKIP_SYMLINK=no
KEEP_CONFIG=no
SKIP_MIGRATE=no
MIGRATE=no

# binary -> purpose (packages are Arch names)
PACKAGES=(
    neomutt     # NeoMutt itself
    isync       # mbsync (IMAP -> Maildir sync)
    msmtp       # SMTP sending (per-account, via ~/.msmtprc)
    notmuch     # indexing/search (Maildir database at ~/Mail)
    pass        # password store (account passwords)
    gnupg       # pass backend
    pinentry    # passphrase prompts for gpg/pass (curses by default; gtk/qt/gnome3 included)
    neovim      # editor (compose, view source)
    elinks      # HTML mail rendering (mailcap + view-html)
    urlscan     # extract/open URLs from messages
    chafa       # inline image rendering (Kitty graphics)
    libnotify   # notify-send (new-mail notifications)
    xdg-utils   # xdg-open (PDFs, attachments)
    poppler     # pdftotext (mailcap fallback rendering)
    python3     # helper scripts (archive-message, view-html, mutt-account)
)

usage() {
    awk 'NR==1{next} /^set -euo/{exit} {sub(/^# ?/,""); print}' "${BASH_SOURCE[0]}"
}

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=yes ;;
        --yes|-y) ASSUME_YES=yes ;;
        --no-packages) NO_PACKAGES=yes ;;
        --skip-systemd) SKIP_SYSTEMD=yes ;;
        --skip-pass-setup) SKIP_PASS_SETUP=yes ;;
        --skip-symlink) SKIP_SYMLINK=yes ;;
        --force-config) ;;  # accepted for compatibility; backup+replace is the default
        --keep-config) KEEP_CONFIG=yes ;;
        --skip-migrate) SKIP_MIGRATE=yes ;;
        --migrate) MIGRATE=yes ;;
        -h|--help) usage; exit 0 ;;
        *) echo "install.sh: unknown flag: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

say()  { printf '%s\n' "$*"; }
warn() { printf 'install.sh: warning: %s\n' "$*" >&2; }

run() {
    if [ "$DRY_RUN" = yes ]; then
        printf '  [dry-run] %s\n' "$*"
    else
        printf '  + %s\n' "$*"
        "$@"
    fi
}

confirm() {
    [ "$ASSUME_YES" = yes ] && return 0
    [ "$DRY_RUN" = yes ] && return 0
    [ -t 0 ] || return 1
    local ans
    read -rp "$1 [y/N]: " ans
    [[ "$ans" =~ ^[Yy] ]]
}

KEPT=()
BACKED_UP=()
INSTALLED=0

# install_file <src> <dest> [mode]
install_file() {
    local src="$1" dest="$2" mode="${3:-}"
    if [ ! -e "$dest" ]; then
        run mkdir -p "$(dirname "$dest")"
        run cp "$src" "$dest"
        if [ -n "$mode" ]; then run chmod "$mode" "$dest"; fi
        INSTALLED=$((INSTALLED + 1))
    elif cmp -s "$src" "$dest"; then
        say "  ok (unchanged) $dest"
    elif [ "$KEEP_CONFIG" = yes ]; then
        KEPT+=("$dest")
        say "  keep (--keep-config) $dest"
    else
        # Update policy: an existing differing (possibly unmanaged/hand-edited)
        # file is backed up next to itself first, then replaced.
        run cp "$dest" "$dest.bak.$TS"
        run cp "$src" "$dest"
        if [ -n "$mode" ]; then run chmod "$mode" "$dest"; fi
        BACKED_UP+=("$dest")
        say "  updated (backup: $dest.bak.$TS) $dest"
        INSTALLED=$((INSTALLED + 1))
    fi
}

# ── 1. packages ──────────────────────────────────────────────────────────────

if [ "$NO_PACKAGES" = yes ]; then
    say "── packages skipped (--no-packages)"
elif command -v pacman >/dev/null 2>&1; then
    say "── packages: ${PACKAGES[*]}"
    missing=()
    for p in "${PACKAGES[@]}"; do
        pacman -Q "$p" >/dev/null 2>&1 || missing+=("$p")
    done
    if [ "${#missing[@]}" -eq 0 ]; then
        say "  all packages already installed"
    elif [ "$DRY_RUN" = yes ]; then
        run sudo pacman -S --needed --noconfirm "${missing[@]}"
    elif confirm "Install missing packages (${missing[*]}) via pacman?"; then
        sudo pacman -S --needed --noconfirm "${missing[@]}"
    else
        warn "skipped package install; missing: ${missing[*]}"
        warn "install manually: sudo pacman -S ${missing[*]}"
    fi
else
    warn "pacman not found — install these manually, then re-run with --no-packages:"
    warn "  ${PACKAGES[*]}"
    if [ "$DRY_RUN" != yes ]; then
        exit 1
    fi
fi

# ── 1b. pass/GPG setup ───────────────────────────────────────────────────────
# Passwords are stored via `pass`, which needs a GPG keypair + `pass init`.
# The manager walks the user through it (key generation offers its own
# prompts via gpg); non-interactively it just prints the manual commands.
# Failure here never aborts the install — mutt-account re-offers the guided
# setup whenever a password actually needs storing.

if [ "$SKIP_PASS_SETUP" = yes ]; then
    say "── pass setup skipped (--skip-pass-setup)"
elif ! command -v pinentry >/dev/null 2>&1; then
    # gpg-agent's compiled-in default is the `pinentry` binary specifically;
    # a lone variant (pinentry-curses/-gtk/…) does not satisfy it.
    warn "pinentry not found on PATH after the package step — gpg passphrase prompts will fail."
    warn "Install it (re-run install.sh interactively, or):  sudo pacman -S pinentry"
    warn "Then run the guided setup:  $SCRIPT_DIR/bin/mutt-account setup-pass"
elif ! command -v pass >/dev/null 2>&1 || ! command -v gpg >/dev/null 2>&1; then
    warn "pass/gnupg not available yet — skipping guided setup; after installing dependencies run:"
    warn "  $SCRIPT_DIR/bin/mutt-account setup-pass"
elif [ -f "${PASSWORD_STORE_DIR:-$HOME/.password-store}/.gpg-id" ] \
     && gpg --list-secret-keys --with-colons 2>/dev/null | grep -q '^sec:'; then
    say "── pass/GPG setup: already set up — skipping"
else
    say "── pass/GPG setup"
    setup_args=()
    [ "$DRY_RUN" = yes ] && setup_args+=(--dry-run)
    [ "$ASSUME_YES" = yes ] && setup_args+=(--yes)
    if ! "$SCRIPT_DIR/bin/mutt-account" "${setup_args[@]}" setup-pass; then
        if [ "$DRY_RUN" = yes ]; then
            warn "pass is not set up (see --dry-run output above)"
        else
            warn "pass is not set up yet — run \`mutt-account setup-pass\` (guided) any time"
        fi
    fi
fi

# ── 2. config tree ───────────────────────────────────────────────────────────

say "── config: $SCRIPT_DIR/config/mutt -> $MUTT_DIR"
# NOTE: ~/.cache/mutt/headers is NeoMutt's single-file header cache (not a
# directory) — only create its parent; neomutt creates/manages the file.
run mkdir -p "$MUTT_DIR/accounts" "$MUTT_DIR/accounts.d" "$MUTT_DIR/scripts" \
             "$CONFIG_HOME/systemd/user" \
             "$HOME/.cache/mutt" "$HOME/.cache/mutt/bodies" \
             "$HOME/Mail"

while IFS= read -r -d '' src; do
    rel="${src#"$SCRIPT_DIR/config/mutt"/}"
    install_file "$src" "$MUTT_DIR/$rel"
done < <(find "$SCRIPT_DIR/config/mutt" -type f -print0 | sort -z)

# account manager (source of truth: bin/)
install_file "$SCRIPT_DIR/bin/mutt-account" "$MUTT_DIR/scripts/mutt-account" 0755
install_file "$SCRIPT_DIR/bin/add-account" "$MUTT_DIR/scripts/add-account" 0755

if [ "$DRY_RUN" != yes ]; then
    chmod +x "$MUTT_DIR"/scripts/* 2>/dev/null || true
elif [ -d "$MUTT_DIR/scripts" ]; then
    say "  [dry-run] chmod +x $MUTT_DIR/scripts/*"
fi

# ── 2b. PATH symlink for mutt-account ────────────────────────────────────────

BIN_DIR="${XDG_BIN_HOME:-$HOME/.local/bin}"
LINK="$BIN_DIR/mutt-account"
TARGET="$MUTT_DIR/scripts/mutt-account"
LINK_HINT=""

if [ "$SKIP_SYMLINK" = yes ]; then
    say "── PATH symlink skipped (--skip-symlink)"
    LINK_HINT="link it yourself: ln -s $TARGET $LINK"
elif [ -L "$LINK" ]; then
    if [ "$(readlink "$LINK")" = "$TARGET" ]; then
        say "── PATH symlink: ok (already linked) $LINK"
        LINK_HINT="on PATH via $LINK"
    else
        KEPT+=("$LINK")
        warn "$LINK already exists and points elsewhere ($(readlink "$LINK")) — keeping it;"
        warn "remove it and re-run install.sh to link $TARGET"
        LINK_HINT="pre-existing $LINK kept (see warning above)"
    fi
elif [ -e "$LINK" ]; then
    say "── PATH symlink: $LINK"
    run cp "$LINK" "$LINK.bak.$TS"
    run rm -f "$LINK"
    run ln -s "$TARGET" "$LINK"
    BACKED_UP+=("$LINK")
    say "  updated (backup: $LINK.bak.$TS) $LINK -> $TARGET"
    LINK_HINT="on PATH via $LINK"
else
    say "── PATH symlink: $LINK"
    run mkdir -p "$BIN_DIR"
    run ln -s "$TARGET" "$LINK"
    say "  linked $LINK -> $TARGET"
    LINK_HINT="on PATH via $LINK"
fi

if [ "$SKIP_SYMLINK" != yes ]; then
    case ":$PATH:" in
        *":$BIN_DIR:"*) ;;
        *) warn "$BIN_DIR is not on your PATH — add it (e.g. export PATH=\"$BIN_DIR:\$PATH\") or move the symlink" ;;
    esac
fi

# ── 3. skeletons (only if missing) ───────────────────────────────────────────

say "── skeletons"
if [ ! -e "$HOME/.msmtprc" ]; then
    if [ "$DRY_RUN" = yes ]; then
        say "  [dry-run] create $HOME/.msmtprc (0600, defaults stanza)"
    else
        cat > "$HOME/.msmtprc" <<'EOF'
# ~/.msmtprc — per-account blocks are managed by mutt-account
# (appended below the "defaults" stanza). Do not edit account blocks by hand;
# use `mutt-account add|edit|delete`.
defaults
auth on
tls on
tls_trust_file /etc/ssl/certs/ca-certificates.crt
logfile %h/.cache/msmtp.log
EOF
        chmod 0600 "$HOME/.msmtprc"
        touch "$HOME/.cache/msmtp.log" 2>/dev/null || true
        say "  created $HOME/.msmtprc"
    fi
else
    say "  ok (exists) $HOME/.msmtprc"
fi

if [ ! -e "$HOME/.mbsyncrc" ]; then
    if [ "$DRY_RUN" = yes ]; then
        say "  [dry-run] create $HOME/.mbsyncrc (managed sections arrive with the first account)"
    else
        cat > "$HOME/.mbsyncrc" <<EOF
# ~/.mbsyncrc — sync with: mbsync -a
# Per-account IMAPAccount/Store/Channel blocks are managed by mutt-account
# between ">>> omamutt accounts >>>" markers; add accounts with:
#   mutt-account add
EOF
        say "  created $HOME/.mbsyncrc"
    fi
else
    say "  ok (exists) $HOME/.mbsyncrc"
fi

NOTMUCH_CFG="$CONFIG_HOME/notmuch/default/config"
if [ ! -e "$HOME/.notmuch-config" ] && [ ! -e "$NOTMUCH_CFG" ]; then
    if [ "$DRY_RUN" = yes ]; then
        say "  [dry-run] create $NOTMUCH_CFG (database.path=$HOME/Mail)"
    else
        mkdir -p "$(dirname "$NOTMUCH_CFG")"
        cat > "$NOTMUCH_CFG" <<EOF
# notmuch configuration (created by omamutt install.sh)
# Database path is the root of all Maildirs (~/Mail/<account>/...).
[database]
path=$HOME/Mail

[user]
# TODO: set your name/address so notmuch attributes replies correctly.
#name=
#primary_email=
#other_email=

[new]
ignore=.uidvalidity;.mbsyncstate;.mbsyncstate.lock;.mbsyncstate.journal;.nnmaildir

[maildir]
synchronize_flags=true
EOF
        say "  created $NOTMUCH_CFG (set user.name/primary_email)"
    fi
else
    say "  ok (exists) notmuch config"
fi

# ── 4. systemd user timer: mbsync every 5 min + notmuch new ─────────────────

if [ "$SKIP_SYSTEMD" = yes ]; then
    say "── systemd skipped (--skip-systemd)"
else
    say "── systemd user units"
    for unit in mbsync.service mbsync.timer; do
        install_file "$SCRIPT_DIR/config/systemd/user/$unit" \
                     "$CONFIG_HOME/systemd/user/$unit"
    done
    if command -v systemctl >/dev/null 2>&1; then
        run systemctl --user daemon-reload
        if [ "$DRY_RUN" = yes ]; then
            say "  [dry-run] systemctl --user enable --now mbsync.timer"
        elif systemctl --user enable --now mbsync.timer >/dev/null 2>&1; then
            say "  enabled mbsync.timer (sync every 5 minutes)"
        else
            warn "could not enable mbsync.timer; enable it with:"
            warn "  systemctl --user enable --now mbsync.timer"
        fi
    else
        warn "systemctl not found; install the units in $CONFIG_HOME/systemd/user/ manually"
    fi
fi

# ── 5. reconcile accounts ----------------------------------------------------
# After deploying/updating templates, bring the managed account config back
# in sync: re-render from registries when they exist, otherwise adopt any
# unmanaged hand-written accounts (migrate backs up everything it rewrites).

MA="$MUTT_DIR/scripts/mutt-account"

run_manager() {  # <subcommand> — always non-interactive under install.sh
    if [ "$DRY_RUN" = yes ]; then
        if [ -x "$MA" ]; then
            "$MA" --dry-run "$@" --yes
        else
            printf '  [dry-run] %s %s\n' "$MA" "$*"
        fi
    else
        "$MA" "$@" --yes
    fi
}

if [ -x "$MA" ] || [ "$DRY_RUN" = yes ]; then
    have_registries=no
    if compgen -G "$MUTT_DIR/accounts.d/*.account" >/dev/null 2>&1; then
        have_registries=yes
    fi
    have_legacy=no
    if compgen -G "$MUTT_DIR/accounts/*.muttrc" >/dev/null 2>&1; then
        have_legacy=yes
    fi

    if [ "$have_registries" = yes ] && [ "$KEEP_CONFIG" != yes ]; then
        say "── regenerating managed config from account registries"
        run_manager regenerate || \
            warn "regenerate failed (see above); backups were taken before any write"
    elif [ "$have_legacy" = yes ] && { [ "$MIGRATE" = yes ] || \
         { [ "$KEEP_CONFIG" != yes ] && [ "$SKIP_MIGRATE" != yes ]; }; }; then
        say "── unmanaged accounts found — adopting them into registries (backed up first)"
        run_manager migrate || \
            warn "migration failed (see above); config was backed up before any write"
    elif [ "$MIGRATE" = yes ]; then
        say "── migrating existing accounts into mutt-account registries"
        run_manager migrate || \
            warn "migration failed (see above); config was backed up before any write"
    fi
elif [ "$MIGRATE" = yes ]; then
    warn "mutt-account not installed at $MA — skipping account migration"
fi

# ── summary ──────────────────────────────────────────────────────────────────

say ""
if [ "$DRY_RUN" = yes ]; then
    say "Dry run complete — nothing was written."
else
    say "Install complete (${INSTALLED} file(s) written)."
fi
if [ "${#BACKED_UP[@]}" -gt 0 ]; then
    if [ "$DRY_RUN" = yes ]; then
        say "Would update these existing files (backing each up to <file>.bak.$TS first):"
    else
        say "Updated these existing files (previous versions backed up alongside as <file>.bak.$TS;"
        say "managed-section rewrites additionally backed up under $MUTT_DIR/backups/<timestamp>/):"
    fi
    printf '  %s\n' "${BACKED_UP[@]}"
fi
if [ "${#KEPT[@]}" -gt 0 ]; then
    say "Kept existing files (not overwritten; --keep-config and pre-existing symlinks — see warnings above):"
    printf '  %s\n' "${KEPT[@]}"
fi
say ""
say "Next steps:"
say "  1. Passwords:  pass init <your-keyid>   (once), then per account:"
say "                 $MUTT_DIR/scripts/mutt-account add            # interactive wizard"
say "                 $MUTT_DIR/scripts/mutt-account add --id work --email … --imap-host …"
say "                 (or: mutt-account migrate   to adopt accounts that already exist)"
say "  2. Manage:     mutt-account list | show <id> | edit <id> | delete <id> | doctor | update"
say "                 ($LINK_HINT)"
say "  3. Sync/index: mbsync -a && notmuch new     (or wait for mbsync.timer)"
say "  4. Launch:     neomutt   (F-keys switch accounts; see muttrc managed block)"
