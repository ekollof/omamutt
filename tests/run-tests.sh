#!/usr/bin/env bash
# Sandbox tests for install.sh + mutt-account. Uses a fake $HOME and a stub
# `pass` on PATH; never touches the real config, network, or packages.
# Exits non-zero on the first failed assertion (keeping the sandbox for debug).

set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BASE="$(mktemp -d /tmp/opencode/omamutt-test.XXXXXX)"
PASS_LOG="$BASE/pass.log"
export PASS_LOG
GPG_LOG="$BASE/gpg.log"
export GPG_LOG
FAILURES=0

say() { printf '\n== %s\n' "$*"; }
fail() {
    printf 'FAIL: %s\n' "$*" >&2
    FAILURES=$((FAILURES + 1))
    echo "sandbox kept at: $BASE"
    exit 1
}
ok() { printf '  ok: %s\n' "$*"; }

assert_contains() { # <file> <pattern> <label>
    grep -q -- "$2" "$1" 2>/dev/null && ok "$3" || fail "$3 (pattern '$2' not in $1)"
}
assert_not_contains() {
    grep -q -- "$2" "$1" 2>/dev/null && fail "$3 (pattern '$2' unexpectedly in $1)" || ok "$3"
}
assert_exists() { [ -e "$1" ] && ok "$2" || fail "$2 (missing: $1)"; }
assert_not_exists() { [ ! -e "$1" ] && ok "$2" || fail "$2 (unexpected: $1)"; }
assert_rc() { # <expected> <actual> <label>
    [ "$1" = "$2" ] && ok "$3" || fail "$3 (rc=$2, want $1)"
}

# stub `pass`: logs every call, always succeeds, prints nothing for show
mkdir -p "$BASE/stubbin"
cat > "$BASE/stubbin/pass" <<'EOF'
#!/usr/bin/env bash
echo "pass $*" >> "$PASS_LOG"
case "${1:-}" in
    init)
        d="${PASSWORD_STORE_DIR:-$HOME/.password-store}"
        mkdir -p "$d"; printf '%s\n' "${2:-}" > "$d/.gpg-id" ;;
esac
exit 0
EOF
chmod +x "$BASE/stubbin/pass"
# shared gpg stub: always reports one secret key (phases A-D simulate a
# ready pass store; phase E shadows this with a stateful stub)
cat > "$BASE/stubbin/gpg" <<'EOF'
#!/usr/bin/env bash
echo "gpg $*" >> "$GPG_LOG"
for a in "$@"; do
    if [ "$a" = "--list-secret-keys" ]; then
        printf 'sec:u:255:22:STUBKEY1234567890:1700000000::u:::scESK::::::23::0:\n'
        printf 'fpr:::::::::ABCDEF0123456789ABCDEF0123456789ABCDEF01:\n'
        printf 'uid:u::::1700000000::X923456789::Stub User <stub@example.com>::::::::::\n'
        exit 0
    fi
done
exit 0
EOF
chmod +x "$BASE/stubbin/gpg"
printf '#!/usr/bin/env bash\nexit 0\n' > "$BASE/stubbin/pinentry"
chmod +x "$BASE/stubbin/pinentry"
cat > "$BASE/stubbin/gpg-connect-agent" <<'EOF'
#!/usr/bin/env bash
echo "gpg-connect-agent $*" >> "$GPG_LOG"
pf="$HOME/.gnupg/.test-agent-pid"
mkdir -p "$HOME/.gnupg"
[ -f "$pf" ] || echo 4242 > "$pf"
echo "D $(cat "$pf")"; echo "OK"; exit 0
EOF
cat > "$BASE/stubbin/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "$GPG_LOG"
case "$*" in
    *restart*gpg-agent*)
        pf="$HOME/.gnupg/.test-agent-pid"; mkdir -p "$HOME/.gnupg"
        [ -f "$pf" ] || echo 4242 > "$pf"
        echo $(( $(cat "$pf") + 1 )) > "$pf" ;;
esac
exit 0
EOF
cat > "$BASE/stubbin/pinentry-curses" <<'EOF'
#!/usr/bin/env bash
echo "pinentry-curses $*" >> "$GPG_LOG"
echo "OK Pleased to meet you"
read -r _line || true
echo "OK closing connection"
exit 0
EOF
chmod +x "$BASE/stubbin/gpg-connect-agent" "$BASE/stubbin/systemctl" "$BASE/stubbin/pinentry-curses"

setup_home() { # <dir>
    export HOME="$1"
    export XDG_CONFIG_HOME="$HOME/.config"
    mkdir -p "$HOME"
    export PATH="$BASE/stubbin:$PATH"
}

MA() { "$HOME/.config/mutt/scripts/mutt-account" "$@"; }

# ══ A. fresh install + add/edit/delete ═══════════════════════════════════════

say "A: sandbox home"
setup_home "$BASE/homeA"
MUTT="$HOME/.config/mutt"

say "A1: syntax"
bash -n "$REPO/install.sh" && bash -n "$REPO/bin/add-account" && ok "bash -n" \
    || fail "bash syntax"
python3 -m py_compile "$REPO/bin/mutt-account" && ok "py_compile" || fail "py_compile"
if grep -nE '\\[[:space:]]+$' "$REPO/install.sh" "$REPO/bin/add-account" >/dev/null 2>&1; then
    fail "trailing whitespace after backslash continuation in shell scripts"
else
    ok "no trailing-whitespace line continuations"
fi

say "A2: install --dry-run writes nothing"
"$REPO/install.sh" --dry-run --no-packages --yes >/dev/null 2>&1 \
    || fail "dry-run install exited non-zero"
assert_not_exists "$MUTT/muttrc" "dry-run: no muttrc"
assert_not_exists "$HOME/.msmtprc" "dry-run: no msmtprc"
assert_not_exists "$HOME/.local/bin/mutt-account" "dry-run: no PATH symlink"

say "A3: install (idempotent, keeps existing files)"
"$REPO/install.sh" --no-packages --yes --skip-pass-setup >/dev/null 2>&1 || fail "install failed"
assert_exists "$MUTT/muttrc" "muttrc deployed"
assert_contains "$MUTT/colors.muttrc" '^color index_number *default *default' "index numbers use terminal fg (not theme brightblack)"
assert_exists "$MUTT/scripts/mutt-account" "mutt-account deployed"
assert_exists "$MUTT/scripts/add-account" "add-account wrapper deployed"
[ -x "$MUTT/scripts/mutt-account" ] && ok "mutt-account executable" || fail "mutt-account not executable"
[ -L "$HOME/.local/bin/mutt-account" ] \
    && [ "$(readlink "$HOME/.local/bin/mutt-account")" = "$MUTT/scripts/mutt-account" ] \
    && ok "mutt-account symlinked into ~/.local/bin" || fail "PATH symlink missing/wrong"
[ "$(stat -c %a "$HOME/.msmtprc")" = 600 ] && ok "msmtprc mode 600" || fail "msmtprc mode != 600"
assert_exists "$HOME/.cache/mutt/bodies" "cache bodies dir created (headers is a neomutt-managed file, not a dir)"
"$REPO/install.sh" --no-packages --yes --skip-pass-setup >/dev/null 2>&1 || fail "second install failed"
if find "$MUTT" -name '*.bak.*' | grep -q .; then
    fail "second install created backups (not idempotent)"
else
    ok "second install: no clobber/backups"
fi

say "A3b: PATH symlink conflicts are kept; --skip-symlink opts out"
ln -sf /bin/true "$HOME/.local/bin/mutt-account"
"$REPO/install.sh" --no-packages --yes --skip-pass-setup >"$BASE/install-symlink.out" 2>&1 \
    || fail "install with conflicting symlink failed"
