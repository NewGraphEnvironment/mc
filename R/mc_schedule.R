#' Dispatch a scheduled send to the appropriate backend
#'
#' Internal dispatcher for [mc_send()]'s `send_at` path. Routes the
#' scheduled-send request to a backend implementation based on `scheduler`.
#'
#' @param target_time POSIXct fire time.
#' @param args Named list of `mc_send()` arguments to invoke at fire time.
#'   Excludes `send_at` (which is always `NULL` for the recursive call) and
#'   `path` (HTML body is pre-rendered into `args$html`).
#' @param scheduler One of `"callr"`, `"auto"`, `"launchd"`, `"at"`.
#' @param account The account to sign in as at fire time. Not one of `args`,
#'   which go to [mc_send()] as they are.
#'
#' @return A backend-specific handle. For `"callr"`, a callr process handle
#'   with `$is_alive()` and `$kill()` methods. For `"launchd"` / `"at"`, a
#'   list with `$backend`, `$label`, `$plist` (launchd), and `$args_path`.
#'
#' @noRd
schedule_send <- function(target_time, args, scheduler = "callr", account) {
  scheduler <- resolve_scheduler(scheduler)
  switch(scheduler,
    callr = schedule_callr(target_time, args, account),
    launchd = schedule_launchd(target_time, args, account),
    at = schedule_at(target_time, args, account),
    stop("Unknown scheduler: ", scheduler, call. = FALSE)
  )
}


#' Resolve `"auto"` scheduler to the OS-native backend
#'
#' On Darwin returns `"launchd"`. On Linux returns `"at"`. Errors with a
#' helpful message on other platforms.
#'
#' @noRd
resolve_scheduler <- function(scheduler) {
  if (scheduler != "auto") return(scheduler)
  sys <- Sys.info()[["sysname"]]
  switch(sys,
    Darwin = "launchd",
    Linux = "at",
    stop(
      "scheduler 'auto' not supported on ", sys,
      "; use scheduler = 'callr' explicitly until OS-native backends ",
      "land on this platform.",
      call. = FALSE
    )
  )
}


#' Scheduler used when the caller names none
#'
#' `"auto"` where an OS-native backend exists, so a scheduled send survives the
#' R session that made it (#8). Elsewhere `"callr"`, whose warning says the send
#' can be dropped; an explicit `"auto"` there still errors in
#' `resolve_scheduler()`.
#'
#' @noRd
default_scheduler <- function() {
  if (Sys.info()[["sysname"]] %in% c("Darwin", "Linux")) "auto" else "callr"
}


#' callr-based scheduler (the fallback where no OS-native backend exists)
#'
#' Spawns a `callr::r_bg` child that sleeps until `target_time` then invokes
#' [mc_send()] via the recursive path. Caffeinate keeps the machine awake on
#' macOS. Lifecycle caveat (mc#36): the bg process can be cleaned up if its
#' parent context exits — `STARTED` log entry never lands, send drops silently.
#'
#' @noRd
schedule_callr <- function(target_time, args, account) {
  if (!requireNamespace("callr", quietly = TRUE)) {
    stop(
      "The callr package is required for scheduler = 'callr'. ",
      "Install with pak::pak('callr').",
      call. = FALSE
    )
  }
  proc <- callr::r_bg(
    function(target_time, grace_secs, args, account) {
      out <- mc:::fire_scheduled(args, target_time, grace_secs, account)
      if (out$status != "SENT") stop(out$detail, call. = FALSE)
    },
    args = list(target_time = target_time, grace_secs = send_grace_secs(),
                args = args, account = account),
    package = "mc"
  )
  caffeinate_send(proc)
  invisible(proc)
}


