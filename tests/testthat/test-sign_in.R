# Every function that reaches Gmail signs in first, with the scope mc needs and
# as a named account: gmailr signs in by itself on a request with no login, and
# asks for the whole mailbox.

draft_file <- function(env = parent.frame()) {
  path <- withr::local_tempfile(fileext = ".md", .local_envir = env)
  writeLines(c("---", "to: bob@example.com", "subject: s", "---", "", "Hello"), path)
  path
}

# One call of each exported function that reaches Gmail
gmail_calls <- list(
  mc_send = function() {
    mc_send(html = "<p>x</p>", to = "bob@example.com", subject = "s", thread_id = "t1", labels = "New")
  },
  mc_draft = function() {
    mc_draft(html = "<p>x</p>", to = "bob@example.com", subject = "s", thread_id = "t1")
  },
  mc_md_send = function() mc_md_send(draft_file()),
  mc_md_draft = function() mc_md_draft(draft_file()),
  mc_thread_modify = function() {
    mc_thread_modify("t1", add = "Fresh", remove = "Old", create_missing = TRUE)
  },
  mc_label_ensure = function() mc_label_ensure("Fresh"),
  mc_message_find = function() mc_message_find("x"),
  mc_thread_find = function() mc_thread_find("x"),
  mc_thread_read = function() mc_thread_read("t1"),
  mc_thread_body_latest = function() mc_thread_body_latest("t1")
)

for (name in names(gmail_calls)) {
  test_that(paste0(name, "() signs in before its first request"), {
    state <- local_login(held = NULL)
    local_requests(state)
    # The label a call makes is not in the made-up list: what matters is before it
    try(suppressWarnings(suppressMessages(gmail_calls[[name]]())), silent = TRUE)
    expect_equal(state$calls[1], "sign in me@example.com gmail.modify")
    expect_match(state$calls[2], "^request ")
    # Once: the login is used again for the requests that follow
    expect_length(grep("^sign in", state$calls), 1)
  })
}

test_that("a call with a wrong argument, or nothing to do, signs in nowhere", {
  state <- local_login(held = NULL)
  expect_error(mc_send(html = "<p>x</p>", to = "", subject = "s"), "Empty address")
  expect_error(mc_thread_modify("t1"), "at least one")
  expect_error(mc_thread_find(1))
  mc_label_ensure(character())
  expect_length(state$calls, 0)
})

test_that("mc_auth() switches account, and the next request uses it", {
  state <- local_login("a@example.com", held = NULL)
  local_requests(state)
  mc_auth("a@example.com")
  mc_auth("b@example.com")
  suppressMessages(mc_thread_read("t1"))
  expect_equal(state$calls, c("sign in a@example.com gmail.modify",
                              "sign in b@example.com gmail.modify", "request thread"))
  expect_equal(state$login$email, "b@example.com")
})

test_that("mc_auth() signs in again even with a good login held", {
  state <- local_login()
  mc_auth()
  expect_equal(state$calls, "sign in me@example.com gmail.modify")
})

test_that("a held login is used only when it is mc's own", {
  after <- function(held) {
    state <- local_login(held = held)
    local_requests(state)
    mc_thread_read("t1")
    state$calls
  }
  again <- c("sign in me@example.com gmail.modify", "request thread")
  expect_equal(after(fake_login("me@example.com")), "request thread")
  expect_equal(after(fake_login("Me@Example.com")), "request thread")
  expect_equal(after(fake_login("me@example.com", "full")), again)
  expect_equal(after(fake_login("other@example.com")), again)
  both <- fake_login("me@example.com")
  both$params$scope <- c(both$params$scope, "https://mail.google.com/")
  expect_equal(after(both), again)
})

test_that("an account other than the one asked for stops, and nothing stays held", {
  state <- local_login(held = NULL, comes_back = "other@example.com")
  local_requests(state)
  expect_error(mc_auth("me@example.com"), "as me@example.com, and other@example.com")
  expect_null(state$login)
  expect_error(mc_thread_read("t1"), "other@example.com")
  expect_null(state$login)
  expect_length(grep("^request", state$calls), 0)

  state <- local_login(held = NULL, comes_back = NA_character_)
  err <- expect_error(mc_auth(), "could not be read")
  expect_match(conditionMessage(err), "GMAILR_EMAIL")
  expect_null(state$login)
})

