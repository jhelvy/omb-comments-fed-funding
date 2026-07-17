# bakeoff.R
# ---------------------------------------------------------------------------
# Runs BOTH providers (Claude Haiku 4.5 and GPT-4o mini) over the same random
# sample of comments so you can decide which to trust. Same taxonomy/prompt as
# the full run (code/classify_common.R). Needs BOTH keys (env or .env).
#
# INCREMENTAL: model predictions are cached in data/bakeoff_comparison.parquet.
# Raising BAKEOFF_N reuses everything already classified and only runs the new
# comments (e.g. going 100 -> 300 classifies just 200 more).
#
# It writes a BLIND per-field label sheet (one CSV per field): you read each
# comment and record YOUR OWN judgment, without seeing what the models said, so
# your labels aren't anchored to them. score_bakeoff.R then reveals the model
# predictions and reports each model's accuracy against your labels.
#
#   BAKEOFF_N=300 Rscript code/bakeoff.R      # realtime (default); or BAKEOFF_MODE=batch
# ---------------------------------------------------------------------------

source("code/classify_common.R")
suppressPackageStartupMessages({ library(purrr); library(readr) })

n    <- suppressWarnings(as.integer(Sys.getenv("BAKEOFF_N", "300")))
if (is.na(n)) n <- 300L
mode <- Sys.getenv("BAKEOFF_MODE", "realtime")
comparison_path <- "data/bakeoff_comparison.parquet"
pred_cols <- c("id", paste0(rep(CLASSIFY_FIELDS, each = 2), c("_haiku", "_4omini")))

# dedup = FALSE: the bake-off sample was drawn from the full (non-deduped)
# corpus; keep it that way so seed 123 reproduces the same sheets.
full <- prep_comments(dedup = FALSE)   # id, text, ...

# --- decide what to reuse vs. classify new ----------------------------------
prior <- if (file.exists(comparison_path)) {
  read_parquet(comparison_path) |> filter(id %in% full$id) |> select(any_of(pred_cols))
} else tibble(id = character())

keep_ids <- head(prior$id, n)
need_new <- n - length(keep_ids)
set.seed(123)
pool    <- setdiff(full$id, keep_ids)
new_ids <- if (need_new > 0 && length(pool) > 0) sample(pool, min(need_new, length(pool))) else character()

message(sprintf("Target N=%d: reusing %d already-classified, running %d new  [%s].",
                n, length(keep_ids), length(new_ids), mode))

# --- classify the new comments (both providers) -----------------------------
classify_ids <- function(ids) {
  todo    <- full |> filter(id %in% ids)
  prompts <- build_prompts(todo$text)
  runp <- function(provider) {
    message(sprintf("  running %s ...", provider))
    chat <- build_chat(provider)
    res <- if (mode == "batch") {
      batch_chat_structured(chat, prompts = prompts,
                            path = sprintf("data/bakeoff_%s.json", provider),
                            type = classify_type, include_cost = TRUE)
    } else {
      parallel_chat_structured(chat, prompts = prompts,
                               type = classify_type, include_cost = TRUE)
    }
    as_tibble(res)
  }
  a <- runp("anthropic"); o <- runp("openai")
  out <- tibble(id = todo$id)
  for (f in CLASSIFY_FIELDS) {
    out[[paste0(f, "_haiku")]]  <- a[[f]]
    out[[paste0(f, "_4omini")]] <- o[[f]]
  }
  attr(out, "cost") <- c(haiku = sum(a$cost %||% 0, na.rm = TRUE),
                         omini = sum(o$cost %||% 0, na.rm = TRUE))
  out
}
new_pred <- if (length(new_ids) > 0) classify_ids(new_ids) else NULL

# --- combined predictions -> comparison parquet (N rows) --------------------
new_keep <- if (!is.null(new_pred)) select(new_pred, any_of(pred_cols)) else NULL
pred <- bind_rows(prior |> filter(id %in% keep_ids), new_keep)
comparison <- pred |> left_join(transmute(full, id, text = str_trunc(text, 200)), by = "id")
for (f in CLASSIFY_FIELDS) {
  comparison[[paste0(f, "_agree")]] <-
    tolower(as.character(comparison[[paste0(f, "_haiku")]])) ==
    tolower(as.character(comparison[[paste0(f, "_4omini")]]))
}
write_parquet(comparison, comparison_path)

