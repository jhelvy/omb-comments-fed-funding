# consolidate.R
# ---------------------------------------------------------------------------
# Collapse the thousands of per-comment `comments/*.rds` files into a single
# tidy table and write it to `comments_full.parquet` (+ a small .rds copy of
# the same table for quick R loading).
#
# Re-runnable: safe to run repeatedly while the scrape is still going. It just
# reads whatever is currently on disk and rebuilds the combined file.
#
# Run from the PROJECT ROOT (paths below are relative to it):
#   Rscript code/consolidate.R
# ---------------------------------------------------------------------------

suppressPackageStartupMessages({
  library(dplyr)
  library(stringr)
  library(arrow)
})

comments_dir <- "comments"                       # raw collection (untouched)
dir.create("data", showWarnings = FALSE)
out_parquet  <- "data/comments_full.parquet"
out_rds      <- "data/comments_full.rds"

files <- list.files(comments_dir, pattern = "\\.rds$", full.names = TRUE)
message(sprintf("Found %s comment files.", format(length(files), big.mark = ",")))

# Regulations.gov stores comment bodies as HTML fragments (e.g. "<br/>",
# "&sect;200.205", "&ldquo;quoted&rdquo;"). Strip tags and decode the handful
# of entities that actually occur so downstream text matching is clean.
clean_html <- function(x) {
  x <- str_replace_all(x, "<[^>]+>", " ")          # drop tags
  ent <- c("&sect;" = "§", "&amp;" = "&", "&nbsp;" = " ",
           "&ldquo;" = "“", "&rdquo;" = "”",
           "&lsquo;" = "‘", "&rsquo;" = "’",
           "&quot;" = "\"", "&#39;" = "'", "&apos;" = "'",
           "&mdash;" = "—", "&ndash;" = "–",
           "&lt;" = "<", "&gt;" = ">", "&hellip;" = "…")
  for (e in names(ent)) x <- str_replace_all(x, fixed(e), ent[[e]])
  x <- str_replace_all(x, "&#\\d+;", " ")           # any remaining numeric entities
  str_squish(x)
}

# Safe getter: pull a scalar attribute, returning NA when missing/empty/NULL.
g <- function(a, field) {
  v <- a[[field]]
  if (is.null(v) || length(v) == 0) return(NA_character_)
  v <- as.character(v)[1]
  if (is.na(v) || !nzchar(v)) NA_character_ else v
}

extract_one <- function(f) {
  d <- readRDS(f)$data
  a <- d$attributes
  id <- if (!is.null(d$id)) d$id else tools::file_path_sans_ext(basename(f))
  tibble(
    id            = id,
    title         = g(a, "title"),
    first_name    = g(a, "firstName"),
    last_name     = g(a, "lastName"),
    organization  = g(a, "organization"),
    category      = g(a, "category"),
    city          = g(a, "city"),
    state         = g(a, "stateProvinceRegion"),
    country       = g(a, "country"),
    document_type = g(a, "documentType"),
    posted_date   = g(a, "postedDate"),
    receive_date  = g(a, "receiveDate"),
    withdrawn     = g(a, "withdrawn"),
    page_count    = g(a, "pageCount"),
    comment       = g(a, "comment")
  )
}

n    <- length(files)
rows <- vector("list", n)
for (i in seq_len(n)) {
  rows[[i]] <- extract_one(files[i])
  if (i %% 5000 == 0 || i == n) {
    message(sprintf("  ...read %s / %s", format(i, big.mark = ","), format(n, big.mark = ",")))
  }
}

comments <- bind_rows(rows) |>
  mutate(
    posted_date  = as.Date(substr(posted_date, 1, 10)),
    receive_date = as.Date(substr(receive_date, 1, 10)),
    withdrawn    = withdrawn == "TRUE",
    page_count   = suppressWarnings(as.integer(page_count)),
    comment      = ifelse(is.na(comment), "", comment),
    comment_clean = clean_html(comment)
  ) |>
  arrange(id)

# ---------------------------------------------------------------------------
# Attachment substitution: comments whose text is empty or just points to an
# attachment ("See attached file(s)") get comment_clean replaced with the
# extracted attachment text — that is the commenter's real statement, and this
# way every downstream metric (word counts, dedup, classification) uses it.
# Attachment text comes from code/fetch_attachments.R + extract_attachments.R
# (markitdown .md files). Stub rule kept in sync with fetch_attachments.R.
# ---------------------------------------------------------------------------

att_text_dir <- "attachments/text"
MIN_ATT_CHARS <- 100L   # below this the extraction is an unreadable scan

stub_rx <- regex(
  "see (the )?attach|attached (letter|comment|file|document|pdf)|in the attach|attachment for",
  ignore_case = TRUE
)
is_stub <- !nzchar(comments$comment_clean) |
  (str_count(comments$comment_clean, "\\S+") <= 60 &
     str_detect(comments$comment_clean, stub_rx))

read_attachment_text <- function(id) {
  fs <- sort(list.files(att_text_dir, pattern = paste0("^", id, "_\\d+\\.md$"),
                        full.names = TRUE))
  if (length(fs) == 0) return(NA_character_)
  txt <- paste(vapply(
    fs, function(f) paste(readLines(f, warn = FALSE), collapse = "\n"), ""
  ), collapse = "\n\n")
  # markitdown output occasionally contains invalid UTF-8 byte sequences and
  # Unicode noncharacters (U+FFFE/U+FFFF), which break tolower()/regex
  # downstream — strip both.
  txt <- iconv(txt, "UTF-8", "UTF-8", sub = "")
  txt <- str_squish(str_remove_all(txt, "[\\x01-\\x08\\x0b\\x0c\\x0e-\\x1f\\ufff0-\\uffff]"))
  if (is.na(txt) || nchar(txt) < MIN_ATT_CHARS) NA_character_ else txt
}

comments$text_source <- "comment"
if (dir.exists(att_text_dir)) {
  att_txt <- vapply(comments$id[is_stub], read_attachment_text, "")
  hit <- !is.na(att_txt)
  comments$comment_clean[is_stub][hit] <- att_txt[hit]
  comments$text_source[is_stub][hit]   <- "attachment"
  message(sprintf(
    "Attachment substitution: %s of %s stub comments now use their attachment text.",
    format(sum(hit), big.mark = ","), format(sum(is_stub), big.mark = ",")))
} else {
  message("WARN: ", att_text_dir, " not found — stub comments keep their ",
          "placeholder text. Sync attachments/ (pCloud) or run ",
          "code/fetch_attachments.R + code/extract_attachments.R.")
}

comments <- comments |>
  mutate(
    n_char = nchar(comment_clean),
    n_word = str_count(comment_clean, "\\S+")
  )

write_parquet(comments, out_parquet)
saveRDS(comments, out_rds)

message(sprintf(
  "\nWrote %s rows to %s (%s) and %s.",
  format(nrow(comments), big.mark = ","),
  out_parquet,
  format(structure(file.size(out_parquet), class = "object_size"), units = "auto"),
  out_rds
))
