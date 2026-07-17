# OMB Comment Downloader

## Goal

Download and analyze all public comments submitted to the regulations.gov docket **OMB-2026-0034**.

**Currently retrievable: 52,312 comments** (of 52,322 the API lists; the 10-comment
gap is unlistable withdrawn/removed records — proven via day-granular enumeration
and per-day count sums, so 52,312 is complete for the *current release*).

**On disk now: 52,302 `.rds` files in `comments/`.** The remaining 10 hit the
permanent HTTP 500 backend bug (duplicated records) — run `code/fetch_missing.R`
to re-attempt them. Phase 2 is otherwise complete for the current release.

**IMPORTANT — this is a rolling, partial release.** The docket page reports
**496,769 "Comments Received"**, but only ~52k are posted/available so far.
regulations.gov releases this docket's comments in batches, so the available count
**will grow over time**. The ~444k gap is submissions
received but not yet individually posted (mass form-letter campaigns posted as
consolidated/sampled documents, plus comments still under moderation). Those
un-posted comments are **not retrievable from any public endpoint** until the
agency posts them.

To catch up after a new batch is released, run **`update.R`** — it re-scans metadata
and downloads ONLY new comments (existing `comments/*.rds` are skipped, never
re-fetched). No full redownload is ever needed.

## Current Status (handoff)

- **Scrape:** 52,302 of 52,312 on disk (10 pending via `fetch_missing.R`).
  `comments_full.rds/.csv` at root are current (Jul 17); `data/comments_full.parquet`
  is older (Jul 16) — **re-run `code/consolidate.R`** to refresh it, then re-render `index.qmd`.
- **Bake-off:** sheets generated, **0 rows labeled yet**. Fill `your_<field>` in
  `data/bakeoff_adjudicate_<field>.csv` (214 disagreement rows total; allowed values
  in `data/bakeoff_label_legend.csv`), then `Rscript code/score_bakeoff.R` for the
  per-field winner. Then fold the chosen model's LLM fields into the report + blog.
- **Rolling release:** don't re-scrape yet; run `code/update.R` when a new batch posts.

## Key Files

All R scripts live in `code/` and are run from the **project root**
(e.g. `Rscript code/download_comments.R`); their relative paths assume that.

- `code/download_comments.R` — main scrape script (run with `source()` or `Rscript`)
- `code/update.R` — incremental catch-up when a new batch of comments is released (only fetches new ones)
- `code/fetch_missing.R` — re-attempts comments that hit the permanent HTTP 500 backend bug (reads failed IDs from `logs/run.log*`)
- `code/enumerate_days.R` — standalone completeness check (day-granular ID enumeration vs metadata)
- `code/consolidate.R` — collapses `comments/*.rds` into `data/comments_full.parquet` (+ `.rds`), cleaning the HTML the API returns
- `code/classify_common.R` — shared taxonomy/prompt/chat builder for the LLM scripts
- `code/classify_comments.R` — LLM batch classify (`PROVIDER` toggle: Haiku 4.5 / GPT-4o-mini) → `data/comments_llm_<provider>.parquet`
- `code/bakeoff.R` — Haiku vs GPT-4o-mini on one fixed sample; writes per-field label + adjudicate sheets
- `code/score_bakeoff.R` — per-field accuracy of each model vs your hand labels
- `index.qmd` — reproducible analysis report (sections/topics/stance); works from `data/comments_full.parquet`, renders to `index.html`
- `.env` — holds `REGULATIONS_API_KEY` and `ANTHROPIC_API_KEY` (never commit this)
- `comments_metadata.rds` — Phase 1 output: metadata for all comment IDs
- `comments/` — Phase 2 output: one `.rds` per comment (full text). A real folder in the repo, **git-ignored** (~52k files) — sync separately across machines (pCloud), git won't carry it
- `logs/` — scrape + enumeration logs (`run.log*`, `enum.log`); git-ignored
- `comments_full.rds` / `comments_full.csv` (root) — Phase 3 output of the scraper (separate from the analysis `data/` copies)
- `data/` — analysis outputs (consolidated + flagged comments, summary CSVs, bake-off sheets); `plots/` — exported charts from the report

## How It Works

The script runs in three resumable phases:

1. **Phase 1 — Metadata**: Calls `GET /v4/comments` with date-range filters and collects all comment IDs + metadata. Uses recursive date-window splitting to work around the regulations.gov API cap of 10,000 results per query (40 pages × 250). Paginates with `sort=documentId` (a unique key) so deep pagination is stable — the default sort has day-level ties that silently drop/duplicate records across pages. Each window is re-paged if it comes back short of its own reported total, then the final unique count is reconciled against the API total (a residual ≤ 50 is accepted as unlistable records). Saves to `comments_metadata.rds`.

2. **Phase 2 — Full text**: Calls `GET /v4/comments/{id}` for each comment. Saves each to `comments/{id}.rds`. Resumable — skips IDs already on disk. Runs in repeated resume passes so any comment that still errors after retries is re-attempted rather than lost.

- `enumerate_days.R` — standalone completeness check: enumerates every listable ID at day granularity (all days < 10k, so no cap and consistent counts) and diffs against `comments_metadata.rds`. Use to re-verify no comments are missing.

3. **Phase 3 — Combine**: Reads all per-comment `.rds` files and writes `comments_full.rds` and `comments_full.csv`.

## API Details

- Base URL: `https://api.regulations.gov/v4/`
- Rate limit: 1,000 req/hr (script throttles to 900/hr to stay safe)
- Page size: 250 (confirmed max)
- 10k cap workaround: recursive binary splitting of date windows via `filter[postedDate][ge]` / `filter[postedDate][le]`
- Stable pagination: always pass `sort=documentId`; the default sort drops/dupes records during deep pagination
- Retries: transient HTTP 429/500/502/503/504 and connection failures are retried (8 tries, backoff capped at 60s). regulations.gov intermittently returns 502s — without this the run dies mid-way.
- Date filter buckets `postedDate` by **Eastern time**, not UTC. Comparing against `substr(postedDate, 1, 10)` (UTC) misattributes ~boundary comments by a day — compare ID sets, not per-day counts.
- Phase 2 ETА at 900 req/hr: ~58 hours for 52k comments

## Dependencies

```r
install.packages(c("dotenv", "httr2", "jsonlite", "dplyr"))
```
