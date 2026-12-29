# Integration tests — require live Gmail auth + explicit opt-in
# Run with: MC_RUN_INTEGRATION=true Rscript -e 'testthat::test_dir("tests/live", package = "mc", load_package = "source")'
# Test emails are trashed automatically after the run.

skip_if_not(
  identical(Sys.getenv("MC_RUN_INTEGRATION"), "true"),
  "Set MC_RUN_INTEGRATION=true to run integration tests"
)

skip_if_not(
  tryCatch({
    gmailr::gm_auth(email = "al@newgraphenvironment.com")
    TRUE
  }, error = function(e) FALSE),
  "Gmail auth not available"
)

# Simple searchable tag (no special chars — Gmail search chokes on brackets/pipes)
test_tag <- format(Sys.time(), "mc-test-%Y%m%d-%H%M%S")

# Metadata for email body — human-readable traceability
test_meta <- sprintf(
  "mc %s | R %s | %s | %s",
  as.character(utils::packageVersion("mc")),
  paste(R.version$major, R.version$minor, sep = "."),
  R.version$os,
  format(Sys.time(), "%Y-%m-%d %H:%M:%S")
)

env <- new.env(parent = emptyenv())

# Trash test messages after the run.
# Safeguards against trashing unrelated mail:
#   1. newer_than:1h — only messages from the last hour
#   2. Subject verified — each message's subject must contain the exact test_tag
#      (Gmail search is fuzzy/tokenized; this confirms the match)
#   3. test_tag includes timestamp to the second — collisions near-impossible
withr::defer({
  Sys.sleep(5)
  for (label in c("", " in:sent", " in:drafts", " in:inbox")) {
    results <- gmailr::gm_messages(
      search = paste0("subject:", test_tag, " newer_than:1h", label),
      num_results = 20
    )
    for (id in gmailr::gm_id(results)) {
      tryCatch({
        msg <- gmailr::gm_message(id)
        subj <- msg$payload$headers |>
          vapply(\(h) if (h$name == "Subject") h$value else NA_character_, character(1))
        subj <- subj[!is.na(subj)][1]
        if (!is.na(subj) && grepl(test_tag, subj, fixed = TRUE)) {
          gmailr::gm_trash_message(id)
        }
      }, error = function(e) NULL)
    }
  }
}, envir = parent.frame())

test_that("mc_draft creates a draft", {
  mc_draft(
    html = paste0("<p>Integration test: ", test_tag, "</p><pre>", test_meta, "</pre>"),
    to = "al@newgraphenvironment.com",
    subject = test_tag,
    sig = FALSE
  )

  # Give Gmail a moment to index
  Sys.sleep(3)

  # Search for the draft by subject
  results <- gmailr::gm_messages(
    search = paste0("subject:", test_tag, " in:drafts"),
    num_results = 1
  )
  ids <- gmailr::gm_id(results)
  expect_true(length(ids) > 0, info = "Draft not found in Gmail")
})

test_that("mc_send sends to self", {
  mc_send(
    html = paste0("<p>Sent test: ", test_tag, "</p><pre>", test_meta, "</pre>"),
    to = "al@newgraphenvironment.com",
    subject = paste("Sent", test_tag),
    to_self = TRUE,
    sig = FALSE
  )

  Sys.sleep(5)

  results <- gmailr::gm_messages(
    search = paste0("subject:", test_tag, " in:sent"),
    num_results = 1
  )
  ids <- gmailr::gm_id(results)
  expect_true(length(ids) > 0, info = "Sent message not found in Gmail")

  # Store thread_id for threading tests
  msg <- gmailr::gm_message(ids[[1]])
  env$test_thread_id <- msg$threadId
})

test_that("mc_thread_find locates the test thread", {
  thread_id <- env$test_thread_id
  results <- mc_thread_find(paste0("subject:", test_tag))
  expect_true(nrow(results) > 0, info = "Thread not found by mc_thread_find")
  expect_true(thread_id %in% results$thread_id)
})

test_that("mc_thread_read returns the test message", {
  thread_id <- env$test_thread_id
  thread <- mc_thread_read(thread_id)
  expect_true(nrow(thread) > 0, info = "No messages in thread")
  expect_true(any(grepl(test_tag, thread$subject, fixed = TRUE)))
})

