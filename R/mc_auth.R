#' Authenticate with Gmail
#'
#' Signs in to Gmail as `email`, asking for the `gmail.modify` scope: read,
#' draft, send and label mail, and move it to the bin, but not delete a message
#' or a conversation for good. Run it once per machine, and complete the
#' browser flow. After that every mc function signs in by itself, with the
#' login gargle has cached.
#'
#' `mc_auth()` always signs in, so it also switches account within a session,
#' and is what to run when a login can no longer be renewed. The functions that
#' reach Gmail then stay with the account you passed, for the session.
#' `mc_auth()` with no account goes back to the configured one.
#'
#' Call it before calling gmailr directly in the same session. gmailr signs in
#' by itself otherwise, and asks for full access to the mailbox.
#'
#' @param email Email address to authenticate as. Default uses the
#'   `GMAILR_EMAIL` environment variable, then `getOption("mc.from")`, then the
#'   `MC_FROM` environment variable. Errors if none is set. `GMAILR_EMAIL`
#'   chooses the account only: the From line of a message is `mc.from`, then
#'   `MC_FROM`.
#'
#' @return Invisible `NULL`. Called for side effect of authenticating. Errors,
#'   with no login held, when the account that signed in is not `email`.
#'
#' @seealso [mc_auth_check()] to check that an unattended send will find its
#'   login.
#'
#' @examples
#' \dontrun{
#' mc_auth()
#'
#' # Set globally in .Rprofile to avoid passing email every time:
#' options(mc.from = "you@example.com")
#' }
#'
#' @importFrom chk chk_string
#' @importFrom gmailr gm_auth gm_deauth gm_has_token gm_token
#' @export
mc_auth <- function(email = default_account()) {
  chk::chk_string(email)
  if (!nzchar(trimws(email))) stop("`email` must not be empty.", call. = FALSE)
  # Only an account that was passed is chosen; without one the configured
  # account is followed. Kept before signing in: if that fails, the next
  # request asks for this account again, and does not leave as the one before.
  auth$account <- if (!missing(email)) email
  sign_in(email)
  invisible(NULL)
}


#' The account mc was told to use, kept for the session
#' @noRd
auth <- new.env(parent = emptyenv())


#' The scopes of a login mc asks for
#'
#' gargle adds the second to every request, to read which account signed in.
#' @noRd
login_scopes <- function() {
  paste0("https://www.googleapis.com/auth/", c("gmail.modify", "userinfo.email"))
}


#' Sign in as `account`, or stop
#'
#' `email` is only a hint to Google's page: the login is for whichever account
#' was picked there, so the one that came back is compared. gmailr's own error
#' says to call `gm_auth()`, which asks for full access, so it is replaced.
#' @noRd
sign_in <- function(account) {
  tryCatch(
    gmailr::gm_auth(email = cached_spelling(account), scopes = "gmail.modify"),
    error = function(e) {
      stop(
        "Could not sign in to Gmail as ", account, ": ",
        if (is.null(gmailr::gm_oauth_client())) {
          "No OAuth client has been configured. Set GMAILR_OAUTH_CLIENT to the path of the client JSON."
        } else {
          strsplit(conditionMessage(e), "\n")[[1]][1]
        },
        "\nRun mc_auth(\"", account, "\") once on this machine from an ",
        "interactive session.",
        call. = FALSE
      )
    }
  )
  got <- scalar_chr(gmailr::gm_token()$auth_token$email)
  if (!same_account(got, account)) {
    gmailr::gm_deauth()
    stop(
      "Asked to sign in as ", account, ", and ",
      if (is.na(got)) "an account that could not be read" else got,
      " signed in. Nothing was done. Run mc_auth(\"", account, "\") and pick ",
      "that account in the browser. If it is only an address you send from, ",
      "set GMAILR_EMAIL to the account itself, then run mc_auth().",
      call. = FALSE
    )
  }
}


#' Make sure the login held is mc's own, before a request
#'
#' Every function that reaches Gmail calls this first. gmailr signs in by itself
#' on a request with no login, and asks for full access to the mailbox.
#' @noRd
auth_ensure <- function() {
  account <- wanted_account()
  if (!login_held(account)) sign_in(account)
  invisible(NULL)
}


#' Is a login with mc's scopes held for `account`?
#'
#' `gm_has_token()` comes first: with none held, `gm_token()` signs in.
#' @noRd
login_held <- function(account) {
  if (!gmailr::gm_has_token()) return(FALSE)
  login <- gmailr::gm_token()$auth_token
  setequal(login$params$scope, login_scopes()) && same_account(login$email, account)
}


#' An account as its cached login spells it, else as given
#'
#' gargle finds a cached login by the exact address, in the spelling Google
#' gave, so `Me@example.com` in a setting would not find `me@example.com`.
#' @noRd
cached_spelling <- function(account, dir = NULL) {
  # Caching may be off
  if (is.null(dir)) dir <- tryCatch(auth_cache_dir(), error = function(e) "")
  cached <- sub("^[0-9a-f]+_", "", list.files(dir, pattern = "^[0-9a-f]+_"))
  same <- cached[tolower(cached) == tolower(account)]
  if (account %in% same || !length(same)) account else same[1]
}


#' Are these two the same address, ignoring case?
#' @noRd
same_account <- function(x, y) {
  isTRUE(tolower(scalar_chr(x)) == tolower(scalar_chr(y)))
}


#' The account the next request uses: the one chosen, else the default
#' @noRd
wanted_account <- function() auth$account %||% default_account()


#' Get the default account to sign in as
#'
#' `GMAILR_EMAIL`, which gmailr reads too, else the address of the default
#' sender, which may be written `Name <address>`.
#' @return Character string.
#' @noRd
default_account <- function() {
  account <- Sys.getenv("GMAILR_EMAIL", unset = "")
  if (nzchar(account)) return(account)
  sub("^.*<([^<>]+)>\\s*$", "\\1", default_from())
}


#' Get the default sender address
#'
#' Checks `getOption("mc.from")`, then `MC_FROM` env var.
#' Errors if neither is set.
#' @return Character string.
#' @noRd
default_from <- function() {
  from <- getOption("mc.from")
  if (!is.null(from) && !identical(from, "")) return(from)
  env <- Sys.getenv("MC_FROM", unset = "")
  if (nzchar(env)) return(env)
  stop(
    "No default email found. Set options(mc.from = \"you@example.com\") ",
    "in .Rprofile or set the MC_FROM environment variable.",
    call. = FALSE
  )
}
