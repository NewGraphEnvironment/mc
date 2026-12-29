#' Render a markdown draft to HTML email body
#'
#' Reads a markdown file, strips everything above the first `---` separator
#' (header metadata), converts the remaining markdown to HTML, inlines table
#' styles for Gmail compatibility, and appends the New Graph signature.
#'
#' @param path Path to the markdown draft file.
#' @param sig Logical. Append a signature? Default `TRUE`.
#' @param sig_path Path to a custom signature HTML file. Default `NULL`
#'   uses the bundled New Graph signature. Ignored when `sig = FALSE`.
#'
#' @return A character string of HTML ready for [mc_send()].
#'
#' @details
#' Gmail strips `<style>` blocks from HTML emails. This function adds inline
#' styles to `<table>`, `<th>`, and `<td>` elements so tables render correctly.
#'
#' Every link gets `target="_blank" rel="noopener noreferrer"`, so a reader
#' clicking it in webmail opens a new tab rather than leaving their inbox. A
#' link that already sets `target` or `rel` keeps its own value.
#'
#' The markdown file should follow the compost template format:
#'
#' ```
#' # Email to Recipient - Topic
#'
#' **Subject:** ...
#'
#' **To:** ...
#'
#' ---
#'
#' Hi Name,
#'
#' Body text here.
#' ```
#'
#' Everything above and including the `---` line is stripped. Everything below
#' is converted to HTML.
#'
#' @examples
#' \dontrun{
#' html <- mc_md_render("communications/20260222_brandon_cottonwood_draft.md")
#' cat(html)
#' }
#'
#' @importFrom chk chk_string chk_flag chk_null_or vld_string
#' @importFrom commonmark markdown_html
#' @export
mc_md_render <- function(path, sig = TRUE, sig_path = NULL) {
  chk::chk_string(path)
  chk::chk_flag(sig)
  chk::chk_null_or(sig_path, vld = chk::vld_string)
  if (!file.exists(path)) {
    stop("File not found: ", path, call. = FALSE)
  }

  raw <- read_md(path)

  # Strip header: everything up to and including the --- separator
  body_md <- strip_md_header(raw)

  # Convert markdown to HTML
  body_html <- commonmark::markdown_html(body_md, extensions = TRUE)

  # Inline table styles for Gmail compatibility, and links in a new tab
  body_html <- inline_table_styles(body_html)
  body_html <- inject_link_target(body_html)

  # Append signature

  if (sig) {
    body_html <- paste0(body_html, "\n", mc_sig(path = sig_path))
  }

  body_html
}


#' Read a markdown file as one UTF-8 string (internal)
#'
#' Without a byte order mark, and with `\n` line ends.
#' @noRd
read_md <- function(path) {
  bytes <- readBin(path, "raw", file.size(path))
  if (length(bytes) >= 3 && identical(bytes[1:3], as.raw(c(0xef, 0xbb, 0xbf)))) bytes <- bytes[-(1:3)]
  sub("\n$", "", gsub("\r\n?", "\n", bytes_to_utf8(bytes)))
}


#' Bytes as a UTF-8 string (internal)
#'
#' A byte that is not part of a UTF-8 character is read as Windows-1252 (latin1
#' with curly quotes and dashes), so latin1 text keeps its accents, and so does
#' UTF-8 text with one such byte pasted in.
#' @param bytes Raw vector.
#' @noRd
bytes_to_utf8 <- function(bytes) {
  bytes <- bytes[bytes != 0]
  text <- rawToChar(bytes)
  Encoding(text) <- "UTF-8"
  if (validUTF8(text)) return(text)
  stray <- gregexpr(paste0(
    "(?:[\\xC2-\\xDF][\\x80-\\xBF]|\\xE0[\\xA0-\\xBF][\\x80-\\xBF]|",
    "[\\xE1-\\xEC\\xEE\\xEF][\\x80-\\xBF]{2}|\\xED[\\x80-\\x9F][\\x80-\\xBF]|",
    "\\xF0[\\x90-\\xBF][\\x80-\\xBF]{2}|[\\xF1-\\xF3][\\x80-\\xBF]{3}|",
    "\\xF4[\\x80-\\x8F][\\x80-\\xBF]{2})(*SKIP)(*FAIL)|[\\x80-\\xFF]"
  ), rawToChar(bytes), perl = TRUE, useBytes = TRUE)[[1]]
  parts <- as.list(bytes)
  parts[stray] <- lapply(bytes[stray], function(b) {
    charToRaw(iconv(rawToChar(b), "CP1252", "UTF-8", sub = "?"))
  })
  text <- rawToChar(unlist(parts))
  Encoding(text) <- "UTF-8"
  text
}


