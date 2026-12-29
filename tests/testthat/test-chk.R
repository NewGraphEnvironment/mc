# Minimal tests that chk validation catches bad types

test_that("mc_sig rejects non-string path", {
  expect_error(mc_sig(path = 123))
  expect_error(mc_sig(path = TRUE))
})

test_that("mc_md_render rejects bad types", {
  expect_error(mc_md_render(path = 123))
  expect_error(mc_md_render(path = "file.md", sig = "yes"))
  expect_error(mc_md_render(path = "file.md", sig_path = 123))
})

test_that("mc_auth rejects non-string email", {
  expect_error(mc_auth(email = 123))
  expect_error(mc_auth(email = NULL))
})

test_that("mc_send names the argument of the wrong type", {
  # A file that exists and a sender, so nothing but the type can stop the call
  draft <- withr::local_tempfile(fileext = ".md", lines = "Hello.")
  good <- list(path = draft, to = "a@b.com", subject = "hi", from = "me@b.com")
  bad <- list(
    path = 123, to = 123, subject = 123, from = 123, cc = 123, bcc = 123,
    thread_id = 123, to_self = "yes", sig = "yes", sig_path = 123,
    attachments = 123, inline_images = 123, labels = 123,
    labels_create = "yes", html = 123
  )
  for (arg in names(bad)) {
    args <- good
    args[[arg]] <- bad[[arg]]
    expect_error(do.call(mc_send, args), paste0("`", arg, "` must be"),
                 fixed = TRUE, info = arg)
  }
  expect_error(do.call(mc_send, c(good, list(draft = "yes"))), "unused argument")
})

test_that("mc_thread_find rejects bad types", {
  expect_error(mc_thread_find(query = 123))
  expect_error(mc_thread_find(query = "test", n = "five"))
})
