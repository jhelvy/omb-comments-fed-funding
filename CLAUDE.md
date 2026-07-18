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
  `data/comments_full.parquet` refreshed Jul 17 (52,302 rows); `index.qmd` re-rendered.
- **Bake-off scored (Jul 17):** Haiku wins every field EXCEPT stance.
  Full 300-row hand-labeled stance sample: **4o-mini 97.3% vs Haiku 94.7%**;
  both caught all 15 true-support rows, but Haiku produced 5 false "support"
  (4o-mini 2) — false support inflates the rare category of interest. Other
  fields (disagreement rows only): commenter_type Haiku 30/41; personal_impact
  47/49; intensity 56/65; primary_concern 21 vs 17. Taxonomy updated per
  hand-labels: added `unscientific_ideological` (primary_concern) and `unclear`
  (commenter_type, intensity).
- **DECISION (Jul 17): run 4o-mini ONLY for now** (stance is the core question and
  it wins there); re-evaluate with a Haiku run later if the other fields are needed
  — `merge_llm.R` is ready for that hybrid.
- **CLASSIFICATION DONE (Jul 18):** `data/comments_llm_openai.parquet` — 46,697
  unique texts → 53,983 comments, $7.48, 0 failures, 97.7% agreement with the 300
  hand labels. Stance: oppose 92.0%, support 5.3% (2,381 of 2,846 = one form
  letter; only 465 original-text support), unclear 2.5%, mixed 0.3%. All big
  templates labeled correctly. NOTE: OpenAI batch files cap at 200MB →
  `classify_comments.R` submits in 15k-prompt chunks (`classify_batch_openai_01..04.json`);
  ellmer silently hangs on a failed batch (check the checkpoint json `status`
  field if a run seems stuck) and doesn't retry transient 504s on results
  download — wrap re-runs in a retry loop; checkpoints make re-runs free.
- **Report wired to LLM fields (Jul 18):** `index.qmd` joins the parquet in setup;
  `stance` = LLM label with keyword fallback (`stance_kw`) for unclassified
  comments (`stance_basis` = "llm"/"explicit"/"tone"/"none"); new sections:
  keyword-vs-LLM cross-check, "Who commented" (commenter_type), primary_concern
  × stance, intensity + personal_impact. New outputs: plots 08/09,
  `summary_commenter_type.csv`, `summary_primary_concern.csv`.
- **Dedup (Jul 17):** identical texts (form letters) are classified ONCE.
  `dedup_key()`/`dedup_map()` in `classify_common.R`; `prep_comments()` dedups by
  default (bakeoff.R pins `dedup = FALSE` to keep its frozen sample). 52,294
  non-empty comments → 45,112 unique texts. Biggest template: the pro-OMB support
  letter, 2,381 verbatim copies (most of all "support" comments). `index.qmd` has a
  "Form letters and duplicate comments" section + unique-text stance table.
- **Heuristic fix (Jul 17):** the keyword stance regex scored the 2,381-copy
  pro-OMB template "unclear" (zero hits) — support was undercounted ~3x. Added its
  phrasings ("support the OMB's proposed", "encourage omb to finalize") to
  `support_rx` in `index.qmd`. LLM stance will supersede this anyway.
- **Comment kinds (Jul 17):** every comment is bucketed `original` / `form letter`
  (text shared verbatim by ≥ FORM_LETTER_MIN = 10 comments) / `attachment stub`
  ("see attached" + empty texts). Computed in `index.qmd` setup; `classify_comments.R`
  writes a `form_letter` flag; results summaries split stance by kind (form letters
  are campaign reach, not independent voices). Threshold constant lives in
  `classify_common.R` (`FORM_LETTER_MIN`) and is duplicated in `index.qmd` setup.
- **Cost plan for full ~500k (when fully posted):** dedup makes this cheap — the
  ~444k unposted are mass form-letter campaigns, so unique texts should grow far
  less than 10x. Current 45k unique ≈ 34M input + 4M output tokens. Batch prices:
  Haiku 4.5 ~$25/run, GPT-4o-mini ~$4/run, Sonnet ~$80/run. Plan: hybrid (both
  cheap models; stance from 4o-mini, rest Haiku); optionally escalate only
  model-disagreement rows to Sonnet (~10% of rows, ~$10) instead of ever running a
  big model on everything.
- **Next:** blog post from the report findings; optionally a Haiku run +
  `merge_llm.R` for higher-quality non-stance fields; after each new comment
  batch: `update.R` → `consolidate.R` → delete `data/classify_batch_openai_*.json`
  and re-run classify (a changed corpus means a fresh batch, ~$8 per full pass) →
  re-render `index.qmd`.
- **Rolling release:** don't re-scrape yet; run `code/update.R` when a new batch posts.

## Key Files

All R scripts live in `code/` and are run from the **project root**
(e.g. `Rscript code/download_comments.R`); their relative paths assume that.

