#' Text of a gmailr message, and what a reader should know about it (internal)
#' @param msg A gmailr message object.
#' @return List: `text`, a string, possibly `""`; `note`, a string that says
#'   what was hidden, left out or differs, or `""`.
#' @noRd
message_body <- function(msg) {
  body <- if (is.null(msg$payload)) read_nothing() else read_part(msg$payload, msg$id, top = TRUE)
  list(text = body$text, note = paste(unique(body$note), collapse = "; "))
}


#' What a part with nothing to read gives (internal)
#' @noRd
read_nothing <- function(note = character()) {
  list(text = "", note = note, html = FALSE, unread = FALSE, other = character())
}


#' Read one part of a message, with all it holds (internal)
#'
#' As a mail program shows it: one version of a `multipart/alternative`, and
#' the parts of any other multipart one after the other. A file, or an attached
#' message with all it holds, is not text of the message.
#' @param part A message payload, or a part of one.
#' @param msg_id Gmail's id of the message, to fetch a part it keeps apart.
#' @param top Is this the message itself, which is its text whatever its name?
#' @return List: `text`; `note`, a character vector; `html`, whether the text
#'   comes from HTML; `unread`, whether some of it could not be read; and
#'   `other`, the links, addresses and image names of the HTML.
#' @noRd
read_part <- function(part, msg_id, top = FALSE) {
  type <- tolower(part$mimeType %||% "")
  is_text <- type %in% c("text/plain", "text/html")
  marked <- grepl("^\\s*attachment", part_header(part, "Content-Disposition"), ignore.case = TRUE)
  if (marked) return(read_nothing())
  if (!top && nzchar(part$filename %||% "")) {
    return(read_nothing(if (is_text) "a text part with a file name was not read"))
  }

  if (is_text) return(read_text(part, msg_id, html = type == "text/html"))
  # An attached message is a `message/rfc822`, not a multipart
  if (!startsWith(type, "multipart/")) return(read_nothing())
  read <- lapply(part$parts, read_part, msg_id = msg_id)
  if (type == "multipart/alternative") read_versions(read) else read_all(read)
}


#' The parts of a multipart one after the other (internal)
#' @param read List of `read_part()` results.
#' @noRd
read_all <- function(read) {
  text <- vapply(read, function(x) x$text, "")
  list(
    text = paste(text[has_text(text)], collapse = "\n"),
    note = unlist(lapply(read, function(x) x$note)),
    html = any(vapply(read, function(x) x$html, NA)),
    unread = any(vapply(read, function(x) x$unread, NA)),
    other = unlist(lapply(read, function(x) x$other))
  )
}


#' One version of a `multipart/alternative`: the plain one, if it has text
#' @inheritParams read_all
#' @noRd
read_versions <- function(read) {
  is_html <- vapply(read, function(x) x$html, NA)
  plain <- read_all(read[!is_html])
  page <- if (any(is_html)) read[[max(which(is_html))]] else read_nothing()
  if (!has_text(plain$text)) {
    if (plain$unread && has_text(page$text)) {
      plain$note <- "the plain version could not be read, so this is the formatted one"
    }
    page$note <- c(plain$note, page$note)
    return(page)
  }
  if (page$unread) {
    plain$note <- c(plain$note, "the formatted version could not be read, so the two were not compared")
  } else if (any(is_html)) {
    plain$note <- c(plain$note, compare_versions(plain$text, page$text, page$other))
  }
  plain
}


