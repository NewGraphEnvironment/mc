put <- function(id, offset = 600, ...) {
  dir <- file.path(Sys.getenv("HOME"), ".mc", "scheduled")
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  path <- file.path(dir, paste0(id, ".json"))
  args <- utils::modifyList(list(to = "bob@x.com", subject = "Site visit", from = "me@x.com",
                                 html = "<p>x</p>"), list(...))
  mc:::write_scheduled_args(args, Sys.time() + offset, path)
  path
}

# Records each call to the job system. `pid` is what launchd says of the job.
local_jobs <- function(sysname, pid = NULL, env = parent.frame()) {
  calls <- list()
  local_mocked_bindings(
    Sys.info = function() c(sysname = sysname),
    system2 = function(command, args, ...) {
      calls[[length(calls) + 1]] <<- c(command, args)
      if (!is.null(pid)) paste0("\t\"PID\" = ", pid, ";") else ""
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
  mc:::schedule_at(Sys.time() + 600, list(to = "bob@x.com", subject = "Site visit"))
  id <- mc_scheduled()$id
  calls <- local_jobs("Linux")
  suppressMessages(mc_unschedule(id))
  expect_equal(calls(), list(c("atrm", "42")))
  expect_length(list.files(file.path(Sys.getenv("HOME"), ".mc", "scheduled")), 0)
})

test_that("a send in progress is not cancelled, and one waiting for its time is", {
  withr::local_envvar(HOME = withr::local_tempdir())
  local_jobs("Darwin", pid = 123)
  path <- put("20261229090000-sending", -5)
  expect_error(mc_unschedule("20261229090000-sending"), "is being sent now")
  expect_true(file.exists(path))
  path <- put("20261229090000-waiting", 30)
  suppressMessages(mc_unschedule("20261229090000-waiting"))
  expect_false(file.exists(path))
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
