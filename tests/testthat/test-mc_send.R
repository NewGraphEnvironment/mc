local_login()

test_that("mc_send errors without path or html", {
  # No sender configured, as on a CI runner: the argument error must still be
  # the one reported, not the sender lookup (#47).
  withr::local_options(mc.from = NULL)
  withr::local_envvar(MC_FROM = NA)
  expect_error(
    mc_send(to = "test@test.com", subject = "test"),
    "Provide either"
  )
})

test_that("resolve_send_at converts minutes to future POSIXct", {
  target <- mc:::resolve_send_at(5)
  expect_s3_class(target, "POSIXct")
  delay <- as.numeric(difftime(target, Sys.time(), units = "secs"))
  expect_true(delay > 290 && delay <= 300)
})

test_that("resolve_send_at passes through future POSIXct", {
  future <- Sys.time() + 120
  target <- mc:::resolve_send_at(future)
  expect_s3_class(target, "POSIXct")
  expect_equal(as.numeric(target), as.numeric(future))
})

test_that("resolve_send_at rejects past times", {
  past <- Sys.time() - 60
  expect_error(mc:::resolve_send_at(past), "future")
})

test_that("resolve_send_at rejects negative minutes", {
  expect_error(mc:::resolve_send_at(-5), "future")
})

test_that("resolve_send_at rejects bad types", {
  expect_error(mc:::resolve_send_at("tomorrow"), "POSIXct")
  expect_error(mc:::resolve_send_at(TRUE), "POSIXct")
  expect_error(mc:::resolve_send_at(c(1, 2)), "POSIXct")
})

test_that("mc_send passes cc and bcc to MIME message", {
  captured_msg <- NULL
  local_mocked_bindings(
    gm_send_message = function(msg, ...) {
      captured_msg <<- msg
      msg
    },
    .package = "gmailr"
  )
  mc_send(
    html = "<p>hi</p>", to = "bob@example.com",
    subject = "CC test", from = "alice@example.com",
    cc = "carol@example.com", bcc = "dave@example.com"
  )
  expect_false(is.null(captured_msg))
})

test_that("mc_send sends into a thread when thread_id is set", {
  captured_args <- list()
  local_mocked_bindings(
    gm_send_message = function(msg, ...) {
      captured_args <<- list(msg = msg, ...)
      list(threadId = "abc123")
    },
    gm_thread = function(id, ...) {
      list(messages = list(list(
        labelIds = "INBOX",
        payload = list(headers = list(list(name = "Message-ID", value = "<p1@x>")))
      )))
    },
    .package = "gmailr"
  )
  res <- mc_send(
    html = "<p>reply</p>", to = "bob@example.com",
    subject = "Re: Thread", from = "alice@example.com",
    thread_id = "abc123"
  )
  expect_equal(captured_args$thread_id, "abc123")
  expect_equal(res, "abc123")
})

test_that("mc_send returns thread_id from new-thread send (no thread_id arg)", {
  local_mocked_bindings(
    gm_send_message = function(msg, ...) {
      list(threadId = "newly_assigned_thread_42")
    },
    .package = "gmailr"
  )
  res <- mc_send(
    html = "<p>fresh</p>", to = "bob@example.com",
    subject = "Fresh thread", from = "alice@example.com"
  )
  expect_equal(res, "newly_assigned_thread_42")
})

test_that("mc_send returns NULL invisibly when gmailr response lacks threadId", {
  local_mocked_bindings(
    gm_send_message = function(msg, ...) list(),
    .package = "gmailr"
  )
  res <- mc_send(
    html = "<p>x</p>", to = "bob@example.com",
    subject = "No thread id", from = "alice@example.com"
  )
  expect_null(res)
})

test_that("mc_send to_self overrides to/cc/bcc/thread_id", {
  captured_msg <- NULL
  local_mocked_bindings(
    gm_send_message = function(msg, ...) {
      captured_msg <<- msg
      msg
    },
    .package = "gmailr"
  )
  # to_self = TRUE should redirect to from, strip cc/bcc/thread_id
  mc_send(
    html = "<p>test</p>", to = "bob@example.com",
    subject = "Test mode", from = "alice@example.com",
    cc = "carol@example.com", bcc = "dave@example.com",
    thread_id = "abc123", to_self = TRUE
  )
  expect_equal(captured_msg$header$To, "alice@example.com")
  expect_null(captured_msg$header$Cc)
  expect_null(captured_msg$header$Bcc)
})

