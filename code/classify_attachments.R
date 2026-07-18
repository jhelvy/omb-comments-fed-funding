# classify_attachments.R
# ---------------------------------------------------------------------------
# Classifies the comments whose text was substituted from an attachment
# (text_source == "attachment" in data/comments_full.parquet — see
# consolidate.R). The main full-corpus run (classify_comments.R) labeled these
# from their stub text ("See attached file(s)") — mostly "unclear" — so this
# small batch re-classifies them from the real attachment text.
#
# Output: data/comments_llm_attachments.parquet (one row per substituted
# comment id). index.qmd overlays these labels over the main run's.
#
#   PROVIDER=openai Rscript code/classify_attachments.R
# ---------------------------------------------------------------------------

source("code/classify_common.R")

provider <- Sys.getenv("PROVIDER", "openai")

# Attachments are long letters — allow more text than the main run's 8k so the
# classifier sees past the letterhead/intro. Cost is trivial at ~1.1k docs.
MAX_CHARS <- 12000L

d <- read_parquet("data/comments_full.parquet") |>
  filter(text_source == "attachment") |>
  mutate(text = str_trunc(comment_clean, MAX_CHARS, ellipsis = " [...]"))

# Dedup identical attachment texts (rare, but campaigns exist here too).
d <- d |>
  mutate(key = dedup_key(comment_clean)) |>
  group_by(key) |>
  mutate(rep_id = min(id), n_copies = n()) |>
  ungroup()
reps <- d |> filter(id == rep_id)

message(sprintf("[%s] %s attachment-substituted comments; %s unique texts.",
                provider, format(nrow(d), big.mark = ","),
                format(nrow(reps), big.mark = ",")))

chat    <- build_chat(provider)
prompts <- build_prompts(reps$text)

res <- as_tibble(batch_chat_structured(
  chat, prompts = prompts,
  path = sprintf("data/classify_batch_%s_attach.json", provider),
  type = classify_type, include_tokens = TRUE, include_cost = TRUE
))

res_unique <- bind_cols(tibble(rep_id = reps$id), res)
out <- d |>
  select(id, rep_id, n_copies) |>
  inner_join(res_unique, by = "rep_id") |>
  mutate(form_letter = n_copies >= FORM_LETTER_MIN) |>
  relocate(id, rep_id, n_copies, form_letter)
write_parquet(out, sprintf("data/comments_llm_%s_attachments.parquet", provider))

message(sprintf("\nWrote %s rows (%s unique texts) to data/comments_llm_%s_attachments.parquet.",
                format(nrow(out), big.mark = ","),
                format(nrow(res_unique), big.mark = ","), provider))
if ("cost" %in% names(res_unique)) {
  message(sprintf("Total cost: $%.2f", sum(res_unique$cost, na.rm = TRUE)))
}
cat("\n--- stance ---\n");          print(count(out, stance, sort = TRUE))
cat("\n--- commenter_type ---\n");  print(count(out, commenter_type, sort = TRUE))
cat("\n--- primary_concern ---\n"); print(count(out, primary_concern, sort = TRUE))
