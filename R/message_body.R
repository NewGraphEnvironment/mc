#' Text of a gmailr message, and what a reader should know about it (internal)
#' @param msg A gmailr message object.
#' @return List: `text`, a string, possibly `""`; `note`, a string that says
#'   what was hidden, left out or differs, or `""`.
#' @noRd
message_body <- function(msg) {
  body <- if (is.null(msg$payload)) read_nothing() else read_part(msg$payload, msg$id, top = TRUE)
  skipped <- unique(body$skipped)
  note <- unique(c(body$note, if (length(skipped)) paste("not read:", paste(skipped, collapse = ", "))))
  if (!length(note) && !has_text(body$text)) note <- "no text was found in the message"
  list(text = body$text, note = paste(note, collapse = "; "))
}


#' What a part with nothing to read gives (internal)
#' @noRd
read_nothing <- function(note = character(), skipped = character()) {
  list(text = "", note = note, skipped = skipped, html = FALSE, unread = FALSE,
       other = character(), marks = character())
}


#' Read one part of a message, with all it holds (internal)
#'
#' As a mail program shows it: one version of a `multipart/alternative`, and
#' the parts of any other multipart one after the other. A file, or an attached
#' message with all it holds, is not text of the message.
#' @param part A message payload, or a part of one.
#' @param msg_id Gmail's id of the message, to fetch a part it keeps apart.
#' @param top Is this the message itself, which is its text whatever its name?
#' @return List: `text`; `note`, a character vector; `skipped`, the parts that
#'   may hold text and are not read here; `html`, whether the text
#'   comes from HTML; `unread`, whether some of it could not be read; and
#'   `other` and `marks`, as `html_text()` gives them.
#' @noRd
read_part <- function(part, msg_id, top = FALSE) {
  type <- tolower(part$mimeType %||% "")
  is_text <- type %in% c("text/plain", "text/html")
  if (type %in% c("multipart/encrypted", "application/pkcs7-mime", "application/x-pkcs7-mime")) {
    return(read_nothing(skipped = type))
  }
  marked <- grepl("^\\s*attachment", part_header(part, "Content-Disposition"), ignore.case = TRUE)
  if (!top && marked) return(read_nothing())
  if (!top && nzchar(part$filename %||% "")) {
    return(read_nothing(skipped = if (is_text) "a text part with a file name" else character()))
  }

  if (is_text) return(read_text(part, msg_id, html = type == "text/html"))
  # An attached message is a `message/rfc822`, not a multipart
  if (!startsWith(type, "multipart/")) {
    return(read_nothing(skipped = if (grepl("^(text|message)/", type)) type else character()))
  }
  read <- lapply(part$parts, read_part, msg_id = msg_id)
  if (type != "multipart/alternative") return(read_all(read))
  read_versions(read, vapply(part$parts, function(x) tolower(x$mimeType %||% ""), ""))
}


#' The parts of a multipart one after the other (internal)
#' @param read List of `read_part()` results.
#' @noRd
read_all <- function(read) {
  text <- vapply(read, function(x) x$text, "")
  list(
    text = paste(text[has_text(text)], collapse = "\n"),
    note = unlist(lapply(read, function(x) x$note)),
    skipped = unlist(lapply(read, function(x) x$skipped)),
    html = any(vapply(read, function(x) x$html, NA)),
    unread = any(vapply(read, function(x) x$unread, NA)),
    other = unlist(lapply(read, function(x) x$other)),
    marks = unlist(lapply(read, function(x) x$marks))
  )
}


#' One version of a `multipart/alternative`: the plain one, if it has text
#' @inheritParams read_all
#' @param type The type of each.
#' @noRd
read_versions <- function(read, type) {
  filled <- vapply(read, function(x) has_text(x$text), NA)
  # A version of another kind, such as a calendar's, says nothing the text lacks
  other_kind <- !filled & startsWith(type, "text/")
  if (any(filled)) read[other_kind] <- lapply(read[other_kind], function(x) {
    x$skipped <- character()
    x
  })
  is_html <- vapply(read, function(x) x$html, NA)
  plain <- read_all(read[!is_html])
  page <- last_version(read[is_html])
  if (!has_text(plain$text)) {
    if (plain$unread && has_text(page$text)) {
      plain$note <- c(plain$note[!startsWith(plain$note, "part of the text is missing")],
                      "the plain version could not be read, so this is the formatted one")
    }
    page$note <- c(plain$note, page$note)
    page$skipped <- c(plain$skipped, page$skipped)
    return(page)
  }
  plain$skipped <- c(plain$skipped, page$skipped)
  if (page$unread) {
    plain$note <- c(plain$note, "the formatted version could not be read, so the two were not compared")
  } else if (any(is_html)) {
    plain$note <- c(plain$note, compare_versions(plain$text, page))
  }
  plain
}