#' Schedule a one-shot send via macOS launchd
#'
#' Serializes `args` to JSON, writes a launchd plist with `StartCalendarInterval`
#' set to `target_time`, loads the plist via `launchctl load -w`. At fire time,
#' launchd invokes `Rscript -e 'mc:::run_scheduled_send("<args.json>")'`. The
#' fire-time helper logs heartbeats, runs the send, and cleans up the plist,
#' and the args JSON once the mail has gone.
#'
#' @noRd
schedule_launchd <- function(target_time, args, account) {
  uuid <- generate_send_uuid()
  scheduled_dir <- file.path(mc_home(), "scheduled")
  if (!dir.exists(scheduled_dir)) dir.create(scheduled_dir, recursive = TRUE)

  args_path <- file.path(scheduled_dir, paste0(uuid, ".json"))

  label <- scheduled_label(uuid)
  plist_path <- scheduled_plist(uuid)
  if (!dir.exists(dirname(plist_path))) dir.create(dirname(plist_path), recursive = TRUE)

  rscript <- Sys.which("Rscript")
  if (rscript == "") {
    stop("Rscript not found on PATH - required by launchd backend.",
         call. = FALSE)
  }

  # Build the plist before writing anything, so a failure here (e.g. reading
  # the system clock) leaves no orphaned args JSON behind.
  plist_xml <- launchd_plist(label, launchd_fire_time(target_time), rscript,
                             args_path, scheduled_dir)
  taken <- FALSE
  on.exit(if (!taken) unlink(c(plist_path, args_path)))
  write_scheduled_args(args, target_time, args_path, account)
  writeLines(plist_xml, plist_path)

  res <- system2(
    "launchctl", c("load", "-w", plist_path),
    stdout = TRUE, stderr = TRUE
  )
  # `launchctl load` exits 0 for a job it refuses, so ask for the job itself
  taken <- launchd_has(label)
  if (!taken) {
    stop("launchctl load failed: ", paste(res, collapse = " "),
         call. = FALSE)
  }

  invisible(list(
    backend = "launchd",
    label = label,
    plist = plist_path,
    args_path = args_path
  ))
}


#' Does launchd have a job of this label?
#' @noRd
launchd_has <- function(label) {
  res <- suppressWarnings(
    system2("launchctl", c("list", label), stdout = TRUE, stderr = TRUE)
  )
  status <- attr(res, "status")
  is.null(status) || status == 0
}


#' The minute to set a launchd job for
#'
#' launchd takes whole minutes and does not run a job set for a minute that has
#' begun, so a target in the current minute is set for the next one, and the
#' send is up to a minute late (within `send_grace_secs()`). Any other target
#' fires at the start of its minute, and `fire_scheduled()` waits for it. The
#' margin covers the time it takes to load the job.
#' @noRd
launchd_fire_time <- function(target_time, now = Sys.time(), margin = 5) {
  next_minute <- (floor((as.numeric(now) + margin) / 60) + 1) * 60
  as.POSIXct(max(as.numeric(target_time), next_minute), origin = "1970-01-01")
}


#' Build a one-shot launchd plist XML for a scheduled send
#'
#' `StartCalendarInterval` triggers the job at the matching minute. launchd
#' lists no `Year` key for it, so [run_scheduled_send()] removes the plist, and
#' the job is gone at the next login.
#'
#' @noRd
launchd_plist <- function(label, target_time, rscript_path, args_json_path,
                          scheduled_dir) {
  # launchd reads these digits in the system zone when the job fires, so they
  # come from the system's own clock, not R's session zone or tz database.
  tt <- system_wall_clock(target_time)
  out_log <- file.path(scheduled_dir, paste0(label, ".out"))
  err_log <- file.path(scheduled_dir, paste0(label, ".err"))

  paste(
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
    '<plist version="1.0">',
    '<dict>',
    paste0("  <key>Label</key><string>", label, "</string>"),
    "  <key>ProgramArguments</key>",
    "  <array>",
    paste0("    <string>", rscript_path, "</string>"),
    "    <string>-e</string>",
    paste0("    <string>mc:::run_scheduled_send(\"",
           args_json_path, "\")</string>"),
    "  </array>",
    "  <key>StartCalendarInterval</key>",
    "  <dict>",
    paste0("    <key>Year</key><integer>", tt[["year"]], "</integer>"),
    paste0("    <key>Month</key><integer>", tt[["month"]], "</integer>"),
    paste0("    <key>Day</key><integer>", tt[["day"]], "</integer>"),
    paste0("    <key>Hour</key><integer>", tt[["hour"]], "</integer>"),
    paste0("    <key>Minute</key><integer>", tt[["minute"]], "</integer>"),
    "  </dict>",
    "  <key>RunAtLoad</key><false/>",
    paste0("  <key>StandardOutPath</key><string>", out_log, "</string>"),
    paste0("  <key>StandardErrorPath</key><string>", err_log, "</string>"),
    "</dict>",
    "</plist>",
    sep = "\n"
  )
}


