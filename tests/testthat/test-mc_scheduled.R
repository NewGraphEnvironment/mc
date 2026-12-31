local_login()

put <- function(id, offset = 600, ..., state = "json") {
  dir <- file.path(Sys.getenv("HOME"), ".mc", "scheduled")
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  path <- file.path(dir, paste0(id, ".", state))
  args <- utils::modifyList(list(to = "bob@x.com", subject = "Site visit", from = "me@x.com",
                                 html = "<p>x</p>"), list(...))
  mc:::write_scheduled_args(args, Sys.time() + offset, path, "me@example.com")
  path
}

# Records each call to the job system
local_jobs <- function(sysname, env = parent.frame()) {
  calls <- list()
  local_mocked_bindings(
    Sys.info = function() c(sysname = sysname),
    system2 = function(command, args, ...) {
      calls[[length(calls) + 1]] <<- c(command, args)
      ""
    },
    .package = "base", .env = env
  )
  function() calls
}

test_that("mc_scheduled() is an empty table when nothing is waiting", {
  withr::local_envvar(HOME = withr::local_tempdir())
  out <- mc_scheduled()
  expect_named(out, c("id", "send_at", "to", "subject", "status"))
  expect_equal(nrow(out), 0)
  # It reads, so it makes no folder
  expect_false(dir.exists(file.path(Sys.getenv("HOME"), ".mc")))
})

test_that("mc_scheduled() lists each send, soonest first, and says what became of it", {
  withr::local_envvar(HOME = withr::local_tempdir())
  put("20261229090003-later", 3600, to = c("a@x.com", "b@x.com"))
  put("20261229090002-soon", 60, to_self = TRUE)
  put("20261229090001-past", -3600)
  put("20261229090000-grace", -60)
  writeLines("{", put("20261229090004-broken"))
  out <- mc_scheduled()
  expect_equal(sub(".*-", "", out$id), c("past", "grace", "soon", "later", "broken"))
  expect_equal(out$status, c("overdue", "waiting", "waiting", "waiting", "unreadable"))
  expect_equal(out$to, c("bob@x.com", "bob@x.com", "me@x.com", "a@x.com, b@x.com", NA))
  expect_s3_class(out$send_at, "POSIXct")
  expect_lt(abs(as.numeric(out$send_at[4]) - as.numeric(Sys.time() + 3600)), 5)
})

test_that("mc_scheduled() says at once that a send failed, was skipped or is going", {
  withr::local_envvar(HOME = withr::local_tempdir())
  put("20261229090000-a", -9000, state = "sending")
  put("20261229090000-b", -5, state = "sending")
  put("20261229090000-c", -4, state = "failed")
  put("20261229090000-d", -3, state = "skipped")
  expect_equal(mc_scheduled()$status, c("unfinished", "sending", "failed", "skipped"))
  local_jobs("Linux")
  for (id in c("a", "c", "d")) suppressMessages(mc_unschedule(paste0("20261229090000-", id)))
  expect_equal(mc_scheduled()$id, "20261229090000-b")
  expect_match(readLines(file.path(Sys.getenv("HOME"), ".mc", "send_log.txt"))[2], "was failed")
})

test_that("mc_unschedule() removes the send and its launchd job", {
  withr::local_envvar(HOME = withr::local_tempdir())
  id <- "20261229090000-abcd1234"
  path <- put(id)
  plist <- mc:::scheduled_plist(id)
  dir.create(dirname(plist), recursive = TRUE)
  writeLines("x", plist)
  calls <- local_jobs("Darwin")
  expect_message(mc_unschedule(id), "Cancelled: Site visit")
  expect_true(any(vapply(calls(), identical, NA, c("launchctl", "remove", mc:::scheduled_label(id)))))
  expect_false(file.exists(path))
  expect_false(file.exists(plist))
  expect_equal(nrow(mc_scheduled()), 0)
  expect_match(readLines(file.path(Sys.getenv("HOME"), ".mc", "send_log.txt")),
               "CANCELLED | To: bob@x.com | Subject: Site visit", fixed = TRUE)
})

test_that("mc_unschedule() removes an at job by its number", {
  withr::local_envvar(HOME = withr::local_tempdir())
  local_mocked_bindings(
    Sys.which = function(names) stats::setNames(paste0("/usr/bin/", names), names),
    system2 = function(...) "job 42 at Sat May 10 14:30:00 2026",
    .package = "base"
  )
  mc:::schedule_at(Sys.time() + 600, list(to = "bob@x.com", subject = "Site visit"),
                   "me@example.com")
  id <- mc_scheduled()$id
  calls <- local_jobs("Linux")
  suppressMessages(mc_unschedule(id))
  expect_equal(calls(), list(c("atrm", "42")))
  expect_length(list.files(file.path(Sys.getenv("HOME"), ".mc", "scheduled")), 0)
})

test_that("an at job on a Mac is removed by its number too", {
  withr::local_envvar(HOME = withr::local_tempdir())
  writeLines("7", sub("json$", "at", put("20261229090000-abcd1234")))
  calls <- local_jobs("Darwin")
  suppressMessages(mc_unschedule("20261229090000-abcd1234"))
  expect_equal(calls(), list(c("atrm", "7")))
  expect_length(list.files(file.path(Sys.getenv("HOME"), ".mc", "scheduled")), 0)
})