[ "$(readlink "$HOME/.local/bin/mutt-account")" = "/bin/true" ] \
    && ok "conflicting symlink kept" || fail "conflicting symlink was replaced"
assert_contains "$BASE/install-symlink.out" 'points elsewhere' "symlink conflict warned"
rm -f "$HOME/.local/bin/mutt-account"
"$REPO/install.sh" --no-packages --yes --skip-pass-setup --skip-symlink </dev/null >/dev/null 2>&1 \
    || fail "install --skip-symlink failed"
assert_not_exists "$HOME/.local/bin/mutt-account" "--skip-symlink leaves PATH untouched"
"$REPO/install.sh" --no-packages --yes --skip-pass-setup </dev/null >/dev/null 2>&1 \
    || fail "install recreating symlink failed"
[ -L "$HOME/.local/bin/mutt-account" ] \
    && ok "symlink recreated on re-run" || fail "symlink not recreated"

say "A4: add generic account (non-interactive)"
mkdir -p "$HOME/.password-store"
printf 'STUBKEY1234567890\n' > "$HOME/.password-store/.gpg-id"
MA add --id demo --realname "Demo User" --email demo@example.com \
    --imap-host imap.example.com --imap-user demo \
    --smtp-host smtp.example.com --smtp-user demo \
    --store-pass --yes </dev/null >/dev/null 2>&1 || fail "add demo failed"
assert_exists "$MUTT/accounts.d/demo.account" "registry written"
assert_exists "$MUTT/accounts/demo.muttrc" "local muttrc generated"
assert_exists "$MUTT/accounts/demo-imap.muttrc" "imap muttrc generated"
assert_exists "$HOME/Mail/demo/Inbox/cur" "Maildir tree created"
assert_contains "$HOME/.mbsyncrc" 'TLSType IMAPS' "mbsyncrc uses TLSType (not SSLType)"
assert_not_contains "$HOME/.mbsyncrc" 'SSLType' "no SSLType typo"
assert_contains "$HOME/.mbsyncrc" 'IMAPAccount demo' "mbsync account block"
assert_contains "$HOME/.msmtprc" 'account        demo' "msmtp account block"
assert_contains "$MUTT/muttrc" '<F1>' "F1 local macro allocated"
assert_contains "$MUTT/muttrc" '<F2>' "F2 imap macro allocated (pair)"
assert_not_contains "$MUTT/muttrc" '<F5> "<enter-command>source' "F5 not allocated to an account"
assert_contains "$MUTT/muttrc" 'source ~/.config/mutt/accounts/demo.muttrc' "default account sourced"
assert_contains "$MUTT/virtual-mailboxes.muttrc" 'path:demo/\*\*' "virtual mailbox for demo"
assert_contains "$PASS_LOG" 'pass insert -f email/imap.imap.example.com/demo' "pass insert called"
TERM=dumb neomutt -n -F "$MUTT/muttrc" -D >/dev/null 2>&1 \
    && ok "neomutt parses generated config" || fail "neomutt -D failed on generated config"

say "A5: duplicates / invalid values rejected, nothing written"
MA add --id demo --realname X --email x@example.com --imap-host imap.example.com \
    --smtp-host smtp.example.com --yes </dev/null >/dev/null 2>&1
assert_rc 1 "$?" "duplicate id rejected"
MA add --id badport --realname X --email x@example.com --imap-host imap.example.com \
    --imap-port nope --smtp-host smtp.example.com --yes </dev/null >/dev/null 2>&1
assert_rc 1 "$?" "invalid port rejected"
assert_not_exists "$MUTT/accounts.d/badport.account" "invalid add wrote no registry"
MA add --id clash --realname X --email x@example.com --imap-host imap.example.com \
    --smtp-host smtp.example.com --fkey-local 1 --yes </dev/null >/dev/null 2>&1
assert_rc 1 "$?" "F-key collision rejected"

say "A6: Gmail preset (channels style, X-GM-RAW, next F-key pair)"
MA add --id gws --realname "G User" --email gws@office.example.com \
    --imap-host imap.gmail.com --imap-user gws@office.example.com \
    --smtp-host smtp.gmail.com --yes --no-store-pass </dev/null >/dev/null 2>&1 \
    || fail "add gws failed"
assert_contains "$HOME/.mbsyncrc" 'Channel gws-inbox' "gmail per-folder channel"
assert_contains "$HOME/.mbsyncrc" 'Group gws gws-inbox' "gmail Group line"
assert_contains "$HOME/.mbsyncrc" '"\[Gmail\]/Sent Mail"' "gmail far folder mapping"
assert_contains "$MUTT/accounts/gws-imap.muttrc" 'X-GM-RAW' "gmail search macro"
assert_contains "$MUTT/muttrc" '<F3>' "next pair: F3 local"
assert_contains "$MUTT/muttrc" '<F4>' "next pair: F4 imap"

say "A7: plaintext mode + secret redaction"
MA add --id plain1 --realname "Plain User" --email plain1@example.net \
    --imap-host imap.example.net --imap-user plain1 \
    --smtp-host smtp.example.net --smtp-user plain1 \
    --pass-mode plain --imap-pass secret-imap-pw --smtp-pass secret-smtp-pw \
    --yes </dev/null >/dev/null 2>&1 || fail "add plain1 failed"
[ "$(stat -c %a "$MUTT/accounts.d/plain1.account")" = 600 ] \
    && ok "plain registry mode 600" || fail "plain registry not 600"
[ "$(stat -c %a "$MUTT/accounts/plain1-imap.muttrc")" = 600 ] \
    && ok "plain generated file mode 600" || fail "plain generated file not 600"
show_out="$(MA show plain1)"
case "$show_out" in
    *secret-imap-pw*|*secret-smtp-pw*) fail "show leaked a plaintext password" ;;
    *) ok "show redacts plaintext passwords" ;;
esac

say "A8: edit via \$EDITOR (valid + invalid)"
cat > "$BASE/editor-ok.sh" <<'EOF'
#!/usr/bin/env bash
sed -i 's/imap\.example\.com/imap.example.org/' "$1"
EOF
cat > "$BASE/editor-bad.sh" <<'EOF'
#!/usr/bin/env bash
sed -i 's/^email = .*/email = not-an-email/' "$1"
EOF
chmod +x "$BASE/editor-ok.sh" "$BASE/editor-bad.sh"
EDITOR="$BASE/editor-ok.sh" MA edit demo </dev/null >/dev/null 2>&1 || fail "edit demo failed"
assert_contains "$HOME/.mbsyncrc" 'Host imap.example.org' "edit propagated to mbsyncrc"
assert_not_exists "$MUTT/backups/nonexistent" "placeholder"
[ -d "$MUTT/backups" ] && ok "backups directory created" || fail "no backups directory"
EDITOR="$BASE/editor-bad.sh" MA edit demo </dev/null >/dev/null 2>&1
assert_rc 1 "$?" "invalid edit rejected"
assert_contains "$MUTT/accounts.d/demo.account" '^email = demo@example.com' "original registry untouched after bad edit"

say "A9: delete (dry-run, then real; maildir + pass kept)"
MA --dry-run --yes delete demo </dev/null >/dev/null 2>&1 || fail "dry-run delete failed"
assert_exists "$MUTT/accounts.d/demo.account" "dry-run delete wrote nothing"
MA delete demo --yes </dev/null >/dev/null 2>&1 || fail "delete demo failed"
assert_not_exists "$MUTT/accounts.d/demo.account" "registry removed"
assert_not_exists "$MUTT/accounts/demo.muttrc" "generated local file removed"
assert_not_exists "$MUTT/accounts/demo-imap.muttrc" "generated imap file removed"
assert_not_contains "$HOME/.mbsyncrc" 'IMAPAccount demo' "mbsync block removed"
assert_not_contains "$MUTT/muttrc" 'accounts/demo.muttrc' "muttrc macros removed"
assert_exists "$HOME/Mail/demo/Inbox/cur" "maildir KEPT on delete (no --purge-mail)"
assert_contains "$MUTT/muttrc" 'source ~/.config/mutt/accounts/gws.muttrc' "default falls back to next account"
MA list </dev/null | grep -q 'gws' && ok "list shows remaining accounts" || fail "list output wrong"

