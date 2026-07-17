library(dotenv)
library(httr2)
library(jsonlite)
library(dplyr)

# Load API key from .env
dotenv::load_dot_env(".env")
api_key <- Sys.getenv("REGULATIONS_API_KEY")
if (api_key == "" || api_key == "your_key_here") stop("Set REGULATIONS_API_KEY in .env")

docket_id  <- "OMB-2026-0034"
page_size  <- 250
output_dir <- "comments"
meta_file  <- "comments_metadata.rds"
text_file  <- "comments_full.rds"
# Wide bounds are fine — the recursive splitter narrows as needed
start_date <- as.Date("2026-01-01")
end_date   <- Sys.Date()

# regulations.gov caps every query at 40 pages (10,000 results).
# fetch_range() detects this and splits the date window in half recursively
# until each sub-window fits within the cap.
API_PAGE_LIMIT <- 40

dir.create(output_dir, showWarnings = FALSE)

# ── Inspect API metadata before a full run (swap docket_id as needed) ───────
# dotenv::load_dot_env(".env")
# library(httr2)
# request("https://api.regulations.gov/v4/comments") |>
#   req_url_query(
#     `filter[docketId]` = "OMB-2026-0034",
#     `page[size]`       = 250,
#     `page[number]`     = 1,
#     `api_key`          = Sys.getenv("REGULATIONS_API_KEY")
#   ) |>
#   req_perform() |>
#   resp_body_json() |>
#   _$meta
# ────────────────────────────────────────────────────────────────────────────

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

null_na <- function(x) if (is.null(x)) NA_character_ else as.character(x)

api_get <- function(endpoint, ...) {
  request(paste0("https://api.regulations.gov/v4/", endpoint)) |>
    req_url_query(..., `api_key` = api_key) |>
    req_retry(
      max_tries        = 6,
      retry_on_failure = TRUE,                       # also retry connection errors
      backoff          = ~ min(30, 2^.x),            # exponential, capped at 30s
      # Retry only genuinely transient gateway/rate errors. NOT 500: this API
      # returns a permanent 500 ("Incorrect result size: expected 1, actual 2")
      # for a handful of comments with duplicated backend records — retrying
      # those just stalls the run for minutes each. They fail fast and are
      # handled separately (see fetch_missing.R).
      is_transient     = function(resp) resp_status(resp) %in% c(429, 502, 503, 504)
    ) |>
    req_throttle(rate = 900 / 3600) |>  # stay under 1000/hr limit
    req_perform() |>
    resp_body_json()
}

fetch_page <- function(start, end, page_num) {
  api_get("comments",
    `filter[docketId]`       = docket_id,
    `filter[postedDate][ge]` = format(start, "%Y-%m-%d"),
    `filter[postedDate][le]` = format(end,   "%Y-%m-%d"),
    `page[size]`             = page_size,
    `page[number]`           = page_num,
    # documentId is unique, so it gives a stable ordering across pages. The
    # default sort has day-level ties that shuffle between page requests,
    # silently dropping and duplicating records during deep pagination.
    sort                     = "documentId"
  )
}

parse_meta <- function(items) {
  bind_rows(lapply(items, function(x) {
    as.data.frame(
      lapply(x$attributes, function(v) if (is.null(v)) NA_character_ else as.character(v)),
      stringsAsFactors = FALSE
    ) |> mutate(id = x$id)
  }))
}

# Recursively fetch all comments in [start, end].
# If a window hits the 10k API cap, split it in half and recurse.
fetch_range <- function(start, end, depth = 0) {
  indent <- strrep("  ", depth)
  first  <- fetch_page(start, end, 1)
  total  <- first$meta$totalElements
  pages  <- first$meta$totalPages

  message(sprintf("%s[%s → %s] %d comments, %d pages",
    indent, format(start, "%Y-%m-%d"), format(end, "%Y-%m-%d"), total, pages))

  if (total == 0) return(NULL)

  if (pages >= API_PAGE_LIMIT) {
    span <- as.numeric(end - start)
    if (span < 1) {
      warning(sprintf("Single day %s exceeds 10k — capturing first 10k only",
        format(start, "%Y-%m-%d")))
      # Fall through and get what we can
    } else {
      mid <- start + floor(span / 2)
      return(bind_rows(
        fetch_range(start,   mid,   depth + 1),
        fetch_range(mid + 1, end,   depth + 1)
      ))
    }
  }

  # Within cap: paginate all pages, then verify the window is complete.
  # The search index shifts slightly between throttled page requests, so a
  # window occasionally comes back a few records short. Re-page and union
  # until we have every unique id the window claims (`total`), or give up
  # after a few tries (a persistent residual means those ids are unlistable,
  # e.g. withdrawn comments the API counts but won't return).
  ids_seen <- character(0)
  df_parts <- list()
  attempt  <- 0
  repeat {
    attempt <- attempt + 1
    page_data <- vector("list", pages)
    page_data[[1]] <- if (attempt == 1) first$data else fetch_page(start, end, 1)$data
    for (i in seq_len(pages)[-1]) {
      page_data[[i]] <- fetch_page(start, end, i)$data
    }
    df <- parse_meta(unlist(page_data, recursive = FALSE))
    new <- df[!(df$id %in% ids_seen), , drop = FALSE]
    df_parts[[length(df_parts) + 1]] <- new
    ids_seen <- c(ids_seen, new$id)

    if (length(ids_seen) >= total || attempt >= 4) break
    message(sprintf("%s  window short (%d/%d unique) — re-paging (attempt %d)",
      indent, length(ids_seen), total, attempt + 1))
  }
  if (length(ids_seen) < total) {
    message(sprintf("%s  window settled at %d/%d unique after %d attempts",
      indent, length(ids_seen), total, attempt))
  }
  bind_rows(df_parts)
}