test_that("mc_send replies into the test thread", {
  thread_id <- env$test_thread_id

  # Can't use to_self = TRUE here — it strips thread_id
  mc_send(
    html = paste0("<p>Reply test: ", test_tag, "</p><pre>", test_meta, "</pre>"),
    to = "al@newgraphenvironment.com",
    subject = paste("Re: Sent", test_tag),
    thread_id = thread_id,
    sig = FALSE
  )

  # Gmail needs time to index the reply into the thread
  Sys.sleep(10)

  # Verify the thread now has 2 messages
  thread <- mc_thread_read(thread_id)
  expect_true(
    nrow(thread) >= 2,
    info = paste("Expected 2+ messages in thread, got", nrow(thread))
  )
})

test_that("mc_thread_modify adds and removes a user label", {
  thread_id <- env$test_thread_id
  skip_if(is.null(thread_id), "Test thread not available")

  label_name <- paste0("mc-label-", format(Sys.time(), "%Y%m%d-%H%M%S"))
  created <- gmailr::gm_create_label(label_name)
  label_id <- created$id
  withr::defer(
    tryCatch(gmailr::gm_delete_label(label_id), error = function(e) NULL)
  )

  # Apply the user label
  mc_thread_modify(thread_id, add = label_name)
  Sys.sleep(3)

  thread <- gmailr::gm_thread(id = thread_id)
  msg_labels <- unlist(lapply(thread$messages, function(m) m$labelIds))
  expect_true(
    label_id %in% msg_labels,
    info = "Label not found on thread after mc_thread_modify(add = ...)"
  )

  # Remove it
  mc_thread_modify(thread_id, remove = label_name)
  Sys.sleep(3)

  thread <- gmailr::gm_thread(id = thread_id)
  msg_labels <- unlist(lapply(thread$messages, function(m) m$labelIds))
  expect_false(
    label_id %in% msg_labels,
    info = "Label still present after mc_thread_modify(remove = ...)"
  )
})

test_that("mc_thread_modify passes system labels through (star/unstar)", {
  thread_id <- env$test_thread_id
  skip_if(is.null(thread_id), "Test thread not available")

  mc_thread_modify(thread_id, add = "STARRED")
  Sys.sleep(3)
  thread <- gmailr::gm_thread(id = thread_id)
  msg_labels <- unlist(lapply(thread$messages, function(m) m$labelIds))
  expect_true("STARRED" %in% msg_labels)

  mc_thread_modify(thread_id, remove = "STARRED")
  Sys.sleep(3)
  thread <- gmailr::gm_thread(id = thread_id)
  msg_labels <- unlist(lapply(thread$messages, function(m) m$labelIds))
  expect_false("STARRED" %in% msg_labels)
})

test_that("mc_send applies labels to a sent thread", {
  label_name <- paste0("mc-send-label-", format(Sys.time(), "%Y%m%d-%H%M%S"))
  created <- gmailr::gm_create_label(label_name)
  label_id <- created$id
  withr::defer(
    tryCatch(gmailr::gm_delete_label(label_id), error = function(e) NULL)
  )

  thread_id <- mc_send(
    html = paste0("<p>Labels send test: ", test_tag, "</p><pre>", test_meta, "</pre>"),
    to = "al@newgraphenvironment.com",
    subject = paste("Labels send", test_tag),
    to_self = TRUE,
    labels = label_name,
    sig = FALSE
  )

  Sys.sleep(5)

  expect_false(is.null(thread_id), info = "mc_send did not return a thread_id")
  thread <- gmailr::gm_thread(id = thread_id)
  msg_labels <- unlist(lapply(thread$messages, function(m) m$labelIds))
  expect_true(
    label_id %in% msg_labels,
    info = "Label not applied to sent thread"
  )
})

test_that("mc_draft applies labels to a draft thread", {
  label_name <- paste0("mc-draft-label-", format(Sys.time(), "%Y%m%d-%H%M%S"))
  created <- gmailr::gm_create_label(label_name)
  label_id <- created$id
  withr::defer(
    tryCatch(gmailr::gm_delete_label(label_id), error = function(e) NULL)
  )

  res <- mc_draft(
    html = paste0("<p>Labels draft test: ", test_tag, "</p><pre>", test_meta, "</pre>"),
    to = "al@newgraphenvironment.com",
    subject = paste("Labels draft", test_tag),
    labels = label_name,
    sig = FALSE
  )
  thread_id <- res$thread_id

  Sys.sleep(3)

  expect_false(is.null(thread_id), info = "mc_draft did not return a draft thread_id")
  thread <- gmailr::gm_thread(id = thread_id)
  msg_labels <- unlist(lapply(thread$messages, function(m) m$labelIds))
  expect_true(
    label_id %in% msg_labels,
    info = "Label not applied to draft thread"
  )
})