#' Read a text part (internal)
#' @noRd
read_text <- function(part, msg_id, html) {
  out <- read_nothing()
  out$html <- html
  data <- part$body$data
  if (is.null(data) && !is.null(part$body$attachmentId)) {
    # Gmail leaves a large body out of the message and gives an id for it
    data <- tryCatch(
      gmailr::gm_attachment(part$body$attachmentId, msg_id)$data,
      error = function(e) NULL
    )
    if (is.null(data)) {
      out$unread <- TRUE
      out$note <- "part of the text is missing: Gmail keeps it apart and it could not be read"
      return(out)
    }
  }
  decoded <- decode_part(data, part_header(part, "Content-Type"))
  out$note <- decoded$note
  out$text <- decoded$text
  if (!html) return(out)

  page <- tryCatch(html_text(decoded$text), error = function(e) NULL)
  if (is.null(page)) {
    out$text <- ""
    out$unread <- TRUE
    out$note <- c(out$note, "part of the text is missing: its HTML could not be read")
    return(out)
  }
  out$text <- page$text
  out$other <- page$other
  if (page$hidden) out$note <- c(out$note, "hidden text was left out")
  out
}


#' A header of a part, or `""` (internal)
#' @noRd
part_header <- function(part, name) extract_header(list(payload = part), name)


#' Which strings have something other than space in them? (internal)
#'
#' Not `trimws()`, which is slow on a long run of spaces.
#' @noRd
has_text <- function(x) grepl("[^[:space:]]", x)


#' Decode a part's base64url data to a string (internal)
#'
#' As UTF-8 when it is that, else in the character set the part names.
#' @param content_type The part's `Content-Type` header.
#' @return List: `text` and `note`.
#' @noRd
decode_part <- function(data, content_type = "") {
  if (is.null(data) || !nzchar(data)) return(list(text = "", note = character()))
  bytes <- jsonlite::base64url_dec(data)
  text <- rawToChar(bytes[bytes != 0])
  Encoding(text) <- "UTF-8"
  if (validUTF8(text)) return(list(text = text, note = character()))
  charset <- regmatches(content_type, regexec("charset\\s*=\\s*[\"']?([^\"';[:space:]]+)", content_type,
                                              ignore.case = TRUE))[[1]][2]
  text <- if (!is.na(charset)) {
    tryCatch(iconv(list(bytes), charset, "UTF-8"), error = function(e) NA_character_)
  } else {
    NA_character_
  }
  if (!is.na(text)) return(list(text = text, note = character()))
  list(text = bytes_to_utf8(bytes), note = "some characters may be wrong: their character set is not known")
}


#' HTML as the text a person would see (internal)
#'
#' Leaves out styles, scripts, and elements hidden by their own `hidden`
#' attribute or in one of the ways `style_hides()` knows.
#' @param html A string.
#' @return List: `text`; `hidden`, whether any text was left out as hidden; and
#'   `other`, the links, addresses and image names.
#' @noRd
html_text <- function(html) {
  if (!has_text(html)) return(list(text = "", hidden = FALSE, other = character()))
  # Wrapped, so a fragment or bare text parses too
  doc <- xml2::read_html(charToRaw(enc2utf8(paste0("<div>", html, "</div>"))),
                         encoding = "UTF-8")
  find <- function(xpath) xml2::xml_find_all(doc, xpath)
  drop <- function(nodes) {
    held <- any(has_text(xml2::xml_text(nodes)))
    xml2::xml_remove(nodes)
    held
  }
  drop(find("//style | //script | //head | //title | //template | //comment()"))

  # The marks below are ours alone
  xml2::xml_set_attr(find("//*[@data-mc-size]"), "data-mc-size", NULL)
  xml2::xml_set_attr(find("//*[@data-mc-seen]"), "data-mc-seen", NULL)
  styled <- find("//*[@style]")
  style <- xml2::xml_attr(styled, "style")
  # A page repeats a few styles many times
  known <- unique(style)
  effect <- do.call(rbind, lapply(known, style_hides))[match(style, known), , drop = FALSE]
  gone <- hide_by <- logical()
  if (length(styled)) {
    gone <- effect$gone
    for (mark in c("size", "seen")) {
      set <- !is.na(effect[[mark]])
      xml2::xml_set_attr(styled[set], paste0("data-mc-", mark), effect[[mark]][set])
    }
  }
  hidden <- c(
    drop(styled[gone]),
    drop(find("//*[@hidden][not(contains(@style, 'display'))]")),
    # These two hide only text that no element nearer to it shows again
    drop(find("//text()[ancestor::*[@data-mc-size][1][@data-mc-size='zero']]")),
    drop(find("//text()[ancestor::*[@data-mc-seen][1][@data-mc-seen='no']]"))
  )
  other <- c(xml2::xml_attr(find("//*[@href]"), "href"), xml2::xml_attr(find("//img[@alt]"), "alt"),
             xml2::xml_attr(find("//img[@src]"), "src"))

  # A line for each block and a space between cells, as a page shows them
  for (node in as.list(find("//td | //th"))) xml2::xml_add_sibling(node, "span", " ")
  blocks <- paste0("//", c("p", "div", "table", "tr", "ul", "ol", "li", "dl", "dt", "dd", "h1", "h2", "h3",
                           "h4", "h5", "h6", "blockquote", "pre", "hr", "section", "article", "header",
                           "footer", "center", "address", "fieldset"))
  for (node in as.list(find(paste(blocks, collapse = " | ")))) {
    xml2::xml_add_sibling(node, "span", "\n", .where = "before")
    xml2::xml_add_sibling(node, "span", "\n")
  }
  for (node in as.list(find("//br"))) xml2::xml_add_sibling(node, "span", "\n")
  text <- gsub("[ \t\r\u00a0]+", " ", xml2::xml_text(doc))
  text <- gsub(" ?\n[ \n]*", "\n", text)
  list(text = gsub("^[ \n]+|[ \n]+$", "", text), hidden = any(hidden), other = other)
}


