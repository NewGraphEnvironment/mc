#' List scheduled sends that have not gone out
#'
#' Reads the sends that [mc_send()] scheduled with the operating system
#' (`launchd` on macOS, `at` on Linux) and that are still in `~/.mc/scheduled`:
#' those waiting for their time, and those whose time passed without a send.
#'
#' A send scheduled with `scheduler = "callr"` lives in an R process and is not
#' listed; cancel it with the `$kill()` of the handle [mc_send()] returned.
#'
#' @return A data frame, soonest first, with one row for each send:
#'   \describe{
#'     \item{`id`}{Its name, for [mc_unschedule()].}
#'     \item{`send_at`}{When it is due.}
#'     \item{`to`, `subject`}{Who it goes to and its subject. `to` is the
#'       sender for a copy to self.}
#'     \item{`status`}{`"waiting"`; `"overdue"` when its time has passed and it
#'       was not sent: it failed, came too late, or its job never ran, and
#'       `~/.mc/send_log.txt` says which; or `"unreadable"` when its file
#'       cannot be read. An overdue send stays listed until [mc_unschedule()]
#'       removes it, and does not go out by itself.}
#'   }
#'
#' @seealso [mc_unschedule()] to cancel one, [mc_send()] to schedule one.
#'
#' @examples
#' mc_scheduled()
#'
#' @export
mc_scheduled <- function() {
  dir <- file.path(Sys.getenv("HOME"), ".mc", "scheduled")
  files <- if (dir.exists(dir)) list.files(dir, "\\.json$", full.names = TRUE)
  if (length(files) == 0) return(scheduled_row(character()))
  mc_home()
  out <- do.call(rbind, lapply(files, scheduled_row))
  out <- out[order(out$send_at, out$id), , drop = FALSE]
  rownames(out) <- NULL
  out
}


#' Cancel a scheduled send
#'
#' Removes a send that [mc_scheduled()] lists, so it does not go out: its job,
#' and its file in `~/.mc/scheduled`. Also clears away an overdue one.
#'
#' @param id The send's `id`, from [mc_scheduled()].
#'
#' @return `id`, invisibly. Errors when there is no such send, and when it is
#'   being sent at this moment.
#'
#' @seealso [mc_scheduled()] to list them.
#'
#' @examples
#' \dontrun{
#' waiting <- mc_scheduled()
#' mc_unschedule(waiting$id[1])
#' }
#' # An id that is not in the list is an error
#' try(mc_unschedule("20260101090000-abcd1234"))
#'
#' @importFrom chk chk_string
#' @export
mc_unschedule <- function(id) {
  chk::chk_string(id)
  path <- file.path(Sys.getenv("HOME"), ".mc", "scheduled", paste0(id, ".json"))
  if (basename(path) != paste0(id, ".json") || !file.exists(path)) {
    stop("No scheduled send `", id, "`. mc_scheduled() lists them.", call. = FALSE)
  }
  row <- scheduled_row(path)
  mac <- Sys.info()[["sysname"]] == "Darwin"
  # A job started early only waits for its time, and can be stopped. Past its
  # time it is sending, and stopping it would leave no record of whether it did.
  if (mac && launchd_running(scheduled_label(id)) &&
        (is.na(row$send_at) || Sys.time() >= row$send_at)) {
    stop("Scheduled send `", id, "` is being sent now, so it cannot be cancelled. ",
         "See ~/.mc/send_log.txt.", call. = FALSE)
  }

  # The file first: without it the job has nothing to send, even if it stays
  unlink(path)
  if (file.exists(path)) stop("Could not remove ", path, call. = FALSE)
  if (mac) {
    if (launchd_has(scheduled_label(id))) {
      suppressWarnings(system2("launchctl", c("remove", scheduled_label(id)),
                               stdout = TRUE, stderr = TRUE))
    }
  } else {
    at_path <- sub("\\.json$", ".at", path)
    if (file.exists(at_path)) {
      suppressWarnings(system2("atrm", readLines(at_path, n = 1),
                               stdout = TRUE, stderr = TRUE))
    }
  }
  cleanup_scheduled_send(path)
  log_event(row$subject, row$to, "CANCELLED",
            if (row$status == "waiting") "" else paste("was", row$status))
  message("Cancelled: ", row$subject, " (", id, ")")
  invisible(id)
}


#' One row of mc_scheduled(), or none
#' @param path Args JSON path, or `character()` for the empty data frame.
#' @noRd
scheduled_row <- function(path) {
  args <- if (length(path)) tryCatch(read_scheduled_args(path), error = function(e) NULL)
  target <- if (is.list(args)) args$.target_time
  readable <- is.numeric(target) && length(target) == 1
  grace <- if (readable) args$.grace_secs %||% send_grace_secs()
  status <- if (!readable) {
    "unreadable"
  } else if (as.numeric(Sys.time()) > target + grace) {
    "overdue"
  } else {
    "waiting"
  }
  text <- function(x) if (length(x)) paste(x, collapse = ", ") else NA_character_
  data.frame(
    id = sub("\\.json$", "", basename(path)),
    send_at = as.POSIXct(if (readable) target else NA_real_, origin = "1970-01-01")[seq_along(path)],
    to = text(if (readable) scheduled_recipients(args))[seq_along(path)],
    subject = text(if (readable) args$subject)[seq_along(path)],
    status = status[seq_along(path)],
    stringsAsFactors = FALSE
  )
}


#' Is a launchd job of this label running?
#' @noRd
launchd_running <- function(label) {
  res <- suppressWarnings(
    system2("launchctl", c("list", label), stdout = TRUE, stderr = TRUE)
  )
  any(grepl('"PID" = [0-9]+', res))
}