say "A10: doctor on sandbox A"
MA doctor </dev/null >/dev/null 2>&1
rc=$?
assert_rc 0 "$rc" "doctor clean on healthy sandbox (got rc=$rc)"

say "A11: regenerate restores drifted generated files"
printf '# tamper junk\n' >> "$MUTT/accounts/gws.muttrc"
MA regenerate --yes </dev/null >/dev/null 2>&1 || fail "regenerate failed"
assert_not_contains "$MUTT/accounts/gws.muttrc" 'tamper junk' "regenerate rewrote drifted file from registry"

say "A12: re-running install.sh updates live config (backing up, then regenerating)"
mkdir -p "$BASE/repo2"
cp -a "$REPO/install.sh" "$REPO/bin" "$REPO/config" "$BASE/repo2/"
printf '\n# template-update-marker\n' >> "$BASE/repo2/config/mutt/mailcap"
printf '\n# template-update-marker\n' >> "$BASE/repo2/config/mutt/muttrc"
"$BASE/repo2/install.sh" --no-packages --yes --skip-pass-setup >/dev/null 2>&1 || fail "re-run install failed"
assert_contains "$MUTT/mailcap" 'template-update-marker' "live mailcap updated to new template"
assert_contains "$MUTT/muttrc" 'template-update-marker' "live muttrc base updated to new template"
assert_contains "$MUTT/muttrc" '>>> omamutt accounts >>>' "managed markers intact after template replace"
assert_contains "$MUTT/muttrc" 'accounts/gws.muttrc' "managed block re-rendered after update (gws macros survive)"
assert_contains "$MUTT/virtual-mailboxes.muttrc" 'path:gws/\*\*' "virtual mailboxes re-rendered after seed replace"
mbak="$(ls "$MUTT"/mailcap.bak.* 2>/dev/null | head -1)"
[ -n "$mbak" ] && ok "previous mailcap backed up ($mbak)" || fail "no mailcap backup created on update"
assert_not_contains "$mbak" 'template-update-marker' "mailcap backup holds previous version"
ls "$MUTT"/muttrc.bak.* >/dev/null 2>&1 && ok "previous muttrc backed up" || fail "no muttrc backup created on update"
TERM=dumb neomutt -n -F "$MUTT/muttrc" -D >/dev/null 2>&1 \
    && ok "neomutt parses after update-install" || fail "neomutt parse failed after update-install"

# ══ B. migration of legacy hand-written config ══════════════════════════════

say "B: sandbox home with legacy config"
setup_home "$BASE/homeB"
MUTT="$HOME/.config/mutt"
"$REPO/install.sh" --no-packages --yes --skip-pass-setup >/dev/null 2>&1 || fail "install B failed"
# overwrite with a legacy (unmarked) layout resembling the original setup:
# mutt id "office" but mbsync account "office-mail", Gmail channels,
# record=+Archives, extra Cases folder, no msmtprc at all.
rm -f "$HOME/.msmtprc" "$MUTT/muttrc"
cat > "$MUTT/muttrc" <<'EOF'
set mbox_type = Maildir
source ~/.config/mutt/colors.muttrc
macro index <F1> "<enter-command>source ~/.config/mutt/accounts/home.muttrc<enter><change-folder>~/Mail/home/Inbox<enter>" "Home account (local)"
macro index <F2> "<enter-command>source ~/.config/mutt/accounts/office.muttrc<enter><change-folder>~/Mail/office-mail/Inbox<enter>" "Office account (local)"
macro index <F3> "<enter-command>source ~/.config/mutt/accounts/home-imap.muttrc<enter><change-folder>=INBOX<enter>" "Home account (IMAP)"
macro index <F4> "<enter-command>source ~/.config/mutt/accounts/office-imap.muttrc<enter><change-folder>=INBOX<enter>" "Office account (IMAP)"
macro pager <F1> "<enter-command>source ~/.config/mutt/accounts/home.muttrc<enter><change-folder>~/Mail/home/Inbox<enter>" "Home account (local)"
macro pager <F2> "<enter-command>source ~/.config/mutt/accounts/office.muttrc<enter><change-folder>~/Mail/office-mail/Inbox<enter>" "Office account (local)"
macro pager <F3> "<enter-command>source ~/.config/mutt/accounts/home-imap.muttrc<enter><change-folder>=INBOX<enter>" "Home account (IMAP)"
macro pager <F4> "<enter-command>source ~/.config/mutt/accounts/office-imap.muttrc<enter><change-folder>=INBOX<enter>" "Office account (IMAP)"
sidebar_pin imaps://imap.example.com/INBOX
sidebar_pin imaps://imap.gmail.com/INBOX
source ~/.config/mutt/accounts/home.muttrc
EOF
cat > "$MUTT/accounts/home.muttrc" <<'EOF'
set realname   = "Alice Example"
set from       = "alice@example.com"
set use_from   = yes
set mbox_type  = Maildir
set folder     = ~/Mail/home
set spoolfile  = +Inbox
set mbox       = +Inbox
set record     = +Sent
set postponed  = +Drafts
set trash      = ~/Mail/home/Trash
set sendmail   = "/usr/bin/msmtp -a home"
unmailboxes *
mailboxes `~/.config/mutt/scripts/list-mailboxes ~/Mail/home`
macro index,pager gi "<change-folder>+Inbox<enter>"    "Go to Inbox"
macro index,pager gd "<change-folder>+Drafts<enter>"   "Go to Drafts"
macro index,pager gs "<change-folder>+Junk<enter>"     "Go to Junk/Spam"
macro index,pager gt "<change-folder>+Trash<enter>"    "Go to Trash"
macro index,pager ga "<change-folder>+Archives<enter>"  "Go to Archive"
macro index,pager gS "<change-folder>+Sent<enter>"     "Go to Sent"
source ~/.config/mutt/virtual-mailboxes.muttrc
EOF
cat > "$MUTT/accounts/home-imap.muttrc" <<'EOF'
set realname   = "Alice Example"
set from       = "alice@example.com"
set folder     = imaps://imap.example.com/
set spoolfile  = +INBOX
set record     = +Sent
set postponed  = +Drafts
set trash      = imaps://imap.example.com/Trash
set imap_user = alice
set imap_pass = "`pass email/imap.example.com/alice | head -1`"
macro index,pager gi "<change-folder>=INBOX<enter>"    "Go to Inbox"
macro index,pager gd "<change-folder>=Drafts<enter>"   "Go to Drafts"
macro index,pager gs "<change-folder>=Junk<enter>"     "Go to Junk/Spam"
macro index,pager gt "<change-folder>=Trash<enter>"    "Go to Trash"
macro index,pager ga "<change-folder>=Archives<enter>" "Go to Archive"
macro index,pager gS "<change-folder>=Sent<enter>"     "Go to Sent"
EOF
cat > "$MUTT/accounts/office.muttrc" <<'EOF'
set realname   = "Alice Example"
set from       = "alice@office.example.com"
set mbox_type  = Maildir
set folder     = ~/Mail/office-mail
set spoolfile  = +Inbox
set record     = +Archives
set postponed  = +Drafts
set trash      = ~/Mail/office-mail/Trash
set sendmail   = "/usr/bin/msmtp -a office"
unmailboxes *
mailboxes `~/.config/mutt/scripts/list-mailboxes ~/Mail/office-mail`
macro index,pager gi "<change-folder>+Inbox<enter>"    "Go to Inbox"
macro index,pager gt "<change-folder>+Trash<enter>"    "Go to Trash"
macro index,pager ga "<change-folder>+Archives<enter>" "Go to Archives"
macro index,pager gC "<change-folder>+Cases<enter>"      "Go to Cases"
source ~/.config/mutt/virtual-mailboxes.muttrc
EOF
cat > "$MUTT/accounts/office-imap.muttrc" <<'EOF'
set realname   = "Alice Example"
set from       = "alice@office.example.com"
set folder     = imaps://imap.gmail.com/
set spoolfile  = +INBOX
set record     = +[Gmail]/Sent\ Mail
set postponed  = +[Gmail]/Drafts
set trash      = imaps://imap.gmail.com/[Gmail]/Trash
set imap_user = alice@office.example.com
set imap_pass = "`pass email/imap.gmail.com/alice@office.example.com | head -1`"
macro index,pager gi "<change-folder>=INBOX<enter>"    "Go to Inbox"
macro index,pager gd "<change-folder>=[Gmail]/Drafts<enter>"   "Go to Drafts"
macro index,pager gs "<change-folder>=[Gmail]/Spam<enter>"     "Go to Spam"
macro index,pager gt "<change-folder>=[Gmail]/Trash<enter>"    "Go to Trash"
macro index,pager ga "<change-folder>=Archives<enter>" "Go to Archives"
macro index,pager gS "<change-folder>=[Gmail]/Sent Mail<enter>" "Go to Sent"
macro index,pager gC "<change-folder>=Cases<enter>"      "Go to Cases"
macro index,pager \Cf "<change-folder>=[Gmail]/All Mail<enter><limit>=/ " "Gmail search"
EOF
cat > "$HOME/.mbsyncrc" <<EOF
# Generated by scripts/setup-mail-accounts.py — do not commit.
Create Both
Expunge Both

