-- shihu_portable 0.1.0 plain psql installer (no extension directory access needed; no superuser needed if you may CREATE in the database)
-- Usage: psql -X -d YOURDB -f install_plain.sql
-- Creates schema "shihu_portable" and creates the functions there directly (not registered as an extension).
-- Then use: SET search_path = shihu_portable, public;   or schema-qualify: shihu_portable.shihu_median(...)
-- To use another schema name, replace the identifier shihu_portable below (schema name only) before running.
\set ON_ERROR_STOP on
BEGIN;
CREATE SCHEMA IF NOT EXISTS shihu_portable;
SET LOCAL search_path = shihu_portable, pg_catalog;
-- Same function names, signatures and semantics as the Rust/pgrx shihu extension.
-- Runs on stock PostgreSQL (LANGUAGE sql / plpgsql only), installable via CREATE EXTENSION or pg_tle.



-- ===== internal helpers (prefix shihu_portable_) =====
CREATE FUNCTION shihu_portable.shihu_portable_err_nan_f64() RETURNS float8 LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE AS $f$ BEGIN RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'shihu does not accept NaN values in numeric array statistics', DETAIL = 'Filter out NaN values before calling shihu_* functions.'; END $f$;
CREATE FUNCTION shihu_portable.shihu_portable_err_naninf_num() RETURNS float8 LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE AS $f$ BEGIN RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'shihu does not accept NaN or Infinity values in numeric[] statistics', DETAIL = 'Filter out NaN/Infinity values before calling shihu_* functions.'; END $f$;
CREATE FUNCTION shihu_portable.shihu_portable_err_nan_wm_num() RETURNS float8 LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE AS $f$ BEGIN RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'shihu does not accept NaN values in numeric[] weighted mean'; END $f$;
CREATE FUNCTION shihu_portable.shihu_portable_err_naninf_w() RETURNS float8 LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE AS $f$ BEGIN RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'shihu does not accept NaN or Infinity values in statistics', DETAIL = 'Filter out NaN/Infinity values before calling shihu_* functions.'; END $f$;
CREATE FUNCTION shihu_portable.shihu_portable_err_p(p float8) RETURNS float8 LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE AS $f$
BEGIN RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = format('percentile p must be between 0.0 and 1.0, got %s', p), DETAIL = 'Pass a fraction in [0.0, 1.0], e.g. 0.5 for median or 0.95 for P95.'; END $f$;
CREATE FUNCTION shihu_portable.shihu_portable_err_trim(p float8) RETURNS float8 LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE AS $f$
BEGIN RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = format('trim proportion must be in [0.0, 0.5), got %s', p), DETAIL = 'Use e.g. 0.1 to trim 10% from each tail.'; END $f$;
CREATE FUNCTION shihu_portable.shihu_portable_err_bins(b int) RETURNS int LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE AS $f$
BEGIN RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = format('bins must be >= 1, got %s', b), DETAIL = 'Pass a positive integer bin count, e.g. 10.'; END $f$;
CREATE FUNCTION shihu_portable.shihu_portable_err_bounds(a float8, b float8) RETURNS float8 LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE AS $f$
BEGIN RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = format('invalid histogram bounds [%s, %s]', CASE WHEN a = 'Infinity'::float8 THEN 'inf' WHEN a = '-Infinity'::float8 THEN '-inf' ELSE a::text END, CASE WHEN b = 'Infinity'::float8 THEN 'inf' WHEN b = '-Infinity'::float8 THEN '-inf' ELSE b::text END), DETAIL = 'Ensure min_val and max_val are finite and min_val <= max_val.'; END $f$;
CREATE FUNCTION shihu_portable.shihu_portable_err_len(vl int, wl int) RETURNS float8 LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE AS $f$
BEGIN RAISE EXCEPTION USING ERRCODE = '2202E', MESSAGE = format('values length (%s) does not match weights length (%s)', vl, wl), DETAIL = 'Pass values and weights arrays of equal length.'; END $f$;
CREATE FUNCTION shihu_portable.shihu_portable_err_negw(wt float8) RETURNS float8 LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE AS $f$
BEGIN RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = format('weights must be finite and non-negative, got %s', CASE WHEN wt = 'Infinity'::float8 THEN 'inf' WHEN wt = '-Infinity'::float8 THEN '-inf' ELSE wt::text END), DETAIL = 'Ensure all non-NULL weights are >= 0.'; END $f$;
CREATE FUNCTION shihu_portable.shihu_portable_err_negw_num() RETURNS numeric LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE AS $f$
BEGIN RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'weights must be non-negative', DETAIL = 'Ensure all non-NULL weights are >= 0.'; END $f$;

-- float8 arrays: reject NaN (returns arr unchanged otherwise)
CREATE FUNCTION shihu_portable.shihu_portable_chk_f64(arr float8[]) RETURNS float8[] LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE STRICT AS $f$
BEGIN
  IF EXISTS (SELECT 1 FROM unnest(arr) x WHERE x = 'NaN'::float8) THEN PERFORM shihu_portable.shihu_portable_err_nan_f64(); END IF;
  RETURN arr;
END $f$;
-- numeric arrays converted to float8: reject numeric NaN/+-Infinity (Rust numeric fast path)
CREATE FUNCTION shihu_portable.shihu_portable_num_to_f64(arr numeric[]) RETURNS float8[] LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE STRICT AS $f$
BEGIN
  IF EXISTS (SELECT 1 FROM unnest(arr) x WHERE x = 'NaN'::numeric OR x = 'Infinity'::numeric OR x = '-Infinity'::numeric) THEN PERFORM shihu_portable.shihu_portable_err_naninf_num(); END IF;
  RETURN arr::float8[];
END $f$;
-- sorted non-NULL values; float8 total order puts -0 before +0 (Rust total_cmp)
CREATE FUNCTION shihu_portable.shihu_portable_sorted(v float8[]) RETURNS float8[] LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT coalesce(array_agg(x ORDER BY x, (CASE WHEN x = 0 THEN (x::text = '-0') END) DESC), '{}'::float8[])
  FROM unnest(v) x WHERE x IS NOT NULL
$f$;
-- type-7 quantile (percentile_cont / numpy linear / R type 7); sorted non-empty
CREATE FUNCTION shihu_portable.shihu_portable_q(s float8[], p float8) RETURNS float8 LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE STRICT AS $f$
DECLARE n int := cardinality(s); h float8; lo int; hi int; frac float8;
BEGIN
  IF NOT (p >= 0.0 AND p <= 1.0) THEN PERFORM shihu_portable.shihu_portable_err_p(p); END IF;
  IF n = 1 THEN RETURN s[1]; END IF;
  h := p * (n - 1)::float8;
  lo := floor(h)::int; hi := ceil(h)::int;
  IF lo = hi THEN RETURN s[lo + 1]; END IF;
  frac := h - lo::float8;
  RETURN s[lo + 1] + frac * (s[hi + 1] - s[lo + 1]);
