test_that("strip_md_header strips YAML frontmatter block", {
  md <- "---\nto: a@x.com\nsubject: hi\n---\nBody here\n"
  out <- mc:::strip_md_header(md)
  expect_equal(out, "Body here\n")
})

test_that("strip_md_header still strips the legacy template header", {
  md <- "# Email to X\n**Subject:** Foo\n\n---\n\nBody here\n"
  out <- mc:::strip_md_header(md)
  expect_equal(out, "Body here\n")
})

test_that("strip_md_header passes through when no separator", {
  md <- "Just a body\nwith no separator\n"
  expect_equal(mc:::strip_md_header(md), md)
})

test_that("parse_frontmatter returns meta and body when YAML present", {
  p <- tempfile(fileext = ".md")
  writeLines(c("---", "to: a@x.com", "subject: Hi there",
               "cc: [b@x.com, c@x.com]", "---", "Body line one", "Body line two"),
             p)
  r <- mc:::parse_frontmatter(p)
  expect_equal(r$meta$to, "a@x.com")
  expect_equal(r$meta$subject, "Hi there")
  expect_equal(r$meta$cc, c("b@x.com", "c@x.com"))
  expect_true(grepl("Body line one", r$body))
})

test_that("parse_frontmatter returns empty meta when no frontmatter", {
  p <- tempfile(fileext = ".md")
  writeLines(c("# Email to X", "---", "Body"), p)
  r <- mc:::parse_frontmatter(p)
  expect_equal(r$meta, list())
  expect_true(grepl("Body", r$body))
})

test_that("parse_frontmatter errors on missing file", {
  expect_error(mc:::parse_frontmatter("/nonexistent/path.md"))
})

# Both readers of one file, over the shapes a header takes
render <- function(p) mc_md_render(p, sig = FALSE)
write_raw <- function(text, env = parent.frame()) {
  p <- withr::local_tempfile(fileext = ".md", .local_envir = env)
  writeBin(if (is.raw(text)) text else charToRaw(text), p)
  p
}

test_that("the header is settings and not body, wherever it starts and ends", {
  header <- "---\nto: a@x.com\nbcc: b@x.com\n---"
  bom <- as.raw(c(0xef, 0xbb, 0xbf))
  shapes <- list(
    plain = paste0(header, "\nBody"),
    ends_the_file = header,
    ends_the_file_with_a_newline = paste0(header, "\n"),
    one_blank_line_first = paste0("\n", header, "\nBody"),
    two_blank_lines_first = paste0("\n\n", header, "\nBody"),
    a_line_of_one_space_first = paste0(" \n", header, "\nBody"),
    a_no_break_space_first = paste0("\u00a0\n", header, "\nBody"),
    a_space_before_the_dashes = paste0(" ", header, "\nBody"),
    a_no_break_space_before_the_dashes = paste0("\u00a0", header, "\nBody"),
    a_byte_order_mark = c(bom, charToRaw(paste0(header, "\nBody"))),
    crlf = gsub("\n", "\r\n", paste0(header, "\nBody"), fixed = TRUE),
    not_utf8 = c(charToRaw(paste0(header, "\nCaf")), as.raw(0xe9)),
    a_rule_in_the_body = paste0(header, "\nBody\n\n---\n\nMore"),
    comments_and_lists = sub("bcc: b@x.com", "# note\nbcc:\n- b@x.com\n\nstatus: ready", paste0(header, "\nBody"))
  )
  for (shape in names(shapes)) {
    p <- write_raw(shapes[[shape]])
    meta <- mc_md_meta(p)
    expect_equal(meta[c("to", "bcc")], list(to = "a@x.com", bcc = "b@x.com"), info = shape)
    expect_no_match(render(p), "x.com", info = shape)
  }
  expect_match(render(write_raw(shapes$not_utf8)), "Caf\u00e9")
})