test_that("mc_md_send reads labels: from YAML and applies them", {
  label_name <- paste0("mc-yaml-label-", format(Sys.time(), "%Y%m%d-%H%M%S"))
  created <- gmailr::gm_create_label(label_name)
  label_id <- created$id
  withr::defer(
    tryCatch(gmailr::gm_delete_label(label_id), error = function(e) NULL)
  )

  draft_path <- tempfile(fileext = ".md")
  writeLines(c(
    "---",
    "to: al@newgraphenvironment.com",
    paste0("subject: YAML labels ", test_tag),
    paste0("labels: [", label_name, "]"),
    "---",
    "body"
  ), draft_path)
  withr::defer(unlink(draft_path))

  thread_id <- mc_md_send(draft_path)

  Sys.sleep(3)

  expect_false(is.null(thread_id), info = "mc_md_send did not return a thread_id")
  thread <- gmailr::gm_thread(id = thread_id)
  msg_labels <- unlist(lapply(thread$messages, function(m) m$labelIds))
  expect_true(
    label_id %in% msg_labels,
    info = "Label from YAML not applied to draft thread"
  )
})

test_that("mc_compose with mc_scroll sends a table email", {
  df <- data.frame(
    Site = c("Nechako", "Mackenzie", "Skeena"),
    Plugs = c(4000, 3000, 3000)
  )

  body <- mc_compose(
    paste0("<p>Table test: ", test_tag, "</p><pre>", test_meta, "</pre>"),
    mc_scroll(knitr::kable(df, format = "html"), direction = "both"),
    sig = FALSE
  )

  mc_send(
    html = body,
    to = "al@newgraphenvironment.com",
    subject = paste("Table", test_tag),
    to_self = TRUE,
    sig = FALSE
  )

  Sys.sleep(5)

  results <- gmailr::gm_messages(
    search = paste0("subject:", test_tag),
    num_results = 1
  )
  ids <- gmailr::gm_id(results)
  expect_true(length(ids) > 0, info = "Table email not found")
})

test_that("mc_md_send auto-creates labels when YAML has new label name", {
  # Use a fresh, unique label name that doesn't yet exist in Gmail.
  fresh_label <- paste0("mc-fresh-label-", format(Sys.time(), "%Y%m%d-%H%M%S"))

  # Confirm pre-state: label does NOT exist yet
  existing_pre <- gmailr::gm_labels()$labels
  pre_names <- vapply(existing_pre, function(l) l$name, character(1))
  expect_false(fresh_label %in% pre_names,
               info = "Fresh test label unexpectedly already exists")

  # Cleanup defer — runs even if test fails midway
  withr::defer({
    # Re-fetch labels in case the test created the label
    labels_now <- gmailr::gm_labels()$labels
    match <- Filter(function(l) identical(l$name, fresh_label), labels_now)
    if (length(match) > 0) {
      tryCatch(gmailr::gm_delete_label(match[[1]]$id),
               error = function(e) NULL)
    }
  })

  # Build draft with new label name in YAML; mc_md_send dispatches with
  # default labels_create = TRUE → mc_label_ensure → gm_create_label
  draft_path <- tempfile(fileext = ".md")
  writeLines(c(
    "---",
    "to: al@newgraphenvironment.com",
    paste0("subject: YAML auto-create ", test_tag),
    paste0("labels: [", fresh_label, "]"),
    "---",
    "body"
  ), draft_path)
  withr::defer(unlink(draft_path))

  thread_id <- mc_md_send(draft_path)
  Sys.sleep(3)

  expect_false(is.null(thread_id), info = "mc_md_send did not return a thread_id")

  # Label should now exist in Gmail
  labels_post <- gmailr::gm_labels()$labels
  post_match <- Filter(function(l) identical(l$name, fresh_label), labels_post)
  expect_equal(length(post_match), 1L,
               info = "Auto-created label not found in Gmail after mc_md_send")

  # And it should be attached to the draft thread
  thread <- gmailr::gm_thread(id = thread_id)
  msg_labels <- unlist(lapply(thread$messages, function(m) m$labelIds))
  expect_true(
    post_match[[1]]$id %in% msg_labels,
    info = "Auto-created label not applied to draft thread"
  )
})