test_that("a sign-in that fails says to run mc_auth(), never gm_auth()", {
  local_login(held = NULL)
  client <- "a client"
  local_mocked_bindings(
    gm_auth = function(...) stop("Can't get Google credentials.\nYou may need to call gm_auth() directly"),
    gm_oauth_client = function() client, .package = "gmailr"
  )
  err <- expect_error(mc_thread_read("t1"), "as me@example.com: Can't get Google credentials", fixed = TRUE)
  expect_match(conditionMessage(err), "Run mc_auth(\"me@example.com\") once", fixed = TRUE)
  expect_no_match(conditionMessage(err), "gm_auth", fixed = TRUE)
  client <- NULL
  expect_error(mc_auth(), "No OAuth client has been configured")
})

test_that("after a switch that failed, a request does not leave as the account before", {
  state <- local_login("a@example.com")
  local_requests(state)
  local_mocked_bindings(gm_auth = function(...) stop("no browser"), .package = "gmailr")
  expect_error(mc_auth("b@example.com"), "no browser")
  expect_error(mc_thread_read("t1"), "no browser")
  expect_length(state$calls, 0)
})

test_that("GMAILR_EMAIL names the account, and not the sender", {
  state <- local_login(held = NULL)
  local_requests(state)
  withr::local_envvar(GMAILR_EMAIL = "box@example.com")
  sent <- NULL
  local_mocked_bindings(gm_send_message = function(msg, ...) {
    sent <<- msg
    list(threadId = "t1")
  }, .package = "gmailr")
  suppressMessages(mc_send(html = "<p>x</p>", to = "bob@example.com", subject = "s", to_self = TRUE))
  expect_equal(state$calls, "sign in box@example.com gmail.modify")
  expect_equal(as.character(sent$header$From), "me@example.com")
  expect_equal(as.character(sent$header$To), "me@example.com")
})

test_that("an empty mc.from falls to MC_FROM, and with no account nothing is asked for", {
  state <- local_login(held = NULL)
  local_requests(state)
  withr::local_options(mc.from = "")
  withr::local_envvar(MC_FROM = "env@example.com")
  expect_equal(mc:::default_from(), "env@example.com")
  mc_thread_read("t1")
  expect_equal(state$calls[1], "sign in env@example.com gmail.modify")

  state <- local_login(held = NULL)
  withr::local_options(mc.from = NULL)
  withr::local_envvar(MC_FROM = NA)
  expect_error(mc_thread_read("t1"), "No default email found")
  expect_length(state$calls, 0)
})

test_that("a later change of the configured account is followed, unless one was chosen", {
  state <- local_login("a@example.com", held = NULL)
  local_requests(state)
  mc_thread_read("t1")
  withr::local_options(mc.from = "b@example.com")
  mc_thread_read("t1")
  mc_auth("c@example.com")
  withr::local_options(mc.from = "d@example.com")
  mc_thread_read("t1")
  expect_equal(grep("^sign in", state$calls, value = TRUE),
               paste("sign in", c("a@example.com", "b@example.com", "c@example.com"), "gmail.modify"))
})

test_that("mc_auth() with no account chooses none, whether or not it works", {
  state <- local_login("a@example.com", held = NULL)
  local_requests(state)
  mc_auth()
  withr::local_options(mc.from = "b@example.com")
  mc_thread_read("t1")
  expect_equal(state$login$email, "b@example.com")
  mc_auth("c@example.com")
  mc_auth()
  expect_equal(state$login$email, "b@example.com")

  # What the message says to do after a sign-in that failed works
  state <- local_login("alias@example.com", held = NULL, comes_back = "box@example.com")
  local_requests(state)
  expect_error(mc_auth(), "set GMAILR_EMAIL to the account itself, then run mc_auth()", fixed = TRUE)
  withr::local_envvar(GMAILR_EMAIL = "box@example.com")
  mc_auth()
  mc_thread_read("t1")
  expect_equal(state$calls[length(state$calls)], "request thread")
})

test_that("an empty account is refused, and the one chosen before is kept", {
  state <- local_login(held = NULL)
  mc_auth("a@example.com")
  expect_error(mc_auth(""), "must not be empty")
  expect_error(mc_auth(" "), "must not be empty")
  expect_equal(mc:::wanted_account(), "a@example.com")
})