- `code/download_comments.R` — main scrape script (run with `source()` or `Rscript`)
- `code/update.R` — incremental catch-up when a new batch of comments is released (only fetches new ones)
- `code/fetch_missing.R` — re-attempts comments that hit the permanent HTTP 500 backend bug (reads failed IDs from `logs/run.log*`)
- `code/enumerate_days.R` — standalone completeness check (day-granular ID enumeration vs metadata)
- `code/consolidate.R` — collapses `comments/*.rds` into `data/comments_full.parquet` (+ `.rds`), cleaning the HTML the API returns
- `code/fetch_attachments.R` — downloads attachment files for "see attached"/empty-text comments → `attachments/meta/` + `attachments/files/` + `data/attachments_index.csv`; resumable; `ATTACH_N=5` to test. NOTE: downloads.regulations.gov 403s non-browser user agents — the script sends a browser UA. `attachments/` is git-ignored (sync via pCloud like `comments/`); text extraction is a later step.
  **DONE (Jul 18): 1,160 stub comments → 1,669 files on disk (142MB), 0 failures.**
  1,170 unique attachments (499 offered as PDF+DOCX pairs — every attachment has
  a PDF, so extraction can be PDF-only: 1,170 pdf / 456 docx / 28 txt / 8 png /
  5 rtf / 2 jpg). 8 stub comments had nothing attached; 47 attachments are
  restricted (42 PII, 5 other) and not downloadable.
- `code/extract_attachments.R` — converts the attachment PDFs to markdown via
  `markitdown` (on PATH; user-installed) → `attachments/text/{comment_id}_{n}.md`;
  4 cores, resumable, ATTACH_N to test. **DONE (Jul 18): all 1,170 PDFs
  extracted, median 7.4k chars; 16 near-empty (1.4%) are image-only scans
  (PNG/JPG originals, no DOCX alternate) — DECISION (Jul 18): ignore these,
  they stay "unclear"/unknown; no OCR.**
- **ATTACHMENTS FOLDED IN (Jul 18):** `consolidate.R` now substitutes the
  extracted attachment text into `comment_clean` for stub comments
  (1,143 of 1,160; `text_source` column = "comment"/"attachment"), so length,
  dedup, and classification all use the commenter's real statement. It also
  sanitizes markitdown output (invalid UTF-8 + U+FFFF noncharacters broke
  `tolower()`). `code/classify_attachments.R` re-classified the substituted
  texts from attachment content ($0.35, 1,071 unique) →
  `data/comments_llm_openai_attachments.parquet`; `index.qmd` overlays those
  labels over the main run's. Attachment texts: oppose 1,085 / mixed 45 /
  unclear 10 / support 3; nonprofit_advocacy jumps (186) — these are the org
  letters. Post-overlay docket stance: **oppose 93.9%, support 5.3%, unclear
  0.5%, mixed 0.3%**. "attachment stub" kind now = unresolved only (~35:
  nothing attached / restricted / unreadable). One attachment PDF is itself a
  54-copy form letter (caught by dedup). Report re-rendered + verified.
  NOTE: on a machine without `attachments/` synced, consolidate.R warns and
  keeps stub text — sync attachments/ (pCloud) before re-consolidating.
- **Report polish (Jul 18):** the 35 unresolved attachment stubs are now
  **dropped from the analysis entirely** (overview notes the exclusion;
  comment kinds = original/form letter only). Figures show a lumped 3-level
  stance via `stance_lump()` (Oppose, Support, Mixed / unclear); tables keep
  the raw 4 levels. Plot 01 stacked by comment kind; plot 05 labels are
  2-line geom_labels; bars flush to x-axis on 01/05. top-templates table:
  Stance column (from llm_stance) instead of Kind.
- **Keyword heuristic ARCHIVED (Jul 18):** every comment carries an LLM label
  (stance_basis was 100% "llm"), so the keyword/tone fallback never fired.
  Removed from index.qmd (stance = llm_stance directly; regexes, stance_kw,
  stance_basis, hits columns, and the kw-vs-LLM section all gone); preserved
  as standalone `code/stance_keywords_archive.R` (prints kw stance + agreement
  vs LLM, last 73.0%). index.qmd now HARD-STOPS if the LLM parquet is missing
  (report is meaningless without it); comments newer than the last classify
  run count as "unclear" and are flagged in the 02_stance subtitle.
  Count reconciliation (Jul 18): API lists 54,011; 53,991 on disk; gap = 10
  unlistable withdrawn + 10 permanent HTTP-500 (19395–19404, re-verified
  still 500). 53,991 − 35 excluded stubs = 53,956 analyzed. Rolling-release
  callout now documents the 20 unretrievable.
- **index.qmd caching (Jul 18):** `knitr::opts_chunk$set(autodep = TRUE)` +
  `cache.extra: file.mtime(...)` on setup; heavy compute split from plots
  (`stance`/`stance-plot`, `sections`/`sections-plot`, `topics`/`topics-plot`).
  Editing a figure chunk re-renders in ~7s. GOTCHAS: (1) after
  `--cache-refresh` the NEXT render re-runs everything once (autodep keys
  stabilize), then it's fast; (2) cached-setup side effects don't replay, so
  every plot must add an explicit `theme_omb_*` — never rely on `theme_set()`.
- `code/classify_common.R` — shared taxonomy/prompt/chat builder for the LLM scripts
- `code/classify_comments.R` — LLM batch classify (`PROVIDER` toggle: Haiku 4.5 / GPT-4o-mini) → `data/comments_llm_<provider>.parquet`
- `code/bakeoff.R` — Haiku vs GPT-4o-mini on one fixed sample; writes per-field label + adjudicate sheets
- `code/merge_llm.R` — combines the two full runs per the bake-off verdict (stance from 4o-mini, everything else from Haiku) → `data/comments_llm.parquet`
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
