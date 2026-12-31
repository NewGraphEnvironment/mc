#' Check that a cached Gmail token will be found without a browser
#'
#' Run before anything that sends without a person at the keyboard (`Rscript`,
#' cron, CI). gargle finds a cached token by its account, by the scopes it was
#' granted, and by the name of the OAuth client it was minted under, which it
#' computes afresh in every session. When one differs, non-interactive auth
#' fails with gargle's generic "Can't get Google credentials", even though the
#' token is still valid. `mc_auth_check()` compares them and says which one
#' differs and how to fix it.
#'
#' @param email Email address whose cached token to check. Default uses
#'   the account a send signs in as: the one given to [mc_auth()] in this
#'   session, then the `GMAILR_EMAIL` environment variable, then
#'   `getOption("mc.from")`, then the `MC_FROM` environment variable.
#' @param cache Path to gargle's token cache. Default `NULL` uses the
#'   `gargle_oauth_cache` option, else gargle's default cache directory.
#'
#' @return `TRUE`, invisibly, when a cached token for `email` has both the
#'   scopes mc asks for and the name of the session's OAuth client. Errors
#'   otherwise.
#'
#' @details
#' The check is necessary, not sufficient. It reads what is on disk and does not
#' ask Google, so it does not see that a login was withdrawn. gargle's cache key
#' also covers the client's secret and redirect addresses, which the check does
#' not compare: after replacing the client's JSON, run [mc_auth()] again.
#' Tokens for the same email minted by other Google
#' packages, under other OAuth clients, are ignored.
#'
#' The check is for the account named by `email`. A scheduled send signs in as
#' the account in use when it was scheduled: the one given to [mc_auth()] in
#' that session, else the same default as here.
#'
#' The check reads the context of the R process it runs in: its OAuth client,
#' its cache option and the rlang it has loaded. Run it the way the send will
#' run: from a fresh process started in your home directory
#' (`cd ~ && Rscript -e 'mc::mc_auth_check()'`), because a launchd job starts
#' in `/` and reads `~/.Renviron` and `~/.Rprofile`, never a project's. Keep
#' `GMAILR_OAUTH_CLIENT`, `GMAILR_EMAIL` and `MC_FROM` in `~/.Renviron`: a
#' launchd job does not see variables exported from a shell profile.
#'
#' @section Troubleshooting:
#' **Upgrading rlang invalidates the gargle token cache.** gargle names the
#' OAuth client `<project_id>_<hash>`, where the hash comes from
#' `rlang::hash()`, and that function's output changed in rlang 1.3.0. A token
#' minted under the older rlang carries the old name, so a session running the
#' newer rlang does not find it. An interactive session hides this, because it
#' opens the browser and signs in anew.
#'
#' To fix it:
#'
#' 1. Start a fresh R session, so the rlang loaded is the one installed.
#'    Re-authenticating from a session started before the upgrade writes the
#'    token under the old name again.
#' 2. Move the stale token file this function names out of the cache.
#' 3. Run [mc_auth()] and complete the browser flow.
#' 4. Run `mc_auth_check()` again from a non-interactive session, e.g.
#'    `Rscript -e 'mc::mc_auth_check()'`.
#'
#' @seealso [mc_auth()] to authenticate.
#'
#' @examples
#' \dontrun{
#' # Before a scheduled or cron-driven send
#' mc_auth_check()
#'
#' mc_auth_check("you@example.com")
#' }
#'
#' @importFrom chk chk_string chk_null_or vld_string
#' @export
mc_auth_check <- function(email = wanted_account(), cache = NULL) {
  chk::chk_string(email)
  chk::chk_null_or(cache, vld = chk::vld_string)

  dir <- auth_cache_dir(cache)
  if (!dir.exists(dir)) {
    stop(
      "No token cache at ", dir, ". Run mc_auth() from an interactive ",
      "session to create one.",
      call. = FALSE
    )
  }

  client <- auth_client()
  expected <- client$name

  # gargle names cache files <hash>_<email>, the hash in hex, and matches the
  # whole email: a suffix test would take sales_al@ for al@.
  email <- cached_spelling(email, dir)
  files <- list.files(dir, pattern = "^[0-9a-f]+_")
  files <- files[sub("^[0-9a-f]+_", "", files) == email]

  # The cache is shared with other Google packages, so keep only tokens minted
  # for this OAuth client (same id). A stale token has the same id and a
  # different name.
  toks <- lapply(files, function(f) {
    tryCatch(readRDS(file.path(dir, f)), error = function(e) NULL)
  })
  ids <- vapply(toks, function(tok) {
    scalar_chr(tok$client$id %||% tok$app$key)
  }, character(1))
  same_client <- !is.na(ids) & ids == client$id
  files <- files[same_client]
  toks <- toks[same_client]

  if (length(files) == 0) {
    stop(
      "No cached gmailr token for ", email, " in ", dir, ". Run mc_auth(\"",
      email, "\") from an interactive session. If that is only an address you ",
      "send from, set GMAILR_EMAIL to the account itself, then run mc_auth().",
      call. = FALSE
    )
  }

  stored <- vapply(toks, function(tok) {
    scalar_chr(tok$client$name %||% tok$app$appname %||% tok$app$name)
  }, character(1))

  # Both on one token: gargle matches a token by its name and scopes together
  named <- !is.na(stored) & stored == expected
  scoped <- vapply(toks, function(tok) setequal(tok$params$scope, login_scopes()), NA)
  if (any(named & scoped)) {
    message(
      "Cached token for ", email, " matches OAuth client ", expected, "."
    )
    return(invisible(TRUE))
  }
  if (any(named)) {
    stop(
      "The cached token for ", email, " has other permissions than mc asks ",
      "for (gmail.modify). Run mc_auth(\"", email, "\") once from an ",
      "interactive session.",
      call. = FALSE
    )
  }

  found <- paste0("  ", files, ": ", ifelse(is.na(stored), "(unreadable)",
                                            stored), collapse = "\n")
  stop(
    "No cached token for ", email, " matches this session's OAuth client ",
    expected, ". Tokens found:\n", found, "\n",
    "gargle derives the client name from rlang::hash(), so this usually ",
    "follows an rlang upgrade. Fix: start a fresh R session, move the file(s) ",
    "above out of ", dir, ", then run mc_auth(\"", email, "\"). ",
    "See ?mc_auth_check.",
    call. = FALSE
  )
}


