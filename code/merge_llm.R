# merge_llm.R
# ---------------------------------------------------------------------------
# Combines the two providers' full classification runs into one best-of table,
# using the bake-off result (scored against hand labels, Jul 17):
#
#   - stance          -> GPT-4o-mini  (won 8/10 contested rows; Haiku calls
#                        terse opposition "unclear" and misreads sarcasm)
#   - all other fields -> Haiku 4.5   (won every other field decisively)
#
# Inputs (produced by classify_comments.R with CLASSIFY_N=0 under each provider):
#   data/comments_llm_anthropic.parquet
#   data/comments_llm_openai.parquet
# Output:
#   data/comments_llm.parquet   (one row per comment id; n_copies flags form
#                                letters — copies share their representative's
#                                classification)
#
#   Rscript code/merge_llm.R
# ---------------------------------------------------------------------------

suppressPackageStartupMessages({
  library(dplyr); library(arrow)
})

paths <- c(
  anthropic = "data/comments_llm_anthropic.parquet",
  openai    = "data/comments_llm_openai.parquet"
)
missing <- paths[!file.exists(paths)]
if (length(missing)) {
  stop("Missing full-run file(s):\n  ", paste(missing, collapse = "\n  "),
       "\nRun: PROVIDER=<anthropic|openai> CLASSIFY_N=0 Rscript code/classify_comments.R")
}

haiku <- read_parquet(paths["anthropic"])
omini <- read_parquet(paths["openai"])

merged <- haiku |>
  select(-stance) |>
  inner_join(omini |> select(id, stance), by = "id") |>
  relocate(stance, .after = n_copies)

n_lost <- nrow(haiku) - nrow(merged)
if (n_lost > 0) {
  warning(sprintf("%d comments present in the Haiku run but not the OpenAI run were dropped.", n_lost))
}

write_parquet(merged, "data/comments_llm.parquet")
message(sprintf("Wrote %s merged classifications to data/comments_llm.parquet",
                format(nrow(merged), big.mark = ",")))

cat("\n--- stance (4o-mini) ---\n");        print(count(merged, stance, sort = TRUE))
cat("\n--- primary_concern (Haiku) ---\n"); print(count(merged, primary_concern, sort = TRUE))
