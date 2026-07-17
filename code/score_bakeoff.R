# score_bakeoff.R
# ---------------------------------------------------------------------------
# Reads your blind per-field label sheets (data/bakeoff_label_<field>.csv, where
# you filled in `your_<field>`) and scores BOTH models against your judgments,
# field by field. Model predictions come from data/bakeoff_comparison.parquet.
# No API calls.
#
#   Rscript code/score_bakeoff.R
# ---------------------------------------------------------------------------

suppressPackageStartupMessages({
  library(dplyr); library(readr); library(arrow); library(purrr)
})

fields <- c("stance", "commenter_type", "primary_concern", "personal_impact", "intensity")
norm   <- function(x) tolower(trimws(as.character(x)))

cmp <- read_parquet("data/bakeoff_comparison.parquet")

# Pull `your_<field>` labels from EITHER the blind or the adjudication sheet
# (whichever you filled in), combined and de-duplicated by comment id.
read_labels <- function(f) {
  ycol  <- paste0("your_", f)
  files <- sprintf(c("data/bakeoff_label_%s.csv", "data/bakeoff_adjudicate_%s.csv"), f)
  parts <- list()
  for (fp in files) if (file.exists(fp)) {
    df <- read_csv(fp, show_col_types = FALSE)
    if (ycol %in% names(df)) parts[[fp]] <- transmute(df, id, y = norm(.data[[ycol]]))
  }
  if (!length(parts)) return(NULL)
  bind_rows(parts) |>
    filter(!is.na(y), !y %in% c("", "na")) |>
    distinct(id, .keep_all = TRUE)
}

score_field <- function(f) {
  lab <- read_labels(f)
  if (is.null(lab) || nrow(lab) == 0) return(NULL)

  j <- lab |>
    left_join(
      cmp |> transmute(id,
                       h = norm(.data[[paste0(f, "_haiku")]]),
                       o = norm(.data[[paste0(f, "_4omini")]])),
      by = "id"
    )
  if (nrow(j) == 0) return(NULL)

  disagree <- j |> filter(h != o)              # rows where the models differ
  tibble(
    field          = f,
    n_labeled      = nrow(j),
    haiku_acc      = round(100 * mean(j$h == j$y), 1),
    omini_acc      = round(100 * mean(j$o == j$y), 1),
    both_wrong_pct = round(100 * mean(j$h != j$y & j$o != j$y), 1),
    # head-to-head on the rows where they disagree (who's right more often):
    n_disagree     = nrow(disagree),
    haiku_wins     = sum(disagree$h == disagree$y),
    omini_wins     = sum(disagree$o == disagree$y)
  )
}

res <- map(fields, score_field) |> compact() |> bind_rows()

if (nrow(res) == 0) {
  stop("No labels found yet. Fill `your_<field>` in data/bakeoff_label_*.csv first.")
}

cat("=== Model accuracy vs YOUR labels (per field) ===\n")
print(as.data.frame(res |> select(field, n_labeled, haiku_acc, omini_acc, both_wrong_pct)),
      row.names = FALSE)

cat("\n=== Head-to-head on rows where the models DISAGREE ===\n")
cat("(who matched your label on the contested rows)\n")
print(as.data.frame(res |> select(field, n_disagree, haiku_wins, omini_wins)),
      row.names = FALSE)

overall <- res |>
  summarise(
    haiku = round(100 * weighted.mean(haiku_acc / 100, n_labeled), 1),
    omini = round(100 * weighted.mean(omini_acc / 100, n_labeled), 1)
  )
cat(sprintf("\nOverall (label-weighted across fields) — Haiku: %.1f%%   4o-mini: %.1f%%\n",
            overall$haiku, overall$omini))
