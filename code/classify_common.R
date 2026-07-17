# classify_common.R
# ---------------------------------------------------------------------------
# Shared taxonomy, system prompt, and provider-aware chat builder for the LLM
# classification scripts. Sourced by classify_comments.R and bakeoff.R so the
# two can never drift. Run everything from the PROJECT ROOT.
# ---------------------------------------------------------------------------

suppressPackageStartupMessages({
  library(ellmer)
  library(dplyr)
  library(stringr)
  library(arrow)
})

# Provider -> model. Edit here to change which model each provider uses.
MODELS <- list(
  anthropic = "claude-haiku-4-5",
  openai    = "gpt-4o-mini"
)

# --- what to extract (edit these enums to re-tune the taxonomy) --------------
classify_type <- type_object(
  stance = type_enum(
    c("oppose", "support", "mixed", "unclear"),
    "Overall stance toward the proposed rule. 'mixed' = supports some parts and opposes others; 'unclear' = no discernible position."
  ),
  commenter_type = type_enum(
    c("individual", "researcher_academic", "student", "healthcare",
      "industry_business", "nonprofit_advocacy", "government", "other", "unclear"),
    "Who the commenter appears to be, based on how they self-identify. 'individual' = a private citizen with no stated professional affiliation to the topic; 'unclear' = the text gives no basis to tell (e.g. a bare name or attachment stub)."
  ),
  primary_concern = type_enum(
    c("political_review", "termination", "funding_cuts", "foreign_collaboration",
      "cost_restrictions", "dei_gender", "unscientific_ideological",
      "admin_burden", "other"),
    paste(
      "The single provision the comment focuses on most:",
      "political_review = political/appointee override of merit/peer review (§200.205);",
      "termination = discretionary termination 'in the national interest' (§200.340);",
      "funding_cuts = general loss/reduction of research funding;",
      "foreign_collaboration = limits on international collaboration (§200.220);",
      "cost_restrictions = limits on publication/conference/membership/indirect costs;",
      "dei_gender = DEI, gender, or abortion-related restrictions;",
      "unscientific_ideological = the rule injects ideology/politics into science or is anti-science, argued in general terms rather than about one provision;",
      "admin_burden = paperwork/compliance/administrative burden."
    )
  ),
  personal_impact = type_boolean(
    "TRUE if the commenter says the rule would directly affect them, their work, or their institution (not just general opinion)."
  ),
  affiliation = type_string(
    "The organization, university, or agency the commenter names as their affiliation, or an empty string if none is stated.",
    required = FALSE
  ),
  intensity = type_enum(
    c("mild", "moderate", "strong", "unclear"),
    "How strongly the stance is expressed, from measured (mild) to impassioned/absolute (strong). 'unclear' = no discernible stance to rate."
  )
)

# Enum fields that can be compared exactly across providers (affiliation is
# free text, so it's excluded from agreement scoring in the bake-off).
CLASSIFY_FIELDS <- c("stance", "commenter_type", "primary_concern",
                     "personal_impact", "intensity")

# --- shared instructions (cached across all requests) -----------------------
classify_system_prompt <- paste(
  "You are analyzing public comments submitted to U.S. regulations.gov docket",
  "OMB-2026-0034, the Office of Management and Budget's proposed 'Regulation for",
  "Federal Financial Assistance'. This rule rewrites 2 CFR Part 200 (the Uniform",
  "Guidance for federal grants) from non-binding guidance into binding regulation,",
  "and adds provisions on political/appointee review of grant merit review",
  "(§200.205), discretionary termination of grants 'in the national interest'",
  "(§200.340), limits on foreign collaboration (§200.220), and restrictions on",
  "what grant funds may pay for (publication/open-access, conferences, memberships).",
  "The comment period drew a large, mostly critical response from the research and",
  "university community.",
  "\n\nFor each comment, classify it according to the provided schema. Judge stance",
  "toward THE RULE specifically — many commenters express support for science or",
  "researchers while opposing the rule; that is 'oppose'. Base every field only on",
  "the comment's text; do not infer beyond what is written.",
  sep = " "
)

# --- helpers ----------------------------------------------------------------

# A "form letter" is any text shared verbatim by at least this many comments.
# Used to bucket results summaries (index.qmd keeps a copy in sync).
FORM_LETTER_MIN <- 10L

# Normalize text for duplicate detection: case- and whitespace-insensitive,
# otherwise exact. Deliberately NOT fuzzy — template variants with personal
# additions can differ on fields like personal_impact, so they are classified
# individually.
dedup_key <- function(x) trimws(gsub("[[:space:]]+", " ", tolower(x)))

# id -> representative id for every comment sharing the same normalized text.
# Deterministic (representative = lowest id in the group), so it never needs to
# be stored: the same parquet always yields the same map.
dedup_map <- function(parquet = "data/comments_full.parquet") {
  read_parquet(parquet, col_select = c("id", "comment_clean")) |>
    filter(nzchar(comment_clean)) |>
    mutate(key = dedup_key(comment_clean)) |>
    group_by(key) |>
    mutate(rep_id = min(id), n_copies = n()) |>
    ungroup() |>
    select(id, rep_id, n_copies)
}

# Load comments and truncate long ones to bound token cost. With dedup = TRUE
# (the default), returns one row per unique normalized text — the
# representative comment — with `n_copies` saying how many comments share it.
# Join classification results back to all ids via dedup_map().
prep_comments <- function(parquet = "data/comments_full.parquet",
                          max_chars = 8000L, dedup = TRUE) {
  d <- read_parquet(parquet) |>
    filter(nzchar(comment_clean)) |>
    mutate(text = str_trunc(comment_clean, max_chars, ellipsis = " [...]"))
  if (!dedup) return(d)
  d |>
    inner_join(dedup_map(parquet), by = "id") |>
    filter(id == rep_id) |>
    select(-rep_id)
}

# ellmer's batch/parallel functions want a *list* of prompts, not a vector.
build_prompts <- function(text) as.list(paste0("Public comment:\n\n", text))

# Build a provider-specific chat object, erroring clearly if the key is unset.
build_chat <- function(provider = c("anthropic", "openai")) {
  provider <- match.arg(provider)
  key <- switch(provider, anthropic = "ANTHROPIC_API_KEY", openai = "OPENAI_API_KEY")
  if (Sys.getenv(key) == "" &&
      requireNamespace("dotenv", quietly = TRUE) && file.exists(".env")) {
    dotenv::load_dot_env(".env")
  }
  if (Sys.getenv(key) == "") {
    stop(sprintf("Set %s (env var or .env) to use provider '%s'.", key, provider))
  }
  if (provider == "anthropic") {
    chat_anthropic(model = MODELS$anthropic,
                   system_prompt = classify_system_prompt, cache = "1h")
  } else {
    chat_openai(model = MODELS$openai, system_prompt = classify_system_prompt)
  }
}