# --- The HTML body mc builds, read back from Gmail (#10, #35, #42, #43) ------

# Leaf MIME parts of a Gmail message payload
mime_leaves <- function(p) {
  if (length(p$parts)) do.call(c, lapply(p$parts, mime_leaves)) else list(p)
}
part_header <- function(part, name) {
  for (h in part$headers) if (tolower(h$name) == tolower(name)) return(h$value)
  NA_character_
}
# A visible PNG, so a person looking at the message can see where it landed
inline_png <- function() {
  f <- tempfile(fileext = ".png")
  grDevices::png(f, width = 240, height = 80)
  graphics::par(mar = c(0, 0, 0, 0))
  graphics::plot.new()
  graphics::rect(0, 0, 1, 1, col = "#2c7fb8", border = NA)
  graphics::text(0.5, 0.5, "mc inline image", col = "white", cex = 1.6)
  grDevices::dev.off()
  f
}
# The HTML of a message as it was sent
html_part <- function(part) {
  if (identical(part$mimeType, "text/html")) return(mc:::decode_part(part$body$data)$text)
  for (p in part$parts) if (!is.null(html <- html_part(p))) return(html)
  NULL
}
# Payload of the first message in a thread
sent_payload <- function(thread_id) {
  Sys.sleep(3)
  gmailr::gm_thread(id = thread_id)$messages[[1]]$payload
}
expect_inline_part <- function(payload, cid) {
  imgs <- Filter(function(p) identical(p$mimeType, "image/png"), mime_leaves(payload))
  expect_length(imgs, 1)
  expect_identical(part_header(imgs[[1]], "Content-Id"), paste0("<", cid, ">"))
  expect_match(part_header(imgs[[1]], "Content-Disposition"), "^inline")
}

test_that("mc_send from a .md file with the signature: header, links, tables and image arrive", {
  img <- inline_png()
  md <- tempfile(fileext = ".md")
  writeLines(c(
    "# Email to self - path test",
    "",
    "---",
    "",
    paste0("Path test ", test_tag, ". ", test_meta),
    "",
    "See [the mc docs](https://www.newgraphenvironment.com/mc/).",
    "",
    "| Site | Plugs |",
    "|:-----|------:|",
    "| Nechako | 4000 |",
    "",
    '<p><img src="cid:card" width="240" alt="mc inline test image"></p>'
  ), md)
  withr::defer(unlink(c(md, img)))

  thread_id <- mc_send(
    path = md,
    to = "al@newgraphenvironment.com",
    subject = paste("Path", test_tag),
    to_self = TRUE,
    sig = TRUE,
    inline_images = c(card = img)
  )
  expect_false(is.null(thread_id), info = "mc_send did not return a thread_id")

  payload <- sent_payload(thread_id)
  html <- html_part(payload)

  # Header above --- stripped, signature appended
  expect_false(grepl("path test", html, fixed = TRUE))
  expect_match(html, "New Graph Environment Ltd.", fixed = TRUE)
  # Link opens in a new tab
  expect_match(
    html,
    '<a href="https://www.newgraphenvironment.com/mc/" target="_blank" rel="noopener noreferrer">',
    fixed = TRUE
  )
  # Each table declaration once; aligned cells styled
  table_tag <- regmatches(html, regexpr("<table[^>]*>", html))
  expect_equal(sum(gregexpr("border-collapse", table_tag, fixed = TRUE)[[1]] > 0), 1)
  expect_match(html, '<th align="left" style="border: 1px solid #ddd; padding: 8px;">', fixed = TRUE)
  expect_match(html, '<td align="right" style="border: 1px solid #ddd; padding: 8px;">', fixed = TRUE)
  # Image arrives as an inline part named by its Content-ID
  expect_match(html, 'src="cid:card"', fixed = TRUE)
  expect_inline_part(payload, "card")
})

test_that("mc_md_send carries frontmatter inline_images with the default signature", {
  img <- inline_png()
  md <- tempfile(fileext = ".md")
  writeLines(c(
    "---",
    "to: al@newgraphenvironment.com",
    paste0("subject: Frontmatter image ", test_tag),
    "inline_images:",
    paste0("  map: ", img),
    "---",
    "",
    paste0("Frontmatter image test. ", test_meta),
    "",
    '<p><img src="cid:map" width="240" alt="mc inline test image"></p>'
  ), md)
  withr::defer(unlink(c(md, img)))

  thread_id <- mc_md_send(md)
  expect_false(is.null(thread_id), info = "mc_md_send did not return a thread_id")

  payload <- sent_payload(thread_id)
  html <- html_part(payload)
  expect_match(html, "New Graph Environment Ltd.", fixed = TRUE)
  expect_inline_part(payload, "map")
})