#' The last of the HTML versions that has text (internal)
#'
#' Without one, the last that could not be read, else the last.
#' @inheritParams read_all
#' @noRd
last_version <- function(read) {
  if (!length(read)) return(read_nothing())
  filled <- vapply(read, function(x) has_text(x$text), NA)
  unread <- vapply(read, function(x) x$unread, NA)
  page <- read[[max(which(if (any(filled)) filled else if (any(unread)) unread else !filled))]]
  page$note <- unique(c(page$note, unlist(lapply(read[unread], function(x) x$note))))
  page$unread <- any(unread)
  page
}


#' Read a text part (internal)
#' @noRd
read_text <- function(part, msg_id, html) {
  out <- read_nothing()
  out$html <- html
  data <- part$body$data
  if (!nzchar(data %||% "") && !is.null(part$body$attachmentId)) {
    # Gmail leaves a large body out of the message and gives an id for it
    data <- tryCatch(
      gmailr::gm_attachment(part$body$attachmentId, msg_id)$data,
      error = function(e) NULL
    )
  }
  if (!nzchar(data %||% "") && (!is.null(part$body$attachmentId) || (part$body$size %||% 0) > 0)) {
    out$unread <- TRUE
    out$note <- "part of the text is missing: Gmail keeps it apart and it could not be read"
    return(out)
  }
  decoded <- decode_part(data, part_header(part, "Content-Type"))
  out$note <- decoded$note
  out$text <- if (has_text(decoded$text)) decoded$text else ""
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
  out$marks <- page$marks
  if (page$pictures && !nzchar(page$text)) out$note <- c(out$note, "it shows pictures and no text")
  if (page$hidden) out$note <- c(out$note, "hidden text was left out")
  out
}


#' A header of a part, or `""` (internal)
#' @noRd
part_header <- function(part, name) extract_header(list(payload = part), name)


#' Which strings have something a person can see in them? (internal)
#'
#' Spaces of any width, those of none, and marks that only join or direct text
#' do not count. Not `trimws()`, which is slow on a long run of spaces.
#' @noRd
has_text <- function(x) {
  grepl(paste0("[^\\s\u00a0\u00ad\u034f\u061c\u115f\u1160\u17b4\u17b5\u180b-\u180e\u2000-\u200f",
               "\u2028-\u202f\u205f-\u206f\u2800\u3000\u3164\ufeff]"), x, perl = TRUE)
}


#' `trimws()` in a time that does not grow with the square of a run of spaces
#' @noRd
trim_ends <- function(x) {
  sub("(?<!\\s)\\s+$", "", sub("^\\s+", "", x, perl = TRUE), perl = TRUE)
}


#' Decode a part's base64url data to a string (internal)
#'
#' As UTF-8 when it is that, else in the character set the part names. Text in
#' ISO-2022 or UTF-16 can pass for UTF-8, so there the bytes that only those use,
#' an escape or a null, bring the named set first. A name is read as mail
#' programs read it: as the larger set that has taken its place.
#' @param content_type The part's `Content-Type` header.
#' @return List: `text` and `note`.
#' @noRd
decode_part <- function(data, content_type = "") {
  if (is.null(data) || !nzchar(data)) return(list(text = "", note = character()))
  bytes <- jsonlite::base64url_dec(data)
  charset <- regmatches(content_type, regexec("charset\\s*=\\s*[\"']?([^\"';[:space:]]+)", content_type,
                                              ignore.case = TRUE))[[1]][2]
  named <- function() {
    if (is.na(charset)) return(NA_character_)
    if (tolower(charset) == "utf-16" && !any(bytes[1:2] %in% as.raw(c(0xfe, 0xff)))) {
      # No byte order mark: a null comes second in most letters of UTF-16LE
      second <- seq_along(bytes) %% 2 == 0
      charset <- if (sum(bytes[second] == 0) > sum(bytes[!second] == 0)) "UTF-16LE" else "UTF-16BE"
    }
    wider <- c("iso-8859-1" = "CP1252", latin1 = "CP1252", "us-ascii" = "CP1252", gb2312 = "GB18030",
               gbk = "GB18030", shift_jis = "CP932", "x-sjis" = "CP932", "euc-kr" = "CP949",
               "ks_c_5601-1987" = "CP949")
    if (tolower(charset) %in% names(wider)) charset <- wider[[tolower(charset)]]
    out <- tryCatch(iconv(list(bytes), charset, "UTF-8"), error = function(e) NA_character_)
    # Some versions of iconv() hand back bytes that are not UTF-8
    if (is.na(out) || !validUTF8(out)) NA_character_ else out
  }
  text <- NA_character_
  first <- (any(bytes == 0x1b) && grepl("^iso-2022", charset, ignore.case = TRUE)) ||
    (any(bytes == 0) && grepl("^utf-?(16|32)", charset, ignore.case = TRUE))
  if (first) text <- named()
  if (!first) {
    text <- rawToChar(bytes[bytes != 0])
    Encoding(text) <- "UTF-8"
    if (!validUTF8(text)) text <- named()
  }
  # Without the byte order mark
  if (!is.na(text)) return(list(text = sub("^\ufeff", "", text), note = character()))
  bytes <- bytes[bytes != 0]
  list(text = bytes_to_utf8(bytes), note = "some characters may be wrong: their character set is not known")
}