test_that("an account is asked for as its cached login spells it", {
  state <- local_login("Me@Example.com", held = NULL)
  local_requests(state)
  cache <- withr::local_tempdir()
  withr::local_options(gargle_oauth_cache = cache)
  file.create(file.path(cache, c("aa11_me@example.com", "bb22_some_me@example.com", "notes.txt")))
  mc_thread_read("t1")
  mc_thread_read("t1")
  expect_equal(state$calls, c("sign in me@example.com gmail.modify", "request thread", "request thread"))
  # An exact match wins, and an account with no login is asked for as given
  file.create(file.path(cache, "cc33_Me@Example.com"))
  expect_equal(mc:::cached_spelling("Me@Example.com"), "Me@Example.com")
  expect_equal(mc:::cached_spelling("New@Example.com"), "New@Example.com")
  withr::local_options(gargle_oauth_cache = FALSE)
  expect_equal(mc:::cached_spelling("Me@Example.com"), "Me@Example.com")
})

test_that("a sender with a name signs in as its address", {
  state <- local_login("Me Myself <me@example.com>", held = NULL)
  local_requests(state)
  mc_thread_read("t1")
  expect_equal(state$calls[1], "sign in me@example.com gmail.modify")
  expect_equal(mc:::default_from(), "Me Myself <me@example.com>")
})

# ---- scheduled sends -------------------------------------------------------

# Schedules a send under `scheduler` with the job system replaced, and returns
# the job as a function: what runs at the time, in this process.
schedule_one <- function(scheduler, env = parent.frame()) {
  testthat::local_mocked_bindings(
    Sys.which = function(names) stats::setNames(paste0("/usr/bin/", names), names),
    system2 = function(...) "job 1 at now",
    .package = "base", .env = env
  )
  child <- NULL
  testthat::local_mocked_bindings(
    r_bg = function(func, args, ...) child <<- list(func = func, args = args),
    .package = "callr", .env = env
  )
  testthat::local_mocked_bindings(
    launchd_plist = function(...) "<plist/>", launchd_has = function(...) TRUE,
    caffeinate_send = function(...) NULL, send_notify = function(...) NULL,
    .package = "mc", .env = env
  )
  handle <- suppressWarnings(suppressMessages(mc_send(
    html = "<p>x</p>", to = "bob@example.com", subject = "s", from = "me@example.com",
    send_at = Sys.time() + 0.2, scheduler = scheduler
  )))
  if (scheduler == "callr") {
    function() do.call(child$func, child$args)
  } else {
    structure(function() mc:::run_scheduled_send(handle$args_path), path = handle$args_path)
  }
}

# Another process: no login, no account chosen, and its own default
new_process <- function(env = parent.frame(), ...) {
  state <- local_login("default@example.com", held = NULL, env = env, ...)
  local_requests(state, env = env)
  state
}

for (scheduler in c("launchd", "at", "callr")) {
  test_that(paste("a send scheduled with", scheduler, "signs in as the account it carries"), {
    skip_if_not_installed("callr")
    withr::local_envvar(HOME = withr::local_tempdir())
    state <- local_login(held = NULL)
    mc_auth("chosen@example.com")
    # Scheduling asks Gmail nothing, so it signs in nowhere, even with none held
    state$calls <- character()
    state$login <- NULL
    job <- schedule_one(scheduler)
    expect_length(state$calls, 0)

    state <- new_process()
    suppressMessages(job())
    expect_equal(state$calls, c("sign in chosen@example.com gmail.modify", "request send"))
  })
}

test_that("with none chosen a scheduled send carries the default account", {
  withr::local_envvar(HOME = withr::local_tempdir(), GMAILR_EMAIL = "box@example.com")
  local_login(held = NULL)
  job <- schedule_one("at")
  expect_equal(jsonlite::read_json(attr(job, "path"))$.account, "box@example.com")
})

test_that("a send with no account to sign in as stops while scheduling", {
  withr::local_envvar(HOME = withr::local_tempdir())
  state <- local_login(held = NULL)
  withr::local_options(mc.from = NULL)
  for (scheduler in c("launchd", "at")) {
    expect_error(schedule_one(scheduler), "No default email found")
  }
  expect_length(state$calls, 0)
  expect_length(list.files(Sys.getenv("HOME"), "json$|plist$", recursive = TRUE, all.files = TRUE), 0)
})

test_that("a scheduled send whose sign-in fails is logged as FAILED", {
  withr::local_envvar(HOME = withr::local_tempdir())
  local_login()
  job <- schedule_one("at")
  state <- new_process(comes_back = "other@example.com")
  expect_error(suppressMessages(job()), "other@example.com")
  expect_length(grep("^request", state$calls), 0)
  log <- readLines(file.path(Sys.getenv("HOME"), ".mc", "send_log.txt"))
  expect_match(log[length(log)], "FAILED.*other@example.com")
  expect_equal(mc_scheduled()$status, "failed")
})

