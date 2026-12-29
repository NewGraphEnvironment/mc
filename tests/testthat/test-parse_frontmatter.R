test_that("strip_md_header strips YAML frontmatter block", {
  md <- "---\nto: a@x.com\nsubject: hi\n---\nBody here\n"
  out <- mc:::strip_md_header(md)
  expect_equal(out, "Body here\n")
})

test_that("strip_md_header still strips legacy compost header", {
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
    "---\nto: a@x.com\nsubject: Hi\n\nHi Bob,\n\n---\n\nMore",
    "---\nto: a@x.com\n...\nBody\n\n---\n\nMore"
  )
  for (text in shapes) {
    p <- write_raw(text)
    expect_error(render(p), "never closed", info = text)
    expect_error(mc_md_meta(p), "never closed", info = text)
  }
  p <- write_raw(shapes[[1]])
  expect_error(mc_send(p, to = "a@x.com", subject = "Hi", from = "me@x.com"), "never closed")
  expect_error(mc_compose(p), "never closed")

  p <- write_raw("<!-- note -->\n---\nto: a@x.com\n---\nBody")
  expect_error(render(p), "something above its opening")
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
