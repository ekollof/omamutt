# omamutt

NeoMutt setup with a small **account manager**: one registry file per mail
account is the source of truth, and everything else (NeoMutt account files,
F-key macros, mbsync channels, msmtp accounts, notmuch virtual mailboxes) is
generated from it. Add / edit / delete an account in one command instead of
hand-editing five files in sync.

Built from an existing two-account setup that already
had an `add-account` script, two modes per account (local Maildir via
mbsync, direct IMAP), `pass`-stored passwords, sidebar, notmuch virtual
mailboxes, and palette-name colors that follow the desktop theme.

## Quick start

```sh
./install.sh               # packages (pacman), config, mbsync systemd timer
./install.sh --migrate     # additionally adopt accounts that already exist
~/.config/mutt/scripts/mutt-account add          # interactive wizard
~/.config/mutt/scripts/mutt-account list
neomutt
```

`install.sh` is idempotent and safe to re-run: re-running **updates** the
running config. Any existing file that differs from the shipped template —
including a hand-written, unmanaged one — is first backed up to
`<file>.bak.<timestamp>` next to it, then replaced. Afterwards the account
config is reconciled automatically: `mutt-account regenerate` re-renders
all managed sections from the registries, or, if no registries exist yet
but hand-written `accounts/*.muttrc` files do, `mutt-account migrate`
adopts them (with its own backups under `~/.config/mutt/backups/`).
`--keep-config` restores the old never-overwrite behaviour,
`--skip-migrate` disables the auto-adoption, and `--force-config` is still
accepted (backup+replace is now the default). `--dry-run` prints
everything it would do. Config goes to `$XDG_CONFIG_HOME/mutt`, skeletons
to `~/.msmtprc` / `~/.mbsyncrc` / notmuch config, units to
`~/.config/systemd/user/`.

## Account manager

```sh
mutt-account add [--interactive] [--editor] [flags...]
mutt-account edit <id>                  # $EDITOR on the registry, then regenerate
mutt-account delete <id> [--purge-mail] [--purge-pass]
mutt-account list | show <id>           # show redacts plaintext passwords
mutt-account passwd <id> [--imap|--smtp]
mutt-account setup-pass [--key <keyid>]   # guided GPG keypair + `pass init` setup
mutt-account update [--check] [--repo PATH] [--no-packages] [--force]
mutt-account regenerate                 # re-render all generated files from registries
mutt-account migrate [--force]          # adopt pre-existing hand-written config
mutt-account doctor                     # deps, neomutt parse, drift, pass entries
mutt-account --dry-run <cmd> …          # diffs only, writes nothing
```

`add-account` still works as a compatibility alias for `mutt-account add`.

### First run: pass/GPG setup

