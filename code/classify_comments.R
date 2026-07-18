# classify_comments.R
# ---------------------------------------------------------------------------
# LLM classification of the OMB-2026-0034 comments via ellmer's structured
# Batch API support. One pass extracts several fields per comment (stance, who
# wrote it, what they focus on, etc.). Taxonomy + prompt live in
# code/classify_common.R.
#
# Uses the provider's *Message Batch API* (batch_chat_structured) — 50% cheaper
# than real-time, async (results within ~1h, up to 24h), and RESUMABLE:
# progress is checkpointed to `path`, so re-running picks up where it left off.
#
# Requires the provider's API key in the environment (or .env):
#   ANTHROPIC_API_KEY=sk-ant-...      (PROVIDER=anthropic, default)
#   OPENAI_API_KEY=sk-...             (PROVIDER=openai)
#
# SAFETY: defaults to a small TEST sample so you can eyeball quality before
# spending on the full ~52k. Set CLASSIFY_N=0 for the full run.
#
#   PROVIDER=anthropic CLASSIFY_N=25 Rscript code/classify_comments.R  # test
#   PROVIDER=openai    CLASSIFY_N=0  Rscript code/classify_comments.R  # full, 4o-mini
# ---------------------------------------------------------------------------

source("code/classify_common.R")

provider <- Sys.getenv("PROVIDER", "anthropic")
test_n   <- suppressWarnings(as.integer(Sys.getenv("CLASSIFY_N", "25")))
if (is.na(test_n)) test_n <- 25L

# Dedup: identical comments (mass form letters) are classified ONCE — the
# representative row carries n_copies; results are expanded back to every
# comment id at the end via dedup_map().
d <- prep_comments()

batch_path  <- sprintf("data/classify_batch_%s.json", provider)
out_parquet <- sprintf("data/comments_llm_%s.parquet", provider)

if (test_n > 0 && test_n < nrow(d)) {
  set.seed(42)
  d <- slice_sample(d, n = test_n)
  batch_path  <- sub("\\.json$", "_test.json", batch_path)
  out_parquet <- sub("\\.parquet$", "_test.parquet", out_parquet)
  message(sprintf("[%s] TEST MODE: %s comments. Set CLASSIFY_N=0 for the full run.",
                  provider, test_n))
} else {
  message(sprintf("[%s] FULL RUN: %s unique texts (covering %s comments).",
                  provider, format(nrow(d), big.mark = ","),
                  format(sum(d$n_copies), big.mark = ",")))
}

chat    <- build_chat(provider)
prompts <- build_prompts(d$text)

# OpenAI caps a batch input file at 200MB; 45k+ structured requests exceed it
# (each JSONL line repeats the schema). Submit in chunks, each with its own
# resumable checkpoint, and row-bind the results in order.
CHUNK_SIZE <- 15000L
chunks <- split(seq_along(prompts), ceiling(seq_along(prompts) / CHUNK_SIZE))
message(sprintf("Submitting %d batch chunk(s) (async; may take a while)...",
                length(chunks)))
res <- bind_rows(lapply(seq_along(chunks), function(i) {
  chunk_path <- if (length(chunks) == 1) batch_path else {
    sub("\\.json$", sprintf("_%02d.json", i), batch_path)
  }
  message(sprintf("--- chunk %d/%d (%s prompts) -> %s",
                  i, length(chunks),
                  format(length(chunks[[i]]), big.mark = ","), chunk_path))
  as_tibble(batch_chat_structured(
    chat, prompts = prompts[chunks[[i]]], path = chunk_path,
    type = classify_type, include_tokens = TRUE, include_cost = TRUE
  ))
}))

res_unique <- bind_cols(tibble(rep_id = d$id), res)

# Expand unique-text results back to one row per comment id. Every comment
# inherits its representative's classification; n_copies flags form letters.
out <- dedup_map() |>
  inner_join(res_unique, by = "rep_id") |>
  mutate(form_letter = n_copies >= FORM_LETTER_MIN) |>
  relocate(id, rep_id, n_copies, form_letter)
write_parquet(out, out_parquet)

message(sprintf("\nWrote %s comments (%s unique texts classified) to %s.",
                format(nrow(out), big.mark = ","),
                format(nrow(res_unique), big.mark = ","), out_parquet))
if ("cost" %in% names(res_unique)) {
  message(sprintf("Total cost: $%.2f", sum(res_unique$cost, na.rm = TRUE)))
}
cat("\n--- stance (split by form letter) ---\n")
print(count(out, stance, form_letter, sort = TRUE))
cat("\n--- commenter_type ---\n");  print(count(out, commenter_type, sort = TRUE))
cat("\n--- primary_concern ---\n"); print(count(out, primary_concern, sort = TRUE))
