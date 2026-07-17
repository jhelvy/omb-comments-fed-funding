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
  message(sprintf("[%s] FULL RUN: %s comments.",
                  provider, format(nrow(d), big.mark = ",")))
}

chat    <- build_chat(provider)
prompts <- build_prompts(d$text)

message("Submitting batch (async; may take a while)...")
res <- batch_chat_structured(
  chat, prompts = prompts, path = batch_path, type = classify_type,
  include_tokens = TRUE, include_cost = TRUE
)

out <- bind_cols(tibble(id = d$id), as_tibble(res))
write_parquet(out, out_parquet)

message(sprintf("\nWrote %s classified comments to %s.", nrow(out), out_parquet))
if ("cost" %in% names(out)) {
  message(sprintf("Total cost: $%.2f", sum(out$cost, na.rm = TRUE)))
}
cat("\n--- stance ---\n");          print(count(out, stance, sort = TRUE))
cat("\n--- commenter_type ---\n");  print(count(out, commenter_type, sort = TRUE))
cat("\n--- primary_concern ---\n"); print(count(out, primary_concern, sort = TRUE))
