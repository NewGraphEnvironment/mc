b64 <- function(x) jsonlite::base64url_enc(charToRaw(enc2utf8(x)))
part <- function(type, text = NULL, parts = NULL, filename = "", id = NULL, disposition = NULL,
                 charset = NULL, bytes = NULL) {
  out <- list(
    mimeType = type, filename = filename, parts = parts,
    body = list(size = nchar(text %||% ""), data = if (!is.null(text)) b64(text), attachmentId = id)
  )
  if (!is.null(bytes)) out$body$data <- jsonlite::base64url_enc(as.raw(bytes))
  if (!is.null(disposition)) {
    out$headers <- list(list(name = "Content-Disposition", value = disposition))
  }
  if (!is.null(charset)) {
    out$headers <- list(list(name = "Content-Type", value = paste0(type, "; charset=\"", charset, "\"")))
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
    "style='opacity:0'", "style='max-height:0px;overflow:hidden'", "hidden",
    "style='font:0/0 a'", "style='font:bold 0px Arial'", "style='height:0;overflow:hidden'",
    "style='width:1px;overflow-x:hidden'", "style='position:absolute;left:-9999px'",
    "style='text-indent:-9999px'", "style='font-size:1px'", "style='opacity:0.01'", "style='opacity:0%'",
    "style='opacity:-1'", "style='transform:scale(0)'", "style='position:absolute;clip:rect(0 0 0 0)'",
    "style='clip-path:inset(100%)'", "style='display:/**/none'", "style='d\\69splay:none'",
    "style='display:none!important;display:block'"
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
    "style='line-height:0'", "title='display:none'", "style='mso-hide:all'", "style='max-height:0'",
    "style='display:none;display:block'", "style='left:-9999px'", "style='font:13px/0 Arial'",
    "style='background:url(a;b);color:red'", "style=''", "style='font-size:large'",
    "hidden style='display:block'"
  )
  for (s in showing) {
    out <- body_of("text/html", paste0("<p>Hello</p><div ", s, ">seen</div>"))
    expect_equal(out, list(text = "Hello\nseen", note = ""), info = s)
  }
  # A layout that sets 0 on the outside and a size on the text
  out <- body_of("text/html", "<td style='font-size:0px'><div style='font-size:13px'>seen</div></td>")
  expect_equal(out, list(text = "seen", note = ""))
  out <- body_of("text/html", "<td style='font-size:0'><div style='font:13px Arial'>seen</div></td>")
  expect_equal(out, list(text = "seen", note = ""))
  out <- body_of("text/html", "<div style='visibility:hidden'><b style='visibility:visible'>seen</b></div>")
  expect_equal(out, list(text = "seen", note = ""))
  # An empty hidden element hides nothing
  out <- body_of("text/html", "<div style='display:none'> </div><p>seen</p>")
  expect_equal(out, list(text = "seen", note = ""))
})

test_that("a size relative to nothing is nothing, and a page cannot set mc's marks", {
  for (size in c("100%", "1em", "inherit", "larger")) {
    out <- body_of("text/html", paste0("<p>Hello</p><div style='font-size:0'><b style='font-size:", size, "'>UNSEEN</b></div>"))
    expect_equal(out, list(text = "Hello", note = "hidden text was left out"), info = size)
  }
  out <- body_of("text/html", "<p>Hello</p><div style='font-size:0'><b data-mc-size='shown' data-mc-seen='yes'>UNSEEN</b></div>")
  expect_equal(out$text, "Hello")
  out <- body_of("text/html", "<p>Hello</p><p data-mc-size='zero'>seen</p><p data-mc-seen='no'>too</p>")
  expect_equal(out, list(text = "Hello\nseen\ntoo", note = ""))
})