END $f$;
-- exact type-7 median (even n: lo + (hi - lo) * 0.5)
CREATE FUNCTION shihu_portable.shihu_portable_median_sorted(s float8[]) RETURNS float8 LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT CASE WHEN n = 0 THEN NULL
              WHEN n % 2 = 1 THEN s[n / 2 + 1]
              ELSE s[n / 2] + (s[n / 2 + 1] - s[n / 2]) * 0.5 END
  FROM (SELECT cardinality(s) AS n) t
$f$;
-- Welford one-pass, same loop and order as Rust (array storage order, NULLs skipped)
CREATE FUNCTION shihu_portable.shihu_portable_welford(v float8[], OUT n bigint, OUT total float8, OUT mean float8, OUT m2 float8)
LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE STRICT AS $f$
DECLARE x float8; k float8; d float8; d2 float8;
BEGIN
  n := 0; total := 0.0; mean := 0.0; m2 := 0.0;
  FOREACH x IN ARRAY v LOOP
    IF x IS NOT NULL THEN
      total := total + x;
      n := n + 1;
      k := n::float8;
      d := x - mean;
      mean := mean + d / k;
      d2 := x - mean;
      m2 := m2 + d * d2;
    END IF;
  END LOOP;
END $f$;
-- MAD: median(|x - median|), no scaling constant
CREATE FUNCTION shihu_portable.shihu_portable_mad(v float8[]) RETURNS float8 LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE STRICT AS $f$
DECLARE s float8[]; med float8; dev float8[];
BEGIN
  s := shihu_portable.shihu_portable_sorted(v);
  IF cardinality(s) = 0 THEN RETURN NULL; END IF;
  med := shihu_portable.shihu_portable_q(s, 0.5);
  SELECT coalesce(array_agg(abs(x - med) ORDER BY abs(x - med)), '{}'::float8[]) INTO dev FROM unnest(s) x;
  RETURN shihu_portable.shihu_portable_q(dev, 0.5);
END $f$;
-- trimmed mean: cut = floor(n * proportion) from each tail
CREATE FUNCTION shihu_portable.shihu_portable_trimmed(v float8[], proportion float8) RETURNS float8 LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE STRICT AS $f$
DECLARE s float8[]; n int; cut int; tot float8 := 0.0; i int;
BEGIN
  IF NOT (proportion >= 0.0 AND proportion < 0.5) THEN PERFORM shihu_portable.shihu_portable_err_trim(proportion); END IF;
  s := shihu_portable.shihu_portable_sorted(v);
  n := cardinality(s);
  IF n = 0 THEN RETURN NULL; END IF;
  cut := floor(n::float8 * proportion)::int;
  IF cut * 2 >= n THEN RETURN NULL; END IF;
  FOR i IN (cut + 1)..(n - cut) LOOP tot := tot + s[i]; END LOOP;
  RETURN tot / (n - 2 * cut)::float8;
END $f$;
-- mode: most frequent; ties -> smallest value; -0 before +0
CREATE FUNCTION shihu_portable.shihu_portable_mode_f64(v float8[]) RETURNS float8 LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT CASE WHEN g.x = 0 AND g.has_neg0 THEN '-0'::float8 ELSE g.x END FROM (
    SELECT x, count(*) AS c, bool_or(x::text = '-0') AS has_neg0
    FROM unnest(v) x WHERE x IS NOT NULL GROUP BY x) g
  ORDER BY g.c DESC, g.x ASC, (g.x = 0 AND g.has_neg0) DESC
  LIMIT 1
$f$;
CREATE FUNCTION shihu_portable.shihu_portable_mode_int(v bigint[]) RETURNS bigint LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT g.x FROM (SELECT x, count(*) AS c FROM unnest(v) x WHERE x IS NOT NULL GROUP BY x) g
  ORDER BY g.c DESC, g.x ASC LIMIT 1
$f$;
CREATE FUNCTION shihu_portable.shihu_portable_mode_int(v integer[]) RETURNS integer LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT g.x FROM (SELECT x, count(*) AS c FROM unnest(v) x WHERE x IS NOT NULL GROUP BY x) g
  ORDER BY g.c DESC, g.x ASC LIMIT 1
$f$;
-- numeric mode: compare by value; ties -> smallest; return the first stored representation in (value, position) order
CREATE FUNCTION shihu_portable.shihu_portable_mode_num(v numeric[]) RETURNS numeric LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT u.x FROM unnest(v) WITH ORDINALITY u(x, o)
  WHERE u.x IS NOT NULL AND u.x = (
    SELECT g.x FROM (SELECT x, count(*) AS c FROM unnest(v) x WHERE x IS NOT NULL GROUP BY x) g
    ORDER BY g.c DESC, g.x ASC LIMIT 1)
  ORDER BY u.o LIMIT 1
$f$;
-- text mode: Rust String ordering = byte order (COLLATE "C"); ties -> smallest
CREATE FUNCTION shihu_portable.shihu_portable_mode_text(v text[]) RETURNS text LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT g.x FROM (SELECT x, count(*) AS c FROM unnest(v) x WHERE x IS NOT NULL GROUP BY x) g
  ORDER BY g.c DESC, g.x COLLATE "C" ASC LIMIT 1
$f$;
-- min/max for float8 keep the first element among ties (e.g. -0 vs +0)
CREATE FUNCTION shihu_portable.shihu_portable_min_f64(v float8[]) RETURNS float8 LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT u.x FROM unnest(v) WITH ORDINALITY u(x, o) WHERE u.x IS NOT NULL ORDER BY u.x ASC, u.o ASC LIMIT 1
$f$;
CREATE FUNCTION shihu_portable.shihu_portable_max_f64(v float8[]) RETURNS float8 LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT u.x FROM unnest(v) WITH ORDINALITY u(x, o) WHERE u.x IS NOT NULL ORDER BY u.x DESC, u.o ASC LIMIT 1
$f$;
-- weighted mean core for float8 pairs (length check done by caller)
CREATE FUNCTION shihu_portable.shihu_portable_wmean_core(vals float8[], weights float8[]) RETURNS float8 LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE STRICT AS $f$
DECLARE r record; v float8; wt float8; num float8 := 0.0; den float8 := 0.0;
BEGIN
  FOR r IN SELECT a.x AS v, b.x AS wt FROM unnest(vals) WITH ORDINALITY a(x, o) JOIN unnest(weights) WITH ORDINALITY b(x, o) USING (o) ORDER BY a.o LOOP
    v := r.v; wt := r.wt;
    IF v IS NOT NULL AND wt IS NOT NULL THEN
      IF v = 'NaN'::float8 THEN PERFORM shihu_portable.shihu_portable_err_nan_f64(); END IF;
      IF wt = 'NaN'::float8 THEN PERFORM shihu_portable.shihu_portable_err_nan_f64(); END IF;
      IF wt = 'Infinity'::float8 OR wt = '-Infinity'::float8 OR wt < 0.0 THEN PERFORM shihu_portable.shihu_portable_err_negw(wt); END IF;
      num := num + v * wt;
      den := den + wt;
    END IF;
  END LOOP;
  IF den = 0.0 THEN RETURN NULL; END IF;
  RETURN num / den;