IMAPAccount office-mail
Host imap.gmail.com
Port 993
User alice@office.example.com
PassCmd "pass show 'email/imap.gmail.com/alice@office.example.com'"
TLSType IMAPS
AuthMechs LOGIN
PipelineDepth 1

IMAPStore office-mail-remote
Account office-mail

MaildirStore office-mail-local
Path $HOME/Mail/office-mail/
Inbox $HOME/Mail/office-mail/Inbox
SubFolders Verbatim

Channel office-mail-inbox
Far :office-mail-remote:INBOX
Near :office-mail-local:Inbox
Create Both
Expunge Both

Channel office-mail-sent
Far :office-mail-remote:"[Gmail]/Sent Mail"
Near :office-mail-local:"Sent Mail"
Create Both
Expunge Both

Channel office-mail-refile
Far :office-mail-remote:"[Gmail]/All Mail"
Near :office-mail-local:Archives
Create Both
Expunge Both

Group office-mail office-mail-inbox office-mail-sent office-mail-refile

IMAPAccount home
Host imap.example.com
Port 993
User alice
PassCmd "pass show 'email/imap.example.com/alice'"
TLSType IMAPS
AuthMechs LOGIN

IMAPStore home-remote
Account home

MaildirStore home-local
Path $HOME/Mail/home/
Inbox $HOME/Mail/home/Inbox
SubFolders Verbatim

Channel home
Far :home-remote:
Near :home-local:
Patterns *
Create Both
Expunge Both
EOF

say "B1: migrate"
MA migrate --yes </dev/null >/dev/null 2>&1 || fail "migrate failed"
assert_exists "$MUTT/accounts.d/home.account" "home registry seeded"
assert_exists "$MUTT/accounts.d/office.account" "office registry seeded (not a bogus 3rd account)"
assert_not_exists "$MUTT/accounts.d/office-mail.account" "no duplicate office-mail registry"
assert_contains "$MUTT/accounts.d/office.account" '^mbsync_id = office-mail' "office keeps its mbsync name (sync state preserved)"
assert_contains "$MUTT/accounts.d/office.account" '^local_record = Archives' "office local_record=Archives preserved"
assert_contains "$MUTT/accounts.d/office.account" '^extra_folders = Cases' "office Cases extra folder preserved"
assert_contains "$MUTT/accounts.d/office.account" '^sync_style = channels' "office channels style detected"
assert_contains "$MUTT/accounts.d/office.account" 'smtp_verified = no' "missing msmtprc -> SMTP flagged unverified"
assert_contains "$MUTT/accounts.d/office.account" '^imap_pipeline_depth = 1' "PipelineDepth preserved in registry"
assert_contains "$HOME/.mbsyncrc" '^PipelineDepth 1' "PipelineDepth regenerated into mbsyncrc"
n_reg="$(ls "$MUTT/accounts.d/"*.account | wc -l)"
[ "$n_reg" = 2 ] && ok "exactly 2 registries (no bogus -imap-suffix accounts)" \
    || fail "registry count = $n_reg (want 2): $(ls "$MUTT/accounts.d")"
assert_contains "$MUTT/accounts.d/home.account" '^fkey_local = 1' "home F1 local preserved"
assert_contains "$MUTT/accounts.d/home.account" '^fkey_imap = 3' "home F3 imap preserved"
assert_contains "$MUTT/accounts.d/office.account" '^fkey_local = 2' "office F2 local preserved"
assert_contains "$MUTT/accounts.d/office.account" '^fkey_imap = 4' "office F4 imap preserved"
assert_contains "$MUTT/accounts.d/home.account" '^notmuch_path = home' "home notmuch_path"
assert_contains "$MUTT/accounts.d/office.account" '^notmuch_path = office-mail' "office notmuch_path from maildir basename"
n_imap="$(grep -c '^IMAPAccount office-mail' "$HOME/.mbsyncrc")"
[ "$n_imap" = 1 ] && ok "mbsyncrc: single office-mail block (legacy stripped, managed inserted)" \
    || fail "mbsyncrc office-mail blocks = $n_imap (want 1)"
assert_contains "$HOME/.mbsyncrc" '>>> omamutt accounts >>>' "mbsyncrc managed markers present"
assert_contains "$MUTT/muttrc" '<F1>' "F-keys preserved after migration"
assert_contains "$MUTT/muttrc" 'source ~/.config/mutt/accounts/home.muttrc' "default (home) preserved"
TERM=dumb neomutt -n -F "$MUTT/muttrc" -D >/dev/null 2>&1 \
    && ok "neomutt parses migrated config" || fail "neomutt -D failed after migration"
MA doctor </dev/null 2>/tmp/opencode/omamutt-doctorB.txt >/dev/null
rc=$?
[ "$rc" = 0 ] && ok "doctor clean after migration" \
    || fail "doctor rc=$rc after migration (see /tmp/opencode/omamutt-doctorB.txt)"

# ══ C. unmanaged legacy config: backup + auto-migrate / --keep-config ═══════

write_legacy() { # uses $MUTT
    cat > "$MUTT/muttrc" <<'EOF'
set mbox_type = Maildir
macro index <F1> "<enter-command>source ~/.config/mutt/accounts/legacy.muttrc<enter><change-folder>~/Mail/legacy/Inbox<enter>" "Legacy account (local)"
macro index <F2> "<enter-command>source ~/.config/mutt/accounts/legacy-imap.muttrc<enter><change-folder>=INBOX<enter>" "Legacy account (IMAP)"
source ~/.config/mutt/accounts/legacy.muttrc
EOF
    cat > "$MUTT/accounts/legacy.muttrc" <<'EOF'
set realname = "Legacy User"
set from = "legacy@example.com"
set folder = ~/Mail/legacy
set spoolfile = +Inbox
set record = +Sent
set postponed = +Drafts
set trash = ~/Mail/legacy/Trash
set sendmail = "/usr/bin/msmtp -a legacy"
macro index,pager gi "<change-folder>+Inbox<enter>" "Go to Inbox"
EOF
    cat > "$MUTT/accounts/legacy-imap.muttrc" <<'EOF'
set realname = "Legacy User"
set from = "legacy@example.com"
set folder = imaps://imap.example.com/
set spoolfile = +INBOX
set record = +Sent
set postponed = +Drafts
set trash = imaps://imap.example.com/Trash
set imap_user = legacy
set imap_pass = "`pass email/imap.example.com/legacy | head -1`"
macro index,pager gi "<change-folder>=INBOX<enter>" "Go to Inbox"
EOF
}