test_that("neighbouring blocks and cells are kept apart", {
  html <- c(
    "<table><tr><td>Invoice 12</td><td>500</td></tr><tr><th>a</th><th>b</th></tr></table>" = "Invoice 12 500\na b",
    "<div dir='ltr'>Hello<div>World</div></div>" = "Hello\nWorld",
    "Thanks<p>Pat</p>" = "Thanks\nPat",
    "<dl><dt>a</dt><dd>b</dd></dl><h6>c</h6>d<br>e" = "a\nb\nc\nd\ne",
    "in<b>side</b> a <i>word</i>" = "inside a word"
  )
  for (h in names(html)) expect_equal(body_of("text/html", h)$text, html[[h]], info = h)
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

test_that("words that only one version has are counted, wherever they stand", {
  alt <- function(plain, html) {
    body_of("multipart/alternative", parts = list(part("text/plain", plain), part("text/html", html)))$note
  }
  expect_match(alt("Hi Pat\n[image: Pay 5000\nto account 99]", "<p>Hi Pat</p>"), "5 word\\(s\\) the formatted one lacks")
  expect_match(alt("Hi https://x.y/pay-5000", "<p>Hi</p>"), "differ")
  expect_match(alt("See https://a.example/pay", "<p>See <a href='https://b.example/pay'>https://b.example/pay</a></p>"), "differ")
  expect_match(alt("Hi pay5000@x", "<p>Hi</p>"), "differ")
  # What a mail program writes differently in the two is no difference
  expect_equal(alt("> 1. Open\n> 2. Close", "<ol><li>Open</li><li>Close</li></ol>"), "")
  expect_equal(alt("invoice", "<p>inv&shy;oi&#8203;ce</p>"), "")
  expect_equal(alt("See [cid:image001.png@01DA]", "<p>See <img src='cid:image001.png@01DA'></p>"), "")
  expect_equal(alt("Hello\nWorld\n500 12", "<div>Hello<div>World</div></div><table><tr><td>500</td><td>12</td></tr></table>"), "")
})

test_that("the parts of a message are read in order, one version of each", {
  footer <- part("text/plain", "-- \nA list footer")
  out <- body_of("multipart/mixed", parts = list(part("text/html", "<p>The visit moved</p>"), footer))
  expect_equal(out, list(text = "The visit moved\n-- \nA list footer", note = ""))
  alt <- part("multipart/alternative", parts = list(
    part("text/plain", "The visit moved"),
    part("multipart/related", parts = list(part("text/html", "<p>The visit moved</p>")))
  ))
  out <- body_of("multipart/mixed", parts = list(alt, footer))
  expect_equal(out, list(text = "The visit moved\n-- \nA list footer", note = ""))
  # A plain version with nothing in it
  out <- body_of("multipart/alternative", parts = list(part("text/plain", " \n"), part("TEXT/HTML", "<p>Hi</p>")))
  expect_equal(out, list(text = "Hi", note = ""))
})

test_that("a version that cannot be read is named, and the other is whole", {
  local_mocked_bindings(gm_attachment = function(...) stop("gone"), .package = "gmailr")
  out <- body_of("multipart/alternative", parts = list(part("text/plain", "whole"), part("text/html", id = "a1")))
  expect_equal(out, list(text = "whole", note = "the formatted version could not be read, so the two were not compared"))
  out <- body_of("multipart/alternative", parts = list(part("text/plain", id = "a1"), part("text/html", "<p>whole</p>")))
  expect_equal(out, list(text = "whole", note = "the plain version could not be read, so this is the formatted one"))

  deep <- strrep("<b>", 3000)
  out <- body_of("multipart/alternative", parts = list(part("text/plain", "whole"), part("text/html", deep)))
  expect_equal(out$text, "whole")
  expect_match(body_of("text/html", deep)$note, "its HTML could not be read")
})

test_that("a text part with a file name is left out, and the note says so", {
  body <- part("text/plain", "Hello")
  out <- body_of("multipart/mixed", parts = list(body, part("text/html", "<p>x</p>", filename = "a.html")))
  expect_equal(out, list(text = "Hello", note = "a text part with a file name was not read"))
  # The message itself is its text, whatever its name
  expect_equal(body_of("text/plain", "Hello", filename = "msg.txt"), list(text = "Hello", note = ""))
})

test_that("a body is read in its own character set", {
  cafe <- c(0x43, 0x61, 0x66, 0xe9)
  expect_equal(body_of("text/plain", bytes = cafe, charset = "ISO-8859-1"), list(text = "Caf\u00e9", note = ""))
  expect_equal(body_of("text/plain", bytes = c(0xcf, 0xf0, 0xe8), charset = "windows-1251")$text, "\u041f\u0440\u0438")
  expect_equal(body_of("text/plain", bytes = c(0x48, 0x00, 0x69, 0x00, 0xe9, 0x00), charset = "utf-16le")$text, "Hi\u00e9")
  # None named, or one R does not know
  for (charset in list(NULL, "x-none")) {
    out <- body_of("text/plain", bytes = c(cafe, 0x93), charset = charset)
    expect_equal(out$text, "Caf\u00e9\u201c")
    expect_match(out$note, "some characters may be wrong")
  }
  expect_equal(body_of("text/plain", bytes = c(0x48, 0x00, 0x69))$text, "Hi")
})

test_that("one message that cannot be read does not take the thread with it", {
  local_mocked_bindings(
    gm_thread = function(id, ...) {
      list(messages = list(list(id = "a", payload = part("text/plain", "First")),
                           list(id = "b", payload = part("text/plain", "Second"))))
    },
    .package = "gmailr"
  )
  real <- mc:::message_body
  local_mocked_bindings(message_body = function(msg) if (msg$id == "a") real(msg) else stop("too deep"), .package = "mc")
  out <- mc_thread_read("t")
  expect_equal(out$body, c("First", ""))
  expect_equal(out$note, c("", "the message could not be read: too deep"))
})

test_that("long runs and long text are read in seconds", {
  spaces <- strrep(" ", 2e5)
  long <- paste(rep("d\u00e9j\u00e0 vu today", 15000), collapse = " ")
  took <- system.time({
    expect_equal(body_of("text/html", paste0("a", spaces, "b"))$text, "a b")
    body_of("multipart/alternative", parts = list(
      part("text/plain", paste0(strrep("a", 2e5), " x@y ", spaces, long)), part("text/html", paste0("<p>", long, "</p>"))
    ))
  })
  expect_lt(took[["elapsed"]], 10)
})
