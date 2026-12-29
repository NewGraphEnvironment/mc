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
#'     \item{`status`}{`"waiting"`, or `"sending"` while it goes. Any other
#'       did not go out, or may not have, and does not go by itself:
#'       `"failed"`; `"skipped"`, when its job ran too late; `"overdue"`, when
#'       its time passed and its job never ran; `"unfinished"`, when its job
#'       started to send and stopped without a result, so look in Gmail's Sent;
#'       and `"unreadable"`, when its file cannot be read.
#'       `~/.mc/send_log.txt` has the reason. It stays listed until
#'       [mc_unschedule()] removes it.}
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
  files <- if (dir.exists(dir)) {
    list.files(dir, "\\.(json|sending|failed|skipped)$", full.names = TRUE)
  }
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
#' and its file in `~/.mc/scheduled`. Also clears away one that did not go.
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
  rows <- mc_scheduled()
  row <- rows[rows$id == id, , drop = FALSE]
  if (nrow(row) == 0) {
    stop("No scheduled send `", id, "`. mc_scheduled() lists them.", call. = FALSE)
  }
  dir <- file.path(Sys.getenv("HOME"), ".mc", "scheduled")
  path <- file.path(dir, paste0(id, ".json"))
  states <- c(waiting = "json", overdue = "json", unreadable = "json", sending = "sending",
              unfinished = "sending", failed = "failed", skipped = "skipped")
  held <- scheduled_file(path, states[[row$status]])
  # The file decides: the job renames it when it starts to send, so when this
  # rename works the job has nothing to send, even one that is already running.
  if (row$status == "sending" || !move_scheduled(held, "cancelled")) {
    if (row$status == "sending" || file.exists(scheduled_file(path, "sending"))) {
      stop("Scheduled send `", id, "` is being sent now, so it cannot be cancelled. ",
           "See ~/.mc/send_log.txt.", call. = FALSE)
    }
    stop("Could not cancel `", id, "`. mc_scheduled() says how it stands.", call. = FALSE)
  }

  unlink(scheduled_file(path, "cancelled"))
  log_event(row$subject, row$to, "CANCELLED",
            if (row$status == "waiting") "" else paste("was", row$status))

  at_path <- scheduled_file(path, "at")
  tryCatch(
    if (file.exists(at_path)) {
      suppressWarnings(system2("atrm", readLines(at_path, n = 1), stdout = TRUE, stderr = TRUE))
    } else if (Sys.info()[["sysname"]] == "Darwin" && launchd_has(scheduled_label(id))) {
      suppressWarnings(system2("launchctl", c("remove", scheduled_label(id)),
                               stdout = TRUE, stderr = TRUE))
    },
    error = function(e) {
      warning("The job of `", id, "` was not removed: ", conditionMessage(e),
              ". It has nothing to send.", call. = FALSE)
    }
  )
  cleanup_scheduled_send(path)
  message("Cancelled: ", row$subject, " (", id, ")")
  invisible(id)
}


#' One row of mc_scheduled(), or none
#' @param path Path of its file, or `character()` for the empty data frame.
#' @noRd
scheduled_row <- function(path) {
  args <- if (length(path)) tryCatch(read_scheduled_args(path), error = function(e) NULL)
  target <- if (is.list(args)) args$.target_time
  readable <- is.numeric(target) && length(target) == 1
  state <- sub(".*\\.", "", basename(path))
  past <- if (readable) as.numeric(Sys.time()) - target - (args$.grace_secs %||% send_grace_secs())
  status <- if (!readable) {
    "unreadable"
  } else if (state == "json") {
    if (past > 0) "overdue" else "waiting"
  } else if (state == "sending") {
    # A send takes minutes at most
    if (past > 1800) "unfinished" else "sending"
  } else {
    state
  }
  text <- function(x) if (length(x)) paste(x, collapse = ", ") else NA_character_
  data.frame(
    id = sub("\\.[^.]*$", "", basename(path)),
    send_at = as.POSIXct(if (readable) target else NA_real_, origin = "1970-01-01")[seq_along(path)],
    to = text(if (readable) scheduled_recipients(args))[seq_along(path)],
    subject = text(if (readable) args$subject)[seq_along(path)],
    status = status[seq_along(path)],
    stringsAsFactors = FALSE
  )
}
