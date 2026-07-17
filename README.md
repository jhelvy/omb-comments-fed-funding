# OMB-2026-0034 Public Comments

Download and analysis of the public comments submitted to regulations.gov
docket **OMB-2026-0034**, OMB's proposed *Regulation for Federal Financial
Assistance* (a binding rewrite of 2 CFR Part 200).

The analysis report is **[`index.qmd`](index.qmd)** → renders to `index.html`
(intended for GitHub Pages). It is fully reproducible from the consolidated
comment data.

## Data

The large data files are **not** committed to git (see `.gitignore`) and are
hosted separately:

- **Raw comments** (`comments/`, one `.rds` per comment) — *[pCloud link TBD]*
- **Consolidated `comments_full.parquet`** (all comments, cleaned) — *[pCloud link TBD]*

Download `comments_full.parquet` into `data/` to render the report, or download
the raw `comments/` collection to run the full pipeline from scratch. The small
`data/summary_*.csv` files (section / topic / stance counts) *are* committed.

## Repository layout

```
.
├── index.qmd                # the analysis report (text + code, renders to HTML)
├── code/                    # all R scripts (run from the project ROOT)
│   ├── download_comments.R  #   scrape: metadata + full text -> comments/
│   ├── update.R             #   incremental catch-up when a new batch posts
│   ├── fetch_missing.R      #   re-attempt comments that hit the API 500 bug
│   ├── enumerate_days.R     #   completeness check (day-granular ID enumeration)
│   ├── consolidate.R        #   comments/*.rds -> data/comments_full.parquet
│   ├── classify_common.R    #   shared taxonomy/prompt/chat builder for the LLM scripts
│   ├── classify_comments.R  #   LLM batch classify (PROVIDER toggle) -> data/comments_llm_*.parquet
│   ├── bakeoff.R            #   Haiku vs GPT-4o mini (incremental; blind per-field label sheets)
│   └── score_bakeoff.R      #   per-field accuracy of each model vs your labels (bakeoff_label_*.csv)
├── comments/                # raw collection: one .rds per comment (untouched)
├── comments_metadata.rds    # Phase-1 scrape output (untouched)
├── data/                    # derived/exported data
│   ├── comments_full.parquet / .rds   # consolidated, HTML-cleaned comments
│   ├── comments_analyzed.parquet      # per-comment flags (written by index.qmd)
│   └── summary_*.csv                  # section / topic / stance summaries
├── plots/                   # exported PNG charts (written by index.qmd)
└── logs/                     # scrape + enumeration logs (git-ignored)
```

## Reproduce

All scripts assume the **project root** as the working directory.

```bash
Rscript code/download_comments.R   # 1. scrape (rolling; or code/update.R for a new batch)
Rscript code/consolidate.R         # 2. collapse raw .rds -> data/comments_full.parquet
quarto render index.qmd            # 3. keyword analysis + build the report

# 4. (optional) LLM classification — needs an API key for the chosen provider
CLASSIFY_N=25 Rscript code/classify_comments.R                 # test, Haiku (default)
PROVIDER=openai CLASSIFY_N=25 Rscript code/classify_comments.R # test, GPT-4o mini
CLASSIFY_N=0  Rscript code/classify_comments.R                 # full docket
BAKEOFF_N=300 Rscript code/bakeoff.R                           # compare both (real-time; incremental)
#   -> fill `your_<field>` in each data/bakeoff_label_<field>.csv
#      (allowed values in data/bakeoff_label_legend.csv), then:
Rscript code/score_bakeoff.R                                   # per-field accuracy vs your labels
```

`bakeoff.R` defaults to `BAKEOFF_MODE=realtime` (parallel calls — right for a
small sample). The classifier's full run uses the cheaper async Batch API;
`BAKEOFF_MODE=batch` is available too but can sit queued a long time, so it's
not the default for the bake-off.

The classifier has a `PROVIDER` toggle (`anthropic` → Claude Haiku 4.5, the
default; `openai` → GPT-4o mini). Both go through the same
`batch_chat_structured()` path and the same taxonomy (`code/classify_common.R`),
writing to `data/comments_llm_<provider>.parquet`. Full-docket cost is roughly
**~$24 (Haiku)** vs **~$3.40 (4o-mini)** at batch pricing. `code/bakeoff.R`
runs both on one fixed sample and reports per-field agreement + stance
disagreements (needs both keys) so you can pick on evidence, not price alone.

`index.qmd` does all of the sectioning, topic tagging, and keyword-based stance
scoring inline from `data/comments_full.parquet` — the raw `comments/`
collection is never touched by the analysis.

`code/classify_comments.R` is the higher-quality stance measure: it uses
[ellmer](https://ellmer.tidyverse.org/)'s `batch_chat_structured()` (the
Anthropic Message Batches API, 50% off, resumable) to have **Claude Haiku** read
each comment and return structured fields — `stance`, `commenter_type`,
`primary_concern`, `personal_impact`, `affiliation`, `intensity` — to
`data/comments_llm_<provider>.parquet`. It defaults to a 25-comment test
sample; set `CLASSIFY_N=0` for the full run.

## Notes

- **`comments/` is git-ignored** (too large; ~52k files). It is now a real
  folder in the repo (52,302 `.rds` files) — not committed via git, so it must
  be synced separately when moving machines (see pCloud). The `logs/` folder is
  git-ignored the same way.
- **Rolling release.** regulations.gov posts this docket's comments in batches,
  so counts grow over time. Re-run steps 2–3 to refresh after a new batch.
- **Two stance measures.** The report's keyword stance (explicit phrases + tone
  fallback) is fast and free but approximate. `code/classify_comments.R` is the
  higher-quality LLM measure — use it as the authoritative one and the keyword
  pass as a cheap baseline to compare against.
- `.env` holds `REGULATIONS_API_KEY` and `ANTHROPIC_API_KEY`; never committed.

## Dependencies

```r
install.packages(c("dotenv", "httr2", "jsonlite", "dplyr", "tidyr",
                   "stringr", "forcats", "ggplot2", "arrow", "readr", "knitr",
                   "ellmer"))
```
Plus [Quarto](https://quarto.org) to render the report.