#' Split a markdown file's YAML header from its body (internal)
#'
#' The one reader of where a header starts and ends, shared by
#' `strip_md_header()`, `parse_frontmatter()` and `frontmatter_set()`.
#' A header opens at a `---` that is the first line with anything on it and
#' closes at the next `---` line, which may end the file. YAML decides what
#' the lines between are:
#' - Keys and values, or nothing: a header.
#' - Lines of the email template (`**To:** ...`): a header with no fields.
#' - Anything else is text between two rules, unless it names one of
#'   `md_fields()` with a colon or starts with a key. Then it is a header that
#'   was not closed or is not valid YAML, and that is an error.
#'
#' @param md Character string of raw markdown.
#' @return `NULL` when `md` has no header, else a list with `meta`, `body`, and
#'   `open` and `close`, the line numbers of the two `---`.
#' @noRd
split_md_header <- function(md) {
  lines <- md_lines(md)
  open <- which(!is_blank(lines))[1]
  if (is.na(open) || !is_md_rule(sub("^[\\s\u00a0]+", "", lines[open], perl = TRUE))) return(NULL)

  after <- seq_along(lines)[-seq_len(open)]
  close <- after[is_md_rule(lines[after])][1]
  if (is.na(close)) {
    if (!any(is_md_field(lines[after])) && !names_field(first_paragraph(lines[after]))) return(NULL)
    stop("The header opened by `---` is never closed. Add a `---` line after ",
         "its last field. ", if_text(), call. = FALSE)
  }

  block <- read_block(lines[after[after < close]])
  # Below a blank line, `# Welcome` between two rules is a heading
  if (block$kind == "comments" && open > 1) return(NULL)
  if (block$kind == "text") return(NULL)
  if (block$kind == "unreadable") {
    stop("The lines between the first two `---` are not a header mc can read",
         if (!is.null(block$error)) paste0(" (", block$error, ")"),
         ". If the header has no `---` after its last field, add one. ", if_text(), call. = FALSE)
  }
  list(meta = block$meta, body = md_body(lines[after[after > close]]), open = open, close = close)
}


#' Join the lines of a body, without the empty ones it starts with (internal)
#' @noRd
md_body <- function(lines) {
  start <- which(!grepl("^\\s*$", lines, perl = TRUE))[1]
  if (!is.na(start)) lines <- lines[start:length(lines)]
  paste(lines, collapse = "\n")
}


#' What the lines before a closing `---` are (internal)
#'
#' The one verdict on a block, for a header at the top of a file and for one
#' with something above it. `!expr` is read as text.
#' @return List: `kind`, one of `"map"` (keys and values, or nothing),
#'   `"comments"` (nothing but `#` lines), `"template"` (`**To:** ...` lines),
#'   `"unreadable"` (a header YAML cannot read) and `"text"`; `meta`, the
#'   values of a map, else an empty list; and `error`, YAML's message or `NULL`.
#' @noRd
read_block <- function(lines) {
  error <- NULL
  meta <- tryCatch(
    suppressWarnings(yaml::yaml.load(paste(lines, collapse = "\n"), eval.expr = FALSE)),
    error = function(e) {
      error <<- conditionMessage(e)
      NULL
    }
  )
  filled <- lines[!is_blank(lines)]
  comment <- grepl("^\\s*#", filled, perl = TRUE)
  kind <- if (is.null(error) && is.null(meta)) {
    if (length(filled)) "comments" else "map"
  } else if (is.null(error) && is.list(meta) && !is.null(names(meta))) {
    "map"
  } else if (all(grepl("^\\s*\\*\\*[^*]+\\*\\*", filled, perl = TRUE)) && any(is_md_field(filled))) {
    "template"
  } else if (names_field(filled) || isTRUE(is_md_key(filled[!comment])[1])) {
    "unreadable"
  } else {
    "text"
  }
  list(kind = kind, meta = if (kind == "map" && length(meta)) meta else list(), error = error)
}