capture_sent <- function(..., env = parent.frame()) {
  sent <- NULL
  local_mocked_bindings(
    gm_send_message = function(msg, ...) {
      sent <<- msg
      list(threadId = "tid")
    },
    .package = "gmailr"
  )
  suppressMessages(mc_send(...))
  sent
}

test_that("the message carries every recipient it was given", {
  msg <- capture_sent(
    html = "<p>x</p>", subject = "Site visit", from = "alice@example.com",
    to = c("bob@example.com", "bea@example.com"),
    cc = "carol@example.com", bcc = c("dave@example.com", "dee@example.com")
  )
  # As it goes out, not as gmailr keeps it
  text <- strsplit(as.character(msg), "\r?\n")[[1]]
  expect_true(all(c(
    "To: bob@example.com, bea@example.com", "Cc: carol@example.com",
    "Bcc: dave@example.com, dee@example.com", "From: alice@example.com",
    "Subject: Site visit"
  ) %in% text))
})

test_that("an empty recipient or thread_id stops the send", {
  send <- function(...) {
    mc_send(html = "<p>x</p>", subject = "s", from = "alice@example.com", ...)
  }
  expect_error(send(to = character(0)), "at least one recipient")
  expect_error(send(to = ""), "Empty address in: to")
  expect_error(send(to = c("bob@example.com", " ")), "Empty address in: to")
  expect_error(send(to = NA_character_), "Empty address in: to")
  expect_error(send(to = "bob@example.com", cc = ""), "Empty address in: cc")
  expect_error(send(to = "bob@example.com", bcc = NA_character_), "Empty address in: bcc")
  expect_error(send(to = "bob@example.com", thread_id = ""), "`thread_id` must not be empty")
})

test_that("a line break in an address or the subject stops the send", {
  good <- list(html = "<p>x</p>", to = "bob@example.com", subject = "Site visit",
               from = "alice@example.com", cc = "carol@example.com",
               bcc = "dave@example.com")
  for (field in c("to", "subject", "from", "cc", "bcc")) {
    for (eol in c("\n", "\r", "\r\n")) {
      args <- good
      args[[field]] <- paste0(args[[field]], eol, "X-Other: 1")
      expect_error(do.call(mc_send, args), paste("Line break in:", field),
                   fixed = TRUE)
    }
  }
})

test_that("labels takes user labels only, and no empty name", {
  send <- function(labels) {
    mc_send(html = "<p>x</p>", to = "bob@example.com", subject = "s",
            from = "alice@example.com", labels = labels)
  }
  for (label in c("TRASH", "Spam", "inbox")) {
    expect_error(send(c("project-x", label)), "takes your own labels")
  }
  expect_error(send(c("project-x", "")), "must not hold an empty name")
})

test_that("the files in a message, and its copies, are named before it goes", {
  file <- withr::local_tempfile(fileext = ".csv", lines = "a,b")
  local_mocked_bindings(
    gm_send_message = function(msg, ...) list(threadId = "tid"),
    .package = "gmailr"
  )
  said <- function(...) {
    paste(testthat::capture_messages(
      mc_send(html = "<p>x</p>", to = "bob@example.com", subject = "s",
              from = "alice@example.com", attachments = file,
              cc = "carol@example.com", bcc = "dave@example.com", ...)
    ), collapse = "")
  }
  expect_match(said(), paste0("Files in this message: ", file), fixed = TRUE)
  expect_match(said(), "Copies to: carol@example.com, dave@example.com", fixed = TRUE)
  # Dropped by to_self, so not named
  expect_no_match(said(to_self = TRUE), "Copies to")
})

test_that("send_log writes to ~/.mc/send_log.txt", {
  log_file <- file.path(Sys.getenv("HOME"), ".mc", "send_log.txt")
  # Record state before
  lines_before <- if (file.exists(log_file)) length(readLines(log_file)) else 0
  mc:::send_log("Test Subject", "bob@example.com", "SENT")
  lines_after <- length(readLines(log_file))
  expect_equal(lines_after, lines_before + 1)
  last_line <- readLines(log_file)[lines_after]
  expect_match(last_line, "SENT")
  expect_match(last_line, "Test Subject")
})

