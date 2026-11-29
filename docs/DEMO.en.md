# FIM Live Demo Guide (Windows 11)

[Bahasa Indonesia](DEMO.md)

This guide runs the complete FIM stack (backend + dashboard) on one
Windows 11 laptop with a single command, then walks through every
detection capability in order. All file changes happen in a sample site
inside the demo folder; no other server is touched and nothing leaves the
machine except Telegram (optional).

Full walkthrough: about 15 minutes. Short version (steps 1–6 and 10):
about 7 minutes.

The dashboard can be switched to English with the language button (ID/EN)
in the top bar; the labels below are the English ones.

## Contents

1. [What the demo shows](#1-what-the-demo-shows)
2. [Preparation, the day before](#2-preparation-the-day-before)
3. [Starting the demo](#3-starting-the-demo)
4. [Step-by-step walkthrough](#4-step-by-step-walkthrough)
5. [Stopping and starting over](#5-stopping-and-starting-over)
6. [Troubleshooting](#6-troubleshooting)
7. [Frequently asked questions](#7-frequently-asked-questions)
8. [Command summary](#8-command-summary)

## 1. What the demo shows

| Capability | Visible evidence | Step |
| --- | --- | --- |
| SHA-256 baseline | Hash of every file; Initialize baseline button | 2 |
| New file detection | `CREATED` event on Dashboard and Audit Trail | 4 |
| Content change detection | `MODIFIED`, old hash ≠ new hash | 5 |
| Uploads policy | An image in `wp-content/uploads` raises no event | 6 |
| Permission change detection | `MODE_CHANGED` with unchanged content | 7 |
| Deletion detection | `DELETED` | 8 |
| Automatic quarantine | File unreadable (`chmod 000`) / ReadOnly | 4, 9 |
| Quarantine undone | `QUARANTINE_BREACH`, then quarantined again | 9 |
| Release with a reason | `RELEASED` block with actor and reason | 10 |
| Hash-chained ledger | Chain verifies; an edited copy fails | 11 |
| Maintenance mode | Scanning paused during an authorised update | 12 |
| Auditor role | Every change control disabled | 13 |

## 2. Preparation, the day before

Preparation needs internet once (Go modules and npm packages). After that
the demo runs offline.

### 2.1 Install the software

Open PowerShell and run:

```powershell
winget install --id GoLang.Go -e
winget install --id OpenJS.NodeJS.LTS -e
winget install --id Git.Git -e
```

Close and reopen PowerShell, then check:

```powershell
go version     # go1.26.x
node --version # v22.12 or newer
```

### 2.2 Linux mode through WSL (recommended)

On Windows, quarantine can only set the ReadOnly attribute: the file can
still be read. To show the same quarantine as on the production server
(`chmod 000`, the file cannot be read at all), run the backend in WSL.
Skip this section if you do not use WSL.

```powershell
wsl --install -d Ubuntu    # once; restart if asked, then create the Ubuntu user
```

In the Ubuntu terminal, install Go (no sudo, into `~/.local/go`):

```bash
curl -fsSL https://go.dev/dl/go1.26.11.linux-amd64.tar.gz -o /tmp/go.tgz
mkdir -p ~/.local && tar -C ~/.local -xzf /tmp/go.tgz
echo 'export PATH=$HOME/.local/go/bin:$PATH' >> ~/.bashrc
~/.local/go/bin/go version
```

### 2.3 Get the code

Both repositories must sit next to each other in one folder:

```powershell
cd D:\
git clone https://github.com/firzaaditiya/backend-fim.git
git clone https://github.com/firzaaditiya/frontend-fim.git
```

```text
D:\
├── backend-fim\
└── frontend-fim\
```

### 2.4 Dress rehearsal

Run the whole walkthrough in section 4 once. The first run installs the
npm packages and compiles the backend, so it takes longer (1–3 minutes).

```powershell
cd D:\backend-fim
powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 -Linux   # or without -Linux
```

Afterwards, clear the data so the demo starts from scratch:

```powershell
powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 reset
```

### 2.5 Telegram (optional)

To receive alerts on a phone during the demo: create a bot with
@BotFather, note the token and chat ID, then during the demo fill them in
**Settings → Telegram notifications** and press the test button. Telegram
needs internet; every other feature works without it.

### 2.6 Laptop

- Power plan: no sleep, screen stays on.
- Turn on *Do not disturb* so notifications do not show on the projector.
- Browser zoom 110–125% so text is readable from a distance.
- Close other programs that use port 3000 or 8080.

## 3. Starting the demo

Open PowerShell in the `backend-fim` folder:

```powershell
cd D:\backend-fim
powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 -Linux
```

Without WSL, leave out `-Linux`.

What happens:

1. The backend is built and started in **its own window**, so the scan log
   (`[Scan]`, `[Quarantine]`, `[Metrics]`) is visible live. This window can
   be shown to the audience.
2. The dashboard (Vite) runs in a second window.
3. The browser opens `http://localhost:3000/secure-gate`.
4. The original PowerShell window prints a summary and is ready for the
   scenario commands.

```text
FIM demo is running
  Dashboard   http://localhost:3000
  Backend     http://127.0.0.1:8080/api/v1/healthz
  Watch path  /home/<user>/fim-demo/www
  Quarantine  chmod 000 (WSL)
```

The watched sample site holds seven WordPress-like files (`index.php`,
`wp-login.php`, `wp-includes/`, a theme, a plugin, `.htaccess`).

## 4. Step-by-step walkthrough

Each scenario changes a file in the sample site. The change shows on the
dashboard at the **next scan, at most 30 seconds later**; the countdown is
on the Dashboard (*Next scan*). Use the wait to explain what is happening.

Run every scenario command in the original PowerShell window, from the
`backend-fim` folder. Define a short alias first:

```powershell
function attack { powershell -ExecutionPolicy Bypass -File scripts\demo-attack.ps1 @args }
```

### Step 1 — Super Admin account

1. On the sign-in page click **First admin setup**.
2. Enter a username (e.g. `admin`) and a password of 8–72 characters, then
   create the account.
3. Sign in with it.

Explain: setup works only once; once an admin exists the setup endpoint
refuses. The session lives in an HttpOnly cookie that JavaScript cannot
read.

### Step 2 — Baseline

First show what the baseline will contain:

```powershell
attack hashes
```

The output is the SHA-256 (and, in Linux mode, the permissions) of every
file.

Then on the dashboard: **Settings → Initialize baseline**, then **Start
monitoring**.

Explain: the baseline is the fingerprint of every file while the site is
clean. Each cycle FIM recomputes the hashes and compares them; timestamps
are not used because they are easy to forge. `BASELINE_INIT` and
`MONITORING_START` blocks appear in the Audit Trail straight away.

### Step 3 — Dashboard

Open **Dashboard**: number of watched files, countdown to the next scan,
per-cycle performance chart, and the quarantine panel (still empty).

### Step 4 — A webshell is uploaded

```powershell
attack webshell
```

Creates `wp-content/uploads/2026/11/wp-cache.php`, a marker file that does
nothing. After the next scan:

- Dashboard: a **CREATED** event; the file appears in *Currently
  quarantined files*.
- Backend window: a `[Quarantine]` log line.

Show what quarantine does:

```powershell
attack check
```

Linux mode: permissions `----------` and `Permission denied` on read.
Windows mode: ReadOnly attribute, writing is refused.

Explain: the file is not deleted so it stays available as evidence; its
original permissions are recorded so they can be restored exactly.

### Step 5 — File content is changed

```powershell
attack modify
```

The output prints the SHA-256 before and after. After the scan: a
**MODIFIED** event and `index.php` is quarantined. Open **Audit Trail**
and click the block: the old and new hashes match the command output.

### Step 6 — An image is uploaded (no alarm)

```powershell
attack upload
```

No event. Explain: non-code files under `wp-content/uploads` (images,
documents) are excluded so legitimate media uploads do not raise alarms;
code-like files (`.php`, `.htaccess`, …) in the same folder are still
watched, as in step 4.

### Step 7 — File permissions are changed

```powershell
attack chmod
```

Linux mode: `chmod 777` on the plugin file without touching its content.
Windows mode: the ReadOnly attribute is set. A **MODE_CHANGED** event; the
file is quarantined.

### Step 8 — A file is deleted

```powershell
attack delete
```

A **DELETED** event. Nothing is quarantined because the file is gone, but
the event is recorded.

### Step 9 — An attacker undoes the quarantine

```powershell
attack breach
```

Restores the permissions of the step 4 webshell outside FIM. A
**QUARANTINE_BREACH** event, and the file is quarantined again right away.
Run `attack check` to show it is locked again.

### Step 10 — Releasing a quarantined file

On the Dashboard, *Currently quarantined files*: pick `index.php`,
**Release quarantine**, enter a reason (e.g. "change reviewed"), confirm.
The original permissions come back and a **RELEASED** block records who
released it and why.

### Step 11 — The ledger cannot be changed silently

1. **Audit Trail → Verify ledger**: *Chain intact*.
2. **Verify baseline**: the baseline digest matches.
3. **Export JSON**: `fim-ledger-export.json` is saved to Downloads.
4. In PowerShell:

   ```powershell
   powershell -ExecutionPolicy Bypass -File scripts\demo-tamper.ps1
   ```

   The script copies the export, changes the file name in one detection
   block (as an attacker hiding a trace would), then checks both files
   with the standalone verifier `cmd/verify`:

   ```text
   1) Original export ...   VALID: ... exit code 0
   2) Edited copy ...       INVALID: block BLK-000003 hash mismatch ... exit code 1
   ```

Explain: every block stores the hash of the previous block. Editing one
record changes its hash so it no longer matches; verification points at
the edited block. The original export and the server data are untouched.

### Step 12 — Maintenance mode (optional)

1. **Settings → Enable maintenance**. The Dashboard shows MAINTENANCE;
   scan cycles are skipped.
2. Explain: used during authorised WordPress or plugin updates so those
   changes are not quarantined.
3. After the update: **Update baseline** with a reason, then **Disable
   maintenance**.

Update baseline is refused while files are still quarantined; release
them in the quarantine panel first, or skip this step.

### Step 13 — Auditor role (optional)

1. **Settings → Auditor account**, create an account.
2. Open an InPrivate/Incognito window and sign in as the auditor.
3. Show that Dashboard and Audit Trail are readable while every change
   control is disabled. The backend also refuses change requests from an
   auditor (HTTP 403), so the restriction is not only in the interface.

## 5. Stopping and starting over

```powershell
powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 status   # what is running
powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 stop     # stop everything
powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 reset    # delete accounts, ledger, sample site
```

`reset` asks you to type `yes`. Demo data lives in `backend-fim\.run\`
(Windows mode) or `~/fim-demo` inside WSL (Linux mode) and never goes into
Git.

## 6. Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `Port 8080 is already in use` | An old backend is still running | `scripts\demo.ps1 stop`; otherwise close the program using the port |
| `Port 3000 is already in use` | Another dev server is running | Close the old Vite/Node window |
| `running scripts is disabled` | Execution policy | Always run `powershell -ExecutionPolicy Bypass -File ...` |
| Backend does not start | Build or config error | Read the backend window, or run `scripts\dev.ps1` to see the error in the same window |
| `-Linux`: `go not found` | Go is not installed in WSL | Repeat section 2.2 |
| `-Linux` is slow the first time | First compile inside WSL | Normal (about a minute); later starts are fast |
| No event yet | Waiting for the cycle | Watch the countdown (max. 30 seconds) |
| `is quarantined ... Release it first` | The scenario file is already quarantined | Release it on the Dashboard, or `reset` |
| `already deleted` | The delete scenario already ran | `reset` restores the sample site |
| Sign-in: *Too many sign-in attempts* | Login limiter, 10/minute | Wait as the message says |
| Telegram test fails | No internet / wrong token | Carry on without Telegram |
| Windows mode: quarantined file still readable | Windows limitation (ReadOnly) | Explain it; use `-Linux` for `chmod 000` |

## 7. Frequently asked questions

**Why polling instead of filesystem notifications (inotify)?**
The result is deterministic and no change is missed while the daemon
restarts; every cycle compares all files with the baseline. The trade-off:
a change that appears and is reverted between two cycles is not seen, and
detection is delayed by at most one interval.

**Why quarantine instead of deleting?**
The file stays as evidence and can be inspected. Its original permissions
are recorded so a release restores them exactly if the file turns out to
be legitimate.

**What if an attacker edits the ledger?**
Changing one block makes its hash disagree with the next block;
verification points at that block (step 11). A local chain cannot detect
removal of the very last blocks; for that, the head hash is sent off the
server in Telegram alerts and backups as a reference.

**What if an attacker gains root?**
An attacker with root can stop the daemon or change anything on the
server. FIM detects and records file changes; it does not replace server
access hardening.

**Does scanning slow the web server down?**
On the server the daemon runs with low CPU and I/O priority and a 256 MB
memory limit (`deploy/fim.service`). Each cycle's duration and memory are
shown in the Dashboard performance chart.

**Why does the Windows demo differ from the server?**
Windows has no Unix permissions; `chmod 000` becomes the ReadOnly
attribute. `-Linux` runs the same backend on Linux (WSL), so it behaves
exactly as on the Ubuntu server.

## 8. Command summary

```powershell
cd D:\backend-fim
function attack { powershell -ExecutionPolicy Bypass -File scripts\demo-attack.ps1 @args }

powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 -Linux   # start (without -Linux: Windows)
attack hashes      # baseline contents
attack webshell    # CREATED
attack check       # effect of quarantine
attack modify      # MODIFIED
attack upload      # no event
attack chmod       # MODE_CHANGED
attack delete      # DELETED
attack breach      # QUARANTINE_BREACH
powershell -ExecutionPolicy Bypass -File scripts\demo-tamper.ps1   # edited ledger -> detected
powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 stop
powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 reset
```