test_that("a header that is not closed, or not at the top, stops the call", {
  shapes <- c(
    "---\nto: a@x.com\nsubject: Hi\n\nBody",
    "---\n  to: a@x.com\n\nBody",
    "---\n\"to\": a@x.com\n\nBody",
    "---\n**To:** a@x.com\n\nBody",
    "---\n{to: a@x.com, bcc: b@x.com}\n\nBody",
    "---\nstatus: ready\n\nto: a@x.com\n\nBody"
  )
  for (text in shapes) {
    p <- write_raw(text)
    expect_error(render(p), "never closed", info = text)
    expect_error(mc_md_meta(p), "never closed", info = text)
  }
  p <- write_raw(shapes[[1]])
  expect_error(mc_send(p, to = "a@x.com", subject = "Hi", from = "me@x.com"), "never closed")
  expect_error(mc_compose(p), "never closed")

  # Closed by a rule further down, or not valid YAML
  for (text in c("---\nto: a@x.com\nsubject: Hi\n\nHi Bob,\n\n---\n\nMore",
                 "---\nto: a@x.com\n...\nBody\n\n---\n\nMore",
                 "---\nto: a@x.com\nsubject: [Hi\n---\nBody",
                 "---\n# note\nstatus: [ready\nowner: me\n---\nBody",
                 "---\nFor Pat\nto: a@x.com\n---\nBody",
                 "---\n{to: a@x.com, subject: Re: Hi, bcc: b@x.com}\n---\nBody",
                 "---\n- to: a@x.com\n- bcc: b@x.com\n---\nBody",
                 "---\n- **To:** a@x.com\n---\nBody",
                 "---\n? to\n: [a@x.com\n---\nBody",
                 "---\n? to\n: a@x.com\nsubject: [Hi\n---\nBody",
                 "---\nto: a@x.com\nto: b@x.com\n---\nBody")) {
    p <- write_raw(text)
    expect_error(render(p), "not a header mc can read", info = text)
    expect_error(mc_md_meta(p), "not a header mc can read", info = text)
  }

  for (text in c("<!-- note -->\n---\nto: a@x.com\n---\nBody",
                 "<!-- note -->\n---\nstatus: ready\nto: a@x.com\nbcc: b@x.com\n---\nBody",
                 "<!-- note -->\n---\n# envelope\nto: a@x.com\n---\nBody",
                 "<!-- note -->\n---\nstatus: ready\nto: a@x.com\n\nBody",
                 "# Title\n\n---\n\n**To:** a@x.com\n\n**Bcc:** b@x.com\n\n---\n\nBody",
                 "note\n---\nto: [a@x.com\n---\nBody",
                 "note\n---\n{to: a@x.com, subject: Re: Hi}\n---\nBody",
                 "note\n---\n**To:** a@x.com\n\nBody",
                 "note\n---\n# envelope\n\nto: a@x.com\n\nBody",
                 "note\n---\nmail:\n  to: a@x.com\n---\nBody",
                 "note\n---\nstatus: [ready\n\nto: a@x.com\n---\nBody",
                 "# Title\n**To:** x\n---\nto: a@x.com\n---\nBody",
                 "# Title\n**To:** x\n---\nto: a@x.com\nbcc: b@x.com\n---\nBody")) {
    expect_error(render(write_raw(text)), "something above its opening", info = text)
  }
})

test_that("a closed header is read whatever its keys and values look like", {
  headers <- c(
    "to: a@x.com\nbcc: b@x.com\nReply by: Friday",
    "to: a@x.com\nbcc: b@x.com\nr\u00e9sum\u00e9: x\na/b: y",
    "to: a@x.com\nsubject: \"Hi\nthere\"\nbcc: b@x.com",
    "to: [a@x.com,\nc@x.com]\nbcc: b@x.com",
    "{to: a@x.com, subject: Hi, bcc: b@x.com}",
    "? to\n: a@x.com\n? bcc\n: b@x.com"
  )
  for (header in headers) {
    p <- write_raw(paste0("---\n", header, "\n---\nBody"))
    expect_equal(render(p), "<p>Body</p>\n", info = header)
    expect_equal(mc_md_meta(p)[["bcc"]], "b@x.com", info = header)
  }
  # No field of a message, and the template's bold lines between two rules
  for (header in c("status: ready\nProject lead: Pat", "**To:** a@x.com\n\n**Bcc:** b@x.com")) {
    for (above in c("", "\n")) {
      p <- write_raw(paste0(above, "---\n", header, "\n---\nBody"))
      expect_equal(render(p), "<p>Body</p>\n", info = header)
    }
  }
})