# A stand-in `osascript`, first on PATH, that writes down each argument it is
# given. The real system2() runs, so what is read back is what the real program
# would get, and no notification shows on a Mac that runs the tests.
local_osascript <- function(status = 0, env = parent.frame()) {
  dir <- withr::local_tempdir(.local_envir = env)
  given <- file.path(dir, "given.txt")
  program <- file.path(dir, "osascript")
  writeLines(c(
    "#!/bin/sh",
    sprintf("for a in \"$@\"; do printf '%%s\\036' \"$a\"; done > %s", shQuote(given)),
    paste("exit", status)
  ), program)
  Sys.chmod(program, "0755")
  withr::local_path(dir, .local_envir = env)
  local_mocked_bindings(
    Sys.info = function() c(sysname = "Darwin"),
    .package = "base", .env = env
  )
  function() {
    text <- readChar(given, file.size(given), useBytes = TRUE)
    Encoding(text) <- "UTF-8"
    strsplit(text, "\036", fixed = TRUE)[[1]]
  }
}

notify_args <- function(title, body) {
  c("-e", "on run argv",
    "-e", "display notification (item 1 of argv) with title \"mc\" subtitle (item 2 of argv)",
    "-e", "end run",
    "--", body, title)
}

test_that("notification text reaches osascript as whole arguments", {
  skip_on_os("windows")
  given <- local_osascript()
  texts <- c(
    "Planting plan",
    "Pat O'Neil \"the planter\" <pat@example.com>",
    "plan $(v2) `final` $5",
    "a; b & c | d > e \\ * ~ #1 !",
    "-e",
    "two\nlines",
    if (l10n_info()[["UTF-8"]]) "Caf\u00e9 \u2014 b\u00f6dy"
  )
  for (text in texts) {
    mc:::send_notify(paste0("Sent: ", text), text)
    expect_equal(given(), notify_args(paste0("Sent: ", text), text), info = text)
    mc:::send_notify(text, paste0("To: ", text))
    expect_equal(given(), notify_args(text, paste0("To: ", text)), info = text)
  }
})

test_that("a failed scheduled send names the missing file in its notification", {
  skip_on_os("windows")
  given <- local_osascript()
  missing <- "/nonexistent/plan $(v2) `final`.csv"
  path <- withr::local_tempfile(fileext = ".json")
  mc:::write_scheduled_args(
    list(to = "bob@example.com", subject = "Planting plan",
         from = "alice@example.com", html = "<p>x</p>", attachments = missing),
    Sys.time(), path, "me@example.com"
  )
  expect_error(mc:::run_scheduled_send(path), "not found")
  args <- given()
  expect_length(args, 9)
  expect_match(args[8], missing, fixed = TRUE)
  expect_equal(args[9], "FAILED: Planting plan")
})

test_that("a notification that fails does not stop the send", {
  skip_on_os("windows")
  given <- local_osascript(status = 1)
  expect_no_error(mc:::send_notify("Sent: Planting plan", "To: bob@example.com"))
  expect_length(given(), 9)
})

test_that("default_from reads option then env then errors", {
  withr::local_options(mc.from = NULL)
  withr::local_envvar(MC_FROM = "")
  expect_error(mc:::default_from(), "No default email found")

  withr::local_envvar(MC_FROM = "env@example.com")
  expect_equal(mc:::default_from(), "env@example.com")

  withr::local_options(mc.from = "opt@example.com")
  expect_equal(mc:::default_from(), "opt@example.com")
})

test_that("mc_send attaches files to MIME message", {
  captured_msg <- NULL
  local_mocked_bindings(
    gm_send_message = function(msg, ...) {
      captured_msg <<- msg
      msg
    },
    .package = "gmailr"
  )

  tmp1 <- tempfile(fileext = ".csv")
  tmp2 <- tempfile(fileext = ".pdf")
  writeLines("a,b\n1,2", tmp1)
  writeBin(charToRaw("fake pdf"), tmp2)

  mc_send(
    html = "<p>hello</p>", to = "bob@example.com",
    subject = "Attachment test", from = "alice@example.com",
    attachments = c(tmp1, tmp2)
  )
  text <- as.character(captured_msg)
  expect_match(text, paste0("filename=\"?", basename(tmp1)))
  expect_match(text, paste0("filename=\"?", basename(tmp2)))
  expect_match(text, jsonlite::base64_enc(charToRaw("fake pdf")), fixed = TRUE)
  unlink(c(tmp1, tmp2))
})

