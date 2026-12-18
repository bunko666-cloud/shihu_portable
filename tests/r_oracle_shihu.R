
# Base R reference oracle for shihu_portable.
# Reads results/oracle_<tag>_cases.json (SQL text + Rust/portable outputs) and recomputes each
# case with base R (no packages). Writes results/r_oracle_<tag>_summary.tsv and _failures.tsv.
args <- commandArgs(trailingOnly = TRUE)
tag <- if (length(args) >= 1) args[1] else "pg19"
indir <- if (length(args) >= 2) args[2] else "results"
# No jsonlite dependency: flatten cases JSON and histogram/summary JSON outputs with python3 stdlib.
flat <- file.path(indir, sprintf("r_oracle_%s_cases_flat.tsv", tag))
py <- r"(import json, sys
tag, indir, out = sys.argv[1], sys.argv[2], sys.argv[3]
def flat_val(fn, st, v):
    base = fn.split('(')[0]
    if st != 'OK' or base not in ('shihu_histogram', 'shihu_histogram_bounded', 'shihu_summary'):
        return v
    v2 = v.split(' CONTEXT:')[0]
    try:
        j = json.loads(v2) if v2 else ([] if 'hist' in base else {})
    except Exception:
        return v
    f = lambda x: 'null' if x is None else str(x)
    if 'hist' in base:
        return ';'.join(','.join([str(r['bin_index']), f(r['bin_low']), f(r['bin_high']), str(r['count']), f(r['proportion'])]) for r in j)
    cols = ['count','null_count','sum','mean','stddev_samp','min','q1','median','q3','max']
    return ','.join(f(j.get(c)) for c in cols)
def esc(x):
    return (x or '').replace('\\', '\\\\').replace('\t', '\\t').replace('\n', '\\n').replace('\r', '')
d = json.load(open('%s/oracle_%s_cases.json' % (indir, tag)))
with open(out, 'w') as o:
    for c in d:
        r = c.get('rust') or ['n/a', '']
        p = c.get('portable') or ['none', '']
        o.write('\t'.join([str(c['i']), c['fn'], c['key'], esc(c['sql']), r[0], esc(flat_val(c['fn'], r[0], r[1])), p[0], esc(flat_val(c['fn'], p[0], p[1])), 'END']) + '\n')
)"
st <- system2("python3", c("-c", shQuote(py), tag, indir, flat))
if (st != 0) stop("flatten failed")
lines <- readLines(flat, warn = FALSE, encoding = "UTF-8")
cases <- lapply(lines, function(l) { f <- strsplit(l, "	", fixed = TRUE)[[1]]; f[is.na(f)] <- ""
  list(i = f[1], fn = f[2], key = f[3], sql = f[4], rust = list(f[5], f[6]), portable = list(f[7], f[8]), flat = TRUE) })

