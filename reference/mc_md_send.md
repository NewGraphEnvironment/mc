# Send an email from a markdown file with YAML frontmatter

One-file workflow: reads metadata (`to`, `subject`, optional `cc`,
`bcc`, `thread_id`, `attachments`, `inline_images`, `labels`, `from`)
from the YAML frontmatter at the top of a markdown draft and dispatches
to
[`mc_send()`](https://newgraphenvironment.github.io/mc/reference/mc_send.md).
Lets callers keep each logical email in a single `.md` file instead of
splitting subject, body, and recipients across a paired `.R` script.

## Usage

``` r
mc_md_send(path, to_self = FALSE, override = list())
```

## Arguments

- path:

  Path to the markdown draft (with YAML frontmatter).

- to_self:

  Logical. If `TRUE`, address the message to the sender and drop `cc`,
  `bcc` and `thread_id`, so it reaches nobody else. The sender is the
  configured one (`getOption("mc.from")` or `MC_FROM`), or `from` in
  `override`, never the file's `from`. Default `FALSE`. Caps the
  recipients; does not stop the send.

- override:

  Named list of arguments to override frontmatter values at call time
  (e.g. `list(subject = "New subject")`). Overrides merge **after**
  frontmatter, so `override` wins.

## Value

Invisibly returns whatever
[`mc_send()`](https://newgraphenvironment.github.io/mc/reference/mc_send.md)
returns.

## Details

Sends. To produce a Gmail draft for review instead, use
[`mc_md_draft()`](https://newgraphenvironment.github.io/mc/reference/mc_md_draft.md).

Required frontmatter fields: `to`, `subject`. Missing either triggers an
error that names the file.

A file may set `to`, `subject`, `cc`, `bcc`, `from`, `thread_id`,
`attachments`, `inline_images`, `labels` and `sig`, and `draft_id`,
which only
[`mc_md_draft()`](https://newgraphenvironment.github.io/mc/reference/mc_md_draft.md)
uses. `labels` takes your own labels, not Gmail's (`TRASH`, `INBOX`). In
`cc`, `bcc`, `attachments`, `inline_images` and `labels` an empty list
(`attachments: []`) is the same as leaving the field out.

`to_self`, `send_at`, `scheduler`, `labels_create`, `html` and
`sig_path` are for the caller to decide, so a file that sets one stops
the call. Pass them in the call. The old names `draft` and `test` stop
it too: use
[`mc_md_draft()`](https://newgraphenvironment.github.io/mc/reference/mc_md_draft.md)
and `to_self`. Any other field, such as `status`, is ignored.

The header starts at the first line that is not blank and ends at the
next `---` line. One that is never closed, or has other text above it,
is an error.

The files in the message, and any `cc` and `bcc`, are printed before it
goes.

## See also

[`mc_md_draft()`](https://newgraphenvironment.github.io/mc/reference/mc_md_draft.md)
to draft from frontmatter,
[`mc_send()`](https://newgraphenvironment.github.io/mc/reference/mc_send.md)
for the argument-driven form.

## Examples

``` r
if (FALSE) { # \dontrun{
mc_md_send("communications/20260413_cindy_newsletter_draft.md")

# Check the rendering in a real inbox without involving anyone else
mc_md_send("communications/20260413_cindy_newsletter_draft.md",
           to_self = TRUE)
} # }
```