#' What to do when lines taken for a header are text (internal)
#' @noRd
if_text <- function() "If those lines are text, write `\\:` for their colons."


#' The lines of a text, an empty last one included (internal)
#' @noRd
md_lines <- function(md) {
  # With a line break added, or strsplit() drops an empty last line
  strsplit(paste0(md, "\n"), "\n", fixed = TRUE)[[1]]
}


#' Which lines are blank, a `---`, or a YAML key? (internal)
#'
#' A no-break space, which pasted text can hold, counts as a space.
#' @noRd
is_blank <- function(lines) grepl("^[\\s\u00a0]*$", lines, perl = TRUE)

#' @noRd
is_md_rule <- function(lines) grepl("^---[\\s\u00a0]*$", lines, perl = TRUE)

#' @noRd
is_md_key <- function(lines) grepl("^[\"']?[\\w.-]+[\"']?\\s*:(?:\\s|$)", lines, perl = TRUE)


#' The fields a markdown file's header may set (internal)
#'
#' `draft_id` is read by [mc_md_draft()] only.
#' @noRd
md_fields <- function() {
  c("to", "subject", "cc", "bcc", "from", "thread_id", "draft_id",
    "attachments", "inline_images", "labels", "sig")
}


#' Which lines set one of `md_fields()`? (internal)
#'
#' As YAML (`to: ...`) or as the email template writes it (`**To:** ...`).
#' @noRd
is_md_field <- function(lines) {
  grepl(paste0("^[\\s\u00a0]*[\"'*]*(?:", paste(md_fields(), collapse = "|"), ")[\"'*]*\\s*:"),
        lines, ignore.case = TRUE, perl = TRUE)
}


#' Is one of `md_fields()` named with a colon anywhere in these lines? (internal)
#'
#' Wider than `is_md_field()`, for lines YAML cannot read: `{to: a, bcc: b`,
#' `- to: a`, and YAML's `? to`.
#' @noRd
names_field <- function(lines) {
  fields <- paste0("[\"'*]*(?:", paste(md_fields(), collapse = "|"), ")[\"'*]*")
  any(grepl(paste0("(?:^|[^\\w.@-]|^\\s*-)", fields, "\\s*:|^\\s*\\?\\s*", fields, "\\s*$"),
            lines, ignore.case = TRUE, perl = TRUE))
}


#' The first paragraph of a text (internal)
#' @noRd
first_paragraph <- function(lines) {
  lines <- lines[cumsum(!is_blank(lines)) > 0]
  lines[cumsum(is_blank(lines)) == 0]
}


#' Strip the header above the first `---` separator in markdown
#'
#' Handles two header styles:
#' - YAML frontmatter: see `split_md_header()`.
#' - Legacy compost template header: strips everything up to and including the
#'   first `---\n`. A YAML header right after that `---` has something above
#'   it, which is an error.
#'
#' Used by both [mc_md_render()] and `resolve_part()` in [mc_compose()].
#' If no `---` is found, the full text is returned unchanged.
#' @param md Character string of raw markdown.
#' @return Markdown with header stripped.
#' @noRd
strip_md_header <- function(md) {
  header <- split_md_header(md)
  if (!is.null(header)) return(header$body)
  # A lone `---` on the first line, above plain text
  if (is_md_rule(md_lines(md)[1])) return(md)
  lines <- md_lines(md)
  # A line that ends in `---`
  rule <- grep("---[\\s\u00a0]*$", lines, perl = TRUE)[1]
  if (is.na(rule)) return(md)
  template <- any(is_md_field(lines[seq_len(rule)]))
  # Text that ends in a rule, and no header
  if (rule == length(lines) && !template) return(md)
  below <- lines[-seq_len(rule)]
  if (starts_with_header(below, template)) {
    stop("The header has something above its opening `---`. Only blank lines ",
         "may come before it. ", if_text(), call. = FALSE)
  }
  md_body(below)
}