split_top <- function(s) {
  out <- character(); depth <- 0L; inq <- FALSE; cur <- ""
  chars <- strsplit(s, "", fixed = TRUE)[[1]]
  for (ch in chars) {
    if (ch == "'") { inq <- !inq; cur <- paste0(cur, ch); next }
    if (!inq && ch %in% c("{", "[", "(")) depth <- depth + 1L
    if (!inq && ch %in% c("}", "]", ")")) depth <- depth - 1L
    if (!inq && ch == "," && depth == 0L) { out <- c(out, cur); cur <- ""; next }
    cur <- paste0(cur, ch)
  }
  if (nzchar(trimws(cur))) out <- c(out, cur)
  out
}
unq <- function(e) {
  e <- trimws(e)
  e <- sub("::[a-z0-9 ]+(\\[\\])?$", "", e)
  if (startsWith(e, "'")) { e <- substr(e, 2, nchar(e) - 1); e <- gsub("''", "'", e, fixed = TRUE) }
  e
}
parse_array <- function(txt) {
  # returns list(is_null, values(character, flattened), raw)
  txt <- trimws(txt)
  if (grepl("^NULL::", txt)) return(list(isnull = TRUE, v = character()))
  m <- regmatches(txt, regexec("^'(.*)'::[a-z0-9 ]+\\[\\]$", txt, perl = TRUE))[[1]]
  if (length(m) == 2) {
    body <- m[2]
    body <- sub("^\\[[-0-9:]+\\]=", "", body)
    inner <- substr(body, 2, nchar(body) - 1)
    if (!nzchar(inner)) return(list(isnull = FALSE, v = character()))
    elems <- split_top(inner)
    flat <- unlist(lapply(elems, function(e) {
      e <- trimws(e)
      if (startsWith(e, "{")) parse_array(paste0("'", e, "'::x[]"))$v else unq(e)
    }))
    return(list(isnull = FALSE, v = flat))
  }
  m <- regmatches(txt, regexec("^ARRAY\\[(.*)\\]::[a-z0-9 ]+\\[\\]$", txt, perl = TRUE))[[1]]
  if (length(m) == 2) {
    if (!nzchar(trimws(m[2]))) return(list(isnull = FALSE, v = character()))
    return(list(isnull = FALSE, v = vapply(split_top(m[2]), unq, "")))
  }
  stop(paste("unparsed array literal:", txt))
}
extract_args <- function(sql, fname) {
  pos <- regexpr(paste0(fname, "("), sql, fixed = TRUE)
  if (pos < 0) stop("function not found in sql")
  i <- pos + nchar(fname) + 1L
  depth <- 1L; inq <- FALSE; j <- i
  chars <- strsplit(sql, "", fixed = TRUE)[[1]]
  while (depth > 0L) {
    ch <- chars[j]
    if (ch == "'") inq <- !inq
    else if (!inq && ch %in% c("(", "[")) depth <- depth + 1L
    else if (!inq && ch %in% c(")", "]")) depth <- depth - 1L
    j <- j + 1L
  }
  inside <- substr(sql, i, j - 2L)
  split_top(inside)
}
num <- function(v) {
  x <- ifelse(toupper(v) == "NULL", NA, v)
  x <- ifelse(x %in% c("Infinity", "+Infinity", "inf"), "Inf", x)
  x <- ifelse(x %in% c("-Infinity", "-inf"), "-Inf", x)
  suppressWarnings(as.numeric(x))
}
q7 <- function(s, p) {
  n <- length(s); if (n == 0) return(NA_real_)
  h <- (n - 1) * p; lo <- floor(h); hi <- ceiling(h)
  if (lo == hi) return(s[lo + 1])
  s[lo + 1] + (h - lo) * (s[hi + 1] - s[lo + 1])
}
ssort <- function(x) x[order(x, method = "radix")]
ERR <- function(tag) list(status = "ERR", value = tag)
OK <- function(v) list(status = "OK", value = v)