#' Schedule a one-shot send via Linux `at`
#'
#' Serializes `args` to JSON, pipes a one-line `Rscript -e ...` invocation
#' into `at -t YYYYMMDDhhmm.ss`. The `atd` daemon owns the job lifecycle —
#' it survives shell exit, parent process death, and (on systemd hosts)
#' the originating R session disappearing entirely.
#'
#' Assumes `atd` is running. On most Linux distros (Ubuntu/Debian VMs in
#' our fleet) it's default-enabled. If `atd` is stopped, `at` will accept
#' and queue the job but it will never fire — a silent failure mode worth
#' watching for. Verify with `systemctl is-active atd` or equivalent.
#'
#' @noRd
schedule_at <- function(target_time, args, account) {
  # Linux defaults to this backend (#8), and `at` is not installed on every
  # image; without this check system2() fails with an empty message.
  if (Sys.which("at") == "") {
    stop(
      "`at` not found on PATH - required by the at backend, the default on ",
      "Linux. Install it and start atd (e.g. apt-get install at), or pass ",
      "scheduler = \"callr\".",
      call. = FALSE
    )
  }
  uuid <- generate_send_uuid()
  scheduled_dir <- file.path(mc_home(), "scheduled")
  if (!dir.exists(scheduled_dir)) dir.create(scheduled_dir, recursive = TRUE)

  args_path <- file.path(scheduled_dir, paste0(uuid, ".json"))

  # Before the file is written, so a failure here leaves none behind
  rscript <- Sys.which("Rscript")
  if (rscript == "") {
    stop("Rscript not found on PATH - required by at backend.",
         call. = FALSE)
  }
  taken <- FALSE
  on.exit(if (!taken) unlink(args_path))
  write_scheduled_args(args, target_time, args_path, account)

  # at -t accepts: [[CC]YY]MMDDhhmm[.ss]
  # at reads this as machine-local time (see launchd_plist()).
  at_time <- format(target_time, "%Y%m%d%H%M.%S", tz = "")

  # Body of the at job — single Rscript invocation that reads the args
  # JSON and runs the send. The args path is written by us above, so
  # quoting safety is bounded to package-generated uuid filenames.
  job_cmd <- sprintf(
    "%s -e 'mc:::run_scheduled_send(\"%s\")'",
    rscript, args_path
  )

  res <- system2(
    "at", c("-t", at_time),
    input = job_cmd,
    stdout = TRUE, stderr = TRUE
  )
  status <- attr(res, "status")
  if (!is.null(status) && status != 0) {
    stop("at command failed: ", paste(res, collapse = " "),
         call. = FALSE)
  }
  taken <- TRUE

  # A stopped atd accepts the job and never runs it. Where pgrep exists, say
  # so now rather than at the missed send time.
  if (Sys.which("pgrep") != "") {
    atd <- suppressWarnings(
      system2("pgrep", c("-x", "atd"), stdout = TRUE, stderr = TRUE)
    )
    atd_status <- attr(atd, "status")
    if (!is.null(atd_status) && atd_status != 0) {
      warning(
        "atd does not appear to be running: the send is queued but will ",
        "not fire until atd starts (e.g. systemctl enable --now atd).",
        call. = FALSE
      )
    }
  }

  # `at` typically prints "job N at <time>" to stderr; capture the job
  # number for diagnostic logging if available.
  job_id <- NA_character_
  job_match <- grep("^job [0-9]+", res, value = TRUE)
  if (length(job_match) > 0) {
    m <- regmatches(job_match[1], regexpr("^job [0-9]+", job_match[1]))
    if (length(m) > 0) job_id <- sub("^job ", "", m)
  }
  # Kept beside the args, for mc_unschedule() to cancel the job by
  if (!is.na(job_id)) writeLines(job_id, sub("\\.json$", ".at", args_path))

  invisible(list(
    backend = "at",
    job_id = job_id,
    args_path = args_path
  ))
}


