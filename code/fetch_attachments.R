# fetch_attachments.R
# ---------------------------------------------------------------------------
# Downloads the attachment files for comments whose substance lives in an
# attachment rather than the comment text ("See attached file(s)" stubs and
# empty-text comments). Text extraction/classification happens later — this
# script just gets the files on disk.
#
# Three resumable phases:
#   A. GET /v4/comments/{id}/attachments for each target comment
#      -> attachments/meta/{id}.rds       (skips ids already on disk)
#   B. Parse all meta into one index      -> data/attachments_index.csv
#   C. Download every listed fileUrl      -> attachments/files/{id}_{n}.{ext}
#      (skips files already on disk; downloads.regulations.gov is not
#      rate-limited like the API, but Phase A calls count against 1000/hr)
#
# Scope (ATTACH_SCOPE env var):
#   "stubs"    (default) — empty text, or short (<=60 words) text pointing at
#                          an attachment (~1.2k comments; superset of
#                          index.qmd's "attachment stub" bucket)
#   "mentions"           — stubs PLUS longer comments that mention an
#                          attachment (their text already carries the argument;
#                          attachment is supplementary)
#
# Test first, then full:
#   ATTACH_N=5 Rscript code/fetch_attachments.R   # first 5 ids only
#   Rscript code/fetch_attachments.R              # full run (~1.3h in Phase A)
# ---------------------------------------------------------------------------

suppressPackageStartupMessages({
  library(dotenv)
  library(httr2)
  library(dplyr)
  library(stringr)
  library(arrow)
})

dotenv::load_dot_env(".env")
api_key <- Sys.getenv("REGULATIONS_API_KEY")
if (api_key == "" || api_key == "your_key_here") stop("Set REGULATIONS_API_KEY in .env")

scope  <- Sys.getenv("ATTACH_SCOPE", "stubs")
test_n <- suppressWarnings(as.integer(Sys.getenv("ATTACH_N", "0")))
if (is.na(test_n)) test_n <- 0L

meta_dir   <- "attachments/meta"
file_dir   <- "attachments/files"
index_file <- "data/attachments_index.csv"
dir.create(meta_dir, recursive = TRUE, showWarnings = FALSE)
dir.create(file_dir, recursive = TRUE, showWarnings = FALSE)

api_get <- function(endpoint) {
  request(paste0("https://api.regulations.gov/v4/", endpoint)) |>
    req_url_query(`api_key` = api_key) |>
    req_retry(
      max_tries        = 6,
      retry_on_failure = TRUE,
      backoff          = ~ min(30, 2^.x),
      is_transient     = function(resp) resp_status(resp) %in% c(429, 502, 503, 504)
    ) |>
    req_throttle(rate = 900 / 3600) |>
    req_perform() |>
    resp_body_json()
}

# ---------------------------------------------------------------------------
# Target comments: text is absent or just points to an attachment
# ---------------------------------------------------------------------------

d <- read_parquet("data/comments_full.parquet") |>
  select(id, comment_clean)

stub_rx <- regex(
  "see (the )?attach|attached (letter|comment|file|document|pdf)|in the attach|attachment for",
  ignore_case = TRUE
)
d <- d |>
  mutate(
    words    = str_count(comment_clean, "\\S+"),
    is_empty = !nzchar(comment_clean),
    is_stub  = is_empty | (words <= 60 & str_detect(comment_clean, stub_rx)),
    mentions = str_detect(comment_clean, regex("attach", ignore_case = TRUE))
  )

target_ids <- switch(scope,
  stubs    = d$id[d$is_stub],
  mentions = d$id[d$is_stub | d$mentions],
  stop("ATTACH_SCOPE must be 'stubs' or 'mentions'")
)
target_ids <- sort(target_ids)
if (test_n > 0) {
  target_ids <- head(target_ids, test_n)
  message(sprintf("TEST MODE: first %d ids only.", test_n))
}
message(sprintf("Scope '%s': %s target comments.",
                scope, format(length(target_ids), big.mark = ",")))

# ---------------------------------------------------------------------------
# Phase A: attachment metadata per comment (resumable, repeat passes)
# ---------------------------------------------------------------------------

message("--- Phase A: fetching attachment listings ---")
pass <- 0
repeat {
  pass <- pass + 1
  done_ids <- gsub("\\.rds$", "", list.files(meta_dir, pattern = "\\.rds$"))
  todo_ids <- setdiff(target_ids, done_ids)
  message(sprintf("Pass %d: %d to fetch, %d already done",
                  pass, length(todo_ids), sum(target_ids %in% done_ids)))
  if (length(todo_ids) == 0) break

  failed <- 0L
  for (i in seq_along(todo_ids)) {
    cid <- todo_ids[[i]]
    if (i %% 100 == 0) message(sprintf("  Listing %d / %d", i, length(todo_ids)))
    result <- tryCatch(
      api_get(paste0("comments/", cid, "/attachments")),
      error = function(e) {
        message("  WARN: failed for ", cid, " — ", conditionMessage(e))
        NULL
      }
    )
    if (!is.null(result)) {
      saveRDS(result, file.path(meta_dir, paste0(cid, ".rds")))
    } else {
      failed <- failed + 1L
    }
  }
  message(sprintf("Pass %d complete: %d failures", pass, failed))
  if (failed == length(todo_ids)) {
    message("No progress this pass — stopping Phase A with ", failed, " unresolved.")
    break
  }
}