test_that("mc_send errors on missing attachment file", {
  expect_error(
    mc_send(
      html = "<p>hi</p>", to = "bob@example.com",
      subject = "Test", from = "alice@example.com",
      attachments = "/nonexistent/file.pdf"
    ),
    "Attachment file.*not found"
  )
})

test_that("mc_send errors on mix of valid and missing attachments", {
  tmp <- tempfile(fileext = ".csv")
  writeLines("a,b", tmp)
  expect_error(
    mc_send(
      html = "<p>hi</p>", to = "bob@example.com",
      subject = "Test", from = "alice@example.com",
      attachments = c(tmp, "/nonexistent/file.pdf")
    ),
    "not found"
  )
  unlink(tmp)
})

test_that("mc_send works without attachments (NULL default)", {
  captured_msg <- NULL
  local_mocked_bindings(
    gm_send_message = function(msg, ...) {
      captured_msg <<- msg
      msg
    },
    .package = "gmailr"
  )
  mc_send(
    html = "<p>no attachments</p>", to = "bob@example.com",
    subject = "No attach", from = "alice@example.com"
  )
  expect_false(is.null(captured_msg))
})

test_that("mc_send applies labels via mc_thread_modify on send path", {
  modify_args <- NULL
  local_mocked_bindings(
    gm_send_message = function(msg, ...) list(threadId = "tid_99"),
    .package = "gmailr"
  )
  local_mocked_bindings(
    mc_thread_modify = function(thread_id, add = NULL, remove = NULL,
                                create_missing = FALSE) {
      modify_args <<- list(thread_id = thread_id, add = add, remove = remove,
                           create_missing = create_missing)
      invisible(NULL)
    },
    .package = "mc"
  )
  res <- mc_send(
    html = "<p>x</p>", to = "bob@example.com",
    subject = "labelled", from = "alice@example.com",
    labels = c("project-x", "urgent")
  )
  expect_equal(res, "tid_99")
  expect_equal(modify_args$thread_id, "tid_99")
  expect_equal(modify_args$add, c("project-x", "urgent"))
  expect_null(modify_args$remove)
})

test_that("mc_send warns when send succeeds but threadId missing and labels set", {
  local_mocked_bindings(
    gm_send_message = function(msg, ...) list(),
    .package = "gmailr"
  )
  local_mocked_bindings(
    mc_thread_modify = function(...) stop("should not be called"),
    .package = "mc"
  )
  expect_warning(
    mc_send(
      html = "<p>x</p>", to = "bob@example.com",
      subject = "no tid", from = "alice@example.com",
      labels = "project-x"
    ),
    "did not include a threadId"
  )
})

test_that("mc_send warns rather than errors when label apply fails", {
  local_mocked_bindings(
    gm_send_message = function(msg, ...) list(threadId = "tid_77"),
    .package = "gmailr"
  )
  local_mocked_bindings(
    mc_thread_modify = function(...) stop("unknown label X"),
    .package = "mc"
  )
  expect_warning(
    res <- mc_send(
      html = "<p>x</p>", to = "bob@example.com",
      subject = "x", from = "alice@example.com",
      labels = "X"
    ),
    "Labels not applied to thread tid_77.*unknown label X"
  )
  expect_equal(res, "tid_77")
})

test_that("mc_send labels arg validation rejects non-character", {
  expect_error(
    mc_send(
      html = "<p>x</p>", to = "bob@example.com",
      subject = "x", from = "alice@example.com",
      labels = 42
    ),
    "labels"
  )
})

