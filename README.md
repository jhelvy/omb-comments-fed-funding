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
│   └── consolidate.R        #   comments/*.rds -> data/comments_full.parquet
├── comments/                # raw collection: one .rds per comment (untouched)
├── comments_metadata.rds    # Phase-1 scrape output (untouched)
├── data/                    # derived/exported data
│   ├── comments_full.parquet / .rds   # consolidated, HTML-cleaned comments
│   ├── comments_analyzed.parquet      # per-comment flags (written by index.qmd)
│   └── summary_*.csv                  # section / topic / stance summaries
├── plots/                   # exported PNG charts (written by index.qmd)
└── run.log*, enum.log       # scrape logs (part of the collection)
```

## Reproduce

All scripts assume the **project root** as the working directory.

```bash
Rscript code/download_comments.R   # 1. scrape (rolling; or code/update.R for a new batch)
Rscript code/consolidate.R         # 2. collapse raw .rds -> data/comments_full.parquet
quarto render index.qmd            # 3. run the analysis + build the report
```

`index.qmd` does all of the sectioning, topic tagging, and stance scoring
inline from `data/comments_full.parquet` — the raw `comments/` collection is
never touched by the analysis.

## Notes

- **`comments/` is git-ignored** (too large; ~52k files). While the initial
  scrape is still running it is a *symlink* to the live download at
  `~/Downloads/omb/comments`; once the download completes, replace the symlink
  with the real folder — it stays git-ignored either way.
- **Rolling release.** regulations.gov posts this docket's comments in batches,
  so counts grow over time. Re-run steps 2–3 to refresh after a new batch.
- **Stance is a keyword heuristic**, not ground truth (explicit phrases + a
  tone fallback). Directionally reliable but approximate; an LLM classifier over
  `comment_clean` is the recommended upgrade. See the caveat in the report.
- `.env` holds `REGULATIONS_API_KEY` and is never committed.

## Dependencies

```r
install.packages(c("dotenv", "httr2", "jsonlite", "dplyr", "tidyr",
                   "stringr", "forcats", "ggplot2", "arrow", "readr", "knitr"))
```
Plus [Quarto](https://quarto.org) to render the report.