#' Does the text below the first `---` start with a header? (internal)
#'
#' It does when the lines before the next `---`, or the first paragraph where
#' there is none, name one of `md_fields()`. Below the template's own fields it
#' is the message, which may start `To: all staff`, so there only YAML with one
#' of `md_fields()`, or a paragraph of two or more keys, counts.
#' @param template Does the text above the `---` set one of `md_fields()`?
#' @noRd
starts_with_header <- function(lines, template) {
  close <- which(is_md_rule(lines))[1]
  block <- if (!is.na(close)) read_block(lines[seq_len(close - 1)])
  if (!is.null(block) && any(tolower(names(block$meta)) %in% md_fields())) return(TRUE)
  # A comment or a title may come before the fields
  first <- first_paragraph(lines[!grepl("^\\s*#", lines, perl = TRUE)])
  if (template) return(sum(is_md_key(first)) > 1 && any(is_md_key(first) & is_md_field(first)))
  names_field(if (is.na(close)) first else lines[seq_len(close - 1)])
}


#' Parse YAML frontmatter from a markdown file
#'
#' Returns `list(meta = <named list>, body = <character>)`. When the file
#' has no YAML frontmatter, `meta` is an empty list and `body` is the full
#' file contents.
#'
#' @param path Path to the markdown file.
#' @return List with `meta` (named list) and `body` (character).
#' @noRd
parse_frontmatter <- function(path) {
  if (!file.exists(path)) stop("File not found: ", path, call. = FALSE)
  raw <- read_md(path)
  header <- tryCatch(
    split_md_header(raw),
    error = function(e) stop(path, ": ", conditionMessage(e), call. = FALSE)
  )
  if (is.null(header)) return(list(meta = list(), body = raw))
  header[c("meta", "body")]
}


#' Set one top-level key in a markdown file's YAML frontmatter (internal)
#'
#' Replaces the line `key: ...` in the frontmatter block, or adds it as the
#' block's first line (after the opening `---`, where it cannot fall inside a
#' block scalar that ends the block), and leaves every other byte of the file as it was
#' (line endings included). The block is the one `parse_frontmatter()` reads.
#' The file is written to a temporary file beside it and moved into place.
#'
#' @param path Path to the markdown file.
#' @param key Top-level key, e.g. `"draft_id"`.
#' @param value A string of letters, digits, `_` and `-`, written quoted.
#' @return `path`, invisibly.
#' @noRd
frontmatter_set <- function(path, key, value) {
  if (!grepl("^[A-Za-z0-9_-]+$", value)) {
    stop("Refusing to write ", key, " value '", value, "' to ", path, call. = FALSE)
  }
  # Write the file a symlink points to, not over the link: the rename below
  # replaces whatever sits at `path`.
  path <- normalizePath(path, mustWork = TRUE)
  header <- split_md_header(read_md(path))
  if (is.null(header)) stop("No YAML frontmatter block found in ", path, call. = FALSE)
  # The same lines, each with its own line ending
  txt <- rawToChar(readBin(path, "raw", file.size(path)))
  lines <- regmatches(txt, gregexpr("[^\\r\\n]*(?:\\r\\n|\\r|\\n)|[^\\r\\n]+$", txt,
                                    perl = TRUE, useBytes = TRUE))[[1]]
  line <- paste0(key, ': "', value, '"')
  block <- seq_len(header$close - header$open - 1) + header$open
  at <- block[grepl(paste0("^", key, ":"), lines[block], perl = TRUE, useBytes = TRUE)]
  if (length(at) > 0) {
    lines[at] <- sub("^[^\\r\\n]*", line, lines[at], perl = TRUE, useBytes = TRUE)
  } else {
    eol <- sub("^[^\\r\\n]*", "", lines[header$open], perl = TRUE, useBytes = TRUE)
    lines <- append(lines, paste0(line, eol), after = header$open)
  }
  tmp <- tempfile(tmpdir = dirname(path), fileext = ".md")
  writeBin(unlist(lapply(lines, charToRaw)), tmp)
  # Read the result back before it replaces the file: the key must read as the
  # value and every other key as it did. A block the line cannot be added to
  # (flow style, say) is refused and the file left alone.
  expected <- parse_frontmatter(path)$meta
  expected[[key]] <- value
  got <- tryCatch(parse_frontmatter(tmp)$meta, error = function(e) NULL)
  if (is.null(got) || !setequal(names(got), names(expected)) ||
        !identical(got[names(expected)], expected)) {
    unlink(tmp)
    stop("Writing `", key, ":` would not read back as written", call. = FALSE)
  }
  Sys.chmod(tmp, file.info(path)$mode)
  if (!file.rename(tmp, path)) {
    unlink(tmp)
    stop("Could not write ", path, call. = FALSE)
  }
  invisible(path)
}


