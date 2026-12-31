# The unit tests get a home folder of their own, and every request and sign-in
# stops, even in a session that has signed in: none can write to the real send
# log or reach a mailbox. The live tests are in tests/live, out of its reach.
env <- testthat::teardown_env()
withr::local_envvar(HOME = withr::local_tempdir(.local_envir = env), .local_envir = env)
# No account and no cached login either, whatever this machine has: a test names
# its own
withr::local_options(mc.from = NULL, gargle_oauth_cache = withr::local_tempdir(.local_envir = env),
                     .local_envir = env)
withr::local_envvar(MC_FROM = NA, GMAILR_EMAIL = NA, .local_envir = env)
no_login <- function(...) stop("A unit test tried to reach Gmail.", call. = FALSE)
testthat::local_mocked_bindings(gm_token = no_login, gm_auth = no_login,
                                .package = "gmailr", .env = env)
# mc imports both, so a call without `gmailr::` finds mc's own copy
testthat::local_mocked_bindings(gm_token = no_login, gm_auth = no_login,
                                .package = "mc", .env = env)
