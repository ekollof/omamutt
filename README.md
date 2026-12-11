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

## Onboarding

End-to-end setup on a fresh machine (Arch/Omarchy assumed for the pacman
dependency install). You need `git` and `python3` (the manager itself is
stdlib-only), plus a real terminal for the interactive GPG/pinentry prompts
(the curses pinentry fallback also works over ssh/tmux).

### 1. Install

```sh
git clone https://github.com/ekollof/omamutt.git ~/Work/omamutt
cd ~/Work/omamutt
./install.sh              # preview first with: ./install.sh --dry-run
```

`install.sh` will:

- install dependencies via `pacman -S --needed` (asks for sudo; `--yes`
  skips confirmations) — including `pass`, `gnupg`, and `pinentry`
- deploy the config to `~/.config/mutt/` (plus `mutt-account`/`add-account`
  into `~/.config/mutt/scripts/`); create `~/.msmtprc`, `~/.mbsyncrc`, and
  the notmuch config skeletons **only if missing**
- enable the `mbsync.timer` systemd user timer (sync + `notmuch new` every
  5 minutes; `--skip-systemd` to opt out)
- run the guided pass/GPG setup (next step; `--skip-pass-setup` to opt out)
- reconcile accounts: re-render managed config from any existing
  registries, or adopt hand-written legacy accounts (see step 3b)

It is idempotent and safe to re-run — re-running **updates** the running
config: any existing file that differs from the shipped template —
including a hand-written, unmanaged one — is first backed up to
`<file>.bak.<timestamp>` next to it, then replaced. `--keep-config`
restores the old never-overwrite behaviour, `--no-packages` deploys config
only, and `--force-config` is still accepted (backup+replace is the
default). Manager-side rewrites additionally back up under
`~/.config/mutt/backups/<timestamp>/`. `--dry-run` prints everything it
would do and writes nothing.

`install.sh` also symlinks the manager into `~/.local/bin/mutt-account`
(`$XDG_BIN_HOME` if set) so `mutt-account` is on PATH — if a link or file
already exists there pointing elsewhere it is kept with a warning instead
(`--skip-symlink` opts out entirely). If that directory isn't on your PATH
the installer warns; add it (e.g. `export PATH="$HOME/.local/bin:$PATH"`).
Smoke-test the result with `mutt-account --help`.

### 2. Set up the password store (pass + GPG)