#' The declarations of a `style` attribute (internal)
#'
#' Comments and escapes are undone, and the last value of a property counts, or
#' the last `!important` one.
#' @return Named character vector, lower case.
#' @noRd
style_values <- function(style) {
  style <- gsub("/\\*.*?\\*/", "", style, perl = TRUE)
  escaped <- gregexpr("\\\\[0-9a-fA-F]{1,6}\\s?", style)
  regmatches(style, escaped) <- lapply(regmatches(style, escaped), function(x) {
    vapply(strtoi(gsub("\\\\|\\s", "", x), 16L), function(n) {
      if (is.na(n) || n == 0 || n > 0x10ffff) "" else intToUtf8(n)
    }, "")
  })
  style <- tolower(gsub("\\\\(.)", "\\1", style))
  pairs <- regmatches(style, gregexpr("[^;:]+:[^;]*", style))[[1]]
  name <- trimws(sub(":.*", "", pairs))
  value <- trimws(sub("^[^:]*:", "", pairs))
  important <- grepl("!\\s*important\\s*$", value)
  value <- trimws(sub("!\\s*important\\s*$", "", value))
  last <- order(important, seq_along(value))
  value <- stats::setNames(value, name)[last]
  value[!duplicated(names(value), fromLast = TRUE)]
}


