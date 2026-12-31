local_login()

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
  expect_equal(mc:::message_body(list(payload = NULL)), list(text = "", note = "no text was found in the message"))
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
  # A comment that is not closed takes the rest
  out <- body_of("text/html", "<p style='color:red; /* a; display:none'>seen</p>")
  expect_equal(out, list(text = "seen", note = ""))
  # An empty hidden element hides nothing
  out <- body_of("text/html", "<div style='display:none'> </div><p>seen</p>")
  expect_equal(out, list(text = "seen", note = ""))
})

test_that("a size relative to nothing is nothing, and attributes mc sets are its own", {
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
  out <- alt("See room 111", "<p>See room 222 today</p>")
  expect_equal(out$text, "See room 111")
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
  expect_match(alt("Hi Pat\n[image: Plan 5000\nof site 99]", "<p>Hi Pat</p>"), "5 word\\(s\\) the formatted one lacks")
  expect_match(alt("Hi https://x.y/map-5000", "<p>Hi</p>"), "differ")
  expect_match(alt("See https://a.example/map", "<p>See <a href='https://b.example/map'>https://b.example/map</a></p>"), "differ")
  expect_match(alt("Hi pat5000@x", "<p>Hi</p>"), "differ")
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

  # Some versions of the parser stop at a depth, and others read it all
  out <- body_of("text/html", paste0("<p>start</p>", strrep("<div>", 3000), "deep"))
  if (nzchar(out$text)) expect_equal(out, list(text = "start\ndeep", note = "")) else {
    expect_match(out$note, "its HTML could not be read")
  }
  local_mocked_bindings(html_text = function(...) stop("too deep"), .package = "mc")
  out <- body_of("multipart/alternative", parts = list(part("text/plain", "whole"), part("text/html", "<p>x</p>")))
  expect_equal(out, list(text = "whole", note = "the formatted version could not be read, so the two were not compared"))
  expect_match(body_of("text/html", "<p>x</p>")$note, "its HTML could not be read")
})