test_that("a send is cancelled when its job cannot be removed, and that is said", {
  withr::local_envvar(HOME = withr::local_tempdir())
  id <- "20261229090000-abcd1234"
  refuse <- list(
    function(...) stop("no such command"),
    function(...) structure("Cannot find jobid 7", status = 1L)
  )
  for (system2_stub in refuse) {
    writeLines("7", sub("json$", "at", put(id)))
    local_mocked_bindings(system2 = system2_stub, .package = "base")
    expect_warning(suppressMessages(mc_unschedule(id)), "no such command|status 1 Cannot find jobid 7")
    expect_length(list.files(file.path(Sys.getenv("HOME"), ".mc", "scheduled")), 0)
  }
  # A send that failed has no job left to remove
  put(id, -5, state = "failed")
  writeLines("7", file.path(Sys.getenv("HOME"), ".mc", "scheduled", paste0(id, ".at")))
  expect_no_warning(suppressMessages(mc_unschedule(id)))
  expect_length(readLines(file.path(Sys.getenv("HOME"), ".mc", "send_log.txt")), 3)
})

test_that("a send that stopped halfway is cleared, not called cancelled", {
  withr::local_envvar(HOME = withr::local_tempdir())
  local_jobs("Linux")
  put("20261229090000-half", -9000, state = "sending")
  expect_message(mc_unschedule("20261229090000-half"), "Cleared: .* It may have gone")
  expect_match(readLines(file.path(Sys.getenv("HOME"), ".mc", "send_log.txt")), "was unfinished, and may have gone")
})

test_that("a damaged file of any state can be cleared", {
  withr::local_envvar(HOME = withr::local_tempdir())
  local_jobs("Linux")
  for (state in c("json", "sending", "failed", "skipped")) {
    writeLines("{", put("20261229090000-broken", -5, state = state))
    expect_equal(mc_scheduled()$status, "unreadable")
    suppressMessages(mc_unschedule("20261229090000-broken"))
    expect_equal(nrow(mc_scheduled()), 0)
  }
})

test_that("a file renamed while the list is read is found under its new name", {
  withr::local_envvar(HOME = withr::local_tempdir())
  path <- put("20261229090000-starts", -1)
  read <- mc:::read_scheduled_args
  local_mocked_bindings(read_scheduled_args = function(p) {
    if (file.exists(path)) file.rename(path, sub("json$", "sending", path))
    read(p)
  }, .package = "mc")
  expect_no_warning(status <- mc_scheduled()$status)
  expect_equal(status, "sending")
  # And a cancel cut short leaves nothing for good
  writeLines("{}", sub("json$", "cancelled", path))
  mc_scheduled()
  expect_equal(list.files(dirname(path)), "20261229090000-starts.sending")
})

test_that("a send in progress is not cancelled", {
  withr::local_envvar(HOME = withr::local_tempdir())
  local_jobs("Darwin")
  path <- put("20261229090000-sending", -5, state = "sending")
  expect_error(mc_unschedule("20261229090000-sending"), "is being sent now")
  expect_true(file.exists(path))

  # It starts between the reading of the list and the cancelling
  path <- put("20261229090000-starts", 1)
  move <- mc:::move_scheduled
  local_mocked_bindings(move_scheduled = function(p, state) {
    file.rename(path, sub("json$", "sending", path))
    move(p, state)
  }, .package = "mc")
  expect_error(mc_unschedule("20261229090000-starts"), "its job had it first. ~/.mc/send_log.txt")
  expect_true(file.exists(sub("json$", "sending", path)))
})

test_that("a job that is waiting for its time sends nothing once cancelled", {
  withr::local_envvar(HOME = withr::local_tempdir())
  id <- "20261229090000-abcd1234"
  path <- put(id, 30)
  local_mocked_bindings(
    gm_send_message = function(...) stop("must not send"), .package = "gmailr"
  )
  # The job system does not stop the job; it is cancelled during the wait
  local_mocked_bindings(
    Sys.sleep = function(time) suppressMessages(mc_unschedule(id)),
    Sys.info = function() c(sysname = "Linux"),
    .package = "base"
  )
  expect_no_error(mc:::run_scheduled_send(path))
  log <- readLines(file.path(Sys.getenv("HOME"), ".mc", "send_log.txt"))
  expect_length(log, 1)
  expect_match(log, "CANCELLED")
  expect_length(list.files(dirname(path)), 0)
})

test_that("mc_unschedule() takes only an id that mc_scheduled() lists", {
  withr::local_envvar(HOME = withr::local_tempdir())
  put("20261229090000-abcd1234")
  writeLines("{}", file.path(Sys.getenv("HOME"), ".mc", "other.json"))
  expect_error(mc_unschedule("no-such"), "No scheduled send")
  expect_error(mc_unschedule("../other"), "No scheduled send")
  expect_error(mc_unschedule(123), "`id` must be")
  expect_equal(nrow(mc_scheduled()), 1)
})