# ---------------------------------------------------------------------------
# Phase 1: Collect all comment metadata via recursive date-range splitting
# ---------------------------------------------------------------------------

if (file.exists(meta_file)) {
  message("Loading existing metadata from ", meta_file)
  all_meta <- readRDS(meta_file)
} else {
  message("--- Phase 1: Fetching comment listing ---")
  all_meta <- fetch_range(start_date, end_date)

  # Reconcile against the docket's reported total before trusting the list.
  reported_total <- fetch_page(start_date, end_date, 1)$meta$totalElements
  n_rows <- nrow(all_meta)
  all_meta <- all_meta[!duplicated(all_meta$id), , drop = FALSE]
  n_unique <- nrow(all_meta)
  gap <- reported_total - n_unique
  message(sprintf("Phase 1: %d rows fetched, %d unique, %d reported by API (gap %d)",
    n_rows, n_unique, reported_total, gap))

  # Per-window verification already re-pages any short window, so a residual
  # gap here is records the API counts but won't list (withdrawn/embargoed).
  # Accept a small residual; a large gap means something is actually broken.
  if (gap > 50) {
    stop(sprintf("INCOMPLETE: %d unique < %d reported. Missing %d — not saving.",
      n_unique, reported_total, gap))
  }
  if (gap > 0) {
    message(sprintf("NOTE: %d id(s) counted but not listable (likely withdrawn) — proceeding with %d.",
      gap, n_unique))
  }

  saveRDS(all_meta, meta_file)
  message(sprintf("Phase 1 done: %d comments saved to %s", n_unique, meta_file))
}

# ---------------------------------------------------------------------------
# Phase 2: Download full comment text for each ID (resumable)
# ---------------------------------------------------------------------------

message("--- Phase 2: Fetching full comment text ---")

# Repeat resume passes until every ID is on disk. A comment that still errors
# after the in-request retries is left for the next pass rather than lost.
pass <- 0
repeat {
  pass <- pass + 1
  done_ids <- gsub("\\.rds$", "", list.files(output_dir, pattern = "\\.rds$"))
  todo_ids <- setdiff(all_meta$id, done_ids)
  message(sprintf("Pass %d: %d to fetch, %d already done",
    pass, length(todo_ids), length(done_ids)))
  if (length(todo_ids) == 0) break

  failed <- 0L
  for (i in seq_along(todo_ids)) {
    cid <- todo_ids[[i]]
    if (i %% 500 == 0) message(sprintf("  Comment %d / %d", i, length(todo_ids)))

    result <- tryCatch(
      api_get(paste0("comments/", cid)),
      error = function(e) {
        message("  WARN: failed for ", cid, " — ", conditionMessage(e))
        NULL
      }
    )

    if (!is.null(result)) {
      saveRDS(result, file.path(output_dir, paste0(cid, ".rds")))
    } else {
      failed <- failed + 1L
    }
  }

  message(sprintf("Pass %d complete: %d failures", pass, failed))
  # Stop if a whole pass made zero progress (all remaining IDs erroring) to
  # avoid an infinite loop; otherwise loop to retry the stragglers.
  if (failed == length(todo_ids)) {
    message("No progress this pass — stopping Phase 2 with ", failed, " unresolved.")
    break
  }
}

# ---------------------------------------------------------------------------
# Phase 3: Combine into a single flat file
# ---------------------------------------------------------------------------

message("--- Phase 3: Combining into ", text_file, " ---")

comment_files <- list.files(output_dir, pattern = "\\.rds$", full.names = TRUE)

combined <- bind_rows(lapply(comment_files, function(f) {
  x     <- readRDS(f)
  attrs <- x$data$attributes
  data.frame(
    id                  = x$data$id,
    title               = null_na(attrs$title),
    comment             = null_na(attrs$comment),
    firstName           = null_na(attrs$firstName),
    lastName            = null_na(attrs$lastName),
    organization        = null_na(attrs$organization),
    city                = null_na(attrs$city),
    stateProvinceRegion = null_na(attrs$stateProvinceRegion),
    country             = null_na(attrs$country),
    postedDate          = null_na(attrs$postedDate),
    stringsAsFactors    = FALSE
  )
}))

saveRDS(combined, text_file)
write.csv(combined, sub("\\.rds$", ".csv", text_file), row.names = FALSE)
message(sprintf("Done. %d comments saved to %s / .csv", nrow(combined), text_file))