#' A single string, or `NA` for anything else
#' @noRd
scalar_chr <- function(x) {
  if (is.character(x) && length(x) == 1 && !is.na(x)) x else NA_character_
}


#' OAuth client this session would authenticate with
#'
#' The configured client when there is one, else the one gmailr would
#' configure from its default JSON, as `gmailr::gm_auth()` does. Returns
#' `list(name, id)`.
#' @noRd
auth_client <- function() {
  client <- gmailr::gm_oauth_client()
  if (is.null(client)) {
    path <- gmailr::gm_default_oauth_client()
    if (is.null(path) || !nzchar(path)) {
      stop(
        "No OAuth client configured. Set GMAILR_OAUTH_CLIENT to the path ",
        "of the client JSON, or call gmailr::gm_auth_configure().",
        call. = FALSE
      )
    }
    client <- gargle::gargle_oauth_client_from_json(path)
  }
  list(name = client$name, id = client$id)
}


#' Directory gargle caches tokens in
#'
#' Resolves the `gargle_oauth_cache` option as gargle does: a path is used as
#' given, `NA` or `TRUE` mean gargle's default directory, `FALSE` means caching
#' is off.
#' @noRd
auth_cache_dir <- function(cache = NULL) {
  if (!is.null(cache)) return(cache)
  opt <- gargle::gargle_oauth_cache()
  if (isFALSE(opt)) {
    stop(
      "gargle token caching is off (options(gargle_oauth_cache = FALSE)), ",
      "so there is no cached token to check.",
      call. = FALSE
    )
  }
  if (is.na(opt) || isTRUE(opt)) {
    return(rappdirs::user_cache_dir("gargle"))
  }
  opt
}