say "C: re-run over unmanaged legacy config backs it up and adopts it"
setup_home "$BASE/homeC"
MUTT="$HOME/.config/mutt"
"$REPO/install.sh" --no-packages --yes --skip-pass-setup >/dev/null 2>&1 || fail "install C failed"
write_legacy
cp "$MUTT/muttrc" "$BASE/legacy-muttrc.before"
"$REPO/install.sh" --no-packages --yes --skip-pass-setup >/dev/null 2>&1 || fail "re-run install over legacy failed"
cbak="$(ls "$MUTT"/muttrc.bak.* 2>/dev/null | head -1)"
[ -n "$cbak" ] && ok "unmanaged muttrc backed up before replace ($cbak)" \
    || fail "no backup of unmanaged muttrc"
cmp -s "$cbak" "$BASE/legacy-muttrc.before" \
    && ok "backup is the original unmanaged muttrc" || fail "muttrc backup content mismatch"
assert_exists "$MUTT/accounts.d/legacy.account" "legacy account auto-migrated into a registry"
assert_contains "$MUTT/muttrc" '>>> omamutt accounts >>>' "managed block present after auto-migrate"
assert_contains "$MUTT/muttrc" 'accounts/legacy.muttrc' "legacy account reachable after auto-migrate"
TERM=dumb neomutt -n -F "$MUTT/muttrc" -D >/dev/null 2>&1 \
    && ok "neomutt parses after legacy auto-migrate" || fail "neomutt parse failed after auto-migrate"

say "C2: --keep-config leaves unmanaged config untouched"
setup_home "$BASE/homeD"
MUTT="$HOME/.config/mutt"
"$REPO/install.sh" --no-packages --yes --skip-pass-setup >/dev/null 2>&1 || fail "install D failed"
write_legacy
cp "$MUTT/muttrc" "$BASE/legacy-muttrc.beforeD"
"$REPO/install.sh" --no-packages --yes --skip-pass-setup --keep-config >/dev/null 2>&1 || fail "keep-config re-run failed"
cmp -s "$MUTT/muttrc" "$BASE/legacy-muttrc.beforeD" \
    && ok "muttrc untouched under --keep-config" || fail "muttrc modified despite --keep-config"
if ls "$MUTT"/muttrc.bak.* >/dev/null 2>&1; then
    fail "backup created despite --keep-config"
else
    ok "no backup taken under --keep-config (nothing overwritten)"
fi
if ls "$MUTT/accounts.d/"*.account >/dev/null 2>&1; then
    fail "auto-migrate ran despite --keep-config"
else
    ok "no auto-migrate under --keep-config"
fi

# ══ E. guided pass/GPG setup (stubbed gpg) ═══════════════════════════════════

say "E: setup-pass walker"
setup_home "$BASE/homeE"
MUTT="$HOME/.config/mutt"
mkdir -p "$BASE/stubbin2"
cat > "$BASE/stubbin2/gpg" <<'EOF'
#!/usr/bin/env bash
echo "gpg $*" >> "$GPG_LOG"
for a in "$@"; do
    case "$a" in
        --list-secret-keys)
            if [ -f "$HOME/.gnupg/.test-key-generated" ]; then
                printf 'sec:u:255:22:ABCD1234EFGH5678:1700000000::u:::scESK::::::23::0:\n'
                printf 'fpr:::::::::ABCDEF0123456789ABCDEF0123456789ABCD1234:\n'
                printf 'uid:u::::1700000000::X923456789::Alice Example <alice@example.com>::::::::::\n'
            fi
            exit 0 ;;
        --full-generate-key|--quick-generate-key)
            mkdir -p "$HOME/.gnupg"; touch "$HOME/.gnupg/.test-key-generated"; exit 0 ;;
    esac
done
exit 0
EOF
chmod +x "$BASE/stubbin2/gpg"
cat > "$BASE/ptyrun.py" <<'EOF'
import os, pty, select, sys, time
cmd = sys.argv[1:]
inputs = [s for s in os.environ.get("PTY_INPUT", "").split("|") if s != ""]
pid, fd = pty.fork()
if pid == 0:
    os.execvp(cmd[0], cmd)
out = b""
idx = 0
deadline = time.time() + 30
while time.time() < deadline:
    r, _, _ = select.select([fd], [], [], 0.2)
    if fd in r:
        try:
            data = os.read(fd, 4096)
        except OSError:
            break
        if not data:
            break
        out += data
        if idx < len(inputs):
            os.write(fd, (inputs[idx] + "\n").encode()); idx += 1
    elif idx < len(inputs):
        os.write(fd, (inputs[idx] + "\n").encode()); idx += 1
_, status = os.waitpid(pid, 0)
sys.stdout.buffer.write(out)
sys.exit(os.waitstatus_to_exitcode(status))
EOF
export PATH="$BASE/stubbin2:$PATH"
export GPG_LOG="$BASE/gpg.log"
: > "$GPG_LOG"; : > "$PASS_LOG"

"$REPO/install.sh" --no-packages --yes --skip-pass-setup >/dev/null 2>&1 || fail "install E failed"
MA add --id demo --realname "Demo User" --email demo@example.com \
    --imap-host imap.example.com --imap-user demo \
    --smtp-host smtp.example.com --smtp-user demo \
    --yes --no-store-pass </dev/null >/dev/null 2>&1 || fail "add demo (E) failed"

doctor_out="$(MA doctor </dev/null 2>&1)"
case "$doctor_out" in
    *setup-pass*) ok "doctor warns about missing GPG/pass setup" ;;
    *) fail "doctor did not warn about pass setup" ;;
esac

MA passwd demo </dev/null >"$BASE/passwd-before.out" 2>&1
assert_rc 1 "$?" "passwd refuses before pass/GPG setup"
assert_contains "$BASE/passwd-before.out" 'mutt-account setup-pass' "passwd failure points at guided setup"
assert_not_contains "$PASS_LOG" 'pass insert' "no password stored before setup"

MA setup-pass </dev/null >"$BASE/setup-noninteractive.out" 2>&1
assert_rc 1 "$?" "non-interactive setup-pass does not generate a key"
assert_contains "$BASE/setup-noninteractive.out" 'gpg --full-generate-key' "non-interactive setup prints manual commands"
assert_not_contains "$GPG_LOG" 'full-generate-key' "gpg generation not attempted non-interactively"

PTY_INPUT='y|y' python3 "$BASE/ptyrun.py" "$HOME/.config/mutt/scripts/mutt-account" setup-pass >/dev/null 2>&1
assert_rc 0 "$?" "interactive setup-pass (pty) succeeds"
assert_contains "$GPG_LOG" 'full-generate-key' "walker generated a GPG keypair"
assert_contains "$PASS_LOG" 'pass init ABCD1234EFGH5678' "walker ran pass init with the new key"
assert_exists "$HOME/.password-store/.gpg-id" ".gpg-id created by walker"

MA setup-pass </dev/null >/dev/null 2>&1
assert_rc 0 "$?" "setup-pass is idempotent when already set up"
gen_count="$(grep -c 'full-generate-key' "$GPG_LOG")"
[ "$gen_count" = 1 ] && ok "keypair generated exactly once" || fail "keypair generated $gen_count times"

