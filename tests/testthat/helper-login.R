# A made-up account and a sign-in that works, for tests that replace a request:
# setup.R refuses both, and clears the account. Nothing reaches Gmail or a real
# login.
#
# `held` is the login the session starts with: `NULL` for none. Returns an
# environment: `calls`, what was asked for, in order (tests add their own
# requests with `note()`), and `login`, the login held now.
local_login <- function(account = "me@example.com", held = fake_login(account),
                        comes_back = NULL, env = parent.frame()) {
  state <- new.env()
  state$calls <- character()
  state$login <- held
  state$note <- function(what) state$calls <- c(state$calls, what)
  withr::local_options(mc.from = account, .local_envir = env)
  chosen <- getFromNamespace("auth", "mc")
  chosen$account <- NULL
  withr::defer(chosen$account <- NULL, envir = env)
  testthat::local_mocked_bindings(
    gm_auth = function(email, scopes = "full", ...) {
      state$note(paste("sign in", email, scopes))
      # Google gives the address in its own spelling, whatever was asked for
      state$login <- fake_login(comes_back %||% tolower(email), scopes)
      invisible()
    },
    gm_has_token = function() !is.null(state$login),
    # gmailr's own gm_token() signs in when no login is held
    gm_token = function() {
      if (is.null(state$login)) gmailr::gm_auth(email = "gmailr's own choice")
      list(auth_token = state$login)
    },
    gm_deauth = function() state$login <- NULL,
    gm_oauth_client = function() "a made-up client",
    .package = "gmailr", .env = env
  )
  state
}

fake_login <- function(email, scopes = "gmail.modify") {
  full <- c(gmail.modify = "https://www.googleapis.com/auth/gmail.modify",
            full = "https://mail.google.com/")
  # gargle sorts the scopes and adds its own to read the account
  list(email = email, params = list(
    scope = sort(c(full[[scopes]], "https://www.googleapis.com/auth/userinfo.email"))
  ))
}

# Replaces every request mc makes with one that notes itself in `state`
local_requests <- function(state, env = parent.frame()) {
  note <- function(what, value) {
    force(what)
    function(...) {
      state$note(paste("request", what))
      value
    }
  }
  message <- list(
    id = "m1", threadId = "t1", labelIds = list("INBOX"),
    payload = list(mimeType = "text/plain", headers = list(
      list(name = "From", value = "bob@example.com"),
      list(name = "Subject", value = "Re: s"),
      list(name = "Message-ID", value = "<p1@x>")
    ), body = list(data = jsonlite::base64url_enc(charToRaw("Hello"))))
  )
  testthat::local_mocked_bindings(
    gm_send_message = note("send", list(id = "m2", threadId = "t1")),
    gm_create_draft = note("draft", list(id = "d1", message = list(id = "m2", threadId = "t1"))),
    gm_thread = note("thread", list(messages = list(message))),
    gm_messages = note("messages", "found"),
    gm_id = function(...) "m1",
    gm_message = note("message", message),
    gm_labels = note("labels", list(labels = list(
      list(id = "L1", name = "Old", type = "user"), list(id = "L2", name = "New", type = "user")
    ))),
    gm_create_label = note("create label", list(id = "L3")),
    .package = "gmailr", .env = env
  )
  testthat::local_mocked_bindings(
    POST = note("POST", "response"),
    PUT = note("PUT", "response"),
    status_code = function(...) 200L,
    stop_for_status = function(...) NULL,
    content = function(...) list(id = "d1", message = list(id = "m2", threadId = "t1")),
    .package = "httr", .env = env
  )
}