# --- Drafts by id, drafts in threads, draft search (#49, #50, #51, #55) -------
# Every draft made here is deleted in withr::defer() by the id mc returned.

delete_draft_later <- function(id, envir = parent.frame()) {
  withr::defer(tryCatch(gmailr::gm_delete_draft(id), error = function(e) NULL),
               envir = envir)
}
draft_header <- function(draft_id, name) {
  extract_header(gmailr::gm_draft(draft_id)$message, name)
}
draft_text <- function(draft_id) mc:::message_body(gmailr::gm_draft(draft_id)$message)$text

test_that("mc_draft returns a draft id, and replacing by it keeps the id", {
  subj <- paste("Replace", test_tag)
  r1 <- mc_draft(html = "<p>first body</p>", to = "al@newgraphenvironment.com",
                 subject = subj, sig = FALSE)
  delete_draft_later(r1$draft_id)
  expect_true(is.character(r1$draft_id) && nzchar(r1$draft_id))
  r2 <- mc_draft(html = "<p>second body</p>", to = "al@newgraphenvironment.com",
                 subject = subj, sig = FALSE, draft_id = r1$draft_id)
  expect_equal(r2$draft_id, r1$draft_id)
  expect_false(identical(r2$message_id, r1$message_id))
  expect_match(draft_text(r1$draft_id), "second body", fixed = TRUE)

  # #50: a draft search finds this draft and only drafts matching the query
  Sys.sleep(3)
  found <- mc_message_find(paste0('subject:"', subj, '"'), status = "draft")
  expect_equal(nrow(found), 1)
  expect_equal(found$status, "draft")
  expect_equal(found$message_id, r2$message_id)
})

test_that("a stale draft id warns and creates a new draft; a malformed id errors", {
  subj <- paste("Stale", test_tag)
  r1 <- mc_draft(html = "<p>x</p>", to = "al@newgraphenvironment.com",
                 subject = subj, sig = FALSE)
  gmailr::gm_delete_draft(r1$draft_id)
  expect_warning(
    r2 <- mc_draft(html = "<p>y</p>", to = "al@newgraphenvironment.com",
                   subject = subj, sig = FALSE, draft_id = r1$draft_id),
    "not found"
  )
  delete_draft_later(r2$draft_id)
  expect_false(identical(r2$draft_id, r1$draft_id))
  # A4: a message id passed as a draft id is not "not found"; record what it is
  bad <- tryCatch(
    mc_draft(html = "<p>z</p>", to = "al@newgraphenvironment.com",
             subject = subj, sig = FALSE, draft_id = "1a1a3d39782240d9"),
    warning = function(w) paste("WARNING:", conditionMessage(w)),
    error = function(e) paste("ERROR:", conditionMessage(e))
  )
  message("A4 malformed id -> ", if (is.list(bad)) "created" else bad)
  if (is.list(bad)) delete_draft_later(bad$draft_id)
  expect_true(is.character(bad) || is.list(bad))
})

test_that("an attachment over 5 MB survives create and replace through the JSON route", {
  big <- tempfile(fileext = ".bin")
  writeBin(as.raw(sample.int(256, 8e6, replace = TRUE) - 1L), big)
  subj <- paste("Big", test_tag)
  r1 <- mc_draft(html = "<p>big</p>", to = "al@newgraphenvironment.com",
                 subject = subj, sig = FALSE, attachments = big)
  delete_draft_later(r1$draft_id)
  # A1: the replace goes through PUT drafts/{id} with a JSON body
  r2 <- mc_draft(html = "<p>big again</p>", to = "al@newgraphenvironment.com",
                 subject = subj, sig = FALSE, attachments = big,
                 draft_id = r1$draft_id)
  expect_equal(r2$draft_id, r1$draft_id)
  d <- gmailr::gm_draft(r1$draft_id)
  sizes <- vapply(d$message$payload$parts, function(p) p$body$size %||% 0, numeric(1))
  expect_gt(max(sizes), 7.9e6)
})