#' HTML as the text a person would see (internal)
#'
#' Leaves out styles, scripts, and elements hidden by their own `hidden`
#' attribute or in one of the ways `style_hides()` knows.
#' @param html A string.
#' @return List: `text`; `hidden`, whether any text was left out as hidden;
#'   `pictures`, whether it has any; `other`, what a plain version may write out
#'   and the text lacks: links, image names and list numbers; and `marks`, the
#'   list marks Outlook writes in the text.
#' @noRd
html_text <- function(html) {
  if (!has_text(html)) {
    return(list(text = "", hidden = FALSE, pictures = FALSE, other = character(), marks = character()))
  }
  # The parser drops a page's own `<html>` and `<body>` with their styles, so
  # they get a name no `</div>` closes. Wrapped, so bare text parses too.
  html <- gsub("</(?:html|body)\\s*>", "", html, ignore.case = TRUE, perl = TRUE)
  html <- gsub("<(?:html|body)(?=[\\s/>])", "<mcpage", html, ignore.case = TRUE, perl = TRUE)
  doc <- xml2::read_html(charToRaw(enc2utf8(paste0("<mcpage>", html, "</mcpage>"))),
                         encoding = "UTF-8")
  find <- function(xpath) xml2::xml_find_all(doc, xpath)
  drop <- function(nodes) {
    held <- any(has_text(xml2::xml_text(nodes)))
    xml2::xml_remove(nodes)
    held
  }
  drop(find("//style | //script | //head | //title | //template | //comment()"))

  # Set below, so one the page has is taken off first
  for (mark in c("data-mc-size", "data-mc-seen", "data-mc-gap")) {
    xml2::xml_set_attr(find(paste0("//*[@", mark, "]")), mark, NULL)
  }
  styled <- find("//*[@style]")
  style <- xml2::xml_attr(styled, "style")
  kind <- element_kind(xml2::xml_name(styled))
  # A page repeats a few styles many times
  each <- paste(kind, style)
  known <- !duplicated(each)
  effect <- do.call(rbind, Map(style_hides, style[known], kind[known], USE.NAMES = FALSE))[match(each, each[known]), , drop = FALSE]
  gone <- hide_by <- logical()
  if (length(styled)) {
    gone <- effect$gone
    for (mark in c("size", "seen", "gap")) {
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
  # An image inside the page is no address
  other <- other[!grepl("^\\s*data:", other, ignore.case = TRUE)]
  marks <- xml2::xml_text(styled[grepl("mso-list\\s*:\\s*ignore", style, ignore.case = TRUE)])
  marks <- marks[nchar(gsub("[\\s\u00a0]+", "", marks, perl = TRUE)) <= 8]
  other <- c(other, list_numbers(find("//ol")))
  pictures <- length(find("//img")) > 0

  # A line for each block and a space between cells, as a page shows them
  beside <- c("td", "th", "button", "option", "*[@data-mc-gap='space']")
  for (node in as.list(find(paste0("//", beside, collapse = " | ")))) xml2::xml_add_sibling(node, "span", " ")
  blocks <- c(block_tags(), "table", "tr", "*[@data-mc-gap='line']")
  for (node in as.list(find(paste0("//", blocks, collapse = " | ")))) {
    xml2::xml_add_sibling(node, "span", "\n", .where = "before")
    xml2::xml_add_sibling(node, "span", "\n")
  }
  for (node in as.list(find("//br"))) xml2::xml_add_sibling(node, "span", "\n")
  text <- gsub("[ \t\r\u00a0]+", " ", xml2::xml_text(doc))
  text <- gsub(" ?\n[ \n]*", "\n", text)
  text <- gsub("^[ \n]+|[ \n]+$", "", text)
  list(text = if (has_text(text)) text else "", hidden = any(hidden), pictures = pictures,
       other = other, marks = marks)
}


#' The elements a page shows as blocks, tables and their rows apart (internal)
#' @noRd
block_tags <- function() {
  c("p", "div", "caption", "ul", "ol", "li", "dl", "dt", "dd", "h1", "h2", "h3", "h4", "h5", "h6",
    "blockquote", "pre", "hr", "section", "article", "header", "footer", "main", "nav", "aside", "form",
    "figure", "figcaption", "details", "summary", "legend", "center", "address", "fieldset")
}


#' How a page lays an element out when its style does not say (internal)
#' @param tag Element names.
#' @return For each, `"block"`, `"table"` (a table or a part of one) or `"inline"`.
#' @noRd
element_kind <- function(tag) {
  ifelse(tag %in% c(block_tags(), "mcpage", "button"), "block",
         ifelse(tag %in% c("table", "thead", "tbody", "tfoot", "tr", "td", "th"), "table", "inline"))
}


#' The numbers a page shows before the items of its lists (internal)
#'
#' They are not in its text, and a plain version writes them out.
#' @param lists The `<ol>` nodes.
#' @noRd
list_numbers <- function(lists) {
  if (!length(lists)) return(character())
  whole <- function(x, or) {
    x <- suppressWarnings(as.integer(x))
    ifelse(is.na(x), or, x)
  }
  start <- whole(xml2::xml_attr(lists, "start"), 1L)
  shown <- unique(unlist(lapply(seq_along(lists), function(i) {
    value <- whole(xml2::xml_attr(xml2::xml_find_all(lists[[i]], "li"), "value"), NA_integer_)
    # The items count on from the last one with a value of its own
    at <- seq_along(value)
    from <- cummax(ifelse(is.na(value), 0L, at))
    c(start[i], value)[from + 1L] + at - pmax(from, 1L)
  })))
  items <- xml2::xml_find_all(lists, "li")
  kinds <- unlist(lapply(list(lists, items), function(x) c(xml2::xml_attr(x, "type"), xml2::xml_attr(x, "style"))))
  few <- shown[shown >= 1 & shown < 4000]
  c(format(shown, scientific = FALSE, trim = TRUE),
    if (any(grepl("^[aA]$|alpha|latin", kinds))) letters[few[few <= 26]],
    if (any(grepl("^[iI]$|roman", kinds))) as.character(utils::as.roman(few)))
}


#' A style with its escapes, such as `\\6e` for `n`, undone (internal)
#' @noRd
css_unescape <- function(style) {
  if (!grepl("\\", style, fixed = TRUE)) return(style)
  piece <- strsplit(style, "\\", fixed = TRUE)[[1]]
  hex <- regexpr("^[0-9a-fA-F]{1,6}", piece, perl = TRUE)
  size <- pmax(attr(hex, "match.length"), 0L)
  size[1] <- 0L
  code <- strtoi(substr(piece, 1, size), 16L)
  code[is.na(code) | code == 0 | code > 0x10ffff | (code >= 0xd800 & code <= 0xdfff)] <- 0x20L
  rest <- substring(piece, size + 1L)
  rest[size > 0] <- sub("^\\s", "", rest[size > 0], perl = TRUE)
  paste0(ifelse(size > 0, intToUtf8(code, multiple = TRUE), ""), rest, collapse = "")
}


#' The declarations of a `style` attribute (internal)
#'
#' Comments and escapes are undone, and the last value of a property counts, or
#' the last `!important` one.
#' @return Named character vector, lower case.
#' @noRd
style_values <- function(style) {
  style <- gsub("(?s)/\\*.*?(?:\\*/|$)", "", style, perl = TRUE)
  style <- tolower(css_unescape(style))
  pairs <- strsplit(style, ";", fixed = TRUE)[[1]]
  name <- trim_ends(sub(":.*", "", pairs))
  value <- trim_ends(sub("^[^:]*:", "", pairs))
  bang <- "!\\s*important$"
  important <- grepl(bang, value)
  value <- trim_ends(sub(bang, "", value))
  last <- order(important, seq_along(value))
  value <- stats::setNames(value, name)[last]
  value[!duplicated(names(value), fromLast = TRUE)]
}


#' How a `style` attribute hides the text in its element (internal)
#'
#' The common ways: `display`, `visibility`, `opacity`, a font size or a box of
#' next to nothing, a place off the page, and clipping. Not a style sheet, or a
#' colour like the background's. A box, a margin or a transform does nothing to
#' an element a page lays out in a way that has none, so its kind counts.
#' @param kind What `element_kind()` says of the element.
#' @return One-row data frame: `gone`, whether nothing in it shows; `size`,
#'   `"zero"`, `"shown"`, or `NA` when it keeps the size around it; `seen`,
#'   `"no"`, `"yes"` or `NA`, by `visibility`; `gap`, `"line"`, `"space"` or
#'   `NA`, what `display` puts between it and the text around it.
#' @noRd
style_hides <- function(style, kind = "block") {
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

  shown <- get("display")
  if (get("position") %in% c("absolute", "fixed") || get("float") %in% c("left", "right") ||
      grepl("^(block|flex|grid|list-item|flow-root|inline-)", shown)) {
    kind <- "block"
  } else if (startsWith(shown, "table")) {
    kind <- "table"
  } else if (shown == "inline") {
    kind <- "inline"
  }

  clipped <- kind == "block" && grepl("hidden|clip", paste(get("overflow"), get("overflow-x"), get("overflow-y")))
  box <- vapply(c("height", "max-height", "width", "max-width"), function(p) tiny(get(p)), NA)
  placed <- get("position") %in% c("absolute", "fixed", "relative")
  away <- vapply(c("left", "right", "top", "bottom"), function(p) off_page(get(p)), NA)
  moves <- list(block = c("text-indent", "margin-left", "margin-top"), table = "text-indent", inline = "margin-left")
  moved <- vapply(moves[[kind]], function(p) off_page(get(p)), NA)
  opacity <- num(get("opacity"))
  if (unit(get("opacity")) == "%") opacity <- opacity / 100
  gone <- get("display") == "none" || (!is.na(opacity) && opacity < 0.05) ||
    (clipped && any(box)) || (placed && any(away)) || any(moved) ||
    (kind != "inline" && grepl("scale[xy]?\\(\\s*0*\\.?0*\\s*[,)]", get("transform"))) ||
    grepl("^rect\\((?:\\s*[01](?:px)?[,\\s]*){4}\\)", get("clip"), perl = TRUE) ||
    (kind != "inline" && grepl("^(?:inset\\(\\s*(?:[5-9][0-9]|100)(?:\\.[0-9]+)?%|circle\\(\\s*0)", get("clip-path"), perl = TRUE))

  size <- get("font-size")
  if (!nzchar(size)) {
    # The size in `font: bold 12px/14px Arial` has a unit, or is 0
    size <- regmatches(get("font"), regexpr("(?<![^\\s])(?:[0-9.]+(?:[a-z]+|%)|0+(?=[/\\s]))", get("font"), perl = TRUE))
    if (!length(size)) size <- ""
  }
  relative <- !nzchar(size) || unit(size) %in% c("em", "%", "ex", "ch") ||
    size %in% c("inherit", "unset", "smaller", "larger")
  seen <- c(hidden = "no", collapse = "no", visible = "yes", initial = "yes")[get("visibility")]
  gap <- if (grepl("^(block|flex|grid|table|table-row|list-item|flow-root)\\b(?!-)", shown, perl = TRUE)) "line" else
    if (grepl("^(inline-|table-cell)", shown)) "space" else NA_character_
  data.frame(gone = gone, size = if (tiny(size)) "zero" else if (relative) NA_character_ else "shown",
             seen = unname(seen), gap = gap, stringsAsFactors = FALSE)
}


#' Do the plain and formatted versions of a message have the same words?
#'
#' Their order, how often each occurs, and signs such as a minus are not compared.
#' @param page A `read_part()` result for the formatted version.
#' @return A note, or `NULL` when neither has a word the other lacks.
#' @noRd
compare_versions <- function(plain, page) {
  words <- function(x) {
    x <- gsub("[\u00ad\u200b-\u200d\u2060\ufeff]", "", x, perl = TRUE)
    # Not `strsplit()` on the pattern, which is slow on one long string
    x <- gsub("[^\\p{L}\\p{N}]+", " ", x, perl = TRUE)
    setdiff(tolower(unlist(strsplit(x, " ", fixed = TRUE))), c("", NA))
  }
  p <- words(plain)
  h <- words(page$text)
  # As a plain version marks a picture and a mail link
  written <- c("image", "cid", "mailto", words(page$other))
  only_plain <- length(setdiff(p, c(h, written)))
  only_page <- length(setdiff(h, c(p, words(page$marks))))
  if (only_plain + only_page == 0) return(NULL)
  paste0("the message has two versions and they differ: this is the plain one, with ",
         only_plain, " word(s) the formatted one lacks, which has ", only_page,
         " of its own")
}
