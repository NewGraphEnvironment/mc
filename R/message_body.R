#' Text of a gmailr message, and what a reader should know about it (internal)
#'
#' The `text/plain` part, or the `text/html` part as text when there is no
#' plain part. Attachments are never taken for the body.
#' @param msg A gmailr message object.
#' @return List: `text`, a string, possibly `""`; `note`, a string that says
#'   what was hidden, left out or differs, or `""`.
#' @noRd
message_body <- function(msg) {
  plain <- read_text_parts(msg, "text/plain")
  html <- read_text_parts(msg, "text/html")
  page <- html_text(html$text)
  note <- c(plain$note, html$note)

  if (nzchar(trimws(plain$text))) {
    text <- plain$text
    if (nzchar(page$text)) note <- c(note, compare_versions(plain$text, page$text))
  } else {
    text <- page$text
    if (page$hidden) note <- c(note, "hidden text was left out")
  }
  list(text = text, note = paste(unique(note), collapse = "; "))
}


#' The body of one type in a message, fetched if Gmail keeps it apart (internal)
#'
#' Several parts of the type (text, a picture, more text) are joined, as a mail
#' program shows them.
#' @return List: `text` and `note` (character vector, possibly empty).
#' @noRd
read_text_parts <- function(msg, mime_type) {
  note <- character()
  text <- vapply(text_parts(msg$payload, mime_type), function(part) {
    data <- part$body$data
    id <- part$body$attachmentId
    if (is.null(data) && !is.null(id)) {
      # Gmail leaves a large body out of the message and gives an id for it
      data <- tryCatch(
        gmailr::gm_attachment(id, msg$id)$data,
        error = function(e) NULL
      )
      if (is.null(data)) note <<- c(note, "part of the text is missing: Gmail keeps it apart and it could not be read")
    }
    decode_part(data)
  }, character(1))
  list(text = paste(text[nzchar(text)], collapse = "\n"), note = note)
}


#' The parts of a payload that are body text of one type (internal)
#'
#' Walks nested multiparts in order. A part with a file name, or marked as an
#' attachment, is a file and not the body, whatever its type; so is an attached
#' message with all it holds.
#' @param payload A message payload (list with `mimeType`, `body`, `parts`).
#' @param mime_type MIME type, e.g. `"text/plain"`.
#' @return List of parts.
#' @noRd
text_parts <- function(payload, mime_type) {
  if (is.null(payload) || is_attachment(payload)) return(list())
  if (identical(tolower(payload$mimeType %||% ""), mime_type)) return(list(payload))
  do.call(c, c(list(list()), lapply(payload$parts, text_parts, mime_type = mime_type)))
}


#' Is a MIME part a file rather than the message's own text? (internal)
#' @noRd
is_attachment <- function(part) {
  disposition <- extract_header(list(payload = part), "Content-Disposition")
  nzchar(part$filename %||% "") ||
    grepl("^\\s*attachment", disposition, ignore.case = TRUE) ||
    identical(tolower(part$mimeType %||% ""), "message/rfc822")
}


#' Decode a part's base64url data to a string (internal)
#' @noRd
decode_part <- function(data) {
  if (is.null(data) || !nzchar(data)) return("")
  bytes <- jsonlite::base64url_dec(data)
  text <- rawToChar(bytes[bytes != 0])
  Encoding(text) <- "UTF-8"
  if (validUTF8(text)) text else iconv(text, "latin1", "UTF-8")
}


#' HTML as the text a person would see (internal)
#'
#' Leaves out styles, scripts and elements hidden by their own `hidden`
#' attribute or `style`. Hiding by a style sheet, or by a colour like the
#' background's, is not seen.
#' @param html A string.
#' @return List: `text`; `hidden`, whether any text was left out as hidden.
#' @noRd
html_text <- function(html) {
  if (!nzchar(trimws(html))) return(list(text = "", hidden = FALSE))
  # Wrapped, so a fragment or bare text parses too
  doc <- xml2::read_html(charToRaw(enc2utf8(paste0("<div>", html, "</div>"))),
                         encoding = "UTF-8")
  drop <- function(nodes) {
    held <- any(nzchar(trimws(xml2::xml_text(nodes))))
    xml2::xml_remove(nodes)
    held
  }
  drop(xml2::xml_find_all(doc, "//style | //script | //head | //title | //template | //comment()"))

  styled <- xml2::xml_find_all(doc, "//*[@style]")
  css <- gsub("\\s", "", tolower(xml2::xml_attr(styled, "style")))
  zero <- "0*(?:\\.0+)?(?:[a-z]+|%)?(?:!important)?(?:;|$)"
  zero <- paste0("(?:0", zero, "|\\.0+", zero, ")")
  gone <- grepl(paste0("(?:^|;)(?:display:none|visibility:(?:hidden|collapse)|mso-hide:all|",
                       "opacity:", zero, "|max-height:", zero, ")"), css, perl = TRUE)
  # A size of 0 hides only text that no element nearer to it gives a size
  sized <- grepl("(?:^|;)font-size:", css, perl = TRUE)
  xml2::xml_set_attr(styled[sized], "data-mc-size", "shown")
  xml2::xml_set_attr(styled[grepl(paste0("(?:^|;)font-size:", zero), css, perl = TRUE)],
                     "data-mc-size", "zero")
  hidden <- c(
    drop(styled[gone]),
    drop(xml2::xml_find_all(doc, "//*[@hidden]")),
    drop(xml2::xml_find_all(doc, "//text()[ancestor::*[@data-mc-size][1][@data-mc-size='zero']]"))
  )

  # A line for each block, as a page shows it
  breaks <- "//br | //p | //div | //tr | //li | //h1 | //h2 | //h3 | //h4 | //blockquote | //hr"
  for (node in as.list(xml2::xml_find_all(doc, breaks))) xml2::xml_add_sibling(node, "span", "\n")
  text <- gsub("[ \t\r\u00a0]+", " ", gsub("[ \t\r]*\n\\s*", "\n", xml2::xml_text(doc)))
  list(text = trimws(text), hidden = any(hidden))
}


#' Do the plain and formatted versions of a message say the same? (internal)
#'
#' Compares their words, without addresses, links and image names, which the
#' two write differently.
#' @return A note, or `NULL` when neither has a word the other lacks.
#' @noRd
compare_versions <- function(plain, page) {
  words <- function(x) {
    x <- gsub("\\[(?:image|cid):[^]]*\\]", " ", x, perl = TRUE)
    x <- gsub("<?\\b(?:https?://|www\\.|mailto:)[^\\s>)\\]]*>?", " ", x, perl = TRUE)
    x <- gsub("[^\\s<>()]+@[^\\s<>()]+", " ", x, perl = TRUE)
    unique(regmatches(tolower(x), gregexpr("[\\p{L}\\p{N}]+", tolower(x), perl = TRUE))[[1]])
  }
  p <- words(plain)
  h <- words(page)
  only_plain <- length(setdiff(p, h))
  only_page <- length(setdiff(h, p))
  if (only_plain + only_page == 0) return(NULL)
  paste0("the message has two versions and they differ: this is the plain one, with ",
         only_plain, " word(s) the formatted one lacks, which has ", only_page,
         " of its own")
}