test_that("a draft with thread_id lands in the thread with reply headers, and stays on replace", {
  thread_id <- env$test_thread_id
  skip_if(is.null(thread_id), "no test thread")
  subj <- paste("Sent", test_tag)
  r1 <- mc_draft(html = "<p>threaded draft</p>", to = "al@newgraphenvironment.com",
                 subject = subj, sig = FALSE, thread_id = thread_id)
  delete_draft_later(r1$draft_id)
  expect_equal(r1$thread_id, thread_id)
  expect_match(draft_header(r1$draft_id, "Subject"), "^Re: Sent ")
  expect_match(draft_header(r1$draft_id, "In-Reply-To"), "^<.+>$")
  expect_match(draft_header(r1$draft_id, "References"), "<.+>")

  # A2: replacing it, with the thread, keeps it in the thread
  r2 <- mc_draft(html = "<p>threaded draft, edited</p>", to = "al@newgraphenvironment.com",
                 subject = subj, sig = FALSE, thread_id = thread_id,
                 draft_id = r1$draft_id)
  expect_equal(r2$thread_id, thread_id)
  expect_match(draft_header(r1$draft_id, "In-Reply-To"), "^<.+>$")

  # #49: the thread reads the draft once, as a draft
  Sys.sleep(3)
  th <- mc_thread_read(thread_id, drafts = TRUE)
  expect_equal(sum(th$status == "draft" & grepl("edited", th$body)), 1)
  expect_false(any(grepl("threaded draft", mc_thread_read(thread_id)$body)))
  expect_false(grepl("threaded draft", mc_thread_body_latest(thread_id, status = "sent")))

  # A2, other half: an explicit to_self replace sends no threadId; record where it lands
  r3 <- mc_draft(html = "<p>self copy</p>", to = "al@newgraphenvironment.com",
                 subject = subj, sig = FALSE, thread_id = thread_id,
                 draft_id = r1$draft_id, to_self = TRUE)
  message("A2 PUT without threadId -> thread ", r3$thread_id,
          if (identical(r3$thread_id, thread_id)) " (kept)" else " (moved)")
  expect_equal(r3$draft_id, r1$draft_id)
})

test_that("labels on a replaced draft", {
  label_name <- paste0("mc-replace-label-", format(Sys.time(), "%Y%m%d-%H%M%S"))
  label_id <- gmailr::gm_create_label(label_name)$id
  withr::defer(tryCatch(gmailr::gm_delete_label(label_id), error = function(e) NULL))
  subj <- paste("Label replace", test_tag)
  r1 <- mc_draft(html = "<p>a</p>", to = "al@newgraphenvironment.com",
                 subject = subj, sig = FALSE, labels = label_name)
  delete_draft_later(r1$draft_id)
  r2 <- mc_draft(html = "<p>b</p>", to = "al@newgraphenvironment.com",
                 subject = subj, sig = FALSE, labels = label_name,
                 draft_id = r1$draft_id)
  expect_true(label_id %in% unlist(gmailr::gm_draft(r2$draft_id)$message$labelIds))
  # A3: a replace without labels; record whether the label survives
  r3 <- mc_draft(html = "<p>c</p>", to = "al@newgraphenvironment.com",
                 subject = subj, sig = FALSE, draft_id = r1$draft_id)
  kept <- label_id %in% unlist(gmailr::gm_draft(r3$draft_id)$message$labelIds)
  message("A3 label after a replace without labels -> ", if (kept) "kept" else "dropped")
  expect_equal(r3$draft_id, r1$draft_id)
})

test_that("mc_md_draft run twice replaces its own draft; mc_md_send leaves it", {
  p <- tempfile(fileext = ".md")
  writeLines(c("---", "to: al@newgraphenvironment.com",
               paste0("subject: MD replace ", test_tag), "sig: false", "---",
               "First body."), p)
  r1 <- mc_md_draft(p)
  delete_draft_later(r1$draft_id)
  expect_equal(mc_md_meta(p)$draft_id, r1$draft_id)
  r2 <- mc_md_draft(p)
  expect_equal(r2$draft_id, r1$draft_id)
  expect_equal(sum(grepl("^draft_id:", readLines(p))), 1)
  expect_equal(readLines(p)[7], "First body.")
  # The real mc_send, with draft_id in the frontmatter (review B1)
  expect_message(mc_md_send(p, to_self = TRUE), "still in Gmail")
})