test_that("caffeinate is not called when send_at is NULL", {
  # Stub caffeinate_send to record whether it was called
  called <- FALSE
  local_mocked_bindings(
    caffeinate_send = function(proc) {
      called <<- TRUE
    },
    .package = "mc"
  )
  # The send itself is mocked: without it, a machine with a sender and a Gmail
  # token would really send, and one without would stop before the code under
  # test (#47).
  local_mocked_bindings(
    gm_send_message = function(msg, ...) list(threadId = "tid_caf"),
    .package = "gmailr"
  )
  # Normal send (send_at = NULL) should never hit caffeinate_send
  suppressMessages(
    mc_send(html = "<p>test</p>", to = "test@test.com",
            subject = "test", from = "a@b.com", send_at = NULL)
  )
  expect_false(called)
})

test_that("mc_send default labels_create=TRUE passes create_missing=TRUE", {
  modify_args <- NULL
  local_mocked_bindings(
    gm_send_message = function(msg, ...) list(threadId = "tid_lc1"),
    .package = "gmailr"
  )
  local_mocked_bindings(
    mc_thread_modify = function(thread_id, add = NULL, remove = NULL,
                                create_missing = FALSE) {
      modify_args <<- list(create_missing = create_missing)
      invisible(NULL)
    },
    .package = "mc"
  )
  mc_send(
    html = "<p>x</p>", to = "bob@example.com",
    subject = "lc default", from = "alice@example.com",
    labels = "new-label"
  )
  expect_true(modify_args$create_missing)
})

test_that("mc_send labels_create=FALSE passes create_missing=FALSE", {
  modify_args <- NULL
  local_mocked_bindings(
    gm_send_message = function(msg, ...) list(threadId = "tid_lc2"),
    .package = "gmailr"
  )
  local_mocked_bindings(
    mc_thread_modify = function(thread_id, add = NULL, remove = NULL,
                                create_missing = FALSE) {
      modify_args <<- list(create_missing = create_missing)
      invisible(NULL)
    },
    .package = "mc"
  )
  mc_send(
    html = "<p>x</p>", to = "bob@example.com",
    subject = "lc strict", from = "alice@example.com",
    labels = "existing-label",
    labels_create = FALSE
  )
  expect_false(modify_args$create_missing)
})

test_that("mc_send rejects non-flag labels_create", {
  expect_error(
    mc_send(
      html = "<p>x</p>", to = "bob@example.com",
      subject = "x", from = "alice@example.com",
      labels = "x", labels_create = "yes"
    ),
    "labels_create"
  )
})

test_that("mc_send warns when send_at is non-NULL (lifecycle caveat)", {
  # Mock callr::r_bg + caffeinate so we don't actually fire a bg process
  local_mocked_bindings(
    r_bg = function(...) {
      list(get_pid = function() 1L, is_alive = function() TRUE)
    },
    .package = "callr"
  )
  local_mocked_bindings(
    caffeinate_send = function(proc) invisible(NULL),
    send_log = function(...) invisible(NULL),
    .package = "mc"
  )
  expect_warning(
    mc_send(
      html = "<p>x</p>", to = "test@test.com",
      subject = "scheduled", from = "test@test.com",
      send_at = 5, scheduler = "callr"
    ),
    "scheduled-send is unreliable"
  )
})

test_that("mc_send writes SCHEDULED log entry at submission time", {
  log_calls <- list()
  local_mocked_bindings(
    r_bg = function(...) {
      list(get_pid = function() 1L, is_alive = function() TRUE)
    },
    .package = "callr"
  )
  local_mocked_bindings(
    caffeinate_send = function(proc) invisible(NULL),
    send_log = function(subject, to, status, detail = "") {
      log_calls[[length(log_calls) + 1]] <<- list(
        subject = subject, to = to, status = status, detail = detail
      )
      invisible(NULL)
    },
    .package = "mc"
  )
  suppressWarnings(
    mc_send(
      html = "<p>x</p>", to = "test@test.com",
      subject = "scheduled subject", from = "test@test.com",
      send_at = 5, scheduler = "callr"
    )
  )
  # Exactly one SCHEDULED entry should land at submission, with target= detail
  scheduled <- Filter(function(c) identical(c$status, "SCHEDULED"), log_calls)
  expect_equal(length(scheduled), 1L)
  expect_equal(scheduled[[1]]$subject, "scheduled subject")
  expect_equal(scheduled[[1]]$to, "test@test.com")
  expect_match(scheduled[[1]]$detail, "^target=")
})