MA passwd demo </dev/null >/dev/null 2>&1 || fail "passwd after setup failed"
assert_contains "$PASS_LOG" 'pass insert' "passwd stores password after setup"
doctor_out="$(MA doctor </dev/null 2>&1)"
case "$doctor_out" in
    *setup-pass*) fail "doctor still warns about pass setup after setup" ;;
    *) ok "doctor clean of pass-setup warnings after setup" ;;
esac

say "E2: install.sh runs the walker (unless --skip-pass-setup)"
setup_home "$BASE/homeG"
export PATH="$BASE/stubbin2:$PATH"
export GPG_LOG="$BASE/gpg2.log"; : > "$GPG_LOG"; : > "$PASS_LOG"
python3 "$BASE/ptyrun.py" "$REPO/install.sh" --no-packages --yes >/dev/null 2>&1
assert_exists "$HOME/.password-store/.gpg-id" "install.sh ran guided pass setup (pty, --yes)"

setup_home "$BASE/homeH"
export PATH="$BASE/stubbin2:$PATH"
"$REPO/install.sh" --no-packages --yes --skip-pass-setup </dev/null >/dev/null 2>&1 || fail "install H failed"
assert_not_exists "$HOME/.password-store/.gpg-id" "--skip-pass-setup leaves pass untouched"

say "E3: missing pinentry blocks key generation with a remedy"
setup_home "$BASE/homeI"
MUTT="$HOME/.config/mutt"
export PATH="$BASE/stubbin2:$PATH"
export GPG_LOG="$BASE/gpg3.log"; : > "$GPG_LOG"; : > "$PASS_LOG"
mkdir -p "$HOME/.gnupg"
printf 'pinentry-program /nonexistent/pinentry-missing\n' > "$HOME/.gnupg/gpg-agent.conf"
"$REPO/install.sh" --no-packages --yes --skip-pass-setup </dev/null >/dev/null 2>&1 || fail "install I failed"
MA add --id demo --realname "Demo User" --email demo@example.com \
    --imap-host imap.example.com --imap-user demo \
    --smtp-host smtp.example.com --smtp-user demo \
    --yes --no-store-pass </dev/null >/dev/null 2>&1 || fail "add demo (I) failed"
PTY_INPUT='y|y' python3 "$BASE/ptyrun.py" "$HOME/.config/mutt/scripts/mutt-account" setup-pass \
    >"$BASE/setup-nopinentry.out" 2>&1
assert_rc 1 "$?" "setup-pass refuses to generate without pinentry"
assert_contains "$BASE/setup-nopinentry.out" 'pacman -S pinentry' "pinentry remedy printed"
assert_not_contains "$GPG_LOG" 'full-generate-key' "generation not attempted without pinentry"
doctor_out="$(MA doctor </dev/null 2>&1)"
case "$doctor_out" in
    *pinentry*) ok "doctor warns about missing pinentry" ;;
    *) fail "doctor did not warn about pinentry" ;;
esac
rm "$HOME/.gnupg/gpg-agent.conf"
PTY_INPUT='y|y' python3 "$BASE/ptyrun.py" "$HOME/.config/mutt/scripts/mutt-account" setup-pass \
    >/dev/null 2>&1
assert_rc 0 "$?" "setup-pass works once pinentry is available again"
assert_exists "$HOME/.password-store/.gpg-id" "keypair + pass init completed after pinentry fix"

say "E4: stale-agent 'No pinentry' failure → guided restart + retry"
setup_home "$BASE/homeJ"
MUTT="$HOME/.config/mutt"
mkdir -p "$BASE/stubbin3" "$HOME/.gnupg"
cat > "$BASE/stubbin3/gpg" <<'EOF'
#!/usr/bin/env bash
echo "gpg $*" >> "$GPG_LOG"
for a in "$@"; do
    case "$a" in
        --list-secret-keys)
            if [ -f "$HOME/.gnupg/.test-key-generated" ]; then
                printf 'sec:u:255:22:ABCD1234EFGH5678:1700000000::u:::scESK::::::23::0:\n'
                printf 'fpr:::::::::ABCDEF0123456789ABCDEF0123456789ABCD1234:\n'
                printf 'uid:u::::1700000000::X923456789::Alice Example <alice@example.com>::::::::::\n'
            fi
            exit 0 ;;
        --full-generate-key|--quick-generate-key)
            if [ -f "$HOME/.gnupg/.test-agent-stale" ]; then
                echo "gpg: agent_genkey failed: No pinentry" >&2
                echo "Key generation failed: No pinentry" >&2
                exit 2
            fi
            touch "$HOME/.gnupg/.test-key-generated"; exit 0 ;;
    esac
done
exit 0
EOF
cat > "$BASE/stubbin3/gpgconf" <<'EOF'
#!/usr/bin/env bash
echo "gpgconf $*" >> "$GPG_LOG"
rm -f "$HOME/.gnupg/.test-agent-stale"
exit 0
EOF
chmod +x "$BASE/stubbin3/gpg" "$BASE/stubbin3/gpgconf"
export PATH="$BASE/stubbin3:$PATH"
export GPG_LOG="$BASE/gpg4.log"; : > "$GPG_LOG"; : > "$PASS_LOG"
touch "$HOME/.gnupg/.test-agent-stale"
"$REPO/install.sh" --no-packages --yes --skip-pass-setup </dev/null >/dev/null 2>&1 || fail "install J failed"
PTY_INPUT='y|y|y' python3 "$BASE/ptyrun.py" "$HOME/.config/mutt/scripts/mutt-account" setup-pass \
    >"$BASE/setup-stale.out" 2>&1
assert_rc 0 "$?" "setup-pass recovers from stale-agent pinentry failure"
assert_contains "$BASE/setup-stale.out" 'gpgconf --kill agent' "stale-agent remedy explained"
assert_contains "$GPG_LOG" 'gpgconf --kill agent' "walker restarted gpg-agent"
gen_count="$(grep -c 'full-generate-key' "$GPG_LOG")"
[ "$gen_count" = 2 ] && ok "key generation retried exactly once" || fail "generation attempts = $gen_count (want 2)"
assert_exists "$HOME/.password-store/.gpg-id" "pass initialized after retry"

say "E5: GUI pinentry in agent.conf → curses fallback"
setup_home "$BASE/homeL"
MUTT="$HOME/.config/mutt"
mkdir -p "$BASE/stubbin5" "$HOME/.gnupg"
cat > "$BASE/stubbin5/gpg" <<'EOF'
#!/usr/bin/env bash
echo "gpg $*" >> "$GPG_LOG"
for a in "$@"; do
    case "$a" in
        --list-secret-keys)
            if [ -f "$HOME/.gnupg/.test-key-generated" ]; then
                printf 'sec:u:255:22:ABCD1234EFGH5678:1700000000::u:::scESK::::::23::0:\n'
                printf 'fpr:::::::::ABCDEF0123456789ABCDEF0123456789ABCD1234:\n'
                printf 'uid:u::::1700000000::X923456789::Alice Example <alice@example.com>::::::::::\n'
            fi
            exit 0 ;;
        --full-generate-key|--quick-generate-key)
            if grep -q 'pinentry-program.*pinentry-curses' "$HOME/.gnupg/gpg-agent.conf" 2>/dev/null; then
                touch "$HOME/.gnupg/.test-key-generated"; exit 0
            fi
            echo "gpg: agent_genkey failed: No pinentry" >&2
            echo "Key generation failed: No pinentry" >&2
            exit 2 ;;
    esac
