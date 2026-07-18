## Incremental update: pick up newly-released comments without redownloading.
##
## regulations.gov releases this docket's comments in rolling batches, so the
## docket total grows over time. Run this script whenever you want to catch up.
##
## What it does:
##   1. Archives the current comments_metadata.rds (timestamped) and forces a
##      fresh Phase 1 re-scan so newly-released comment IDs are discovered.
##   2. Runs the normal pipeline. Phase 2 SKIPS every comment already saved in
##      comments/, so only genuinely new comments are fetched. Phase 3 rebuilds
##      comments_full.rds / .csv from all files on disk (old + new).
##
## Cost: ~30-60 min for the metadata re-scan, plus full text for only the NEW
## comments (~4s each). Existing comments are never re-downloaded.
##
## Only run this when no other download is already in progress.

suppressMessages({library(dotenv); library(httr2)})

# Quick before/after count so you can see how many new comments were released.
dotenv::load_dot_env(".env")
k <- Sys.getenv("REGULATIONS_API_KEY")
current_total <- request("https://api.regulations.gov/v4/comments") |>
  req_url_query(`filter[docketId]` = "OMB-2026-0034", `page[size]` = 5, api_key = k) |>
  req_retry(max_tries = 5) |> req_perform() |> resp_body_json() |> (\(x) x$meta$totalElements)()

have <- length(list.files("comments", pattern = "[.]rds$"))
message(sprintf("Released now: %d | already downloaded: %d | new to fetch: ~%d",
  current_total, have, max(0, current_total - have)))

if (file.exists("comments_metadata.rds")) {
  archive <- paste0("comments_metadata_", format(Sys.time(), "%Y%m%d_%H%M%S"), ".rds")
  file.rename("comments_metadata.rds", archive)
  message("Archived old metadata to ", archive)
}

# Re-scan metadata (Phase 1), download only new comments (Phase 2), recombine (Phase 3).
source("code/download_comments.R")