#' Add inline styles to HTML tables for Gmail
#'
#' Gmail strips `<style>` blocks so table styling must be inline.
#' Handles bare tags (from commonmark), tags with attributes but no style
#' (commonmark's aligned cells, `<th align="left">`), and tags with an existing
#' `style` attribute (kable/kableExtra), whose declarations are kept after
#' ours. Each tag is matched once, so each declaration is written once, and a
#' tag that already starts with our declarations is left alone.
#'
#' @param html Character string of HTML.
#' @return HTML with inline table styles.
#' @noRd
inline_table_styles <- function(html) {
  cell_css <- "border: 1px solid #ddd; padding: 8px;"
  html <- style_tag(html, "table", "border-collapse: collapse; margin: 12px 0;")
  html <- style_tag(html, "th", cell_css)
  html <- style_tag(html, "td", cell_css)
  html
}


#' Put `css` first in the style of every `<tag>` (internal)
#'
#' @param html Character string of HTML.
#' @param tag Element name, lower case, e.g. `"td"`.
#' @param css Declarations to add.
#' @return HTML with each `<tag>` styled once.
#' @noRd
style_tag <- function(html, tag, css) {
  rewrite_start_tags(html, function(t, name) {
    if (name != tag) return(t)
    a <- tag_attrs(t)
    i <- match("style", a$name)
    if (is.na(i)) {
      return(sub("\\s*/?>$", paste0(' style="', css, '">'), t, perl = TRUE))
    }
    # Valueless (`style`, `style=`): replace the whole attribute
    if (is.na(a$vstart[i])) {
      return(paste0(substr(t, 1, a$astart[i] - 1), ' style="', css, '"',
                    substr(t, a$astart[i] + a$alen[i], nchar(t))))
    }
    if (startsWith(a$value[i], css)) return(t)
    # Rewrite the style value in place, quoted, our declarations first
    new <- paste0('"', css, if (nzchar(a$value[i])) " ", gsub('"', "&quot;", a$value[i], fixed = TRUE), '"')
    if (nzchar(a$quote[i]) && a$quote[i] == "'") {
      new <- paste0("'", css, if (nzchar(a$value[i])) " ", a$value[i], "'")
    }
    paste0(substr(t, 1, a$vstart[i] - 1), new, substr(t, a$vstart[i] + a$vlen[i], nchar(t)))
  })
}


#' Open every link in a new tab (internal)
#'
#' Adds `target="_blank"` and `rel="noopener noreferrer"` to each `<a>` tag
#' that has an `href`, leaving any `target` or `rel` it already sets. A link to
#' an anchor in the message (`href="#notes"`) is left alone.
#'
#' @param html Character string of HTML.
#' @return HTML with each link opening in a new tab.
#' @noRd
inject_link_target <- function(html) {
  rewrite_start_tags(html, function(t, name) {
    if (name != "a") return(t)
    a <- tag_attrs(t)
    href <- a$value[match("href", a$name)]
    # Not a link, or a link within the message, which stays in the message
    if (is.na(href) || startsWith(trimws(href), "#")) return(t)
    add <- c(
      if (!"target" %in% a$name) 'target="_blank"',
      if (!"rel" %in% a$name) 'rel="noopener noreferrer"'
    )
    if (length(add) == 0) return(t)
    sub("\\s*>$", paste0(" ", paste(add, collapse = " "), ">"), t, perl = TRUE)
  })
}


#' The grammar of one HTML attribute (internal)
#'
#' As an HTML reader tokenizes it: a name, which may contain a stray quote
#' (`pipe"`), then optionally `=` and a value. A quote starts a value only
#' after `=`. Shared by `start_tag_regex()` and `tag_attrs()`, so the two agree
#' about where every value ends.
#'
#' @param capture Capture the name (group 1) and raw value (group 2)?
#' @return A PCRE fragment.
#' @noRd
html_attr_regex <- function(capture = FALSE) {
  g <- if (capture) "(" else "(?:"
  paste0(g, "[^\\s/>=]++)(?:\\s*=\\s*", g, "\"[^\"]*\"|'[^']*'|[^\\s>]*))?")
}