done
exit 0
EOF
printf '#!/usr/bin/env bash\necho "gpgconf $*" >> "$GPG_LOG"\nexit 0\n' > "$BASE/stubbin5/gpgconf"
chmod +x "$BASE/stubbin5/gpg" "$BASE/stubbin5/gpgconf"
export PATH="$BASE/stubbin5:$PATH"
export GPG_LOG="$BASE/gpg5.log"; : > "$GPG_LOG"; : > "$PASS_LOG"
printf '# agent config\npinentry-program /usr/bin/pinentry-gtk\ndefault-cache-ttl 3600\n' \
    > "$HOME/.gnupg/gpg-agent.conf"
"$REPO/install.sh" --no-packages --yes --skip-pass-setup </dev/null >/dev/null 2>&1 || fail "install L failed"
DISPLAY=:0 PTY_INPUT='y|y|y|y' python3 "$BASE/ptyrun.py" "$HOME/.config/mutt/scripts/mutt-account" setup-pass \
    >"$BASE/setup-curses.out" 2>&1
assert_rc 0 "$?" "setup-pass recovers via curses pinentry fallback"
assert_contains "$BASE/setup-curses.out" 'curses pinentry as a fallback' "curses fallback explained"
assert_contains "$HOME/.gnupg/gpg-agent.conf" 'pinentry-program .*pinentry-curses' "agent.conf switched to curses"
[ "$(grep -c '^pinentry-program' "$HOME/.gnupg/gpg-agent.conf")" = 1 ] \
    && ok "exactly one pinentry-program line after switch" || fail "pinentry-program line count != 1"
assert_contains "$HOME/.gnupg/gpg-agent.conf" 'default-cache-ttl 3600' "unrelated agent.conf lines preserved"
ls "$HOME"/.gnupg/gpg-agent.conf.bak.* >/dev/null 2>&1 \
    && ok "agent.conf backed up before switch" || fail "no agent.conf backup"
gen_count="$(grep -c 'full-generate-key' "$GPG_LOG")"
[ "$gen_count" = 3 ] && ok "generation attempted, restarted-retry, curses-retry" || fail "generation attempts = $gen_count (want 3)"
assert_exists "$HOME/.password-store/.gpg-id" "pass initialized after curses fallback"

say "E6: pinentry-emacs configured + TERM=dumb → curses fallback (no restart retry)"
setup_home "$BASE/homeM"
MUTT="$HOME/.config/mutt"
mkdir -p "$BASE/stubbin6" "$HOME/.gnupg"
cat > "$BASE/stubbin6/gpg" <<'EOF'
#!/usr/bin/env bash
echo "gpg $* TERM=$TERM" >> "$GPG_LOG"
for a in "$@"; do
    case "$a" in
        --list-secret-keys)
            if [ -f "$HOME/.gnupg/.test-key-generated" ]; then
                printf 'sec:u:255:22:ABCD1234EFGH5678:1700000000::u:::scESK::::::23::0:\n'
                printf 'fpr:::::::::ABCDEF0123456789ABCDEF0123456789ABCD1234:\n'
                printf 'uid:u::::1700000000::X923456789::Alice Example <alice@example.com>::::::::::\n'
            fi
            exit 0 ;;
        --full-generate-key|--quick-generate-key)
            if [ "$TERM" != "dumb" ] && grep -q 'pinentry-program.*pinentry-curses' "$HOME/.gnupg/gpg-agent.conf" 2>/dev/null; then
                touch "$HOME/.gnupg/.test-key-generated"; exit 0
            fi
            echo "gpg: agent_genkey failed: No pinentry" >&2
            echo "Key generation failed: No pinentry" >&2
            exit 2 ;;
    esac
done
exit 0
EOF
printf '#!/usr/bin/env bash\necho "gpgconf $*" >> "$GPG_LOG"\nexit 0\n' > "$BASE/stubbin6/gpgconf"
chmod +x "$BASE/stubbin6/gpg" "$BASE/stubbin6/gpgconf"
export PATH="$BASE/stubbin6:$PATH"
export GPG_LOG="$BASE/gpg6.log"; : > "$GPG_LOG"; : > "$PASS_LOG"
printf 'pinentry-program /usr/bin/pinentry-emacs\n' > "$HOME/.gnupg/gpg-agent.conf"
"$REPO/install.sh" --no-packages --yes --skip-pass-setup </dev/null >/dev/null 2>&1 || fail "install M failed"
TERM=dumb PTY_INPUT='y|y|y' python3 "$BASE/ptyrun.py" "$HOME/.config/mutt/scripts/mutt-account" setup-pass \
    >"$BASE/setup-emacs.out" 2>&1
assert_rc 0 "$?" "setup-pass recovers from pinentry-emacs + TERM=dumb"
assert_contains "$BASE/setup-emacs.out" 'pinentry-emacs requires a running Emacs' "emacs cause explained"
assert_not_contains "$BASE/setup-emacs.out" 'Restart gpg-agent and retry' "pointless restart-retry skipped for emacs"
gen_count="$(grep -c 'full-generate-key' "$GPG_LOG")"
kill_count="$(grep -c 'gpgconf --kill agent' "$GPG_LOG")"
[ "$gen_count" = 2 ] && ok "generation attempted once, then curses retry" || fail "generation attempts = $gen_count (want 2)"
[ "$kill_count" = 1 ] && ok "agent restarted once (curses switch only)" || fail "agent kills = $kill_count (want 1)"
assert_contains "$HOME/.gnupg/gpg-agent.conf" 'pinentry-curses' "agent.conf switched from emacs to curses"
assert_exists "$HOME/.password-store/.gpg-id" "pass initialized after emacs→curses fallback"

say "E7: systemd-supervised agent ignores gpgconf kill → systemctl restart"
setup_home "$BASE/homeN"
MUTT="$HOME/.config/mutt"
mkdir -p "$BASE/stubbin7" "$HOME/.gnupg"
cat > "$BASE/stubbin7/gpg" <<'EOF'
#!/usr/bin/env bash
echo "gpg $*" >> "$GPG_LOG"
pf="$HOME/.gnupg/.test-agent-pid"
for a in "$@"; do
    case "$a" in
        --list-secret-keys)
            if [ -f "$HOME/.gnupg/.test-key-generated" ]; then
                printf 'sec:u:255:22:ABCD1234EFGH5678:1700000000::u:::scESK::::::23::0:\n'
                printf 'fpr:::::::::ABCDEF0123456789ABCDEF0123456789ABCD1234:\n'
                printf 'uid:u::::1700000000::X923456789::Alice Example <alice@example.com>::::::::::\n'
            fi
            exit 0 ;;
        --full-generate-key|--quick-generate-key)
            if grep -q 'pinentry-program.*pinentry-curses' "$HOME/.gnupg/gpg-agent.conf" 2>/dev/null \
               && [ "$(cat "$pf" 2>/dev/null)" != "4242" ]; then
                touch "$HOME/.gnupg/.test-key-generated"; exit 0
            fi
            echo "gpg: agent_genkey failed: No pinentry" >&2
            echo "Key generation failed: No pinentry" >&2
            exit 2 ;;
    esac
done
exit 0
EOF
printf '#!/usr/bin/env bash\necho "gpgconf $*" >> "$GPG_LOG"\nexit 0\n' > "$BASE/stubbin7/gpgconf"
chmod +x "$BASE/stubbin7/gpg" "$BASE/stubbin7/gpgconf"
export PATH="$BASE/stubbin7:$PATH"
export GPG_LOG="$BASE/gpg7.log"; : > "$GPG_LOG"; : > "$PASS_LOG"
printf 'pinentry-program /usr/bin/pinentry-gtk\n' > "$HOME/.gnupg/gpg-agent.conf"
echo 4242 > "$HOME/.gnupg/.test-agent-pid"
"$REPO/install.sh" --no-packages --yes --skip-pass-setup </dev/null >/dev/null 2>&1 || fail "install N failed"
DISPLAY=:0 PTY_INPUT='y|y|y|y' python3 "$BASE/ptyrun.py" "$HOME/.config/mutt/scripts/mutt-account" setup-pass \
    >"$BASE/setup-supervised.out" 2>&1