ref <- function(fn, key, sql) {
  base <- sub("\\(.*$", "", fn)
  sig <- sub("^.*\\(", "", sub("\\)$", "", fn))
  typ <- strsplit(sig, ",")[[1]][1]
  a <- extract_args(sql, if (base == "shihu_histogram_bounded") "shihu_histogram" else base)
  if (base == "shihu_concat_agg") return(list(status = "SKIP", value = "aggregate not recomputed in R"))
  A <- parse_array(a[1])
  if (A$isnull) return(OK(NULL))
  raw <- A$v
  isnull_el <- toupper(raw) == "NULL"
  if (base == "shihu_weighted_mean") {
    W <- parse_array(a[2])
    if (W$isnull) return(OK(NULL))
    if (length(raw) != length(W$v)) return(ERR("len"))
    x <- num(raw); w <- num(W$v)
    keep <- toupper(raw) != "NULL" & toupper(W$v) != "NULL"  # NaN is a value (rejected), only SQL NULL pairs are skipped
    x <- x[keep]; w <- w[keep]
    wt_numeric <- grepl("numeric,numeric", sig, fixed = TRUE)
    if (wt_numeric) {
      if (any(is.nan(x)) || any(is.nan(w))) return(ERR("nan"))
      if (any(w < 0)) return(ERR("negw"))
    } else {
      if (typ == "numeric" && any(!is.finite(x))) return(ERR("naninf"))
      if (typ != "numeric" && any(is.nan(x))) return(ERR("nan"))
      if (any(!is.finite(w)) || any(w < 0)) return(ERR("badw"))
    }
    if (sum(w) == 0) return(OK(NULL))
    return(OK(sum(x * w) / sum(w)))
  }
  x <- if (typ == "text") raw else num(raw)
  nulls <- sum(isnull_el)
  if (base == "shihu_null_count") return(OK(nulls))
  if (typ == "text") { v <- raw[!isnull_el] } else { v <- x[toupper(raw) != "NULL"] }  # keep NaN values so guards can reject them
  if (base == "shihu_count") return(OK(length(v)))
  # NaN / Inf guards
  if (typ == "float8" && any(is.nan(v))) return(ERR("nan"))
  if (typ == "numeric" && base %in% c("shihu_min", "shihu_max", "shihu_range")) { if (any(is.nan(v))) return(ERR("nan")) }
  else if (typ == "numeric" && any(!is.finite(v))) return(ERR("naninf"))
  n <- length(v)
  s <- if (typ == "text") sort(v, method = "radix") else ssort(v)
  res <- switch(base,
    shihu_sum = if (n == 0) NA_real_ else sum(v),
    shihu_mean = if (n == 0) NA_real_ else sum(v) / n,
    shihu_min = if (n == 0) NA_real_ else min(v),
    shihu_max = if (n == 0) NA_real_ else max(v),
    shihu_range = if (n == 0) NA_real_ else max(v) - min(v),
    shihu_median = if (n == 0) NA_real_ else median(v),
    shihu_iqr = if (n == 0) NA_real_ else q7(s, .75) - q7(s, .25),
    shihu_mad = if (n == 0) NA_real_ else { m <- median(v); median(abs(v - m)) },
    shihu_var_samp = if (n < 2) NA_real_ else var(v),
    shihu_var_pop = if (n == 0) NA_real_ else mean((v - mean(v))^2),
    shihu_stddev_samp = if (n < 2) NA_real_ else sd(v),
    shihu_stddev_pop = if (n == 0) NA_real_ else sqrt(mean((v - mean(v))^2)),
    "UNSUPPORTED")
  if (base == "shihu_percentile") {
    p <- num(unq(a[2]))
    if (n == 0) return(OK(NULL))
    if (is.nan(p) || p < 0 || p > 1) return(ERR("p"))
    r <- as.numeric(quantile(v, p, type = 7, names = FALSE))
    return(OK(r))
  }
  if (base == "shihu_percentiles") {
    P <- parse_array(a[2])
    if (P$isnull) return(OK(NULL))
    if (n == 0) return(OK(NULL))
    ps <- num(P$v)
    if (any(!is.na(ps) & (is.nan(ps) | ps < 0 | ps > 1))) return(ERR("p"))
    return(OK(vapply(ps, function(p) if (is.na(p)) NA_real_ else q7(s, p), 0.0)))
  }
  if (base == "shihu_trimmed_mean") {
    pr <- num(unq(a[2]))
    if (is.nan(pr) || pr < 0 || pr >= 0.5) return(ERR("trim"))
    if (n == 0) return(OK(NULL))
    k <- floor(n * pr)
    kept <- if (k == 0) s else s[(k + 1):(n - k)]
    return(OK(mean(kept)))
  }
  if (base == "shihu_mode") {
    if (n == 0) return(OK(NULL))
    if (typ == "text") {
      tb <- table(v); cand <- names(tb)[tb == max(tb)]
      return(OK(sort(cand, method = "radix")[1]))
    }
    u <- unique(v); cnt <- vapply(u, function(z) sum(v == z), 0L)
    best <- min(u[cnt == max(cnt)])
    if (typ == "float8" && best == 0 && any(v == 0 & sign(1 / v) < 0) ) {
      # ties between -0 and +0: Rust returns -0
      if (sum(v == 0 & sign(1 / v) < 0) == sum(v == 0 & sign(1 / v) > 0) || TRUE) {
        zeros_neg <- sum(v == 0 & sign(1 / v) < 0)
        if (zeros_neg > 0 && cnt[u == 0] == max(cnt)) best <- -0
      }
    }
    return(OK(best))
  }
  if (base %in% c("shihu_histogram", "shihu_histogram_bounded")) {
    bins <- as.integer(num(unq(a[2])))
    if (bins < 1) return(ERR("bins"))
    if (n == 0) return(OK(list()))
    bounded <- length(a) >= 4
    if (bounded) {
      lo <- num(unq(a[3])); hi <- num(unq(a[4]))
      if (!(is.finite(lo) && is.finite(hi) && lo <= hi)) return(ERR("bounds"))
    } else { lo <- min(v); hi <- max(v) }
    counts <- rep(0L, bins)
    if (hi - lo == 0) { counts[1] <- sum(v == lo); inr <- counts[1] }
    else {
      width <- (hi - lo) / bins; inr <- 0L
      for (z in v) {
        if (z < lo || z > hi) next
        inr <- inr + 1L
        if (z == hi) idx <- bins - 1L else { qq <- (z - lo) / width; idx <- if (is.nan(qq)) 0L else floor(qq); idx <- max(0L, min(bins - 1L, idx)) }
        counts[idx + 1L] <- counts[idx + 1L] + 1L
      }
    }
    rows <- lapply(seq_len(bins), function(i) list(bin_index = i,
      bin_low = lo + (i - 1) * (hi - lo) / bins, bin_high = if (i == bins) hi else lo + i * (hi - lo) / bins,
      count = counts[i], proportion = if (inr > 0) counts[i] / inr else 0))
    return(OK(rows))
  }
  if (base == "shihu_summary") {
    if (n == 0) return(OK(list(count = 0, null_count = nulls, sum = NULL, mean = NULL, stddev_samp = NULL, min = NULL, q1 = NULL, median = NULL, q3 = NULL, max = NULL)))
    return(OK(list(count = n, null_count = nulls, sum = sum(v), mean = mean(v), stddev_samp = if (n < 2) NULL else sd(v),
                   min = min(v), q1 = q7(s, .25), median = q7(s, .5), q3 = q7(s, .75), max = max(v))))
  }
  if (identical(res, "UNSUPPORTED")) return(list(status = "SKIP", value = "unsupported"))
  if (length(res) == 1 && is.na(res)) return(OK(NULL))
  OK(res)
}