#' Fire-time entry point for OS-native scheduled sends
#'
#' Reads the serialized args, sends through `fire_scheduled()` and cleans up.
#' The args file's extension says how far the send has come, for
#' [mc_scheduled()]: `.json` until its time, `.sending` from then on, and
#' `.failed` or `.skipped` when the mail did not go. It is removed once the mail
#' has gone. [mc_unschedule()] renames the same file, so only one of the two
#' gets it, and a send that finds it gone stops there.
#'
#' @param args_json_path Path to the JSON file written by the backend at
#'   schedule time (e.g. `~/.mc/scheduled/<uuid>.json`).
#'
#' @return Invisibly `NULL`. Side effects: log entries, `mc_send()` call,
#'   cleanup of scheduling artifacts. Errors when the send failed, and not when
#'   it came too late or was cancelled.
#'
#' @keywords internal
run_scheduled_send <- function(args_json_path) {
  fail <- function(detail) {
    id <- sub("\\.json$", "", basename(args_json_path))
    report_scheduled("FAILED", paste("scheduled send", id), "(not read)", detail)
    cleanup_scheduled_send(args_json_path, keep_args = TRUE)
    stop(detail, call. = FALSE)
  }
  args <- tryCatch(
    read_scheduled_args(args_json_path),
    error = function(e) {
      fail(paste("Nothing was sent: could not read", args_json_path, "-", conditionMessage(e)))
    }
  )
  target <- args$.target_time
  grace <- args$.grace_secs %||% send_grace_secs()
  if (!is.numeric(target) || length(target) != 1 || is.na(target)) {
    fail(paste("Nothing was sent: no target time in", args_json_path))
  }
  # A file written before mc 0.7.0 names no account
  account <- args$.account
  args$.target_time <- NULL
  args$.grace_secs <- NULL
  args$.account <- NULL

  sending <- scheduled_file(args_json_path, "sending")
  claim <- function() {
    if (move_scheduled(args_json_path, "sending")) return(TRUE)
    if (file.exists(args_json_path)) {
      fail(paste("Nothing was sent: could not rename", args_json_path))
    }
    FALSE
  }
  out <- fire_scheduled(args, as.POSIXct(target, origin = "1970-01-01"), grace,
                        account, claim)
  if (out$status == "CANCELLED") return(invisible(NULL))
  if (out$status == "SENT") unlink(sending) else move_scheduled(sending, tolower(out$status))
  cleanup_scheduled_send(args_json_path)
  if (out$status == "FAILED") stop(out$detail, call. = FALSE)
  invisible(NULL)
}


#' The file of a scheduled send, by how far it has come (internal)
#' @param path Its path, with any of the extensions `mc_scheduled()` reads.
#' @noRd
scheduled_file <- function(path, state) sub("[^.]*$", state, path)


#' Rename it to a new state; `FALSE` when it is not there or cannot be renamed
#' @noRd
move_scheduled <- function(path, state) {
  suppressWarnings(file.rename(path, scheduled_file(path, state)))
}