test_that("a text part with a file name is left out, and the note says so", {
  body <- part("text/plain", "Hello")
  out <- body_of("multipart/mixed", parts = list(body, part("text/html", "<p>x</p>", filename = "a.html")))
  expect_equal(out, list(text = "Hello", note = "not read: a text part with a file name"))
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

test_that("a body whose bytes pass for UTF-8 is read in the set it names", {
  expect_equal(body_of("text/plain", bytes = c(0x1b, 0x24, 0x42, 0x32, 0x71, 0x1b, 0x28, 0x42, 0x20, 0x61),
                       charset = "ISO-2022-JP"), list(text = "\u4f1a a", note = ""))
  da <- list(le = c(0x34, 0x04, 0x30, 0x04, 0x20, 0x00), be = c(0x04, 0x34, 0x04, 0x30, 0x00, 0x20))
  expect_equal(body_of("text/plain", bytes = da$le, charset = "UTF-16LE")$text, "\u0434\u0430 ")
  for (bytes in list(da$le, da$be, c(0xff, 0xfe, da$le), c(0xfe, 0xff, da$be))) {
    expect_equal(body_of("text/plain", bytes = bytes, charset = "utf-16")$text, "\u0434\u0430 ")
  }
  # A byte order mark is no text
  expect_equal(body_of("text/plain", bytes = c(0xff, 0xfe, da$le), charset = "utf-16le")$text, "\u0434\u0430 ")
  expect_equal(body_of("text/plain", "\ufeffHi")$text, "Hi")
  # Named so, and converted by the time it is read
  expect_equal(body_of("text/plain", "Hi \u4f1a", charset = "utf-16")$text, "Hi \u4f1a")
  expect_equal(body_of("text/plain", "Hi \u4f1a", charset = "iso-2022-jp")$text, "Hi \u4f1a")
})

test_that("a message with nothing to read, or a part that is not read, says so", {
  footer <- part("text/plain", "A footer")
  expect_equal(body_of("text/calendar", "BEGIN:VCALENDAR"), list(text = "", note = "not read: text/calendar"))
  out <- body_of("multipart/mixed", parts = list(part("text/enriched", "Hi"), footer))
  expect_equal(out, list(text = "A footer", note = "not read: text/enriched"))
  digest <- part("multipart/digest", parts = list(part("message/rfc822"), part("message/rfc822")))
  out <- body_of("multipart/mixed", parts = list(part("text/plain", "Today"), digest, footer))
  expect_equal(out, list(text = "Today\nA footer", note = "not read: message/rfc822"))
  sealed <- part("multipart/encrypted", parts = list(part("application/pgp-encrypted", "Version: 1")))
  expect_equal(body_of("multipart/mixed", parts = list(sealed, footer))$note, "not read: multipart/encrypted")
  expect_equal(body_of("application/pkcs7-mime", filename = "smime.p7m")$note, "not read: application/pkcs7-mime")
  # The message itself is its text, whatever its header says
  expect_equal(body_of("text/plain", "Hi", disposition = "attachment"), list(text = "Hi", note = ""))
  # Pictures, spaces and an attached file alone
  expect_match(body_of("text/html", "<img src='cid:a' alt='Plan'>")$note, "pictures and no text")
  expect_equal(body_of("text/html", "<p>&nbsp;&#8203;</p>"), list(text = "", note = "no text was found in the message"))
  expect_equal(body_of("text/plain", "\u200b\u00a0\n"), list(text = "", note = "no text was found in the message"))
  # Text Gmail counts and does not give
  lost <- part("text/plain")
  lost$body$size <- 5
  expect_match(mc:::message_body(list(id = "m1", payload = lost))$note, "part of the text is missing")
})

test_that("an empty body with an id beside it is fetched", {
  local_mocked_bindings(gm_attachment = function(id, message_id, ...) list(data = b64("Fetched")), .package = "gmailr")
  expect_equal(body_of("text/plain", "", id = "a1"), list(text = "Fetched", note = ""))
})

test_that("of several versions, the last with text is read, and another kind is no loss", {
  alt <- function(...) body_of("multipart/alternative", parts = list(...))
  hi <- part("text/html", "<p>Hi</p>")
  expect_equal(alt(hi, part("text/html", "<p>&nbsp;</p>")), list(text = "Hi", note = ""))
  expect_equal(alt(part("text/plain", "Hi"), hi, part("text/calendar", "BEGIN")), list(text = "Hi", note = ""))
  expect_equal(alt(part("text/plain", "\u00a0"), hi), list(text = "Hi", note = ""))
  # An attached message inside a version is still said
  both <- part("multipart/mixed", parts = list(hi, part("message/rfc822")))
  expect_equal(alt(part("text/plain", "Hi"), both), list(text = "Hi", note = "not read: message/rfc822"))
  expect_equal(alt(both), list(text = "Hi", note = "not read: message/rfc822"))
  # A later version that cannot be read
  local_mocked_bindings(gm_attachment = function(...) stop("gone"), .package = "gmailr")
  expect_match(alt(hi, part("text/html", id = "a1"))$note, "part of the text is missing")
})

test_that("empty spacers are not hidden text", {
  for (spacer in c("<table><tr><td style='font-size:1px;height:20px'>&nbsp;</td></tr></table>",
                   "<div style='font-size:0;line-height:0'>&nbsp;</div>",
                   "<div style='height:1px;overflow:hidden'>&nbsp;</div>",
                   "<div style='display:none'>&#8203;&zwnj;&nbsp;&#847;</div>")) {
    expect_equal(body_of("text/html", paste0(spacer, "<p>Hi</p>")), list(text = "Hi", note = ""), info = spacer)
  }
})

test_that("a page's own <html> and <body> can hide its text", {
  for (html in c("<body style='display:none'>HID</body>", "<BODY hidden>HID</BODY>",
                 "<html style='display:none'><body><p>HID</p></body></html>",
                 "<html><head><title>t</title></head><body style='font-size:0'>HID</body>HID</html>",
                 "<!DOCTYPE html>\n<html><body style='visibility:hidden'></div>HID</body></html>")) {
    expect_equal(body_of("text/html", html), list(text = "", note = "hidden text was left out"), info = html)
  }
  expect_equal(body_of("text/html", "Hi <html><body class='a'><p>Pat</p></body></html>"), list(text = "Hi\nPat", note = ""))
})

test_that("elements shown as blocks or side by side are kept apart", {
  html <- c(
    "<a style='display:block'>Yes</a><a style='display:block'>No</a>" = "Yes\nNo",
    "<span style='display:inline-block'>a</span><span style='display:table-cell'>b</span>c" = "a b c",
    "<span style='display:inline'>a</span><span>b</span>" = "ab",
    "<button>a</button><button>b</button>" = "a b",
    "<main>a</main><nav>b</nav><form>c</form><figure>d<figcaption>e</figcaption></figure>f" = "a\nb\nc\nd\ne\nf",
    "<b data-mc-gap='line'>a</b>b" = "ab"
  )
  for (h in names(html)) expect_equal(body_of("text/html", h)$text, html[[h]], info = h)
})

test_that("list numbers and marks are no difference, and other numbers are", {
  alt <- function(plain, html) {
    body_of("multipart/alternative", parts = list(part("text/plain", plain), part("text/html", html)))$note
  }
  mark <- function(x) paste0("<p><span style='mso-list:Ignore'>", x, "<span>&nbsp;&nbsp; </span></span>")
  same <- list(
    c("We start on December\n12. Bring boots", "<p>We start on December 12. Bring boots</p>"),
    c("We start on December 12. Bring boots", "<p>We start on December\n12. Bring boots</p>"),
    c("9. a\n10. b", "<ol start='9'><li>a</li><li>b</li></ol>"),
    c("1. x\n7. y\n8. z", "<ol><li>x</li><li value='7'>y</li><li>z</li></ol>"),
    c("5. a\n6. b\n2. c\n3. d", "<ol start='5'><li>a</li><li>b</li><li value='2'>c</li><li>d</li></ol>"),
    c("1. a\n1. b", "<ol><li>a</li></ol><ol><li>b</li></ol><ol></ol>"),
    c("a. one\nb. two", "<ol type='a'><li>one</li><li>two</li></ol>"),
    c("a. one\nb. two", "<ol><li style='list-style-type:lower-alpha'>one</li><li>two</li></ol>"),
    c("i. one\nii. two", "<ol style='list-style-type:lower-roman'><li>one</li><li>two</li></ol>"),
    c("* one\n   * two", paste0(mark("\u00b7"), "one</p>", mark("o"), "two</p>")),
    c("* one", paste0(mark("\u00d8"), "one</p>")),
    c("1. one", paste0(mark("1."), "one</p>"))
  )
  for (x in same) expect_equal(alt(x[1], x[2]), "", info = x[1])
  differ <- list(
    c("Meet at room\n500. now", "<p>Meet at room<br>900. now</p>"),
    c("3. one", "<ol><li>one</li></ol>"),
    c("a. one", "<ol><li>one</li></ol>"),
    c("one", paste0(mark("a longer text"), "one</p>")),
    c("Hi aB3", "<p>Hi</p><img src='data:image/png;base64,aB3/aB3'>")
  )
  for (x in differ) expect_match(alt(x[1], x[2]), "two versions and they differ", info = x[1])
})

test_that("a character set is read as the larger one mail programs take it for", {
  expect_equal(body_of("text/plain", bytes = c(0x50, 0x80, 0x35), charset = "iso-8859-1"), list(text = "P\u20ac5", note = ""))
  # A character outside the named set, inside the larger one
  expect_equal(body_of("text/plain", bytes = c(0x87, 0x40, 0x88, 0xea), charset = "Shift_JIS")$text, "\u2460\u4e00")
  expect_equal(body_of("text/plain", bytes = c(0x81, 0x41, 0xb0, 0xa1), charset = "euc-kr")$text, "\uac02\uac00")
  expect_equal(body_of("text/plain", bytes = c(0x81, 0x40, 0xb0, 0xa1), charset = "gb2312")$text, "\u4e02\u554a")
  # Bytes the named set does not know are said, and the rest is kept
  out <- body_of("text/plain", bytes = c(0x1b, 0x24, 0x42, 0x2d, 0x21, 0x1b, 0x28, 0x42, 0x61), charset = "iso-2022-jp")
  expect_match(out$note, "some characters may be wrong")
  out <- body_of("text/plain", bytes = c(charToRaw("Friday "), as.raw(c(0xed, 0xa0, 0xbd, 0xed, 0xb8, 0x80))), charset = "UTF-8")
  expect_match(out$text, "^Friday ")
  expect_match(out$note, "some characters may be wrong")
})

test_that("a style that does nothing to an element does not hide its text", {
  seen <- c(
    "<table><tr><td style='width:100%;max-width:0;overflow:hidden'>seen</td></tr></table>",
    "<table><tr style='height:0;overflow:hidden'><td>seen</td></tr></table>",
    "<table style='width:1px;overflow:hidden'><tr><td>seen</td></tr></table>",
    "<span style='height:0;overflow:hidden'>seen</span>", "<a style='text-indent:-9999px'>seen</a>",
    "<b style='margin-top:-9999px'>seen</b>", "<i style='transform:scale(0)'>seen</i>",
    "<i style='clip-path:inset(100%)'>seen</i>", "<div style='display:inline;height:0;overflow:hidden'>seen</div>",
    "<div style='display:table-cell;height:0;overflow:hidden'>seen</div>",
    "<p style='font-size:-1px'>seen</p>", "<p style='clip:rect(0,0,0,0)'>seen</p>"
  )
  for (html in seen) expect_equal(body_of("text/html", html), list(text = "seen", note = ""), info = html)
  # One style, on two kinds of element
  out <- body_of("text/html", "<p style='height:0;overflow:hidden'>HID</p><b style='height:0;overflow:hidden'>seen</b>")
  expect_equal(out, list(text = "seen", note = "hidden text was left out"))
  gone <- c(
    "<span style='display:block;height:0;overflow:hidden'>HID</span>",
    "<span style='display:inline-block;transform:scale(0)'>HID</span>",
    "<span style='position:absolute;height:1px;overflow:hidden'>HID</span>",
    "<span style='float:left;width:0;overflow:hidden'>HID</span>",
    "<span style='margin-left:-9999px'>HID</span>", "<td style='text-indent:-9999px'>HID</td>",
    "<div style='margin-top:-9999px'>HID</div>", "<p style='clip-path:inset(100%)'>HID</p>",
    "<body style='height:0;overflow:hidden'>HID</body>"
  )
  for (html in gone) expect_equal(body_of("text/html", html), list(text = "", note = "hidden text was left out"), info = html)
})

test_that("an escape in a style is undone", {
  hid <- list(text = "Hi", note = "hidden text was left out")
  for (style in c("display:n\\6f ne", "display:n\\00006fne", "d\\69splay:none", "display:\\none", "x:\u00e9\\41 ;display:none")) {
    expect_equal(body_of("text/html", paste0("<p>Hi</p><p style='", style, "'>HID</p>")), hid, info = style)
  }
  for (style in c("x:\\0;color:red", "x:\\ffffff", "x:\\d800", "x:\\")) {
    expect_equal(body_of("text/html", paste0("<p style='", style, "'>Hi</p>")), list(text = "Hi", note = ""), info = style)
  }
})

test_that("what a version left aside holds and is not read is said", {
  alt <- function(...) body_of("multipart/alternative", parts = list(...))
  mixed <- function(...) part("multipart/mixed", parts = list(...))
  hi <- part("text/plain", "Hi")
  page <- part("text/html", "<p>Hi</p>")
  file <- part("text/plain", "FILE", filename = "a.txt")
  expect_equal(alt(hi, mixed(page, file)), list(text = "Hi", note = "not read: a text part with a file name"))
  expect_equal(alt(hi, mixed(part("text/plain", " "), part("message/rfc822"))), list(text = "Hi", note = "not read: message/rfc822"))
  expect_equal(alt(hi, part("message/rfc822"), part("multipart/encrypted"))$note, "")
  expect_equal(alt(hi, file)$note, "not read: a text part with a file name")
  local_mocked_bindings(gm_attachment = function(...) stop("gone"), .package = "gmailr")
  expect_match(alt(hi, page, part("text/html", id = "a1"))$note, "formatted version could not be read")
  expect_equal(alt(mixed(part("text/plain", id = "a1"), file), page)$note,
               "the plain version could not be read, so this is the formatted one; not read: a text part with a file name")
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
  image <- paste0("<img src='data:image/png;base64,", strrep("aB3/", 2.5e5), "'>")
  gap <- strrep(" ", 5e4)
  took <- system.time({
    expect_equal(body_of("multipart/alternative", parts = list(
      part("text/plain", "Hi"), part("text/html", paste0("<p>Hi</p>", image))
    )), list(text = "Hi", note = ""))
    for (style in c(paste0("color:red", gap, ";x", gap, "y"), strrep("a", 5e4), strrep("/*", 2.5e4), strrep("\u00e9\\41 ", 5e4))) {
      expect_equal(body_of("text/html", paste0("<p style='", style, "'>Hi</p>"))$text, "Hi")
    }
    expect_equal(mc:::strip_quoted(paste0("a", gap, "b", strrep("\n", 5e4))), paste0("a", gap, "b"))
    body_of("multipart/alternative", parts = list(
      part("text/plain", strrep("\u4f1a\u8bae", 5e4)), part("text/html", strrep("\u4f1a\u8bae", 5e4))
    ))
  })
  expect_lt(took[["elapsed"]], 10)
})
