b64 <- function(x) jsonlite::base64url_enc(charToRaw(enc2utf8(x)))
part <- function(type, text = NULL, parts = NULL, filename = "", id = NULL, disposition = NULL) {
  out <- list(
    mimeType = type, filename = filename, parts = parts,
    body = list(size = nchar(text %||% ""), data = if (!is.null(text)) b64(text), attachmentId = id)
  )
  if (!is.null(disposition)) {
    out$headers <- list(list(name = "Content-Disposition", value = disposition))
  }
  out
}
`%||%` <- function(x, y) if (is.null(x)) y else x
body_of <- function(...) mc:::message_body(list(id = "m1", payload = part(...)))

read_as <- function(payload, labels) {
  payload$headers <- list(list(name = "From", value = "al@test.com"),
                          list(name = "Date", value = "d"), list(name = "Subject", value = "s"))
  local_mocked_bindings(
    gm_thread = function(id, ...) list(messages = list(list(id = "m1", labelIds = labels, payload = payload))),
    .package = "gmailr"
  )
  mc_thread_read("t", drafts = TRUE)
}

test_that("whose a message is, and where it is, come from Gmail's labels", {
  msg <- part("text/plain", "Hi")
  expect_equal(read_as(msg, c("INBOX", "UNREAD"))[c("mine", "location", "status")],
               data.frame(mine = FALSE, location = "mailbox", status = "sent"))
  expect_equal(read_as(msg, "SENT")[c("mine", "location", "status")],
               data.frame(mine = TRUE, location = "mailbox", status = "sent"))
  expect_equal(read_as(msg, "DRAFT")[c("mine", "location", "status")],
               data.frame(mine = TRUE, location = "mailbox", status = "draft"))
  expect_equal(read_as(msg, "SPAM")$location, "spam")
  expect_equal(read_as(msg, c("SENT", "TRASH"))$location, "trash")
  expect_equal(read_as(msg, "INBOX")$note, "")
})

test_that("the plain version is the body, wherever it is nested", {
  alt <- part("multipart/alternative", parts = list(
    part("text/plain", "nested body"), part("text/html", "<p>nested <b>body</b></p>")
  ))
  out <- body_of("multipart/mixed", parts = list(
    part("multipart/related", parts = list(alt, part("image/jpeg", "x", filename = "a.jpg")))
  ))
  expect_equal(out, list(text = "nested body", note = ""))
  expect_equal(mc:::message_body(list(payload = NULL)), list(text = "", note = ""))
})

test_that("an attached file is never the body", {
  body <- part("text/plain", "The body")
  for (file in list(
    part("text/plain", "FILE", filename = "notes.txt"),
    part("text/plain", "FILE", disposition = "attachment"),
    part("message/rfc822", parts = list(part("text/plain", "FILE")))
  )) {
    expect_equal(body_of("multipart/mixed", parts = list(file, body))$text, "The body")
    expect_equal(body_of("multipart/mixed", parts = list(file))$text, "")
  }
})

test_that("text on both sides of a picture is all there", {
  out <- body_of("multipart/mixed", parts = list(
    part("text/plain", "Before"), part("image/png", "x", filename = "a.png"),
    part("text/plain", "After")
  ))
  expect_equal(out$text, "Before\nAfter")
})

test_that("a body Gmail keeps apart is fetched, or said to be missing", {
  asked <- NULL
  local_mocked_bindings(
    gm_attachment = function(id, message_id, ...) {
      asked <<- c(id, message_id)
      list(data = b64("A long body"))
    },
    .package = "gmailr"
  )
  expect_equal(body_of("text/plain", id = "a1"), list(text = "A long body", note = ""))
  expect_equal(asked, c("a1", "m1"))
  local_mocked_bindings(gm_attachment = function(...) stop("gone"), .package = "gmailr")
  out <- body_of("text/plain", id = "a1")
  expect_equal(out$text, "")
  expect_match(out$note, "part of the text is missing")
})

test_that("hidden text of an HTML message is left out, and the note says so", {
  hiding <- c(
    "style='display:none'", "style='DISPLAY : NONE !important'", "style='color:red;visibility:hidden'",
    "style='font-size:0'", "style='font-size: 0px; line-height:1'", "style='font-size:0.0em'",
    "style='opacity:0'", "style='max-height:0px;overflow:hidden'", "style='mso-hide:all'", "hidden"
  )
  for (h in hiding) {
    out <- body_of("text/html", paste0("<p>Hello</p><div ", h, "><p>UNSEEN <b>words</b></p></div><p>Bye</p>"))
    expect_equal(out, list(text = "Hello\nBye", note = "hidden text was left out"), info = h)
  }
})

test_that("text a person sees stays, and nothing is said of it", {
  showing <- c(
    "style='display:block'", "style='font-size:0.9em'", "style='font-size:10px'",
    "style='opacity:0.8'", "style='max-height:0.5em'", "style='opacity:.5'", "class='hidden'",
    "style='line-height:0'", "title='display:none'"
  )
  for (s in showing) {
    out <- body_of("text/html", paste0("<p>Hello</p><div ", s, ">seen</div>"))
    expect_equal(out, list(text = "Hello\nseen", note = ""), info = s)
  }
  # A layout that sets 0 on the outside and a size on the text
  out <- body_of("text/html", "<td style='font-size:0px'><div style='font-size:13px'>seen</div></td>")
  expect_equal(out, list(text = "seen", note = ""))
  # An empty hidden element hides nothing
  out <- body_of("text/html", "<div style='display:none'> </div><p>seen</p>")
  expect_equal(out, list(text = "seen", note = ""))
})

test_that("styles, scripts and comments are not text", {
  out <- body_of("text/html", paste0(
    "<html><head><title>t</title><style>p{x:y}</style></head><body><!-- c -->",
    "<script>var a</script><p>Caf\u00e9 &amp; tea</p></body></html>"
  ))
  expect_equal(out, list(text = "Caf\u00e9 & tea", note = ""))
})

test_that("two versions that differ are said to differ, and by how much", {
  alt <- function(plain, html) {
    body_of("multipart/alternative", parts = list(part("text/plain", plain), part("text/html", html)))
  }
  out <- alt("Pay account 111", "<p>Pay account 222 today</p>")
  expect_equal(out$text, "Pay account 111")
  expect_match(out$note, "1 word\\(s\\) the formatted one lacks, which has 2 of its own")
  # Hidden in the formatted one, so a person does not see it
  out <- alt("Hello there extra", "<p>Hello there</p><p style='display:none'>extra</p>")
  expect_match(out$note, "1 word\\(s\\) the formatted one lacks, which has 0")
  # The same text, as mail programs write it twice
  same <- alt(
    "Hi *Pat*,\n\nSee our site <https://example.com/a?b=c>.\n\n[image: Logo]\nCall pat@example.com <pat@example.com>\n> quoted\n",
    paste0("<p>Hi <b>Pat</b>,</p><p>See <a href='https://example.com/a?b=c'>our site</a>.</p><img alt='Logo'>",
           "<p>Call <a href='mailto:pat@example.com'>pat@example.com</a></p><blockquote>quoted</blockquote>")
  )
  expect_equal(same$note, "")
})
