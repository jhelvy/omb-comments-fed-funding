# extract_attachments.R
# ---------------------------------------------------------------------------
# Converts the downloaded attachment files (code/fetch_attachments.R) to
# markdown via `markitdown` (must be on PATH). Every unique attachment has a
# PDF version, so only PDFs are converted — the DOCX/TXT/RTF/image files are
# secondary formats of the same attachments.
#
#   attachments/files/{comment_id}_{n}.pdf -> attachments/text/{comment_id}_{n}.md
#
# Resumable: existing non-empty .md files are skipped. Near-empty output
# (< MIN_CHARS) usually means a scanned/image-only PDF that would need OCR —
# those are reported at the end.
#
#   ATTACH_N=5 Rscript code/extract_attachments.R   # test on first 5
#   Rscript code/extract_attachments.R              # full run
# ---------------------------------------------------------------------------

suppressPackageStartupMessages({
  library(dplyr)
})

file_dir  <- "attachments/files"
text_dir  <- "attachments/text"
MIN_CHARS <- 100L
N_CORES   <- 4L
dir.create(text_dir, showWarnings = FALSE)

if (Sys.which("markitdown") == "") stop("markitdown not found on PATH")

test_n <- suppressWarnings(as.integer(Sys.getenv("ATTACH_N", "0")))
if (is.na(test_n)) test_n <- 0L

pdfs <- sort(list.files(file_dir, pattern = "\\.pdf$", full.names = TRUE))
if (test_n > 0) pdfs <- head(pdfs, test_n)
out <- file.path(text_dir, sub("\\.pdf$", ".md", basename(pdfs)))

done <- file.exists(out) & file.size(out) > 0
message(sprintf("%d PDFs: %d already extracted, %d to convert.",
                length(pdfs), sum(done), sum(!done)))

status <- parallel::mcmapply(function(src, dst) {
  code <- system2("markitdown", shQuote(src), stdout = dst, stderr = FALSE)
  if (code != 0 && file.exists(dst)) file.remove(dst)  # no partial output
  code == 0
}, pdfs[!done], out[!done], mc.cores = N_CORES)

n_fail <- sum(!unlist(status))
if (n_fail > 0) message(sprintf("WARN: %d conversions failed (re-run to retry).", n_fail))

# ---------------------------------------------------------------------------
# Quality summary
# ---------------------------------------------------------------------------

md    <- list.files(text_dir, pattern = "\\.md$", full.names = TRUE)
chars <- vapply(md, function(f) nchar(paste(readLines(f, warn = FALSE), collapse = "\n")), 1L)
empty <- chars < MIN_CHARS

message(sprintf(
  "\n%s markdown files in %s; median %s chars; %d near-empty (< %d chars, likely scanned -> OCR).",
  format(length(md), big.mark = ","), text_dir,
  format(median(chars), big.mark = ","), sum(empty), MIN_CHARS
))
if (any(empty)) {
  cat("Near-empty extractions:\n")
  cat(sprintf("  %s (%d chars)\n", basename(md[empty]), chars[empty]))
}