test_that("a waiting file that names no account signs in as the default one", {
  withr::local_envvar(HOME = withr::local_tempdir())
  local_login()
  job <- schedule_one("at")
  path <- attr(job, "path")
  args <- jsonlite::read_json(path, simplifyVector = TRUE)
  args$.account <- NULL
  jsonlite::write_json(args, path, auto_unbox = TRUE, digits = NA, null = "null")
  state <- new_process()
  suppressMessages(job())
  expect_equal(state$calls, c("sign in default@example.com gmail.modify", "request send"))
})

# ---- nothing new reaches Gmail unseen --------------------------------------

# gmailr functions that ask Gmail nothing. Any other one counts as a request,
# so a new one has to be put here or tested above.
no_request <- c("gm_mime", "gm_to", "gm_from", "gm_cc", "gm_bcc", "gm_subject",
                "gm_html_body", "gm_attach_file", "gm_attach_part", "gm_id",
                "gm_auth", "gm_deauth", "gm_has_token", "gm_oauth_client",
                "gm_default_oauth_client")
# Where gm_token() reads the login held, and is not part of a request
reads_login <- c("sign_in", "login_held")

# What a function's code uses: gmailr's functions, by `gmailr::` or by a bare
# name mc imports, and mc's own, by name or as a string given to do.call()
code_uses <- function(fun, own, imported) {
  gmail <- mine <- character()
  walk <- function(x) {
    if (is.symbol(x)) {
      nm <- as.character(x)
      if (nm %in% own) mine <<- c(mine, nm)
      if (nm %in% imported) gmail <<- c(gmail, nm)
    } else if (is.call(x)) {
      head <- x[[1]]
      if (is.symbol(head) && as.character(head) %in% c("::", ":::")) {
        if (as.character(x[[2]]) == "gmailr") gmail <<- c(gmail, as.character(x[[3]]))
        if (as.character(x[[2]]) == "mc") mine <<- c(mine, as.character(x[[3]]))
        return(invisible())
      }
      if (identical(head, quote(do.call)) && is.character(x[[2]])) mine <<- c(mine, x[[2]])
      for (part in as.list(x)) if (!missing(part)) walk(part)
    } else if (is.pairlist(x) || is.expression(x) || is.list(x)) {
      for (part in as.list(x)) if (!missing(part)) walk(part)
    }
  }
  walk(body(fun))
  walk(formals(fun))
  list(gmail = unique(gmail), mine = intersect(unique(mine), own))
}

# The functions of `funs` that make a request, and those that reach one
gmail_reach <- function(funs, imported) {
  uses <- lapply(funs, code_uses, own = names(funs), imported = imported)
  makes <- vapply(names(uses), function(nm) {
    quiet <- if (nm %in% reads_login) c(no_request, "gm_token") else no_request
    length(setdiff(uses[[nm]]$gmail, quiet)) > 0
  }, NA)
  makes <- reach <- names(uses)[makes]
  repeat {
    more <- names(uses)[vapply(uses, function(u) any(u$mine %in% reach), NA)]
    if (!length(setdiff(more, reach))) break
    reach <- union(reach, more)
  }
  list(makes = makes, reach = reach)
}

test_that("every exported function that reaches Gmail is tested above", {
  ns <- asNamespace("mc")
  funs <- Filter(is.function, mget(ls(ns, all.names = TRUE), envir = ns))
  imports <- getNamespaceImports(ns)
  imported <- unlist(imports[names(imports) == "gmailr"], use.names = FALSE)
  found <- gmail_reach(funs, imported)
  expect_length(found$makes, 11)
  expect_setequal(intersect(found$reach, getNamespaceExports(ns)), names(gmail_calls))
})

test_that("the walk sees a request however it is written", {
  funs <- list(
    direct = function() gmailr::gm_thread("t"),
    inside = function() gmailr:::gm_thread("t"),
    bare = function() gm_labels(),
    passed = function() lapply("t", gmailr::gm_message),
    default = function(x = gmailr::gm_profile()) x,
    nested = function() function() gmailr::gm_thread("t"),
    token = function() httr::GET("u", gmailr::gm_token()),
    quiet = function() gmailr::gm_mime(),
    calls = function() direct(),
    by_name = function() do.call("direct", list()),
    by_symbol = function() do.call(direct, list()),
    second_hand = function() calls(),
    neither = function(x, ...) x[, 1]
  )
  found <- gmail_reach(funs, imported = "gm_labels")
  expect_setequal(found$makes, c("direct", "inside", "bare", "passed", "default", "nested", "token"))
  expect_setequal(found$reach, setdiff(names(funs), c("quiet", "neither")))
})