Account passwords are stored with [`pass`](https://www.passwordstore.org/),
which encrypts them with a GPG keypair. On a fresh machine neither exists
yet, so omamutt walks you through it:

- `install.sh` runs the guided setup after installing packages
  (`--skip-pass-setup` to opt out), and
- `mutt-account setup-pass` runs it any time: it detects whether a GPG
  secret key exists, offers to generate one (`gpg --full-generate-key`, with
  a passphrase prompt via gpg-agent), lets you pick among multiple keys
  (`--key <keyid>`), and finishes with `pass init <keyid>`. It is idempotent
  when everything is already in place, and non-interactive runs just print
  the equivalent manual commands instead of generating anything.
- `add --store-pass` and `passwd` check readiness first and offer the same
  guided setup on the spot; `doctor` warns while pass/GPG isn't ready.
- Key generation also needs a **pinentry** program for the passphrase prompt
  (without one gpg fails with `agent_genkey failed: No pinentry`).
  `install.sh` installs the `pinentry` package (curses dialog by default —
  works over ssh/tmux; gtk/qt/gnome3 variants ship in the same package),
  `setup-pass` detects a missing/broken pinentry before attempting
  generation and prints the remedy, and `doctor` warns about it too.
  If generation still fails with `No pinentry` even though a pinentry
  binary exists — typically a gpg-agent started before pinentry was
  installed (stale state), or a `pinentry-program` in `gpg-agent.conf`
  pointing at a missing/GUI-only binary — `setup-pass` explains this and
  offers to restart the agent (`gpgconf --kill agent`) and retry; if that
  still fails (e.g. the `/usr/bin/pinentry` wrapper picks a GUI backend
  whenever `$DISPLAY` is set, even when no display is reachable from the
  session, or `pinentry-emacs` is configured without a running Emacs
  pinentry server), it offers to fall back to `pinentry-curses` in
  `gpg-agent.conf` (backed up first), probes it with an Assuan handshake,
  and retries generation only if the probe succeeds. Generation runs with
  a sane `TERM` (`dumb`/unset is upgraded for the subprocess). Agent
  restarts are verified by pid (`GETINFO pid`): systemd-supervised agents
  that ignore `gpgconf --kill agent` are restarted via
  `systemctl --user restart gpg-agent.service` instead.

Manual equivalent:

```sh
gpg --full-generate-key                # create a keypair (set a passphrase)
pass init <keyid>                      # gpg --list-secret-keys --keyid-format=long
```

### Updating

`mutt-account update` brings the installed manager and config up to date
from the omamutt git checkout: it fast-forward pulls the checkout
(`--repo PATH`, `$OMAMUTT_REPO`, the repo the running script belongs to, or
`~/Work/omamutt` by default) and then redeploys by running that checkout's
`install.sh` — which, as always, backs up differing files before replacing
them and re-renders managed account config.

```sh
mutt-account update --check   # fetch only; exit 1 if updates are available
mutt-account update           # pull (fast-forward only) + redeploy everything
mutt-account update --force   # deploy the working tree as-is (dirty checkout ok)
```

Uncommitted changes in the checkout make `update` refuse (commit/stash
first, or use `--force`). `--no-packages` skips the dependency section of
the redeploy. `--dry-run` fetches and reports without pulling or deploying.

### How accounts are stored

`~/.config/mutt/accounts.d/<id>.account` — plain `key = value` lines:

| key | meaning |
|---|---|
| `realname`, `email`, `default` | identity; `default = yes` loads on startup |
| `local`, `imap` | enable Maildir / direct-IMAP mode (both by default) |
| `maildir`, `notmuch_path` | e.g. `~/Mail/home`; notmuch `path:<notmuch_path>/**` |
| `mbsync_id` | mbsync account/channel name (defaults to the account id; differs when migrating e.g. `office` whose mbsync account is `office-mail` — preserving it keeps existing sync state) |
| `imap_host/port/user/ssl/search/pipeline_depth` | `search = gmail` enables X-GM-RAW `\Cf`; `pipeline_depth` (e.g. `1` for Gmail) is emitted as mbsync `PipelineDepth` |
| `smtp_host/port/user`, `smtp_verified` | `465` ⇒ implicit TLS; `no` = guessed at migration |
| `pass_mode`, `pass_imap`, `pass_smtp` | `pass` (default) or `plain` |
| `imap_pass_plain`, `smtp_pass_plain` | only for `pass_mode = plain` (files become 0600) |
| `sync_style`, `channel_map` | `patterns` (one `Patterns *` channel) or `channels` (per-folder + `Group`); Gmail preset picks `channels` |
| `local_*` / `imap_*` folders | inbox/drafts/junk/trash/archive/sent, plus `*_record` (defaults to sent) — separate local/IMAP names make Gmail `[Gmail]/Sent Mail` vs local `Sent Mail` work |
| `extra_folders` | extra named folders (macro `g<First letter>`, e.g. `Cases` → `gC`) |
| `local_shortcuts`, `imap_shortcuts` | which `g…` macros to emit (`gi,gd,gs,gt,ga,gS,gC`) |
| `fkey_local`, `fkey_imap` | `0` = none; F5 is reserved for sync, never allocated |

Generated from the registry:

- `accounts/<id>.muttrc` and `accounts/<id>-imap.muttrc`
- the `>>> omamutt accounts >>>` block in `muttrc` (F-key macros, IMAP
  sidebar pins, default-account `source`)
- `virtual-mailboxes.muttrc` (wholly regenerated; adds `All <id>`)
- managed sections in `~/.mbsyncrc` and `~/.msmtprc`

Every write is backed up to `~/.config/mutt/backups/<timestamp>/` first and
done atomically. `delete` keeps your Maildir and `pass` entries unless you
pass `--purge-mail` / `--purge-pass`.

Non-interactive example:

```sh
mutt-account add \
  --id demo --realname "Demo User" --email demo@example.com \
  --imap-host imap.example.com --imap-user demo \
  --smtp-host smtp.example.com --smtp-user demo \
  --store-pass --yes
```

Deploying over an existing setup updates differing files (including the old
`scripts/add-account`, which differs from the new wrapper) — each previous
version is kept as `<file>.bak.<timestamp>` next to it first; pass
`--keep-config` to leave everything untouched instead.

### Migration notes

`mutt-account migrate` reads existing `accounts/*.muttrc`, `~/.mbsyncrc`,
`~/.msmtprc`, muttrc F-key macros and the default account, seeds registries,
strips the legacy (unmarked) mbsync/msmtp blocks for those ids, and
regenerates everything in managed form. Backups are taken before any write,
so a migration is reviewable and reversible.

Known intentional normalisations on migration:

- Gmail hosts get the `[Gmail]/…` preset and X-GM-RAW search.
- An mbsync account whose name differs from the mutt account id (matched by
  Maildir path) is kept as `mbsync_id`, so channel names and sync state
  survive migration unchanged.
- An account whose local `record` folder differs from its sent folder
  (e.g. `record = +Archives`) keeps it via `local_record`; extra-folder
  macros (e.g. `gC`/`Cases`) are preserved via `extra_folders`.
- If an account has no `~/.msmtprc` entry, SMTP host/port are **guessed**
  (`smtp.gmail.com:587` for Gmail, else `smtp.<mail-domain>:587`) and
  marked `smtp_verified = no` — `doctor` warns until you confirm them.
  A legacy `accounts/account.personal` `smtp_url`, when its `from` matches,
  is used as a hint (its passwords are *not* copied).
- Legacy `accounts/account.personal` (builtin `smtps://` SMTP, orphaned —
  nothing sources it) is left alone.

## Layout

```
install.sh                  dependencies (pacman) + config deployment + systemd timer
bin/mutt-account            account manager (Python 3, stdlib only)
bin/add-account             compat wrapper → mutt-account add
config/mutt/
  muttrc                    base config (account block is generated)
  colors.muttrc             palette-name colors (follow the desktop theme)
  mailcap                   MIME handlers (elinks/chafa/xdg-open)
  virtual-mailboxes.muttrc  generated by mutt-account (zero-account seed shipped)
  scripts/                  list-mailboxes, archive-message, view-html,
                            remove-imap-artifacts (installed alongside mutt-account)
config/systemd/user/        mbsync.service + mbsync.timer (every 5 min: mbsync -a && notmuch new)

(Install note: `~/.cache/mutt/headers` is NeoMutt's single-file header cache,
so the installer creates only its parent directory plus `bodies/`.)
tests/run-tests.sh          sandbox test suite (fake $HOME, stub pass)
```

## Dependencies

`neomutt`, `isync` (mbsync), `msmtp`, `notmuch`, `pass`, `gnupg`, `pinentry`, `neovim`,
`elinks`, `urlscan`, `chafa`, `libnotify`, `xdg-utils`, `poppler`, `python3`
— all installed by `install.sh` via `pacman -S --needed` on Arch/Omarchy.

Passwords: runs through `pass` by default
(`email/imap.<host>/<user>`, `email/smtp.<host>/<user>`, reuse allowed).
Gmail/Google Workspace accounts need an App Password when 2FA is on.

## Tests

```sh
./tests/run-tests.sh
```

Runs `install.sh` + `mutt-account` in a throwaway `$HOME` with a stubbed
`pass`: dry-run writes nothing, install is idempotent, add (incl. Gmail
preset + plaintext redaction), edit via `$EDITOR`, delete (mail kept),
duplicate/invalid rejection, F-key allocation skipping F5, and migration of
a synthetic legacy config — finishing with a real `neomutt -D` parse and
`mutt-account doctor`.