test_that("the scheduled time is shown in the process zone, whatever send_at carries", {
  log_detail <- NULL
  local_mocked_bindings(
    schedule_send = function(target_time, args, scheduler, account) list(),
    send_log = function(subject, to, status, detail = "") log_detail <<- detail,
    .package = "mc"
  )
  withr::local_timezone("Asia/Tokyo") # no DST, so JST whatever the tz data
  target <- as.POSIXct(format(Sys.time() + 3600, tz = "UTC"), tz = "UTC")
  msgs <- testthat::capture_messages(
    mc_send(html = "<p>x</p>", to = "t@t.com", subject = "s",
            from = "f@f.com", send_at = target, scheduler = "launchd")
  )
  expect_match(log_detail, "^target=.* JST scheduler=launchd$")
  expect_match(paste(msgs, collapse = ""), "Scheduled to send at .* JST")
  expect_equal(
    sub("^target=(.*) JST.*$", "\\1", log_detail),
    format(target, "%Y-%m-%d %H:%M:%S", tz = "Asia/Tokyo")
  )
})

test_that("mc_send rejects the removed draft and test arguments", {
  expect_error(
    mc_send(
      html = "<p>x</p>", to = "bob@example.com",
      subject = "x", from = "alice@example.com", draft = TRUE
    )
  )
  expect_error(
    mc_send(
      html = "<p>x</p>", to = "bob@example.com",
      subject = "x", from = "alice@example.com", test = TRUE
    )
  )
})

test_that("mc_send never calls gm_create_draft", {
  local_mocked_bindings(
    gm_send_message = function(msg, ...) list(threadId = "sent_tid"),
    gm_create_draft = function(msg) stop("mc_send must never draft"),
    .package = "gmailr"
  )
  expect_no_error(
    mc_send(
      html = "<p>x</p>", to = "bob@example.com",
      subject = "no draft", from = "alice@example.com"
    )
  )
})

test_that("a scheduled send carries attachments as absolute paths", {
  # The fired job runs elsewhere (a launchd job starts in /), so a relative
  # path that resolves at scheduling time must not reach it (#47 round 4).
  captured <- NULL
  local_mocked_bindings(
    schedule_send = function(target_time, args, scheduler, account) {
      captured <<- args
      list()
    },
    send_log = function(...) invisible(NULL),
    .package = "mc"
  )
  dir <- withr::local_tempdir()
  writeLines("x", file.path(dir, "report.txt"))
  withr::local_dir(dir)
  suppressMessages(
    mc_send(html = "<p>x</p>", to = "t@t.com", subject = "s",
            from = "f@f.com", attachments = "report.txt",
            send_at = 5, scheduler = "launchd")
  )
  expect_equal(captured$attachments,
               file.path(normalizePath(dir), "report.txt"))
})

test_that("a scheduled attachment keeps the name it was given through a symlink", {
  # gmailr names the attachment after the basename (#47 round 5)
  captured <- NULL
  local_mocked_bindings(
    schedule_send = function(target_time, args, scheduler, account) {
      captured <<- args
      list()
    },
    send_log = function(...) invisible(NULL),
    .package = "mc"
  )
  dir <- withr::local_tempdir()
  dir.create(file.path(dir, "build"))
  writeLines("x", file.path(dir, "build", "report_8f3a.pdf"))
  file.symlink(file.path(dir, "build", "report_8f3a.pdf"),
               file.path(dir, "report.pdf"))
  suppressMessages(
    mc_send(html = "<p>x</p>", to = "t@t.com", subject = "s",
            from = "f@f.com", attachments = file.path(dir, "report.pdf"),
            send_at = 5, scheduler = "launchd")
  )
  expect_equal(basename(captured$attachments), "report.pdf")
  expect_true(file.exists(captured$attachments))
})

test_that("send_log lines name their zone", {
  withr::local_envvar(HOME = withr::local_tempdir())
  withr::local_timezone("Asia/Tokyo")
  mc:::send_log("s", "t@t.com", "SENT")
  line <- readLines(file.path(Sys.getenv("HOME"), ".mc", "send_log.txt"))
  expect_match(line, "^[0-9-]+ [0-9:]+ JST [|] SENT [|]")
})