Account passwords are stored with [`pass`](https://www.passwordstore.org/),
encrypted by a GPG keypair. On a fresh machine neither exists yet, so
omamutt walks you through it — automatically during `./install.sh`
(skipped with a one-line note when already set up), or any time via:

```sh
mutt-account setup-pass                # add --key <keyid> to pick among keys
```

The walker detects whether GPG secret keys exist; if none, it offers to
generate one (`gpg --full-generate-key`, including the passphrase prompt via
pinentry), then finishes with `pass init <keyid>`. It is idempotent, and
non-interactive runs print the equivalent manual commands instead of
generating anything. Details, the pinentry requirement, and the manual
equivalent are in [First run: pass/GPG setup](#first-run-passgpg-setup)
below. `add --store-pass` and `passwd` also check readiness first and offer
this setup on the spot.

### 3. Add your first account

**a) Fresh setup** — interactive wizard:

```sh
mutt-account add
```

It asks for identity (name/email and a short account id used in file names,
mbsync, and msmtp), IMAP host/user/port/SSL, where passwords live
(`pass` recommended; plaintext is an opt-in that forces 0600 files), SMTP
host/port/user (derived defaults; reusing the IMAP pass entry is offered),
the local Maildir (default `~/Mail/<id>`), and special-folder names
(sensible defaults are shown). Gmail/Google Workspace hosts are detected
automatically and get the `[Gmail]/…` folder preset, per-folder mbsync
channels, and X-GM-RAW search. The account gets the next free F-key **pair**
(local + direct-IMAP mode, e.g. F1/F2 for the first account — F5 is reserved
for mail sync, never allocated), a summary is shown for confirmation, and
passwords are stored if you agree. Everything is generated from the new
registry at `~/.config/mutt/accounts.d/<id>.account` (see
[How accounts are stored](#how-accounts-are-stored)); afterwards:

```sh
mutt-account doctor        # should be clean-ish; see step 4
mbsync <id>                # initial sync (add prints the exact mbsync_id)
notmuch new                # index the mail
```

The same command works non-interactively with flags — see the example in
[How accounts are stored](#how-accounts-are-stored). Two modes are always
generated: **local Maildir** (offline, via mbsync) and **direct IMAP**
(live connection), switchable with the account's two F-keys.

**b) Existing hand-written setup** — adopt it instead of re-creating:

```sh
./install.sh --migrate     # or just re-run ./install.sh (auto-migrates when
                           # unmanaged accounts/*.muttrc files are found)
```

This seeds a registry per account from your existing
`accounts/*.muttrc`, `~/.mbsyncrc`, `~/.msmtprc`, F-key macros, and default
account, then regenerates everything in managed form — with backups before
any write (see [Migration notes](#migration-notes)). One duty afterwards:
if an account had no `~/.msmtprc` entry, its SMTP host/port were **guessed**
and marked `smtp_verified = no` (`doctor` warns). Send a test mail from
that account; if it arrives, flip the flag with `mutt-account edit <id>`
(set `smtp_verified = yes`).

### 4. Verify and first launch

```sh
mutt-account doctor        # aim: 0 errors, 0 warnings
mbsync -a && notmuch new   # or wait for the timer:
systemctl --user status mbsync.timer
neomutt                    # F-keys switch accounts; F5 or S syncs mail
```

`doctor` checks dependencies, config parse (`neomutt -D`), registry drift,
Maildir presence, and that every `pass` entry exists. Send a test mail from
each account once — that also proves the SMTP side. Gmail/Google Workspace
with 2FA needs an [App Password](https://support.google.com/accounts/answer/185833);
a regular password will be rejected.

### Day-to-day

```sh
mutt-account list                 # accounts, F-keys, modes
mutt-account show <id>            # registry for one account (secrets redacted)
mutt-account edit <id>            # $EDITOR on the registry → validate + regenerate
mutt-account delete <id>          # removes config; Maildir + pass entries kept
                                  # (--purge-mail / --purge-pass to remove those too)
mutt-account passwd <id>          # set/change stored password(s)
mutt-account setup-pass           # guided pass/GPG setup (idempotent)
mutt-account update --check       # is a newer omamutt available? (exit 1 = yes)
mutt-account update               # pull + redeploy (see Updating)
mutt-account doctor               # health check
```

### Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `gpg: agent_genkey failed: No pinentry` during setup | A pinentry program is needed for the passphrase prompt. Missing entirely → `./install.sh` installs the `pinentry` package. Binary exists but agent still fails → stale agent (started before pinentry existed), a `pinentry-program` in `gpg-agent.conf` pointing at a missing/GUI/emacs binary, or the `pinentry` wrapper choosing a GUI backend with no reachable display. `setup-pass` now diagnoses which (configured program, `$DISPLAY`, `TERM`, controlling tty), offers a pid-verified agent restart (`gpgconf --kill agent`, falling back to `systemctl --user restart gpg-agent.service` for systemd-supervised agents), then a `pinentry-curses` fallback (probed before retrying). Details in [First run: pass/GPG setup](#first-run-passgpg-setup). |
| `pass not ready …` from `add`/`passwd` | No GPG secret key and/or no `pass init` yet. Run `mutt-account setup-pass` (guided) — interactive runs offer it automatically. |
| `doctor` warns `SMTP … unverified` | SMTP was guessed during migration. Send a test mail from the account, then `mutt-account edit <id>` → `smtp_verified = yes`. |
| Gmail sign-in rejected | With 2FA on, use an App Password for both IMAP and SMTP. |
| F5 doesn't switch accounts | By design: F5 (and `S`) syncs mail. Accounts use the F-key pairs shown by `mutt-account list` and in the managed block at the top of `~/.config/mutt/muttrc`. |
| NeoMutt won't start / config error | Run `mutt-account doctor` (it runs a real `neomutt -D` parse). To roll back: restore `<file>.bak.<timestamp>` copies next to each config file, or the manager backups in `~/.config/mutt/backups/<timestamp>/`; `mutt-account regenerate` re-renders all managed files from the registries. |
| `update` refuses: `uncommitted changes` | Commit or stash in the checkout first, or deploy as-is with `mutt-account update --force`. |
| Mail not syncing | `systemctl --user status mbsync.timer`, `journalctl --user -u mbsync.service`; manual sync: `mbsync -a && notmuch new`. |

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
tests/run-tests.sh          sandbox test suite (fake $HOME, stubbed pass/gpg/pinentry)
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

Runs `install.sh` + `mutt-account` in a throwaway `$HOME` with stubbed
`pass`/`gpg`/`pinentry`: dry-run writes nothing, install is idempotent and
updates templates on re-run (with backups, incl. auto-migrating unmanaged
legacy config), add (incl. Gmail preset + plaintext redaction), edit via
`$EDITOR`, delete (mail kept), duplicate/invalid rejection, F-key
allocation skipping F5, regenerate after drift, guided pass/GPG setup
(driven over a pty, incl. missing-pinentry, stale-agent, GUI/emacs pinentry
and `TERM=dumb` cases), self-update from a local git checkout, and
migration of a synthetic legacy config — finishing with a real
`neomutt -D` parse and `mutt-account doctor`.
