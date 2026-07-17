## Handle comments that Phase 2 could not fetch.
##
## A few comment IDs return a permanent HTTP 500 from the detail endpoint
## ("Incorrect result size: expected 1, actual 2") because their backend record
## is duplicated. The main download fails these fast and logs them. This script
## collects every such ID from the run logs, re-attempts the API once (in case
## the backend has since been fixed), saves any that now succeed, and reports
## the ones still broken so they can be recovered another way (e.g. scraping the
## public comment page at https://www.regulations.gov/comment/<id>).

suppressMessages({library(dotenv); library(httr2)})
dotenv::load_dot_env(".env"); api_key <- Sys.getenv("REGULATIONS_API_KEY")
output_dir <- "comments"

# Gather failed IDs from all run logs, minus any already saved.
logs <- list.files("logs", pattern = "^run\\.log", full.names = TRUE)
failed <- unique(unlist(lapply(logs, function(f) {
  ln <- grep("WARN: failed for", readLines(f, warn = FALSE), value = TRUE)
  regmatches(ln, regexpr("OMB-[0-9-]+", ln))
})))
done <- gsub("[.]rds$", "", list.files(output_dir, pattern = "[.]rds$"))
todo <- setdiff(failed, done)
message(sprintf("%d distinct failed IDs, %d still missing", length(failed), length(todo)))
if (length(todo) == 0) { message("Nothing to recover."); quit(save = "no") }

still_broken <- character(0)
for (cid in todo) {
  resp <- request(paste0("https://api.regulations.gov/v4/comments/", cid)) |>
    req_url_query(api_key = api_key) |>
    req_error(is_error = function(resp) FALSE) |>
    req_retry(max_tries = 3, is_transient = function(resp) resp_status(resp) %in% c(429, 502, 503, 504)) |>
    req_throttle(rate = 500 / 3600) |>
    req_perform()
  if (resp_status(resp) == 200) {
    saveRDS(resp_body_json(resp), file.path(output_dir, paste0(cid, ".rds")))
    message("  recovered ", cid)
  } else {
    still_broken <- c(still_broken, cid)
    detail <- tryCatch(resp_body_json(resp)$errors[[1]]$detail, error = function(e) "")
    message(sprintf("  STILL BROKEN %s (HTTP %d: %s)", cid, resp_status(resp), detail))
  }
}

if (length(still_broken) > 0) {
  saveRDS(still_broken, "still_broken_ids.rds")
  message(sprintf("\n%d comment(s) unavailable via the API detail endpoint. IDs saved to still_broken_ids.rds", length(still_broken)))
  message("These can be viewed at https://www.regulations.gov/comment/<id>")
} else {
  message("\nAll previously-failed comments recovered.")
}