#' Wait for the target time, send, and record what happened
#'
#' The one path from "it is time" to a sent mail, shared by the callr child and
#' [run_scheduled_send()]. Each step that records something is outside the part
#' that sends, so a log that cannot be written neither stops the send nor turns
#' one that went into a failure.
#'
#' @param args Named list of [mc_send()] arguments.
#' @param target POSIXct target time.
#' @param grace Seconds past `target` after which the send is skipped.
#' @param account The account to sign in as, or `NULL` for the default one.
#' @param claim Called once the wait is over. `FALSE` says the send was
#'   cancelled, and nothing more happens.
#' @return List: `status`, one of `"SENT"`, `"SKIPPED"`, `"FAILED"`,
#'   `"CANCELLED"`, and `detail`.
#' @noRd
fire_scheduled <- function(args, target, grace, account, claim = function() TRUE) {
  to <- scheduled_recipients(args)
  done <- function(status, detail = "", body = detail) {
    report_scheduled(status, args$subject, to, detail, body)
    list(status = status, detail = detail)
  }

  # launchd and atd both run a job missed while asleep at the next wake, and a
  # sleeping callr child wakes with the machine, so skip a send past its grace.
  # Early: launchd has no seconds field, and a Mac that changed zone since
  # scheduling fires hours off. Wait for the target, then check.
  late <- as.numeric(difftime(Sys.time(), target, units = "secs"))
  if (late < 0) {
    Sys.sleep(-late)
    late <- as.numeric(difftime(Sys.time(), target, units = "secs"))
  }
  if (!claim()) return(list(status = "CANCELLED", detail = ""))
  if (late > grace) {
    return(done("SKIPPED", paste0(
      "Scheduled send SKIPPED. Fired ", round(late / 60, 1),
      " min past target time ",
      format(target, "%Y-%m-%d %H:%M:%S %Z", tz = ""),
      ". Not sent to protect against stale context."
    )))
  }

  log_event(args$subject, to, "STARTED")
  # What mc_send() warns about (a label that failed, a thread it could not
  # reply to) goes in the log: the job's own output is not kept.
  warned <- character()
  failure <- tryCatch(
    {
      mc_auth(account %||% default_account())
      withCallingHandlers(
        do.call(mc_send, c(args, list(send_at = NULL))),
        warning = function(w) {
          warned <<- c(warned, conditionMessage(w))
          invokeRestart("muffleWarning")
        }
      )
      NULL
    },
    error = function(e) conditionMessage(e)
  )
  if (!is.null(failure)) return(done("FAILED", paste(c(failure, warned), collapse = "; ")))
  done("SENT", paste(warned, collapse = "; "),
       body = paste(c(paste0("To: ", paste(to, collapse = ", ")), warned), collapse = "; "))
}


#' Who a scheduled send goes to: the sender alone for a copy to self
#' @noRd
scheduled_recipients <- function(args) {
  if (isTRUE(args$to_self)) args$from else args$to
}


#' Log an outcome and show it
#'
#' The notification says so when the log could not be written.
#' @noRd
report_scheduled <- function(status, subject, to, detail = "", body = detail) {
  if (!log_event(subject, to, status, detail)) {
    body <- paste0(body, " (not in the send log, which could not be written)")
  }
  title <- if (status == "SENT") "Sent: " else paste0(status, ": ")
  send_notify(paste0(title, subject), body)
}


#' Write a send log line, or say that it cannot be written
#'
#' With a message: `options(warn = 2)` would turn a warning into an error.
#' @return `TRUE` when the line was written, else `FALSE`.
#' @noRd
log_event <- function(subject, to, status, detail = "") {
  tryCatch(
    {
      send_log(subject, to, status, detail)
      TRUE
    },
    error = function(e) {
      message("Could not write mc's send log (", status, "): ", conditionMessage(e))
      FALSE
    }
  )
}


#' Cleanup launchd plist + args JSON after a scheduled send completes
#'
#' Idempotent - safe to call multiple times. Unlinks the scheduling artifacts
#' (plist, args JSON, the `at` job number, captured stdout/stderr).
#'
#' @param args_json_path Path to the args JSON.
#' @param keep_args Keep the args JSON? For a mail that was not sent.
#'
#' @section macOS lifecycle note:
#' We deliberately do NOT call `launchctl unload` from inside the running
#' job. `unload` sends SIGTERM to the entire job process group, killing
#' this R process before any subsequent unlink calls run - leaving the
#' plist + args JSON + log files on disk forever (real failure observed
#' in a live test on 2026-05-08). Instead we just unlink the plist file
#' directly. launchd keeps the job in memory until the next login, and
#' without the plist does not load it again. [mc_unschedule()], which runs
#' outside the job, does unload it.
#'
#' @noRd
cleanup_scheduled_send <- function(args_json_path, keep_args = FALSE) {
  uuid <- sub("\\.json$", "", basename(args_json_path))
  label <- scheduled_label(uuid)
  scheduled_dir <- dirname(args_json_path)

  if (!keep_args) unlink(args_json_path)
  unlink(file.path(scheduled_dir, paste0(uuid, ".at")))

  if (Sys.info()[["sysname"]] == "Darwin") {
    unlink(scheduled_plist(uuid))
    unlink(file.path(scheduled_dir, paste0(label, c(".out", ".err"))))
  }

  invisible(NULL)
}