END $f$;
-- weighted mean core for numeric values with float8 weights: Rust reports +-Inf weights with the NaN/Infinity message here
CREATE FUNCTION shihu_portable.shihu_portable_wmean_core_numf64(vals float8[], weights float8[]) RETURNS float8 LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE STRICT AS $f$
DECLARE r record; v float8; wt float8; num float8 := 0.0; den float8 := 0.0;
BEGIN
  FOR r IN SELECT a.x AS v, b.x AS wt FROM unnest(vals) WITH ORDINALITY a(x, o) JOIN unnest(weights) WITH ORDINALITY b(x, o) USING (o) ORDER BY a.o LOOP
    v := r.v; wt := r.wt;
    IF v IS NOT NULL AND wt IS NOT NULL THEN
      IF v = 'NaN'::float8 THEN PERFORM shihu_portable.shihu_portable_err_nan_f64(); END IF;
      IF wt = 'NaN'::float8 OR wt = 'Infinity'::float8 OR wt = '-Infinity'::float8 THEN PERFORM shihu_portable.shihu_portable_err_naninf_w(); END IF;
      IF wt < 0.0 THEN PERFORM shihu_portable.shihu_portable_err_negw(wt); END IF;
      num := num + v * wt;
      den := den + wt;
    END IF;
  END LOOP;
  IF den = 0.0 THEN RETURN NULL; END IF;
  RETURN num / den;
END $f$;
-- histogram core (numpy.histogram semantics)
CREATE FUNCTION shihu_portable.shihu_portable_hist(v float8[], bins int, use_bounds boolean, bmin float8, bmax float8)
RETURNS TABLE(bin_index int, bin_low float8, bin_high float8, count bigint, proportion float8)
LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE AS $f$
DECLARE q float8; vals float8[]; n int; lo float8; hi float8; b int := bins; width float8; counts bigint[];
  inrange bigint := 0; x float8; idx int; i int; inside bigint := 0;
BEGIN
  IF bins IS NULL OR use_bounds IS NULL OR (use_bounds AND (bmin IS NULL OR bmax IS NULL)) THEN RETURN; END IF; -- STRICT
  IF b < 1 THEN PERFORM shihu_portable.shihu_portable_err_bins(b); END IF;
  IF v IS NULL THEN RETURN; END IF;
  SELECT coalesce(array_agg(e), '{}'::float8[]) INTO vals FROM unnest(v) e WHERE e IS NOT NULL;
  n := cardinality(vals);
  IF n = 0 THEN RETURN; END IF;
  IF use_bounds THEN
    IF NOT (bmin > '-Infinity'::float8 AND bmin < 'Infinity'::float8 AND bmax > '-Infinity'::float8 AND bmax < 'Infinity'::float8 AND bmin <= bmax) THEN
      PERFORM shihu_portable.shihu_portable_err_bounds(bmin, bmax);
    END IF;
    lo := bmin; hi := bmax;
  ELSE
    lo := shihu_portable.shihu_portable_min_f64(vals); hi := shihu_portable.shihu_portable_max_f64(vals);
  END IF;
  counts := array_fill(0::bigint, ARRAY[b]);
  IF hi - lo = 0.0 THEN
    SELECT count(*) INTO inside FROM unnest(vals) e WHERE e = lo;
    FOR i IN 1..b LOOP
      bin_index := i; bin_low := lo; bin_high := hi;
      count := CASE WHEN i = 1 THEN inside ELSE 0 END;
      proportion := CASE WHEN inside > 0 THEN count::float8 / inside::float8 ELSE 0.0 END;
      RETURN NEXT;
    END LOOP;
    RETURN;
  END IF;
  width := (hi - lo) / b::float8;
  FOREACH x IN ARRAY vals LOOP
    IF x < lo OR x > hi THEN CONTINUE; END IF;
    inrange := inrange + 1;
    IF x = hi THEN idx := b - 1;
    ELSE
      q := (x - lo) / width;
      IF q = 'NaN'::float8 THEN idx := 0;  -- NaN quotient (-Inf - -Inf): Rust saturating float->int cast gives 0
      ELSIF q >= b::float8 THEN idx := b - 1;
      ELSIF q < 0 THEN idx := 0;
      ELSE idx := floor(q)::int; END IF;
    END IF;
    counts[idx + 1] := counts[idx + 1] + 1;
  END LOOP;
  FOR i IN 1..b LOOP
    bin_index := i;
    bin_low := lo + (i - 1)::float8 * width;
    bin_high := CASE WHEN i = b THEN hi ELSE lo + i::float8 * width END;
    count := counts[i];
    proportion := CASE WHEN inrange > 0 THEN counts[i]::float8 / inrange::float8 ELSE 0.0 END;
    RETURN NEXT;
  END LOOP;
END $f$;

-- guards that raise only when needed (plpgsql IF; a SQL CASE may evaluate the RAISE branch anyway)
CREATE FUNCTION shihu_portable.shihu_portable_chk_num_nan(arr numeric[]) RETURNS numeric[] LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE STRICT AS $f$
BEGIN
  IF EXISTS (SELECT 1 FROM unnest(arr) x WHERE x = 'NaN'::numeric) THEN
    RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'shihu does not accept NaN values in numeric[] statistics';
  END IF;
  RETURN arr;
END $f$;
CREATE FUNCTION shihu_portable.shihu_portable_chk_len(a anycompatiblearray, b anycompatiblearray) RETURNS boolean LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE STRICT AS $f$
BEGIN
  IF cardinality(a) <> cardinality(b) THEN PERFORM shihu_portable.shihu_portable_err_len(cardinality(a), cardinality(b)); END IF;
  RETURN true;