assert_rc 0 "$?" "setup-pass recovers with supervised agent (systemctl restart)"
assert_contains "$GPG_LOG" 'systemctl --user restart gpg-agent.service' "walker restarted agent via systemctl"
kill_count="$(grep -c 'gpgconf --kill agent' "$GPG_LOG")"
[ "$kill_count" = 2 ] && ok "gpgconf kill tried before systemctl fallback (twice)" || fail "gpgconf kills = $kill_count (want 2)"
gen_count="$(grep -c 'full-generate-key' "$GPG_LOG")"
[ "$gen_count" = 3 ] && ok "generation: initial + restart-retry + curses-retry" || fail "generation attempts = $gen_count (want 3)"
assert_contains "$HOME/.gnupg/gpg-agent.conf" 'pinentry-curses' "agent.conf switched to curses (supervised)"
assert_exists "$HOME/.password-store/.gpg-id" "pass initialized after supervised-agent recovery"

# ══ F. self-update from a git checkout ═══════════════════════════════════════

say "F: mutt-account update (local git upstream/checkout)"
setup_home "$BASE/homeF"
MUTT="$HOME/.config/mutt"
mkdir -p "$HOME/.password-store"
printf 'STUBKEY1234567890\n' > "$HOME/.password-store/.gpg-id"
mkdir -p "$BASE/upstream"
cp -a "$REPO/bin" "$REPO/config" "$REPO/install.sh" "$REPO/README.md" "$BASE/upstream/"
git -C "$BASE/upstream" init -q -b main
git -C "$BASE/upstream" add -A
git -C "$BASE/upstream" -c user.name=Tester -c user.email=test@example.com commit -qm v1
git clone -q "$BASE/upstream" "$BASE/checkout"
"$BASE/checkout/install.sh" --no-packages --yes --skip-pass-setup </dev/null >/dev/null 2>&1 \
    || fail "install F (v1) failed"
DEPMGR="$MUTT/scripts/mutt-account"

printf '\n# v2 marker\n' >> "$BASE/upstream/config/mutt/mailcap"
printf '\n# v2 marker\n' >> "$BASE/upstream/bin/mutt-account"
git -C "$BASE/upstream" add -A
git -C "$BASE/upstream" -c user.name=Tester -c user.email=test@example.com commit -qm v2

"$DEPMGR" update --repo "$BASE/checkout" --no-packages --yes </dev/null >"$BASE/update1.out" 2>&1 \
    || fail "update to v2 failed: $(tail -5 "$BASE/update1.out")"
assert_contains "$BASE/update1.out" 'Update complete' "update reported completion"
[ "$(git -C "$BASE/checkout" rev-parse HEAD)" = "$(git -C "$BASE/upstream" rev-parse HEAD)" ] \
    && ok "checkout fast-forwarded to v2" || fail "checkout not at upstream HEAD"
cmp -s "$DEPMGR" "$BASE/checkout/bin/mutt-account" \
    && ok "deployed manager updated to v2" || fail "deployed manager differs from v2"
assert_contains "$MUTT/mailcap" 'v2 marker' "config redeployed to v2 templates"

"$DEPMGR" update --repo "$BASE/checkout" --no-packages --yes </dev/null >"$BASE/update2.out" 2>&1 \
    || fail "second update failed"
assert_contains "$BASE/update2.out" 'Already up to date' "second update: already up to date"

printf 'junk\n' >> "$BASE/checkout/README.md"
"$DEPMGR" update --repo "$BASE/checkout" --no-packages --yes </dev/null >"$BASE/update-dirty.out" 2>&1
assert_rc 1 "$?" "update refuses a dirty checkout"
assert_contains "$BASE/update-dirty.out" 'uncommitted changes' "dirty refusal explains itself"
git -C "$BASE/checkout" restore README.md

printf '\n# v3 marker\n' >> "$BASE/upstream/config/mutt/mailcap"
git -C "$BASE/upstream" add -A
git -C "$BASE/upstream" -c user.name=Tester -c user.email=test@example.com commit -qm v3
"$DEPMGR" update --check --repo "$BASE/checkout" </dev/null >"$BASE/update-check.out" 2>&1
assert_rc 1 "$?" "--check exits 1 when updates are available"
assert_contains "$BASE/update-check.out" 'available' "--check reports available commits"
"$DEPMGR" update --repo "$BASE/checkout" --no-packages --yes </dev/null >/dev/null 2>&1 \
    || fail "update to v3 failed"
assert_contains "$MUTT/mailcap" 'v3 marker' "update to v3 redeployed"

"$DEPMGR" update --repo "$BASE" --yes </dev/null >"$BASE/update-badrepo.out" 2>&1
assert_rc 1 "$?" "update rejects a non-git --repo path"
assert_contains "$BASE/update-badrepo.out" 'not a git checkout' "bad --repo guidance printed"

# ══ G. already-set-up pass: walker (and install.sh) skip cleanly ═════════════

say "G: ready pass store skips key selection everywhere"
setup_home "$BASE/homeK"
MUTT="$HOME/.config/mutt"
mkdir -p "$BASE/stubbin4"
cat > "$BASE/stubbin4/gpg" <<'EOF'
#!/usr/bin/env bash
echo "gpg $*" >> "$GPG_LOG"
for a in "$@"; do
    if [ "$a" = "--list-secret-keys" ]; then
        printf 'sec:u:255:22:KEYONE1111111111:1700000000::u:::scESK::::::23::0:\n'
        printf 'fpr:::::::::AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA:\n'
        printf 'uid:u::::1700000000::X111::Alice Example <alice@example.com>::::::::::\n'
        printf 'sec:u:255:22:KEYTWO2222222222:1700000000::u:::scESK::::::23::0:\n'
        printf 'fpr:::::::::BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB:\n'
        printf 'uid:u::::1700000000::X222::Alice Example <alice@office.example.com>::::::::::\n'
        exit 0
    fi
done
exit 0
EOF
chmod +x "$BASE/stubbin4/gpg"
export PATH="$BASE/stubbin4:$PATH"
export GPG_LOG="$BASE/gpg5.log"; : > "$GPG_LOG"; : > "$PASS_LOG"
mkdir -p "$HOME/.password-store"
printf 'alice@example.com\n' > "$HOME/.password-store/.gpg-id"

"$REPO/install.sh" --no-packages --yes </dev/null >"$BASE/installK.out" 2>&1 \
    || fail "install K failed"
assert_contains "$BASE/installK.out" 'already set up — skipping' "install.sh fast-path skips walker when ready"
assert_not_contains "$BASE/installK.out" 'Multiple GPG secret keys' "install did not list keys when ready"
"$HOME/.config/mutt/scripts/mutt-account" setup-pass </dev/null >"$BASE/setupK.out" 2>&1
assert_rc 0 "$?" "setup-pass ready short-circuit exits 0"
assert_contains "$BASE/setupK.out" 'already initialized' "setup-pass reports initialized"
assert_not_contains "$BASE/setupK.out" 'Multiple GPG secret keys' "setup-pass does not list keys when ready"
assert_not_contains "$BASE/setupK.out" 'Select key number' "setup-pass does not prompt for a key when ready"
grep -qx 'alice@example.com' "$HOME/.password-store/.gpg-id" \
    && ok ".gpg-id untouched by ready short-circuits" || fail ".gpg-id modified"

say ""
if [ "$FAILURES" -ne 0 ]; then
    echo "FAILED with $FAILURES failure(s); sandbox: $BASE" >&2
    exit 1
fi
echo "ALL TESTS PASSED (sandbox: $BASE)"
rm -rf "$BASE"