#' launchd's name for a scheduled send, and its plist
#' @noRd
scheduled_label <- function(uuid) paste0("com.newgraph.mc.send-", uuid)

#' @noRd
scheduled_plist <- function(uuid) {
  file.path(Sys.getenv("HOME"), "Library", "LaunchAgents",
            paste0(scheduled_label(uuid), ".plist"))
}


#' Wall-clock digits of an instant in the system zone (macOS)
#'
#' launchd reads `StartCalendarInterval` in the system zone, which R's session
#' zone need not match: `TZ` may be set, and with `TZ` set R uses its bundled
#' tz database rather than the system's. So ask the system's own `date`, with
#' `TZ` unset, by absolute path (a GNU `date` may come first on `PATH`).
#' Seconds are dropped: launchd has no seconds field, and
#' `run_scheduled_send()` waits out the rest.
#'
#' @return Named integer vector: year, month, day, hour, minute.
#' @noRd
system_wall_clock <- function(target_time) {
  secs <- sprintf("%.0f", floor(as.numeric(target_time)))
  cmd <- paste("/usr/bin/env -u TZ /bin/date -r", secs,
               shQuote("+%Y %m %d %H %M"))
  out <- suppressWarnings(system(cmd, intern = TRUE))
  digits <- suppressWarnings(as.integer(strsplit(out[1], " ")[[1]]))
  if (length(digits) != 5 || anyNA(digits)) {
    stop("Could not read the system clock for the launchd job (",
         cmd, " returned: ", paste(out, collapse = " "), ").",
         call. = FALSE)
  }
  stats::setNames(digits, c("year", "month", "day", "hour", "minute"))
}


#' Seconds past its target time after which a scheduled send is skipped
#' @noRd
send_grace_secs <- function() 300


#' Write scheduled-send args to JSON, with when, how late and as whom to send
#'
#' `.target_time` (epoch seconds), `.grace_secs` and `.account` are read back
#' and removed by `run_scheduled_send()` before it calls [mc_send()], which does not take
#' them. The one writer for both OS-native backends.
#' @noRd
write_scheduled_args <- function(args, target_time, path, account) {
  # JSON writes a zero-length vector as [], which reads back as list() and
  # fails mc_send()'s checks; NULL means the same here and round-trips.
  args <- lapply(args, function(v) if (length(v) == 0) NULL else v)
  # JSON drops the names of a character vector, and an inline image's name is
  # its Content-ID, so write it as an object; read_scheduled_args() undoes it.
  if (!is.null(args$inline_images)) {
    args$inline_images <- as.list(args$inline_images)
  }
  args <- c(args, list(.target_time = as.numeric(target_time),
                       .grace_secs = send_grace_secs(),
                       .account = account))
  jsonlite::write_json(args, path, auto_unbox = TRUE, null = "null")
}


#' Read scheduled-send args written by write_scheduled_args()
#'
#' The one reader, so each field comes back as the value [mc_send()] was
#' given: `inline_images`, written as a JSON object to keep its names, reads
#' back as a named list and is returned to a named character vector.
#' @noRd
read_scheduled_args <- function(path) {
  args <- jsonlite::read_json(path, simplifyVector = TRUE)
  if (is.list(args$inline_images)) {
    args$inline_images <- unlist(args$inline_images)
  }
  args
}


#' Generate a unique-ish identifier for a scheduled send
#'
#' Combines a timestamp prefix with random suffix for sortability and
#' uniqueness. Not cryptographically random — collision risk is negligible
#' for the intended use (one user's scheduled sends, sub-second uniqueness).
#'
#' @noRd
generate_send_uuid <- function() {
  paste0(
    format(Sys.time(), "%Y%m%d%H%M%S"), "-",
    paste(sample(c(0:9, letters), 8, replace = TRUE), collapse = "")
  )
}
