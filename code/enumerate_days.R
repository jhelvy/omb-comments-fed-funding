## Definitive completeness check: enumerate every listable comment ID at
## day granularity (all days are < 10k, so counts are consistent and there is
## no 40-page cap), union them, and diff against comments_metadata.rds to find
## the exact IDs we are missing.

suppressMessages({library(dotenv); library(httr2); library(dplyr)})
load_dot_env(".env"); api_key <- Sys.getenv("REGULATIONS_API_KEY")

api_get <- function(...) {
  request("https://api.regulations.gov/v4/comments") |>
    req_url_query(..., `filter[docketId]` = "OMB-2026-0034",
      `page[size]` = 250, sort = "documentId", api_key = api_key) |>
    req_retry(max_tries = 8, retry_on_failure = TRUE, backoff = ~ min(60, 2^.x),
      is_transient = function(resp) resp_status(resp) %in% c(429,500,502,503,504)) |>
    req_throttle(rate = 900 / 3600) |> req_perform() |> resp_body_json()
}
parse_meta <- function(items) {
  bind_rows(lapply(items, function(x) {
    as.data.frame(lapply(x$attributes, function(v) if (is.null(v)) NA_character_ else as.character(v)),
      stringsAsFactors = FALSE) |> mutate(id = x$id)
  }))
}
fetch_day <- function(day) {
  first <- api_get(`filter[postedDate][ge]` = day, `filter[postedDate][le]` = day, `page[number]` = 1)
  pages <- first$meta$totalPages; total <- first$meta$totalElements
  if (total == 0) return(NULL)
  parts <- vector("list", pages); parts[[1]] <- first$data
  for (p in seq_len(pages)[-1]) {
    parts[[p]] <- api_get(`filter[postedDate][ge]` = day, `filter[postedDate][le]` = day, `page[number]` = p)$data
  }
  df <- parse_meta(unlist(parts, recursive = FALSE))
  df <- df[!duplicated(df$id), , drop = FALSE]
  message(sprintf("  %s: reported %d, got %d unique", day, total, nrow(df)))
  df
}

days <- format(seq(as.Date("2026-05-27"), as.Date("2026-07-14"), by = "day"), "%Y-%m-%d")
message("Enumerating ", length(days), " days at day granularity...")
all_days <- bind_rows(lapply(days, fetch_day))
all_days <- all_days[!duplicated(all_days$id), , drop = FALSE]
message(sprintf("Enumerated %d unique IDs across all days", nrow(all_days)))

m <- readRDS("comments_metadata.rds")
missing <- setdiff(all_days$id, m$id)   # listable but not in our metadata
extra   <- setdiff(m$id, all_days$id)   # in our metadata but not listable now
message(sprintf("missing (in enumeration, not metadata): %d", length(missing)))
message(sprintf("extra   (in metadata, not enumeration): %d", length(extra)))

saveRDS(all_days, "enumerated_full_metadata.rds")
saveRDS(missing, "missing_ids.rds")
if (length(missing) > 0) { message("Missing IDs:"); print(missing) }
