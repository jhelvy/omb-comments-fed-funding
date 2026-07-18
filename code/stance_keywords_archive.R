# stance_keywords_archive.R
# ---------------------------------------------------------------------------
# ARCHIVED (Jul 18): the keyword/tone stance heuristic that index.qmd used
# before (and alongside) the LLM classification. Once every comment in the
# corpus carried a GPT-4o-mini label the fallback never fired, so it was
# removed from the report. Kept here for reference / re-validation.
#
# Standalone: reads data/comments_full.parquet (+ the LLM parquets if present),
# scores every comment with the heuristic, and prints the agreement table
# against the LLM labels (last measured: 73.0% agreement; disagreements were
# almost entirely heuristic-"unclear" that the LLM resolved to oppose).
#
#   Rscript code/stance_keywords_archive.R
# ---------------------------------------------------------------------------

suppressPackageStartupMessages({
  library(dplyr)
  library(stringr)
  library(arrow)
})

d <- read_parquet("data/comments_full.parquet")
txt <- tolower(d$comment_clean)

oppose_rx <- paste(
  "\\boppos",
  "\\breject",
  "\\brescind",
  "disagree",
  "against (this|the|omb|omb.?s)? ?(rule|proposal|proposed|regulation|change|omb)",
  "withdraw (this|the) (rule|proposal|proposed|regulation)",
  "must be withdrawn",
  "do not (adopt|implement|finalize|proceed|support)",
  "urge[^.]{0,50}(withdraw|reconsider|reject|not|against|carefully)",
  sep = "|"
)
support_rx <- paste(
  "support (this|the) (rule|proposed|proposal|change|regulation|reform)",
  # the dominant pro-rule form letter: "I support the Office of Management and
  # Budget's proposed reforms ... I encourage OMB to finalize these reforms"
  "support the (office of management and budget|omb)[’']?s? proposed",
  "(encourage|urge) (the )?omb to finalize",
  "in favor of (this|the) (rule|proposal|change)",
  "\\bi (strongly )?support the propos",
  "applaud",
  "commend",
  "welcome (this|the) (rule|proposal|change)",
  "long overdue",
  "common.?sense reform",
  sep = "|"
)
neg_tone_rx <- paste(
  "catastroph", "disastrous", "dangerous", "harmful", "\\bharm", "destroy",
  "undermine", "devastat", "chilling", "politiciz", "censor", "dismantle",
  "\\bgut\\b", "erode", "threat", "alarming", "misguided", "reckless",
  "deeply (concerned|troubled)", "\\bconcern", "cannot support", "flawed",
  "overreach", "unconstitutional", "arbitrary", "cripple", "jeopard", "stifl",
  "suppress", "terrible", "horrible", "awful", "\\bbad idea", "\\bwrong\\b",
  "mistake", "prejudic", "ignoran", "stall", "silenc", "damag", "setback",
  "falling behind", "negative (impact|effect|consequence)", "fascis",
  "authoritarian", "detrimental",
  sep = "|"
)
pos_tone_rx <- paste(
  "strongly support", "\\bapplaud", "\\bwelcome\\b", "\\bcommend",
  "necessary reform", "long overdue", "reduce.{0,15}burden",
  "improve accountab", "increase.{0,15}transparen", "common.?sense",
  sep = "|"
)

d <- d |>
  mutate(
    oppose_hits  = str_count(txt, oppose_rx),
    support_hits = str_count(txt, support_rx),
    neg_tone     = str_count(txt, neg_tone_rx),
    pos_tone     = str_count(txt, pos_tone_rx)
  )
stance_explicit <- case_when(
  d$oppose_hits > d$support_hits ~ "oppose",
  d$support_hits > d$oppose_hits ~ "support",
  d$oppose_hits > 0 ~ "mixed",
  TRUE ~ NA_character_
)
stance_tone <- case_when(
  d$neg_tone > d$pos_tone ~ "oppose",
  d$pos_tone > d$neg_tone ~ "support",
  TRUE ~ NA_character_
)
d$stance_kw <- coalesce(stance_explicit, stance_tone, "unclear")
d$stance_basis_kw <- case_when(
  !is.na(stance_explicit) ~ "explicit",
  !is.na(stance_tone) ~ "tone",
  TRUE ~ "none"
)

cat("--- keyword stance ---\n")
print(count(d, stance_kw, sort = TRUE))
cat("\n--- basis ---\n")
print(count(d, stance_basis_kw, sort = TRUE))

# Agreement with the LLM labels, if the classification parquets are present.
llm_path <- "data/comments_llm_openai.parquet"
att_path <- "data/comments_llm_openai_attachments.parquet"
if (file.exists(llm_path)) {
  llm <- read_parquet(llm_path) |>
    select(id, llm_stance = stance) |>
    mutate(llm_stance = as.character(llm_stance))
  if (file.exists(att_path)) {
    att <- read_parquet(att_path) |>
      select(id, att_stance = stance) |>
      mutate(att_stance = as.character(att_stance))
    llm <- llm |>
      left_join(att, by = "id") |>
      mutate(llm_stance = coalesce(att_stance, llm_stance)) |>
      select(-att_stance)
  }
  cmp <- d |>
    select(id, stance_kw) |>
    inner_join(llm, by = "id")
  cat(sprintf("\nAgreement with LLM: %.1f%% (n = %s)\n",
              100 * mean(cmp$stance_kw == cmp$llm_stance),
              format(nrow(cmp), big.mark = ",")))
  cat("\n--- disagreement flows ---\n")
  cmp |>
    filter(stance_kw != llm_stance) |>
    count(stance_kw, llm_stance, sort = TRUE) |>
    print()
}