#' A regex for any HTML start tag, outside comments and raw text (internal)
#'
#' Attributes are consumed by `html_attr_regex()`, so a `>` or a stray quote
#' inside a value (kableExtra writes tooltips unescaped) does not end the tag.
#' Comments, CDATA and the contents of `<script>` and `<style>` are skipped,
#' as a reader skips them. It matches every tag name, so a scan consumes each
#' tag whole and never reads markup inside another tag's value; pick a tag by
#' name afterwards, as `rewrite_start_tags()` does.
#'
#' @return A PCRE pattern matching one whole start tag.
#' @noRd
start_tag_regex <- function() {
  skip <- "(?:<!--.*?-->|<!\\[CDATA\\[.*?\\]\\]>|<(script|style)\\b.*?</\\1\\s*>)(*SKIP)(*FAIL)|"
  paste0("(?s)", skip, "<[A-Za-z][A-Za-z0-9-]*(?:\\s+", html_attr_regex(), ")*+\\s*/?>")
}


#' Rewrite each HTML start tag in turn (internal)
#'
#' The one walk over start tags, shared by the table styles, the link pass and
#' the cid reader, so all three see the same tags. A body that is not valid
#' UTF-8 (a latin1 signature, say) has its bad bytes replaced with `?` first;
#' otherwise the regex fails and the walk sees nothing.
#'
#' @param html Character string of HTML.
#' @param fun Function of the tag text and its lower-case name, returning the
#'   tag to put in its place.
#' @return HTML with each start tag replaced by `fun()`'s result.
#' @noRd
rewrite_start_tags <- function(html, fun) {
  if (!validUTF8(html)) html <- iconv(html, "UTF-8", "UTF-8", sub = "?")
  m <- gregexpr(start_tag_regex(), html, perl = TRUE)
  regmatches(html, m) <- lapply(regmatches(html, m), function(tags) {
    vapply(tags, function(t) {
      fun(t, tolower(regmatches(t, regexpr("(?<=^<)[A-Za-z][A-Za-z0-9-]*", t, perl = TRUE))))
    }, character(1), USE.NAMES = FALSE)
  })
  html
}


#' Read the attributes of one HTML start tag (internal)
#'
#' Tokenizes left to right, so a quoted value is consumed by the attribute it
#' belongs to and text inside it (`title="a style=b"`) is never read as an
#' attribute of its own.
#'
#' @param tag One start tag, e.g. `'<td align="left" style="x">'`.
#' @return Data frame: `name` (lower case), `value` (unquoted, `""` when
#'   absent), `quote` (`"\""`, `"'"` or `""`), `vstart`/`vlen`, the position
#'   and length of the raw value in `tag` (`NA` when there is none, as in
#'   `style` or `style=`), and `astart`/`alen`, the whole attribute with its
#'   leading space.
#' @noRd
tag_attrs <- function(tag) {
  body_start <- regexpr("^<[A-Za-z][A-Za-z0-9-]*", tag, perl = TRUE)
  offset <- attr(body_start, "match.length")
  rest <- substr(tag, offset + 1, nchar(tag))
  # \G: each attribute starts where the last one ended, as in start_tag_regex()
  m <- gregexpr(paste0("\\G\\s+", html_attr_regex(capture = TRUE)), rest, perl = TRUE)[[1]]
  empty <- data.frame(name = character(), value = character(), quote = character(),
                      vstart = integer(), vlen = integer(), astart = integer(), alen = integer())
  if (m[1] == -1) return(empty)
  cs <- attr(m, "capture.start")
  cl <- attr(m, "capture.length")
  name <- tolower(substring(rest, cs[, 1], cs[, 1] + cl[, 1] - 1))
  has_value <- cl[, 2] > 0
  raw <- ifelse(has_value, substring(rest, cs[, 2], cs[, 2] + cl[, 2] - 1), "")
  quote <- ifelse(grepl("^[\"']", raw) & nchar(raw) >= 2 & substr(raw, 1, 1) == substring(raw, nchar(raw)),
                  substr(raw, 1, 1), "")
  value <- ifelse(nzchar(quote), substr(raw, 2, nchar(raw) - 1), raw)
  data.frame(
    name = name, value = value, quote = quote,
    vstart = ifelse(has_value, cs[, 2] + offset, NA_integer_),
    vlen = ifelse(has_value, cl[, 2], NA_integer_),
    astart = as.integer(m) + offset, alen = attr(m, "match.length")
  )
}