#' How a `style` attribute hides the text in its element (internal)
#'
#' The common ways: `display`, `visibility`, `opacity`, a font size or a box of
#' next to nothing, a place off the page, and clipping. Not a style sheet, or a
#' colour like the background's.
#' @return One-row data frame: `gone`, whether nothing in it shows; `size`,
#'   `"zero"`, `"shown"`, or `NA` when it keeps the size around it; `seen`,
#'   `"no"`, `"yes"` or `NA`, by `visibility`.
#' @noRd
style_hides <- function(style) {
  css <- style_values(style)
  get <- function(name) if (name %in% names(css)) css[[name]] else ""
  number <- "^[+-]?(?:[0-9]+\\.?[0-9]*|\\.[0-9]+)(?:e[+-]?[0-9]+)?"
  num <- function(x) {
    m <- regmatches(x, regexpr(number, x, perl = TRUE))
    if (length(m)) as.numeric(m) else NA_real_
  }
  unit <- function(x) sub("[^a-z%].*", "", sub(number, "", x, perl = TRUE))
  # Next to nothing: 1px or less, or less than a tenth of anything else
  tiny <- function(x) {
    n <- num(x)
    !is.na(n) && (n < 0.1 || (n <= 1 && unit(x) %in% c("px", "pt")))
  }
  off_page <- function(x) {
    n <- num(x)
    !is.na(n) && n <= switch(unit(x), em = , rem = -50, `%` = , vw = , vh = -100, -500)
  }

  clipped <- grepl("hidden|clip", paste(get("overflow"), get("overflow-x"), get("overflow-y")))
  box <- vapply(c("height", "max-height", "width", "max-width"), function(p) tiny(get(p)), NA)
  placed <- get("position") %in% c("absolute", "fixed", "relative")
  away <- vapply(c("left", "right", "top", "bottom"), function(p) off_page(get(p)), NA)
  moved <- vapply(c("text-indent", "margin-left", "margin-top"), function(p) off_page(get(p)), NA)
  opacity <- num(get("opacity"))
  if (unit(get("opacity")) == "%") opacity <- opacity / 100
  gone <- get("display") == "none" || (!is.na(opacity) && opacity < 0.05) ||
    (clipped && any(box)) || (placed && any(away)) || any(moved) ||
    grepl("scale[xy]?\\(\\s*0*\\.?0*\\s*[,)]", get("transform")) ||
    grepl("^rect\\((?:\\s*[01](?:px)?[,\\s]*){4}\\)", get("clip"), perl = TRUE) ||
    grepl("^(?:inset\\(\\s*(?:[5-9][0-9]|100)(?:\\.[0-9]+)?%|circle\\(\\s*0)", get("clip-path"), perl = TRUE)

  size <- get("font-size")
  if (!nzchar(size)) {
    # The size in `font: bold 12px/14px Arial` has a unit, or is 0
    size <- regmatches(get("font"), regexpr("(?<![^\\s])(?:[0-9.]+(?:[a-z]+|%)|0+(?=[/\\s]))", get("font"), perl = TRUE))
    if (!length(size)) size <- ""
  }
  relative <- !nzchar(size) || unit(size) %in% c("em", "%", "ex", "ch") ||
    size %in% c("inherit", "unset", "smaller", "larger")
  seen <- c(hidden = "no", collapse = "no", visible = "yes", initial = "yes")[get("visibility")]
  data.frame(gone = gone, size = if (tiny(size)) "zero" else if (relative) NA_character_ else "shown",
             seen = unname(seen), stringsAsFactors = FALSE)
}


#' Do the plain and formatted versions of a message have the same words?
#'
#' Neither their order nor signs such as a minus are compared.
#' @param other The formatted version's links, addresses and image names, which
#'   a plain version writes out.
#' @return A note, or `NULL` when neither has a word the other lacks.
#' @noRd
compare_versions <- function(plain, page, other = character()) {
  words <- function(x) {
    x <- gsub("[\u00ad\u200b-\u200d\u2060\ufeff]", "", x, perl = TRUE)
    # Split on spaces first: words out of one long string take far longer
    lines <- strsplit(x, "\n", fixed = TRUE)
    # A page's list numbers are not in its text
    lines <- sub("^[> \t]*[0-9]{1,3}[.)][ \t]", "", unlist(lines))
    tokens <- unique(tolower(unlist(strsplit(lines, "[[:space:]]+"))))
    setdiff(unlist(strsplit(tokens, "[^\\p{L}\\p{N}]+", perl = TRUE)), c("", NA))
  }
  p <- words(plain)
  h <- words(page)
  # As a plain version marks a picture and a mail link
  written <- c("image", "cid", "mailto", words(other))
  only_plain <- length(setdiff(p, c(h, written)))
  only_page <- length(setdiff(h, p))
  if (only_plain + only_page == 0) return(NULL)
  paste0("the message has two versions and they differ: this is the plain one, with ",
         only_plain, " word(s) the formatted one lacks, which has ", only_page,
         " of its own")
}