# ---------------------------------------------------------------------------
# Phase B: flatten listings into one index (one row per comment x file format)
# ---------------------------------------------------------------------------

message("--- Phase B: building attachment index ---")

null_na <- function(x) if (is.null(x)) NA_character_ else as.character(x)

meta_files <- file.path(meta_dir, paste0(target_ids, ".rds"))
meta_files <- meta_files[file.exists(meta_files)]

index <- bind_rows(lapply(meta_files, function(f) {
  x   <- readRDS(f)
  cid <- gsub("\\.rds$", "", basename(f))
  if (length(x$data) == 0) {           # "see attached" but nothing attached
    return(tibble(comment_id = cid, attachment_id = NA_character_))
  }
  bind_rows(lapply(x$data, function(att) {
    a   <- att$attributes
    fmt <- a$fileFormats
    if (is.null(fmt) || length(fmt) == 0) {   # restricted/removed attachment
      return(tibble(
        comment_id      = cid,
        attachment_id   = att$id,
        doc_order       = a$docOrder %||% NA_integer_,
        title           = null_na(a$title),
        restrict_reason = null_na(a$restrictReasonType),
        file_url        = NA_character_
      ))
    }
    bind_rows(lapply(fmt, function(ff) tibble(
      comment_id      = cid,
      attachment_id   = att$id,
      doc_order       = a$docOrder %||% NA_integer_,
      title           = null_na(a$title),
      restrict_reason = null_na(a$restrictReasonType),
      file_url        = null_na(ff$fileUrl),
      format          = null_na(ff$format),
      size            = as.integer(ff$size %||% NA)
    )))
  }))
}))

index <- index |>
  mutate(
    ext       = ifelse(is.na(file_url), NA_character_, tools::file_ext(file_url)),
    file_name = ifelse(is.na(file_url), NA_character_,
                       sprintf("%s_%d.%s", comment_id, doc_order, ext))
  )
write.csv(index, index_file, row.names = FALSE)
cat("\n--- attachment file types ---\n")
index |>
  filter(!is.na(file_url)) |>
  count(ext, sort = TRUE) |>
  mutate(pct = sprintf("%.1f%%", 100 * n / sum(n))) |>
  as.data.frame() |>
  print(row.names = FALSE)
message(sprintf(
  "Index: %s comments listed; %s downloadable files; %s with no attachment; %s restricted.",
  format(length(unique(index$comment_id)), big.mark = ","),
  format(sum(!is.na(index$file_url)), big.mark = ","),
  sum(is.na(index$attachment_id)),
  sum(!is.na(index$attachment_id) & is.na(index$file_url))
))

# ---------------------------------------------------------------------------
# Phase C: download the files (resumable)
# ---------------------------------------------------------------------------

message("--- Phase C: downloading files ---")

dl <- index |> filter(!is.na(file_url))
dl$dest <- file.path(file_dir, dl$file_name)
todo <- dl[!file.exists(dl$dest), , drop = FALSE]
message(sprintf("%d to download, %d already on disk", nrow(todo), sum(file.exists(dl$dest))))

failed_dl <- 0L
for (i in seq_len(nrow(todo))) {
  if (i %% 100 == 0) message(sprintf("  File %d / %d", i, nrow(todo)))
  ok <- tryCatch({
    request(todo$file_url[[i]]) |>
      # downloads.regulations.gov 403s the default R/curl user agent but
      # serves the (public) files to browser UAs
      req_user_agent(paste0("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) ",
                            "AppleWebKit/537.36 (KHTML, like Gecko) ",
                            "Chrome/126.0 Safari/537.36")) |>
      req_retry(max_tries = 5, retry_on_failure = TRUE,
                backoff = ~ min(30, 2^.x)) |>
      req_throttle(rate = 2) |>          # politeness only; not the API limit
      req_perform(path = todo$dest[[i]])
    TRUE
  }, error = function(e) {
    message("  WARN: download failed for ", todo$file_name[[i]], " — ",
            conditionMessage(e))
    FALSE
  })
  if (!ok) {
    failed_dl <- failed_dl + 1L
    if (file.exists(todo$dest[[i]])) file.remove(todo$dest[[i]])  # no partials
  }
}

n_disk <- length(list.files(file_dir))
message(sprintf("Done. %d files on disk in %s (%d download failures this run).",
                n_disk, file_dir, failed_dl))
