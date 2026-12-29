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
#'       its time passed and its job never began to send; `"unfinished"`, when its job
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
  if (!dir.exists(dir)) return(scheduled_row(character()))
  mc_home()
  # Left by a cancel that was cut short
  unlink(list.files(dir, "\\.cancelled$", full.names = TRUE))
  # A job can rename its file between the listing and the reading, so look again
  for (try in 1:3) {
    files <- list.files(dir, "\\.(json|sending|failed|skipped)$", full.names = TRUE)
    rows <- lapply(files, scheduled_row)
    there <- file.exists(files)
    if (all(there)) break
  }
  out <- do.call(rbind, c(list(scheduled_row(character())), rows[there]))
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
  path <- file.path(Sys.getenv("HOME"), ".mc", "scheduled", paste0(id, ".json"))
  states <- c("json", "sending", "failed", "skipped")
  state <- states[file.exists(vapply(states, scheduled_file, "", path = path))][1]
  if (identical(state, "sending") && row$status %in% c("waiting", "sending")) {
    stop("Scheduled send `", id, "` is being sent now, so it cannot be cancelled. ",
         "See ~/.mc/send_log.txt.", call. = FALSE)
  }
  # The job renames its `.json` when it starts to send, so when this rename
  # works on one, the job has nothing to send, even if it is already running.
  if (is.na(state) || !move_scheduled(scheduled_file(path, state), "cancelled")) {
    stop("Scheduled send `", id, "` was not cancelled: its job had it first. ",
         "~/.mc/send_log.txt says what became of it.", call. = FALSE)
  }
  unlink(scheduled_file(path, "cancelled"))
  log_event(row$subject, row$to, "CANCELLED", paste0(
    if (row$status == "waiting") "" else paste("was", row$status),
    if (state == "sending") ", and may have gone" else ""
  ))

  left <- remove_job(id, path)
  if (length(left) && state == "json") {
    warning("The job of `", id, "` was not removed: ", left, ". It has nothing to ",
            "send, and at its time it reports that it found no file.", call. = FALSE)
  }
  cleanup_scheduled_send(path)
  if (state == "sending") {
    message("Cleared: ", row$subject, " (", id, "). It may have gone: look in Gmail's Sent.")
  } else {
    message("Cancelled: ", row$subject, " (", id, ")")
  }
  invisible(id)
}


#' Take a scheduled send's job from the job system (internal)
#' @param path Path of its `.json` file, for the `at` job number beside it.
#' @return `NULL`, or why the job was not removed.
#' @noRd
remove_job <- function(id, path) {
  at_path <- scheduled_file(path, "at")
  tryCatch({
    res <- if (file.exists(at_path)) {
      suppressWarnings(system2("atrm", readLines(at_path, n = 1), stdout = TRUE, stderr = TRUE))
    } else if (Sys.info()[["sysname"]] == "Darwin" && launchd_has(scheduled_label(id))) {
      suppressWarnings(system2("launchctl", c("remove", scheduled_label(id)),
                               stdout = TRUE, stderr = TRUE))
    }
    status <- attr(res, "status") %||% 0
    if (status != 0) paste(c(paste("status", status), res), collapse = " ")
  }, error = conditionMessage)
}


#' One row of mc_scheduled(), or none
#' @param path Path of its file, or `character()` for the empty data frame.
#' @noRd
scheduled_row <- function(path) {
  args <- if (length(path)) tryCatch(suppressWarnings(read_scheduled_args(path)), error = function(e) NULL)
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
