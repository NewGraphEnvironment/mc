# mc

> Mail Composer. Three lines to draft an email.

Compose, draft, and send emails from markdown files via the Gmail API.
Wraps [gmailr](https://gmailr.r-lib.org/) to eliminate the 80 lines of
boilerplate that every email script repeats.

## Installation

``` r

pak::pak("NewGraphEnvironment/mc")
```

## Setup

Set your default sender address in `~/.Rprofile`:

``` r

options(mc.from = "you@example.com")
```

Or via environment variable in `~/.Renviron`:

    MC_FROM=you@example.com

Then authenticate once per machine:

``` r

mc_auth()
```

## Usage

Write your email body in markdown. Everything above the `---` separator
is a human-readable envelope (notes for the author) and is stripped by
[`mc_md_render()`](https://newgraphenvironment.github.io/mc/reference/mc_md_render.md)
before conversion. Recipients, subject, and other envelope fields are
set as R parameters in
[`mc_send()`](https://newgraphenvironment.github.io/mc/reference/mc_send.md).

``` markdown
# Email to Brandon - Cottonwood

**Subject:** Cottonwood plugs - 2026 planting
**To:** brandon@example.com

---

Hi Brandon,

Quick question about the cottonwood plugs.

Thanks,
Al
```

Draft it in three lines:

``` r

library(mc)
mc_draft("communications/draft.md",
         to = "brandon@example.com",
         subject = "Cottonwood plugs - 2026 planting")
```

That creates a Gmail draft with HTML formatting and the standard
signature appended. Authentication happens automatically via cached
OAuth tokens (run
[`mc_auth()`](https://newgraphenvironment.github.io/mc/reference/mc_auth.md)
once per machine to set up).

When you’re ready to send for real, name the act:

``` r

mc_send("communications/draft.md",
        to = "brandon@example.com",
        subject = "Cottonwood plugs")
```

[`mc_draft()`](https://newgraphenvironment.github.io/mc/reference/mc_draft.md)
can only draft and
[`mc_send()`](https://newgraphenvironment.github.io/mc/reference/mc_send.md)
can only send — there is no flag that flips one into the other. The same
split applies to the frontmatter-driven pair,
[`mc_md_draft()`](https://newgraphenvironment.github.io/mc/reference/mc_md_draft.md)
and
[`mc_md_send()`](https://newgraphenvironment.github.io/mc/reference/mc_md_send.md).

## Tables in emails

Need an R-generated table in your email? Use
[`mc_compose()`](https://newgraphenvironment.github.io/mc/reference/mc_compose.md)
to mix markdown files, HTML, and kable/kableExtra objects:

``` r

df <- data.frame(Site = c("Nechako", "Mackenzie"), Plugs = c(4000, 3000))

body <- mc_compose(
  "communications/intro.md",
  knitr::kable(df, format = "html"),
  "<p>Let me know if this looks right.</p>"
)

mc_send(html = body, to = "brandon@example.com", subject = "Planting plan")
```

Large tables? Wrap in
[`mc_scroll()`](https://newgraphenvironment.github.io/mc/reference/mc_scroll.md)
for horizontal/vertical scrolling:

``` r

mc_compose(
  "<p>Full dataset:</p>",
  mc_scroll(knitr::kable(big_df, format = "html"), direction = "both")
)
```

See
[`vignette("tables-in-emails")`](https://newgraphenvironment.github.io/mc/articles/tables-in-emails.md)
for kableExtra styling and scrolling examples.

## Reference

Full function documentation with examples:
[newgraphenvironment.github.io/mc](https://newgraphenvironment.github.io/mc/)

## Threading

Reply into an existing conversation:

``` r

# Find the thread
mc_thread_find("from:brandon subject:cottonwood")

# Read the conversation to review context
mc_thread_read("19c05f0a98188c91")

# Include drafts in the thread (adds a status column: "sent" / "draft")
mc_thread_read("19c05f0a98188c91", drafts = TRUE)

# Send into it
mc_send("draft.md",
        to = "brandon@example.com",
        subject = "Re: Cottonwood plugs",
        thread_id = "19c05f0a98188c91")
```

[`mc_draft()`](https://newgraphenvironment.github.io/mc/reference/mc_draft.md)
takes `thread_id` too: the draft lands in the conversation, ready to
review and send from there. Drafts and sends into a thread carry
`In-Reply-To` and `References` headers and a `Re:` subject, so
recipients’ mail clients thread them as well.

## Scheduled send

Send an email later with `send_at` — either minutes from now or a
specific time. On macOS and Linux the operating system schedules the
send, so it fires even after the R session that made it has exited:

``` r

# Send in 10 minutes via launchd (macOS) or atd (Linux)
mc_send("draft.md",
        to = "brandon@example.com",
        subject = "Cottonwood plugs",
        send_at = 10)

# Send at a specific time
mc_send("draft.md",
        to = "brandon@example.com",
        subject = "Cottonwood plugs",
        send_at = as.POSIXct("2026-02-24 09:11:00"))
```

The `scheduler` argument selects the backend. Left unset, it is `"auto"`
on macOS and Linux and `"callr"` elsewhere:

- `"auto"` — resolves to `launchd` on macOS or `at` on Linux. The
  OS-native daemon owns the job lifecycle independent of any R session —
  survives shell exit, parent process death, and (on macOS) sleep/wake
  cycles.
- `"callr"` —
  [`callr::r_bg`](https://callr.r-lib.org/reference/r_bg.html)
  background R process, the fallback where no OS-native backend exists.
  **Can be cleaned up if its parent context exits** (one-shot
  `Rscript -e`, RStudio sessions that close, CI), and emits a
  [`warning()`](https://rdrr.io/r/base/warning.html) saying so.
- `"launchd"` / `"at"` — force a specific backend.

Heartbeat log entries land in `~/.mc/send_log.txt` so missed fires are
auditable from the log alone:

- `SCHEDULED` at submission with the target time
- `STARTED` at fire, just before the actual send
- `SENT` / `SKIPPED` / `FAILED` at outcome, with any warning, such as a
  label that could not be applied
- `CANCELLED` when
  [`mc_unschedule()`](https://newgraphenvironment.github.io/mc/reference/mc_unschedule.md)
  removed it

A `SCHEDULED` line with none of the others after its time means the job
never began to send: with callr, its R process died before firing, the
failure mode that the OS-native backends solve.

[`mc_scheduled()`](https://newgraphenvironment.github.io/mc/reference/mc_scheduled.md)
lists the sends waiting with the operating system, and those that did
not go out.
[`mc_unschedule()`](https://newgraphenvironment.github.io/mc/reference/mc_unschedule.md)
cancels one:

``` r

mc_scheduled()
mc_unschedule("20260224090011-k3x9q2ab")
```

If the machine is asleep at the send time, the send fires when it wakes,
within a 5-minute grace period; past that it is skipped and logged as
`SKIPPED`, so a stale email never goes out hours late. With the callr
backend, `caffeinate` also keeps a Mac awake until the email sends.

Outcomes also trigger a macOS desktop notification on success, skip, or
failure.

## Labels

Apply Gmail labels to threads via `mc_send(labels = ...)` or in YAML
frontmatter as `labels:`. Missing user labels are auto-created on first
use (via
[`mc_label_ensure()`](https://newgraphenvironment.github.io/mc/reference/mc_label_ensure.md)):

``` r

mc_send("draft.md",
        to = "brandon@example.com",
        subject = "Cottonwood plugs",
        labels = c("project-x", "urgent"))
```

``` yaml
---
to: brandon@example.com
subject: Cottonwood plugs
labels:
  - project-x
  - urgent
---
```

Pass `labels_create = FALSE` for strict typo-guard (errors on unknown
labels). After-the-fact labelling on existing threads via
`mc_thread_modify(thread_id, add = ...)` — also accepts Gmail system
labels like `INBOX`, `STARRED`, `TRASH` for archive / star / trash
workflows.

## Sending to yourself

`to_self = TRUE` redirects to your own address, strips CC/BCC, and
ignores `thread_id`:

``` r

mc_send("draft.md",
        to = "brandon@example.com",
        subject = "Cottonwood plugs",
        to_self = TRUE)
```

It caps who receives the message — it does not stop the send. If you
want nothing delivered at all, use
[`mc_draft()`](https://newgraphenvironment.github.io/mc/reference/mc_draft.md).

## Troubleshooting

**Sending works from RStudio but fails from `Rscript`, cron or CI with
“Can’t get Google credentials”.** Upgrading rlang invalidates gargle’s
token cache: gargle names the OAuth client with
[`rlang::hash()`](https://rlang.r-lib.org/reference/hash.html), whose
output changed in rlang 1.3.0, so a token minted before the upgrade is
no longer found by a non-interactive session. Check before you rely on
an unattended send, from a fresh process in your home directory, so the
check reads the same startup files as a scheduled send’s job:

    cd ~ && Rscript -e 'mc::mc_auth_check()'

If it reports a mismatch, start a fresh R session (one opened before the
upgrade writes the token under the old name again), move the token file
it names out of the cache, and run
[`mc_auth()`](https://newgraphenvironment.github.io/mc/reference/mc_auth.md).
Keep `GMAILR_OAUTH_CLIENT`, `GMAILR_EMAIL` and `MC_FROM` in
`~/.Renviron`, where a scheduled send’s job can read them.
[`?mc_auth_check`](https://newgraphenvironment.github.io/mc/reference/mc_auth_check.md)
has the details.

## License

MIT