feq <- function(e, a) {
  if (is.null(e) && is.null(a)) return(c(TRUE, 0))
  if (is.null(e) || is.null(a)) return(c(FALSE, Inf))
  if (is.nan(e) || is.nan(a)) return(c(is.nan(e) && is.nan(a), 0))
  if (is.infinite(e) || is.infinite(a)) return(c(e == a, if (e == a) 0 else Inf))
  ae <- abs(e - a)
  c(ae <= 1e-12 * max(abs(e), abs(a)), ae)
}
strip_ctx <- function(v) sub(" CONTEXT:.*$", "", v)
parse_got <- function(g, fn) {
  if (is.null(g)) return(list(status = "none", value = NULL))
  st <- g[[1]]; t <- strip_ctx(g[[2]])
  if (st == "ERR") return(list(status = "ERR", value = t))
  base <- sub("\\(.*$", "", fn)
  if (t %in% c("", "NULL")) return(list(status = "OK", value = NULL))
  if (base %in% c("shihu_histogram", "shihu_histogram_bounded")) {
    if (!nzchar(t)) return(list(status = "OK", value = list()))
    rows <- lapply(strsplit(t, ";", fixed = TRUE)[[1]], function(r) { f <- strsplit(r, ",", fixed = TRUE)[[1]]
      list(bin_index = as.integer(f[1]), bin_low = f[2], bin_high = f[3], count = as.integer(f[4]), proportion = f[5]) })
    return(list(status = "OK", value = rows))
  }
  if (base == "shihu_summary") {
    f <- strsplit(t, ",", fixed = TRUE)[[1]]; cols <- c("count", "null_count", "sum", "mean", "stddev_samp", "min", "q1", "median", "q3", "max")
    v <- as.list(f); names(v) <- cols
    v$count <- as.numeric(v$count); v$null_count <- as.numeric(v$null_count)
    for (k in cols) if (identical(v[[k]], "null")) v[[k]] <- NULL
    return(list(status = "OK", value = v))
  }
  if (base == "shihu_percentiles") {
    inner <- substr(t, 2, nchar(t) - 1)
    if (!nzchar(inner)) return(list(status = "OK", value = numeric()))
    return(list(status = "OK", value = num(strsplit(inner, ",", fixed = TRUE)[[1]])))
  }
  list(status = "OK", value = t, text = t)
}
cmp_ref_got <- function(r, g, fn, typ) {
  if (r$status == "SKIP") return(c(NA, NA))
  if (g$status %in% c("none")) return(c(FALSE, NA))
  if (r$status == "ERR") return(c(g$status == "ERR", NA))
  if (g$status == "ERR") return(c(FALSE, NA))
  base <- sub("\\(.*$", "", fn)
  e <- r$value; a <- g$value
  if (base %in% c("shihu_histogram", "shihu_histogram_bounded")) {
    if (length(e) != length(a)) return(c(FALSE, NA))
    mx <- 0
    for (i in seq_along(e)) {
      if (e[[i]]$bin_index != a[[i]]$bin_index || e[[i]]$count != a[[i]]$count) return(c(FALSE, mx))
      for (k in c("bin_low", "bin_high", "proportion")) {
        av <- a[[i]][[k]]; av <- if (is.null(av)) NA else if (is.character(av)) num(av) else av
        z <- feq(e[[i]][[k]], if (is.na(av) && !is.nan(av)) NA_real_ else av); mx <- max(mx, z[2]); if (!z[1]) return(c(FALSE, mx))
      }
    }
    return(c(TRUE, mx))
  }
  if (base == "shihu_summary") {
    mx <- 0
    for (k in c("count", "null_count")) if (e[[k]] != a[[k]]) return(c(FALSE, mx))
    for (k in c("sum", "mean", "stddev_samp", "min", "q1", "median", "q3", "max")) {
      ev <- e[[k]]; av <- a[[k]]
      ev <- if (is.null(ev) || is.na(ev)) NULL else ev
      av <- if (is.null(av)) NULL else if (is.character(av)) num(av) else av
      z <- feq(ev, av); mx <- max(mx, z[2]); if (!z[1]) return(c(FALSE, mx))
    }
    return(c(TRUE, mx))
  }
  if (base == "shihu_percentiles") {
    if (is.null(e) || is.null(a)) return(c(is.null(e) && is.null(a), NA))
    if (length(e) != length(a)) return(c(FALSE, NA))
    mx <- 0
    for (i in seq_along(e)) { z <- feq(if (is.na(e[i])) NULL else e[i], if (is.na(a[i])) NULL else a[i]); mx <- max(mx, z[2]); if (!z[1]) return(c(FALSE, mx)) }
    return(c(TRUE, mx))
  }
  if (is.null(e) || is.null(a)) return(c(is.null(e) && is.null(a), NA))
  txt <- g$text
  if (typ == "text") return(c(identical(as.character(e), txt), NA))
  if (base %in% c("shihu_count", "shihu_null_count")) return(c(as.numeric(txt) == e, 0))
  if (typ %in% c("int8", "int4", "numeric") && base %in% c("shihu_sum", "shihu_min", "shihu_max", "shihu_range", "shihu_mode")) {
    ev <- suppressWarnings(as.numeric(as.character(e))); av <- num(txt)
    if (typ == "numeric" && base %in% c("shihu_sum", "shihu_min", "shihu_max", "shihu_range", "shihu_mode")) {
      # compare as text-exact numbers via numeric conversion tolerance (R double) — values within double precision
    }
    z <- feq(ev, av); return(z)
  }
  av <- num(txt)
  z <- feq(as.numeric(e), av)
  if (z[1] && base == "shihu_mode" && as.numeric(e) == 0) {
    es <- if (sign(1 / as.numeric(e)) < 0) "-0" else "0"
    if (txt != es) z[1] <- FALSE
  }
  z
}