agreement <- tibble(
  field = CLASSIFY_FIELDS,
  agreement_pct = round(100 * map_dbl(CLASSIFY_FIELDS,
    \(f) mean(comparison[[paste0(f, "_agree")]], na.rm = TRUE)), 1)
)
cat(sprintf("\n=== Per-field agreement (Haiku vs 4o-mini), N = %d ===\n", nrow(comparison)))
print(as.data.frame(agreement), row.names = FALSE)

# --- blind per-field label sheets -------------------------------------------
enum_vals <- list(
  stance          = c("oppose", "support", "mixed", "unclear"),
  commenter_type  = c("individual", "researcher_academic", "student", "healthcare",
                      "industry_business", "nonprofit_advocacy", "government", "other"),
  primary_concern = c("political_review", "termination", "funding_cuts",
                      "foreign_collaboration", "cost_restrictions", "dei_gender",
                      "admin_burden", "other"),
  personal_impact = c("TRUE", "FALSE"),
  intensity       = c("mild", "moderate", "strong")
)
text_full <- full |> filter(id %in% comparison$id) |> transmute(id, text = str_trunc(text, 1500))

for (f in CLASSIFY_FIELDS) {
  csv  <- sprintf("data/bakeoff_label_%s.csv", f)
  ycol <- paste0("your_", f)
  sheet <- tibble(id = comparison$id) |> left_join(text_full, by = "id")
  sheet[[ycol]] <- NA_character_
  if (file.exists(csv)) {                      # preserve labels you already entered
    prevl <- read_csv(csv, show_col_types = FALSE)
    if (ycol %in% names(prevl)) {
      prior_vals <- prevl[[ycol]][match(sheet$id, prevl$id)]
      sheet[[ycol]] <- ifelse(!is.na(prior_vals), as.character(prior_vals), sheet[[ycol]])
    }
  }
  write_csv(sheet[, c("id", ycol, "text")], csv)
}
write_csv(
  tibble(field = names(enum_vals),
         allowed_values = map_chr(enum_vals, \(v) paste(v, collapse = " | "))),
  "data/bakeoff_label_legend.csv"
)

# --- disagreements-only adjudication sheets (fast path) ---------------------
# Only the rows where the two models differ, WITH each model's answer shown, so
# you can adjudicate quickly. Fill `your_<field>` with the correct value.
# score_bakeoff.R reads labels from EITHER the blind or the adjudication sheet.
for (f in CLASSIFY_FIELDS) {
  csv  <- sprintf("data/bakeoff_adjudicate_%s.csv", f)
  ycol <- paste0("your_", f)
  adj <- comparison |>
    filter(!.data[[paste0(f, "_agree")]]) |>
    transmute(id,
              haiku_says     = as.character(.data[[paste0(f, "_haiku")]]),
              gpt4omini_says = as.character(.data[[paste0(f, "_4omini")]])) |>
    left_join(text_full, by = "id")
  adj[[ycol]] <- NA_character_
  if (file.exists(csv)) {                       # preserve labels you already entered
    prevl <- read_csv(csv, show_col_types = FALSE)
    if (ycol %in% names(prevl)) {
      prior_vals <- prevl[[ycol]][match(adj$id, prevl$id)]
      adj[[ycol]] <- ifelse(!is.na(prior_vals), as.character(prior_vals), adj[[ycol]])
    }
  }
  write_csv(adj[, c("id", "haiku_says", "gpt4omini_says", ycol, "text")], csv)
}

if (!is.null(new_pred)) {
  co <- attr(new_pred, "cost")
  cat(sprintf("\nNew-run cost (%d comments) — Haiku: $%.4f   4o-mini: $%.4f\n",
              length(new_ids), co[["haiku"]], co[["omini"]]))
}
cat("\nBlind sheets       -> data/bakeoff_label_<field>.csv       (unbiased: fill `your_<field>`)\n")
cat("Adjudication sheets -> data/bakeoff_adjudicate_<field>.csv  (fast: models shown, only disagreements)\n")
cat("Allowed values     -> data/bakeoff_label_legend.csv\n")
cat("Then               -> Rscript code/score_bakeoff.R\n")