END $f$;
CREATE FUNCTION shihu_portable.shihu_portable_chk_wm_num_f64("values" numeric[], weights float8[]) RETURNS boolean LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE STRICT AS $f$
BEGIN
  IF cardinality(values) <> cardinality(weights) THEN PERFORM shihu_portable.shihu_portable_err_len(cardinality(values), cardinality(weights)); END IF;
  IF EXISTS (SELECT 1 FROM unnest(values, weights) u(v, wt) WHERE v IS NOT NULL AND wt IS NOT NULL
             AND (v = 'NaN'::numeric OR v = 'Infinity'::numeric OR v = '-Infinity'::numeric)) THEN
    PERFORM shihu_portable.shihu_portable_err_naninf_num();
  END IF;
  RETURN true;
END $f$;

-- ===== 1. counts & basic aggregates =====
CREATE FUNCTION shihu_portable.shihu_count(arr double precision[]) RETURNS bigint LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT count(x) FROM unnest(arr) x $f$;
CREATE FUNCTION shihu_portable.shihu_count(arr bigint[]) RETURNS bigint LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT count(x) FROM unnest(arr) x $f$;
CREATE FUNCTION shihu_portable.shihu_count(arr integer[]) RETURNS bigint LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT count(x) FROM unnest(arr) x $f$;
CREATE FUNCTION shihu_portable.shihu_count(arr numeric[]) RETURNS bigint LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT count(x) FROM unnest(arr) x $f$;
CREATE FUNCTION shihu_portable.shihu_null_count(arr double precision[]) RETURNS bigint LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT count(*) - count(x) FROM unnest(arr) x $f$;
CREATE FUNCTION shihu_portable.shihu_null_count(arr bigint[]) RETURNS bigint LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT count(*) - count(x) FROM unnest(arr) x $f$;
CREATE FUNCTION shihu_portable.shihu_null_count(arr integer[]) RETURNS bigint LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT count(*) - count(x) FROM unnest(arr) x $f$;
CREATE FUNCTION shihu_portable.shihu_null_count(arr numeric[]) RETURNS bigint LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT count(*) - count(x) FROM unnest(arr) x $f$;
CREATE FUNCTION shihu_portable.shihu_sum(arr double precision[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT CASE WHEN w.n = 0 THEN NULL ELSE w.total END FROM shihu_portable.shihu_portable_welford(shihu_portable.shihu_portable_chk_f64(arr)) w $f$;
CREATE FUNCTION shihu_portable.shihu_sum(arr bigint[]) RETURNS numeric LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT sum(x)::numeric FROM unnest(arr) x $f$;
CREATE FUNCTION shihu_portable.shihu_sum(arr integer[]) RETURNS numeric LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT sum(x)::numeric FROM unnest(arr) x $f$;
CREATE FUNCTION shihu_portable.shihu_sum(arr numeric[]) RETURNS numeric LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE STRICT AS $f$
DECLARE r numeric;
BEGIN
  PERFORM shihu_portable.shihu_portable_num_to_f64(arr);  -- raises on numeric NaN/+-Infinity
  SELECT sum(x) INTO r FROM unnest(arr) x;
  RETURN r;
END $f$;
CREATE FUNCTION shihu_portable.shihu_mean(arr double precision[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT CASE WHEN w.n = 0 THEN NULL ELSE w.mean END FROM shihu_portable.shihu_portable_welford(shihu_portable.shihu_portable_chk_f64(arr)) w $f$;
CREATE FUNCTION shihu_portable.shihu_mean(arr bigint[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT sum(x)::float8 / count(x)::float8 FROM unnest(arr) x $f$;
CREATE FUNCTION shihu_portable.shihu_mean(arr integer[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT sum(x)::float8 / count(x)::float8 FROM unnest(arr) x $f$;
CREATE FUNCTION shihu_portable.shihu_mean(arr numeric[]) RETURNS numeric LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE STRICT AS $f$
DECLARE r numeric;
BEGIN
  PERFORM shihu_portable.shihu_portable_num_to_f64(arr);  -- raises on numeric NaN/+-Infinity
  SELECT avg(x) INTO r FROM unnest(arr) x;
  RETURN r;
END $f$;
CREATE FUNCTION shihu_portable.shihu_min(arr double precision[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT shihu_portable.shihu_portable_min_f64(shihu_portable.shihu_portable_chk_f64(arr)) $f$;
CREATE FUNCTION shihu_portable.shihu_max(arr double precision[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT shihu_portable.shihu_portable_max_f64(shihu_portable.shihu_portable_chk_f64(arr)) $f$;
CREATE FUNCTION shihu_portable.shihu_min(arr bigint[]) RETURNS bigint LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT min(x) FROM unnest(arr) x $f$;
CREATE FUNCTION shihu_portable.shihu_max(arr bigint[]) RETURNS bigint LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT max(x) FROM unnest(arr) x $f$;
CREATE FUNCTION shihu_portable.shihu_min(arr integer[]) RETURNS integer LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT min(x) FROM unnest(arr) x $f$;
CREATE FUNCTION shihu_portable.shihu_max(arr integer[]) RETURNS integer LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT max(x) FROM unnest(arr) x $f$;
CREATE FUNCTION shihu_portable.shihu_min(arr numeric[]) RETURNS numeric LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT u.x FROM unnest(shihu_portable.shihu_portable_chk_num_nan(arr)) WITH ORDINALITY u(x, o) WHERE u.x IS NOT NULL ORDER BY u.x ASC, u.o ASC LIMIT 1
$f$;
CREATE FUNCTION shihu_portable.shihu_max(arr numeric[]) RETURNS numeric LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT u.x FROM unnest(shihu_portable.shihu_portable_chk_num_nan(arr)) WITH ORDINALITY u(x, o) WHERE u.x IS NOT NULL ORDER BY u.x DESC, u.o ASC LIMIT 1
$f$;
CREATE FUNCTION shihu_portable.shihu_range(arr double precision[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT max(x) - min(x) FROM unnest(shihu_portable.shihu_portable_chk_f64(arr)) x $f$;
CREATE FUNCTION shihu_portable.shihu_range(arr bigint[]) RETURNS numeric LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT max(x)::numeric - min(x)::numeric FROM unnest(arr) x $f$;
CREATE FUNCTION shihu_portable.shihu_range(arr integer[]) RETURNS bigint LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT (max(x) - min(x))::bigint FROM unnest(arr) x $f$;
CREATE FUNCTION shihu_portable.shihu_range(arr numeric[]) RETURNS numeric LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE STRICT AS $f$
DECLARE a numeric[]; hi numeric; lo numeric;
BEGIN
  a := shihu_portable.shihu_portable_chk_num_nan(arr);
  SELECT u.x INTO hi FROM unnest(a) WITH ORDINALITY u(x, o) WHERE u.x IS NOT NULL ORDER BY u.x DESC, u.o ASC LIMIT 1;
  IF hi IS NULL THEN RETURN NULL; END IF;
  SELECT u.x INTO lo FROM unnest(a) WITH ORDINALITY u(x, o) WHERE u.x IS NOT NULL ORDER BY u.x ASC, u.o ASC LIMIT 1;
  RETURN pg_catalog.round(hi - lo, GREATEST(pg_catalog.scale(hi), pg_catalog.scale(lo)));
END $f$;

-- ===== 2. quantiles, dispersion =====
CREATE FUNCTION shihu_portable.shihu_median(arr double precision[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT shihu_portable.shihu_portable_median_sorted(shihu_portable.shihu_portable_sorted(shihu_portable.shihu_portable_chk_f64(arr))) $f$;
CREATE FUNCTION shihu_portable.shihu_median(arr bigint[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT shihu_portable.shihu_portable_median_sorted(shihu_portable.shihu_portable_sorted((arr)::float8[])) $f$;
CREATE FUNCTION shihu_portable.shihu_median(arr integer[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT shihu_portable.shihu_portable_median_sorted(shihu_portable.shihu_portable_sorted((arr)::float8[])) $f$;
CREATE FUNCTION shihu_portable.shihu_median(arr numeric[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT shihu_portable.shihu_portable_median_sorted(shihu_portable.shihu_portable_sorted(shihu_portable.shihu_portable_num_to_f64(arr))) $f$;
CREATE FUNCTION shihu_portable.shihu_percentile(arr double precision[], p double precision) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT CASE WHEN cardinality(s) = 0 THEN NULL ELSE shihu_portable.shihu_portable_q(s, p) END FROM (SELECT shihu_portable.shihu_portable_sorted(shihu_portable.shihu_portable_chk_f64(arr)) AS s) t
$f$;
CREATE FUNCTION shihu_portable.shihu_percentile(arr bigint[], p double precision) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT CASE WHEN cardinality(s) = 0 THEN NULL ELSE shihu_portable.shihu_portable_q(s, p) END FROM (SELECT shihu_portable.shihu_portable_sorted((arr)::float8[]) AS s) t
$f$;
CREATE FUNCTION shihu_portable.shihu_percentile(arr integer[], p double precision) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT CASE WHEN cardinality(s) = 0 THEN NULL ELSE shihu_portable.shihu_portable_q(s, p) END FROM (SELECT shihu_portable.shihu_portable_sorted((arr)::float8[]) AS s) t
$f$;
CREATE FUNCTION shihu_portable.shihu_percentile(arr numeric[], p double precision) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT CASE WHEN cardinality(s) = 0 THEN NULL ELSE shihu_portable.shihu_portable_q(s, p) END FROM (SELECT shihu_portable.shihu_portable_sorted(shihu_portable.shihu_portable_num_to_f64(arr)) AS s) t
$f$;
CREATE FUNCTION shihu_portable.shihu_percentiles(arr double precision[], ps double precision[]) RETURNS double precision[] LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT CASE WHEN cardinality(s) = 0 THEN NULL
              ELSE (SELECT coalesce(array_agg(CASE WHEN u.p IS NULL THEN NULL ELSE shihu_portable.shihu_portable_q(s, u.p) END ORDER BY u.o), '{}'::float8[]) FROM unnest(ps) WITH ORDINALITY u(p, o)) END
  FROM (SELECT shihu_portable.shihu_portable_sorted(shihu_portable.shihu_portable_chk_f64(arr)) AS s) t
$f$;
CREATE FUNCTION shihu_portable.shihu_percentiles(arr bigint[], ps double precision[]) RETURNS double precision[] LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT CASE WHEN cardinality(s) = 0 THEN NULL
              ELSE (SELECT coalesce(array_agg(CASE WHEN u.p IS NULL THEN NULL ELSE shihu_portable.shihu_portable_q(s, u.p) END ORDER BY u.o), '{}'::float8[]) FROM unnest(ps) WITH ORDINALITY u(p, o)) END
  FROM (SELECT shihu_portable.shihu_portable_sorted((arr)::float8[]) AS s) t
$f$;
CREATE FUNCTION shihu_portable.shihu_percentiles(arr integer[], ps double precision[]) RETURNS double precision[] LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT CASE WHEN cardinality(s) = 0 THEN NULL
              ELSE (SELECT coalesce(array_agg(CASE WHEN u.p IS NULL THEN NULL ELSE shihu_portable.shihu_portable_q(s, u.p) END ORDER BY u.o), '{}'::float8[]) FROM unnest(ps) WITH ORDINALITY u(p, o)) END
  FROM (SELECT shihu_portable.shihu_portable_sorted((arr)::float8[]) AS s) t
$f$;
CREATE FUNCTION shihu_portable.shihu_percentiles(arr numeric[], ps double precision[]) RETURNS double precision[] LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT CASE WHEN cardinality(s) = 0 THEN NULL
              ELSE (SELECT coalesce(array_agg(CASE WHEN u.p IS NULL THEN NULL ELSE shihu_portable.shihu_portable_q(s, u.p) END ORDER BY u.o), '{}'::float8[]) FROM unnest(ps) WITH ORDINALITY u(p, o)) END
  FROM (SELECT shihu_portable.shihu_portable_sorted(shihu_portable.shihu_portable_num_to_f64(arr)) AS s) t
$f$;
CREATE FUNCTION shihu_portable.shihu_iqr(arr double precision[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT CASE WHEN cardinality(s) = 0 THEN NULL ELSE shihu_portable.shihu_portable_q(s, 0.75) - shihu_portable.shihu_portable_q(s, 0.25) END FROM (SELECT shihu_portable.shihu_portable_sorted(shihu_portable.shihu_portable_chk_f64(arr)) AS s) t
$f$;
CREATE FUNCTION shihu_portable.shihu_iqr(arr bigint[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT CASE WHEN cardinality(s) = 0 THEN NULL ELSE shihu_portable.shihu_portable_q(s, 0.75) - shihu_portable.shihu_portable_q(s, 0.25) END FROM (SELECT shihu_portable.shihu_portable_sorted((arr)::float8[]) AS s) t
$f$;
CREATE FUNCTION shihu_portable.shihu_iqr(arr integer[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT CASE WHEN cardinality(s) = 0 THEN NULL ELSE shihu_portable.shihu_portable_q(s, 0.75) - shihu_portable.shihu_portable_q(s, 0.25) END FROM (SELECT shihu_portable.shihu_portable_sorted((arr)::float8[]) AS s) t
$f$;
CREATE FUNCTION shihu_portable.shihu_iqr(arr numeric[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT CASE WHEN cardinality(s) = 0 THEN NULL ELSE shihu_portable.shihu_portable_q(s, 0.75) - shihu_portable.shihu_portable_q(s, 0.25) END FROM (SELECT shihu_portable.shihu_portable_sorted(shihu_portable.shihu_portable_num_to_f64(arr)) AS s) t
$f$;
CREATE FUNCTION shihu_portable.shihu_var_samp(arr double precision[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT CASE WHEN w.n < 2 THEN NULL ELSE w.m2 / (w.n - 1)::float8 END FROM shihu_portable.shihu_portable_welford(shihu_portable.shihu_portable_chk_f64(arr)) w $f$;
CREATE FUNCTION shihu_portable.shihu_var_pop(arr double precision[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT CASE WHEN w.n = 0 THEN NULL ELSE w.m2 / w.n::float8 END FROM shihu_portable.shihu_portable_welford(shihu_portable.shihu_portable_chk_f64(arr)) w $f$;
CREATE FUNCTION shihu_portable.shihu_stddev_samp(arr double precision[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT CASE WHEN w.n < 2 THEN NULL ELSE sqrt(w.m2 / (w.n - 1)::float8) END FROM shihu_portable.shihu_portable_welford(shihu_portable.shihu_portable_chk_f64(arr)) w $f$;
CREATE FUNCTION shihu_portable.shihu_stddev_pop(arr double precision[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT CASE WHEN w.n = 0 THEN NULL ELSE sqrt(w.m2 / w.n::float8) END FROM shihu_portable.shihu_portable_welford(shihu_portable.shihu_portable_chk_f64(arr)) w $f$;
CREATE FUNCTION shihu_portable.shihu_var_samp(arr bigint[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT CASE WHEN w.n < 2 THEN NULL ELSE w.m2 / (w.n - 1)::float8 END FROM shihu_portable.shihu_portable_welford((arr)::float8[]) w $f$;
CREATE FUNCTION shihu_portable.shihu_var_pop(arr bigint[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT CASE WHEN w.n = 0 THEN NULL ELSE w.m2 / w.n::float8 END FROM shihu_portable.shihu_portable_welford((arr)::float8[]) w $f$;
CREATE FUNCTION shihu_portable.shihu_stddev_samp(arr bigint[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT CASE WHEN w.n < 2 THEN NULL ELSE sqrt(w.m2 / (w.n - 1)::float8) END FROM shihu_portable.shihu_portable_welford((arr)::float8[]) w $f$;
CREATE FUNCTION shihu_portable.shihu_stddev_pop(arr bigint[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT CASE WHEN w.n = 0 THEN NULL ELSE sqrt(w.m2 / w.n::float8) END FROM shihu_portable.shihu_portable_welford((arr)::float8[]) w $f$;
CREATE FUNCTION shihu_portable.shihu_var_samp(arr integer[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT CASE WHEN w.n < 2 THEN NULL ELSE w.m2 / (w.n - 1)::float8 END FROM shihu_portable.shihu_portable_welford((arr)::float8[]) w $f$;
CREATE FUNCTION shihu_portable.shihu_var_pop(arr integer[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT CASE WHEN w.n = 0 THEN NULL ELSE w.m2 / w.n::float8 END FROM shihu_portable.shihu_portable_welford((arr)::float8[]) w $f$;
CREATE FUNCTION shihu_portable.shihu_stddev_samp(arr integer[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT CASE WHEN w.n < 2 THEN NULL ELSE sqrt(w.m2 / (w.n - 1)::float8) END FROM shihu_portable.shihu_portable_welford((arr)::float8[]) w $f$;
CREATE FUNCTION shihu_portable.shihu_stddev_pop(arr integer[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT CASE WHEN w.n = 0 THEN NULL ELSE sqrt(w.m2 / w.n::float8) END FROM shihu_portable.shihu_portable_welford((arr)::float8[]) w $f$;
CREATE FUNCTION shihu_portable.shihu_var_samp(arr numeric[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT CASE WHEN w.n < 2 THEN NULL ELSE w.m2 / (w.n - 1)::float8 END FROM shihu_portable.shihu_portable_welford(shihu_portable.shihu_portable_num_to_f64(arr)) w $f$;
CREATE FUNCTION shihu_portable.shihu_var_pop(arr numeric[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT CASE WHEN w.n = 0 THEN NULL ELSE w.m2 / w.n::float8 END FROM shihu_portable.shihu_portable_welford(shihu_portable.shihu_portable_num_to_f64(arr)) w $f$;
CREATE FUNCTION shihu_portable.shihu_stddev_samp(arr numeric[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT CASE WHEN w.n < 2 THEN NULL ELSE sqrt(w.m2 / (w.n - 1)::float8) END FROM shihu_portable.shihu_portable_welford(shihu_portable.shihu_portable_num_to_f64(arr)) w $f$;
CREATE FUNCTION shihu_portable.shihu_stddev_pop(arr numeric[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT CASE WHEN w.n = 0 THEN NULL ELSE sqrt(w.m2 / w.n::float8) END FROM shihu_portable.shihu_portable_welford(shihu_portable.shihu_portable_num_to_f64(arr)) w $f$;
CREATE FUNCTION shihu_portable.shihu_mad(arr double precision[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT shihu_portable.shihu_portable_mad(shihu_portable.shihu_portable_chk_f64(arr)) $f$;
CREATE FUNCTION shihu_portable.shihu_mad(arr bigint[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT shihu_portable.shihu_portable_mad((arr)::float8[]) $f$;
CREATE FUNCTION shihu_portable.shihu_mad(arr integer[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT shihu_portable.shihu_portable_mad((arr)::float8[]) $f$;
CREATE FUNCTION shihu_portable.shihu_mad(arr numeric[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT shihu_portable.shihu_portable_mad(shihu_portable.shihu_portable_num_to_f64(arr)) $f$;
CREATE FUNCTION shihu_portable.shihu_trimmed_mean(arr double precision[], proportion double precision) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT shihu_portable.shihu_portable_trimmed(shihu_portable.shihu_portable_chk_f64(arr), proportion) $f$;
CREATE FUNCTION shihu_portable.shihu_trimmed_mean(arr bigint[], proportion double precision) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT shihu_portable.shihu_portable_trimmed((arr)::float8[], proportion) $f$;
CREATE FUNCTION shihu_portable.shihu_trimmed_mean(arr integer[], proportion double precision) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT shihu_portable.shihu_portable_trimmed((arr)::float8[], proportion) $f$;
CREATE FUNCTION shihu_portable.shihu_trimmed_mean(arr numeric[], proportion double precision) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT shihu_portable.shihu_portable_trimmed(shihu_portable.shihu_portable_num_to_f64(arr), proportion) $f$;

-- ===== 3. histogram =====
CREATE FUNCTION shihu_portable.shihu_histogram(arr double precision[], bins integer) RETURNS TABLE(bin_index integer, bin_low double precision, bin_high double precision, count bigint, proportion double precision) LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT * FROM shihu_portable.shihu_portable_hist(shihu_portable.shihu_portable_chk_f64(arr), bins, false, NULL, NULL) $f$;
CREATE FUNCTION shihu_portable.shihu_histogram(arr double precision[], bins integer, min_val double precision, max_val double precision) RETURNS TABLE(bin_index integer, bin_low double precision, bin_high double precision, count bigint, proportion double precision) LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT * FROM shihu_portable.shihu_portable_hist(shihu_portable.shihu_portable_chk_f64(arr), bins, true, min_val, max_val) $f$;
CREATE FUNCTION shihu_portable.shihu_histogram(arr bigint[], bins integer) RETURNS TABLE(bin_index integer, bin_low double precision, bin_high double precision, count bigint, proportion double precision) LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT * FROM shihu_portable.shihu_portable_hist((arr)::float8[], bins, false, NULL, NULL) $f$;
CREATE FUNCTION shihu_portable.shihu_histogram(arr bigint[], bins integer, min_val double precision, max_val double precision) RETURNS TABLE(bin_index integer, bin_low double precision, bin_high double precision, count bigint, proportion double precision) LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT * FROM shihu_portable.shihu_portable_hist((arr)::float8[], bins, true, min_val, max_val) $f$;
CREATE FUNCTION shihu_portable.shihu_histogram(arr integer[], bins integer) RETURNS TABLE(bin_index integer, bin_low double precision, bin_high double precision, count bigint, proportion double precision) LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT * FROM shihu_portable.shihu_portable_hist((arr)::float8[], bins, false, NULL, NULL) $f$;
CREATE FUNCTION shihu_portable.shihu_histogram(arr integer[], bins integer, min_val double precision, max_val double precision) RETURNS TABLE(bin_index integer, bin_low double precision, bin_high double precision, count bigint, proportion double precision) LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT * FROM shihu_portable.shihu_portable_hist((arr)::float8[], bins, true, min_val, max_val) $f$;
CREATE FUNCTION shihu_portable.shihu_histogram(arr numeric[], bins integer) RETURNS TABLE(bin_index integer, bin_low double precision, bin_high double precision, count bigint, proportion double precision) LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT * FROM shihu_portable.shihu_portable_hist(shihu_portable.shihu_portable_num_to_f64(arr), bins, false, NULL, NULL) $f$;
CREATE FUNCTION shihu_portable.shihu_histogram(arr numeric[], bins integer, min_val double precision, max_val double precision) RETURNS TABLE(bin_index integer, bin_low double precision, bin_high double precision, count bigint, proportion double precision) LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT * FROM shihu_portable.shihu_portable_hist(shihu_portable.shihu_portable_num_to_f64(arr), bins, true, min_val, max_val) $f$;

-- ===== 4. weighted mean =====
CREATE FUNCTION shihu_portable.shihu_weighted_mean("values" double precision[], weights double precision[]) RETURNS double precision LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE STRICT AS $f$
BEGIN
  PERFORM shihu_portable.shihu_portable_chk_len(values, weights);
  RETURN shihu_portable.shihu_portable_wmean_core(values, weights);
END $f$;
CREATE FUNCTION shihu_portable.shihu_weighted_mean("values" bigint[], weights double precision[]) RETURNS double precision LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE STRICT AS $f$
BEGIN
  PERFORM shihu_portable.shihu_portable_chk_len(values, weights);
  RETURN shihu_portable.shihu_portable_wmean_core(values::float8[], weights);
END $f$;
CREATE FUNCTION shihu_portable.shihu_weighted_mean("values" integer[], weights double precision[]) RETURNS double precision LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE STRICT AS $f$
BEGIN
  PERFORM shihu_portable.shihu_portable_chk_len(values, weights);
  RETURN shihu_portable.shihu_portable_wmean_core(values::float8[], weights);
END $f$;
CREATE FUNCTION shihu_portable.shihu_weighted_mean("values" numeric[], weights double precision[]) RETURNS double precision LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE STRICT AS $f$
BEGIN
  PERFORM shihu_portable.shihu_portable_chk_wm_num_f64(values, weights);
  RETURN shihu_portable.shihu_portable_wmean_core_numf64(values::float8[], weights);
END $f$;
CREATE FUNCTION shihu_portable.shihu_weighted_mean("values" numeric[], weights numeric[]) RETURNS numeric LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE STRICT AS $f$
DECLARE r record; v numeric; wt numeric;
  num numeric := 0; den numeric := 0;
BEGIN
  IF cardinality(values) <> cardinality(weights) THEN
    PERFORM shihu_portable.shihu_portable_err_len(cardinality(values), cardinality(weights));
  END IF;
  FOR r IN SELECT a.x AS v, b.x AS wt FROM unnest(values) WITH ORDINALITY a(x, o) JOIN unnest(weights) WITH ORDINALITY b(x, o) USING (o) ORDER BY a.o LOOP
    v := r.v; wt := r.wt;
    IF v IS NOT NULL AND wt IS NOT NULL THEN
      IF v = 'NaN'::numeric OR wt = 'NaN'::numeric THEN PERFORM shihu_portable.shihu_portable_err_nan_wm_num(); END IF;
      IF wt < 0 THEN PERFORM shihu_portable.shihu_portable_err_negw_num(); END IF;
      num := num + v * wt;
      den := den + wt;
    END IF;
  END LOOP;
  IF den = 0 THEN RETURN NULL; END IF;
  RETURN num / den;
END $f$;

-- ===== 5. mode =====
CREATE FUNCTION shihu_portable.shihu_mode(arr double precision[]) RETURNS double precision LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT shihu_portable.shihu_portable_mode_f64(shihu_portable.shihu_portable_chk_f64(arr)) $f$;
CREATE FUNCTION shihu_portable.shihu_mode(arr bigint[]) RETURNS bigint LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT shihu_portable.shihu_portable_mode_int(arr) $f$;
CREATE FUNCTION shihu_portable.shihu_mode(arr integer[]) RETURNS integer LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT shihu_portable.shihu_portable_mode_int(arr) $f$;
CREATE FUNCTION shihu_portable.shihu_mode(arr numeric[]) RETURNS numeric LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE STRICT AS $f$
BEGIN
  PERFORM shihu_portable.shihu_portable_num_to_f64(arr);  -- raises on numeric NaN/+-Infinity
  RETURN shihu_portable.shihu_portable_mode_num(arr);
END $f$;
CREATE FUNCTION shihu_portable.shihu_mode(arr text[]) RETURNS text LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$ SELECT shihu_portable.shihu_portable_mode_text(arr) $f$;

-- ===== 6. summary =====
CREATE FUNCTION shihu_portable.shihu_summary(arr double precision[]) RETURNS TABLE(count bigint, null_count bigint, sum double precision, mean double precision, stddev_samp double precision, min double precision, q1 double precision, median double precision, q3 double precision, max double precision)
LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT w.n, (SELECT count(*) - count(e) FROM unnest(arr) e),
         CASE WHEN w.n = 0 THEN NULL ELSE w.total END,
         CASE WHEN w.n = 0 THEN NULL ELSE w.mean END,
         CASE WHEN w.n < 2 THEN NULL ELSE sqrt(w.m2 / (w.n - 1)::float8) END,
         CASE WHEN w.n = 0 THEN NULL ELSE s[1] END,
         CASE WHEN w.n = 0 THEN NULL ELSE shihu_portable.shihu_portable_q(s, 0.25) END,
         CASE WHEN w.n = 0 THEN NULL ELSE shihu_portable.shihu_portable_q(s, 0.50) END,
         CASE WHEN w.n = 0 THEN NULL ELSE shihu_portable.shihu_portable_q(s, 0.75) END,
         CASE WHEN w.n = 0 THEN NULL ELSE s[cardinality(s)] END
  FROM shihu_portable.shihu_portable_welford(shihu_portable.shihu_portable_chk_f64(arr)) w, LATERAL (SELECT shihu_portable.shihu_portable_sorted(shihu_portable.shihu_portable_chk_f64(arr)) AS s) q
$f$;
CREATE FUNCTION shihu_portable.shihu_summary(arr bigint[]) RETURNS TABLE(count bigint, null_count bigint, sum double precision, mean double precision, stddev_samp double precision, min double precision, q1 double precision, median double precision, q3 double precision, max double precision)
LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT w.n, (SELECT count(*) - count(e) FROM unnest(arr) e),
         CASE WHEN w.n = 0 THEN NULL ELSE w.total END,
         CASE WHEN w.n = 0 THEN NULL ELSE w.mean END,
         CASE WHEN w.n < 2 THEN NULL ELSE sqrt(w.m2 / (w.n - 1)::float8) END,
         CASE WHEN w.n = 0 THEN NULL ELSE s[1] END,
         CASE WHEN w.n = 0 THEN NULL ELSE shihu_portable.shihu_portable_q(s, 0.25) END,
         CASE WHEN w.n = 0 THEN NULL ELSE shihu_portable.shihu_portable_q(s, 0.50) END,
         CASE WHEN w.n = 0 THEN NULL ELSE shihu_portable.shihu_portable_q(s, 0.75) END,
         CASE WHEN w.n = 0 THEN NULL ELSE s[cardinality(s)] END
  FROM shihu_portable.shihu_portable_welford((arr)::float8[]) w, LATERAL (SELECT shihu_portable.shihu_portable_sorted((arr)::float8[]) AS s) q
$f$;
CREATE FUNCTION shihu_portable.shihu_summary(arr integer[]) RETURNS TABLE(count bigint, null_count bigint, sum double precision, mean double precision, stddev_samp double precision, min double precision, q1 double precision, median double precision, q3 double precision, max double precision)
LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT w.n, (SELECT count(*) - count(e) FROM unnest(arr) e),
         CASE WHEN w.n = 0 THEN NULL ELSE w.total END,
         CASE WHEN w.n = 0 THEN NULL ELSE w.mean END,
         CASE WHEN w.n < 2 THEN NULL ELSE sqrt(w.m2 / (w.n - 1)::float8) END,
         CASE WHEN w.n = 0 THEN NULL ELSE s[1] END,
         CASE WHEN w.n = 0 THEN NULL ELSE shihu_portable.shihu_portable_q(s, 0.25) END,
         CASE WHEN w.n = 0 THEN NULL ELSE shihu_portable.shihu_portable_q(s, 0.50) END,
         CASE WHEN w.n = 0 THEN NULL ELSE shihu_portable.shihu_portable_q(s, 0.75) END,
         CASE WHEN w.n = 0 THEN NULL ELSE s[cardinality(s)] END
  FROM shihu_portable.shihu_portable_welford((arr)::float8[]) w, LATERAL (SELECT shihu_portable.shihu_portable_sorted((arr)::float8[]) AS s) q
$f$;
CREATE FUNCTION shihu_portable.shihu_summary(arr numeric[]) RETURNS TABLE(count bigint, null_count bigint, sum double precision, mean double precision, stddev_samp double precision, min double precision, q1 double precision, median double precision, q3 double precision, max double precision)
LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $f$
  SELECT w.n, (SELECT count(*) - count(e) FROM unnest(arr) e),
         CASE WHEN w.n = 0 THEN NULL ELSE w.total END,
         CASE WHEN w.n = 0 THEN NULL ELSE w.mean END,
         CASE WHEN w.n < 2 THEN NULL ELSE sqrt(w.m2 / (w.n - 1)::float8) END,
         CASE WHEN w.n = 0 THEN NULL ELSE s[1] END,
         CASE WHEN w.n = 0 THEN NULL ELSE shihu_portable.shihu_portable_q(s, 0.25) END,
         CASE WHEN w.n = 0 THEN NULL ELSE shihu_portable.shihu_portable_q(s, 0.50) END,
         CASE WHEN w.n = 0 THEN NULL ELSE shihu_portable.shihu_portable_q(s, 0.75) END,
         CASE WHEN w.n = 0 THEN NULL ELSE s[cardinality(s)] END
  FROM shihu_portable.shihu_portable_welford(shihu_portable.shihu_portable_num_to_f64(arr)) w, LATERAL (SELECT shihu_portable.shihu_portable_sorted(shihu_portable.shihu_portable_num_to_f64(arr)) AS s) q
$f$;

-- ===== 7. aggregate =====
CREATE AGGREGATE shihu_concat_agg(anycompatiblearray) (
    SFUNC = array_cat,
    STYPE = anycompatiblearray
);

COMMIT;