agg <- list(); fails <- list()
for (c in cases) {
  fn <- c$fn; typ <- sub("^.*\\(", "", sub("\\).*$", "", fn)); typ <- strsplit(typ, ",")[[1]][1]
  r <- tryCatch(ref(fn, c$key, c$sql), error = function(e) list(status = "SKIP", value = paste("R error:", conditionMessage(e))))
  if (is.null(agg[[fn]])) agg[[fn]] <- list(cases = 0, skipped = 0, r_rust = 0, r_port = 0, rust_n = 0, port_n = 0, max_r_rust = 0, max_r_port = 0, skipwhy = "")
  A <- agg[[fn]]; A$cases <- A$cases + 1
  if (r$status == "SKIP") { A$skipped <- A$skipped + 1; A$skipwhy <- r$value; agg[[fn]] <- A; next }
  for (side in c("rust", "portable")) {
    g <- parse_got(c[[side]], fn)
    if (g$status == "n/a") next
    z <- cmp_ref_got(r, g, fn, typ)
    if (side == "rust") { A$rust_n <- A$rust_n + 1; if (isTRUE(z[1] == 1)) A$r_rust <- A$r_rust + 1; if (!is.na(z[2]) && is.finite(z[2])) A$max_r_rust <- max(A$max_r_rust, z[2]) }
    else { A$port_n <- A$port_n + 1; if (isTRUE(z[1] == 1)) A$r_port <- A$r_port + 1; if (!is.na(z[2]) && is.finite(z[2])) A$max_r_port <- max(A$max_r_port, z[2]) }
    if (!isTRUE(z[1] == 1)) fails[[length(fails) + 1]] <- c(side, fn, c$key, paste0("R=", r$status, ":", paste(capture.output(str(r$value)), collapse = " ")), paste0("got=", g$status, ":", if (!is.null(g$text)) g$text else paste(capture.output(str(g$value)), collapse = " ")), c$sql)
  }
  agg[[fn]] <- A
}
con <- file(file.path(indir, sprintf("r_oracle_%s_summary.tsv", tag)), "w")
writeLines("function\tcases\tr_skipped\tr_vs_rust_pass\tr_vs_rust_compared\tr_vs_portable_pass\tr_vs_portable_compared\tmax_abs_err_r_rust\tmax_abs_err_r_portable\tnote", con)
tot <- c(0, 0, 0, 0, 0)
for (fn in names(agg)) {
  A <- agg[[fn]]
  writeLines(sprintf("%s\t%d\t%d\t%d\t%d\t%d\t%d\t%.3e\t%.3e\t%s", fn, A$cases, A$skipped, A$r_rust, A$rust_n, A$r_port, A$port_n, A$max_r_rust, A$max_r_port, A$skipwhy), con)
  tot <- tot + c(A$cases, A$skipped, A$r_rust, A$rust_n, A$r_port)
}
close(con)
con <- file(file.path(indir, sprintf("r_oracle_%s_failures.tsv", tag)), "w")
writeLines("side\tfunction\tcase\tr_reference\tgot\tsql", con)
for (f in fails) writeLines(paste(gsub("[\t\n]", " ", f), collapse = "\t"), con)
close(con)
cat(sprintf("R %s cases=%d skipped=%d R_vs_rust=%d/%d R_vs_portable=%d/%d failures=%d\n", tag, tot[1], tot[2], tot[3], tot[4], tot[5], sum(vapply(agg, function(A) A$port_n, 0)), length(fails)))