test_that("text below the template's header may open like a field", {
  top <- "# Title\n\n**To:** x\n\n---"
  for (body in c("To: all staff\n\nBody", "From: the crew, some news.\n\nBody\n\n---\n\nMore",
                 "Note: one\nPlace: two\n\nBody")) {
    html <- render(write_raw(paste0(top, "\n\n", body)))
    expect_match(html, sub(":.*", ":", body), info = body)
    expect_match(html, "Body", info = body)
    expect_no_match(html, "Title", info = body)
  }
  expect_match(render(write_raw(paste0(top, "\n\nTo\\: all\n---\nBody"))), "To: all")
  expect_equal(render(write_raw(paste0(top, "\u00a0\nBody"))), "<p>Body</p>\n")
})

test_that("the template's header may end the file, and a text may end in a rule", {
  expect_equal(render(write_raw("# Title\n\n**To:** a@x.com\n\n**Bcc:** b@x.com\n\n---\n")), "")
  expect_match(render(write_raw("Hello\n\nBody\n\n---\n")), "Hello.*Body")
})

test_that("text between rules that names no field is text", {
  expect_match(render(write_raw("---\nPlease go into: [the map\nthen on\n---\nBody")), "<hr.*go into: .*Body")
  expect_match(render(write_raw("Hi\n---\nNote: [see this\n---\nBody")), "Note: .*Body")
})

test_that("a heading between two rules is a comment on the first line only", {
  expect_equal(render(write_raw("---\n# Welcome\n---\nBody")), "<p>Body</p>\n")
  expect_match(render(write_raw("\n---\n# Welcome\n---\nBody")), "Welcome.*Body")
})

test_that("a byte that is not UTF-8 is read as Windows-1252, and the rest is kept", {
  mixed <- c(charToRaw(enc2utf8("Caf\u00e9 \u65e5\u672c \U0001f600 it")), as.raw(0x92), charToRaw("s"))
  expect_equal(read_md(write_raw(mixed)), "Caf\u00e9 \u65e5\u672c \U0001f600 it\u2019s")
  expect_equal(read_md(write_raw(as.raw(c(0x43, 0xe9, 0x74, 0xe9, 0x81)))), "C\u00e9t\u00e9?")
  expect_equal(read_md(write_raw(as.raw(c(0x48, 0x00, 0x69)))), "Hi")
})

test_that("a --- with no field after it is a rule, or an empty header", {
  expect_match(render(write_raw("---\n\nNote: see you there.")), "see you there")
  expect_equal(mc_md_meta(write_raw("---\n\nNote: see you there.")), list())
  for (text in c("\n---\nPara one\n\n---\n\nPara two", "---\nPara one\n\n---\n\nPara two")) {
    html <- render(write_raw(text))
    expect_match(html, "Para one", info = text)
    expect_match(html, "Para two", info = text)
  }
  expect_equal(render(write_raw("---\n---\nBody")), "<p>Body</p>\n")
})

test_that("a long body is read whole", {
  long <- paste(rep("0123456789", 110000), collapse = "")
  expect_match(render(write_raw(paste0("---\nto: a@x.com\n---\n", long, "\n\nThe end"))), "The end")
})

test_that("`!expr` in a header is read as text", {
  withr::local_options(yaml.eval.expr = TRUE)
  p <- write_raw("---\nto: a@x.com\nsubject: !expr 1 + 1\n---\nBody")
  suppressWarnings(meta <- mc_md_meta(p))
  expect_equal(meta$subject, "1 + 1")
})
