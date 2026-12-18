#!/usr/bin/env python3
"""Three-way oracle for shihu: Python reference vs Rust shihu vs shihu_portable.
Functional comparison only (no timing).
Usage: oracle_shihu.py --psql PATH --host SOCKDIR --port PORT --db DB --rust-schema public --port-schema shihu_portable --outdir DIR --tag NAME
"""
import argparse, subprocess, json, math, os, random
from decimal import Decimal, getcontext
getcontext().prec = 60

ap = argparse.ArgumentParser()
ap.add_argument("--psql", required=True); ap.add_argument("--host", required=True)
ap.add_argument("--port", required=True); ap.add_argument("--db", required=True)
ap.add_argument("--rust-schema", default=None)  # None => Rust shihu not available (e.g. PG18)
ap.add_argument("--port-schema", default="shihu_portable")
ap.add_argument("--outdir", required=True); ap.add_argument("--tag", required=True)
ap.add_argument("--r-out", default=None)
A = ap.parse_args()

def psql(sql):
    p = subprocess.run([A.psql, "-X", "-q", "-A", "-t", "-h", A.host, "-p", A.port, "-d", A.db, "-v", "ON_ERROR_STOP=0"],
                       input=sql, capture_output=True, text=True)
    return p.stdout

# ---------------- literal helpers ----------------
def flit(x):
    if x is None: return "NULL"
    if isinstance(x, str): return "'%s'::float8" % x
    if math.isnan(x): return "'NaN'::float8"
    if math.isinf(x): return "'%sInfinity'::float8" % ("-" if x < 0 else "")
    if x == 0.0 and math.copysign(1, x) < 0: return "'-0'::float8"
    return repr(float(x)) + "::float8"

def ilit(x): return "NULL" if x is None else str(x)
def nlit(x): return "NULL" if x is None else "'%s'::numeric" % x
def tlit(x): return "NULL" if x is None else "'" + x.replace("'", "''") + "'"

def arrlit(vals, typ, lit):
    if vals is None: return "NULL::%s[]" % typ
    return "ARRAY[%s]::%s[]" % (",".join(lit(v) for v in vals), typ) if vals else "'{}'::%s[]" % typ

TYPES = [("float8", "double precision", flit), ("int8", "bigint", ilit), ("int4", "integer", ilit), ("numeric", "numeric", nlit)]

# ---------------- datasets ----------------
rng = random.Random(20261218)
DS = []  # (name, kind, values)  values: list of python numbers/strings/None
def add(name, vals): DS.append((name, vals))
add("normal", [round(rng.gauss(50, 10), 3) for _ in range(31)])
add("skewed", [round(rng.expovariate(0.3), 3) for _ in range(24)])
add("outliers", [1.0, 2.0, 2.5, 3.0, 3.5, 4.0, 100.0, -50.0, 3.2])
add("constant", [7.0] * 8)
add("ties_heavy", [rng.choice([1.0, 2.0, 3.0]) for _ in range(20)])
add("big", [1e16, 1.0, -1e16, 3.0, 1e16, 2.0])
add("small", [1e-9, 3e-9, 2e-9, 2.5e-9, -1e-9])
add("negative", [-5.5, -1.25, -3.0, -3.0, -9.75, -0.5])
add("null_mixed", [1.0, None, 3.0, None, 2.0, 5.0, None])
add("even_len", [4.0, 1.0, 3.0, 2.0])
add("odd_len", [3.0, 1.0, 2.0])
add("single", [42.5])
add("two", [1.5, 2.5])
add("empty", [])
add("all_null", [None, None])
add("dup_pairs", [3.0, 1.0, 3.0, 1.0])
add("signed_zero", [0.0, -0.0, 0.0, -0.0, 1.0])
add("signed_zero_rev", [-0.0, 0.0])
add("ints_like", [5.0, 3.0, 9.0, 1.0, 3.0, 7.0, 3.0])
add("many", [round(rng.uniform(-100, 100), 4) for _ in range(101)])
add("with_inf", [1.0, float("inf"), 3.0])
add("with_neginf", [float("-inf"), 2.0, 3.0, 4.0])
add("with_nan", [1.0, float("nan"), 3.0])
INTDS = []
def addi(name, vals): INTDS.append((name, vals))
addi("i_normal", [rng.randint(-1000, 1000) for _ in range(25)])
addi("i_ties", [rng.choice([1, 2, 3, 4]) for _ in range(17)])
addi("i_null", [3, None, 1, None, 2])
addi("i_empty", [])
addi("i_single", [9])
addi("i_even", [10, 20, 30, 45])
addi("i_big", [9223372036854775807, -9223372036854775808, 5])
addi("i_neg", [-7, -3, -3, -9])
NUMDS = []
def addn(name, vals): NUMDS.append((name, vals))
addn("n_money", ["120.50", "135.00", None, "98.25", "210.00", "145.75"])
addn("n_scale", ["1.10", "1.1", "2.00", "1.100", "3"])
addn("n_tiny", ["1e-20", "3e-20", "2e-20"])
addn("n_huge", ["1e40", "3e40", "123456789012345678901234567890"])
addn("n_empty", [])
addn("n_single", ["5.5"])
addn("n_nan", ["1", "NaN"])
addn("n_inf", ["1", "Infinity"])
addn("n_neginf", ["-Infinity", "2"])
TEXTDS = [("t_basic", ["b", "a", "b", "a"]), ("t_case", ["B", "a", "B", "a"]), ("t_null", [None, "x", "x", None, "y"]),
          ("t_empty", []), ("t_unicode", ["石虎", "雲豹", "石虎", "abc"]), ("t_tie3", ["c", "b", "a", "c", "b", "a"])]

def to_float(v):
    if v is None: return None
    if isinstance(v, str):
        return float(v)
    return float(v)

# ---------------- Python reference ----------------
ERR = ("ERROR",)
def isnan(x): return isinstance(x, float) and math.isnan(x)
def nonnull(vals): return [to_float(v) for v in vals if v is not None]
def raw_nn(vals): return [v for v in vals if v is not None]  # original ints / numeric strings, no float conversion

def chk_f64(vals):
    return any(isnan(to_float(v)) for v in vals if v is not None)
def chk_num(vals):
    return any(v is not None and (str(v) in ("NaN", "Infinity", "-Infinity")) for v in vals)

def q7(s, p):
    n = len(s)
    if n == 1: return s[0]
    h = p * (n - 1)
    lo = math.floor(h); hi = math.ceil(h)
    if lo == hi: return s[lo]
    frac = h - lo
    return s[lo] + frac * (s[hi] - s[lo])

def skey(x):  # total order: -0 before +0
    return (x, 0 if (x == 0.0 and math.copysign(1, x) < 0) else 1)
def ssort(v): return sorted(v, key=skey)

def welford(v):
    n = 0; total = 0.0; mean = 0.0; m2 = 0.0
    for x in v:
        total += x; n += 1
        d = x - mean; mean += d / n; d2 = x - mean; m2 += d * d2
    return n, total, mean, m2

def median_ref(s):
    n = len(s)
    if n == 0: return None
    if n % 2 == 1: return s[n // 2]
    return s[n // 2 - 1] + (s[n // 2] - s[n // 2 - 1]) * 0.5

def first_extreme(v, want_max):
    best = None
    for x in v:
        if best is None: best = x
        elif want_max and x > best: best = x
        elif (not want_max) and x < best: best = x
    return best

def trimmed(v, p):
    s = ssort(v); n = len(s)
    if n == 0: return None
    cut = math.floor(n * p)
    if cut * 2 >= n: return None
    sl = s[cut:n - cut]; tot = 0.0
    for x in sl: tot += x
    return tot / len(sl)

def mode_f(v):
    if not v: return None
    s = ssort(v); best = s[0]; bc = 0; i = 0
    while i < len(s):
        j = i
        while j < len(s) and s[j] == s[i]: j += 1
        if j - i > bc: bc = j - i; best = s[i]
        i = j
    return best

def hist(v, bins, bounds=None):
    if bins < 1: return ("ERR", "bins must be >= 1, got %d" % bins)
    if not v: return []
    if bounds is None:
        lo = first_extreme(v, False); hi = first_extreme(v, True)
    else:
        a, b = bounds
        if not (math.isfinite(a) and math.isfinite(b) and a <= b):
            return ("ERR", "invalid histogram bounds")
        lo, hi = a, b
    b = bins; counts = [0] * b
    if hi - lo == 0.0:
        inside = sum(1 for x in v if x == lo); counts[0] = inside
        return [(i + 1, lo, hi, counts[i], counts[i] / inside if inside > 0 else 0.0) for i in range(b)]
    width = (hi - lo) / b; inr = 0
    for x in v:
        if x < lo or x > hi: continue
        inr += 1
        if x == hi: idx = b - 1
        else:
            q_ = (x - lo) / width; idx = 0 if math.isnan(q_) else math.floor(q_)  # NaN quotient (-Inf - -Inf): Rust saturating cast -> bin 0; idx = max(0, min(b - 1, idx))
        counts[idx] += 1
    out = []
    for i in range(b):
        bl = lo + i * width; bh = hi if i + 1 == b else lo + (i + 1) * width
        out.append((i + 1, bl, bh, counts[i], counts[i] / inr if inr > 0 else 0.0))
    return out

# ---------------- build cases ----------------
# case: dict(fn, key, sql_template with {s}, kind, expected, cmp)
cases = []
def C(fn, key, sql, expected, cmp="float"):
    cases.append(dict(fn=fn, key=key, sql=sql, expected=expected, cmp=cmp))

def guard(short, vals):
    """returns error tag or None"""
    if short == "float8":
        return "nan_f64" if chk_f64(vals) else None
    if short == "numeric":
        return "naninf_num" if chk_num(vals) else None
    return None

def datasets_for(short):
    if short in ("int8", "int4"): return INTDS
    if short == "numeric": return NUMDS
    return DS

for short, typ, lit in TYPES:
    for name, vals in datasets_for(short):
        a = arrlit(vals, typ, lit)
        if short == "int4" and any(v is not None and not (-2147483648 <= v <= 2147483647) for v in vals):
            continue
        g = guard(short, vals)
        nn = nonnull(vals)
        key = "%s/%s" % (short, name)
        # count / null_count
        C("shihu_count(%s)" % short, key, "shihu_count(%s)::text" % a, str(len(nn)), "exact")
        C("shihu_null_count(%s)" % short, key, "shihu_null_count(%s)::text" % a, str(sum(1 for v in vals if v is None)), "exact")
        # sum
        if g: exp = ("ERR", g)
        elif not nn: exp = None
        elif short == "float8": exp = welford(nn)[1]
        elif short in ("int8", "int4"): exp = str(sum(int(v) for v in raw_nn(vals)))
        else: exp = str(sum(Decimal(v) for v in raw_nn(vals)))
        cmp = "exact" if short != "float8" else "float"
        C("shihu_sum(%s)" % short, key, "shihu_sum(%s)::text" % a, exp, "exact" if short != "float8" else "float")
        # mean
        if g: exp = ("ERR", g)
        elif not nn: exp = None
        elif short == "float8": exp = welford(nn)[2]
        elif short in ("int8", "int4"): exp = float(sum(int(v) for v in raw_nn(vals))) / len(nn)
        else: exp = None
        if short == "numeric" and not g and nn:
            C("shihu_mean(numeric)", key, "shihu_mean(%s)::text" % a, "NUMERIC_MEAN", "nummean")
        else:
            C("shihu_mean(%s)" % short, key, "shihu_mean(%s)::text" % a, exp, "exact" if short == "numeric" else "float")
        if short == "numeric":
            cases[-1]["vals"] = nn
        # min / max
        for f, wm in (("min", True), ("max", False)):
            pass
        for f in ("min", "max"):
            gg = g
            if short == "numeric":
                gg = "nan_f64" if any(v is not None and str(v) == "NaN" for v in vals) else None
            if gg: exp = ("ERR", gg)
            elif not nn: exp = None
            elif short == "float8": exp = first_extreme([to_float(v) for v in vals if v is not None], f == "max")
            elif short in ("int8", "int4"): exp = str(max(int(v) for v in raw_nn(vals)) if f == "max" else min(int(v) for v in raw_nn(vals)))
            else: exp = ("DEC", str(max(Decimal(v) for v in raw_nn(vals)) if f == "max" else min(Decimal(v) for v in raw_nn(vals))))
            C("shihu_%s(%s)" % (f, short), key, "shihu_%s(%s)::text" % (f, a), exp, "float" if short == "float8" else ("dec" if short == "numeric" else "exact"))
        # range
        gg = g
        if short == "numeric":
            gg = "nan_f64" if any(v is not None and str(v) == "NaN" for v in vals) else None
        if gg: exp = ("ERR", gg)
        elif not nn: exp = None
        elif short == "float8": exp = max(nn) - min(nn)
        elif short == "int4": exp = str(int(max(nn) - min(nn)))
        elif short == "int8": exp = str(max(int(v) for v in raw_nn(vals)) - min(int(v) for v in raw_nn(vals)))
        else: exp = ("DEC", str(max(Decimal(v) for v in raw_nn(vals)) - min(Decimal(v) for v in raw_nn(vals))))
        C("shihu_range(%s)" % short, key, "shihu_range(%s)::text" % a, exp, "float" if short == "float8" else ("dec" if short != "int4" else "exact"))
        s = ssort(nn)
        if g: 
            for fn in ("median", "iqr", "mad"):
                C("shihu_%s(%s)" % (fn, short), key, "shihu_%s(%s)::text" % (fn, a), ("ERR", g))
        else:
            C("shihu_median(%s)" % short, key, "shihu_median(%s)::text" % a, median_ref(s))
            C("shihu_iqr(%s)" % short, key, "shihu_iqr(%s)::text" % a, None if not s else q7(s, 0.75) - q7(s, 0.25))
            if not s: mad = None
            else:
                med = q7(s, 0.5); mad = q7(sorted(abs(x - med) for x in s), 0.5)
            C("shihu_mad(%s)" % short, key, "shihu_mad(%s)::text" % a, mad)
        for p in (0.0, 0.25, 0.5, 0.9, 1.0):
            e = ("ERR", g) if g else (None if not s else q7(s, p))
            C("shihu_percentile(%s)" % short, key + "/p=%s" % p, "shihu_percentile(%s, %s)::text" % (a, repr(p)), e)
        ps = [0.1, None, 0.5, 0.99]
        e = ("ERR", g) if g else (None if not s else [None if p is None else q7(s, p) for p in ps])
        C("shihu_percentiles(%s)" % short, key, "coalesce(shihu_percentiles(%s, ARRAY[0.1, NULL, 0.5, 0.99]::float8[])::text, 'NULL')" % a, e, "arr")
        n_, total, mean, m2 = welford(nn) if nn else (0, 0, 0, 0)
        for fn in ("var_samp", "var_pop", "stddev_samp", "stddev_pop"):
            if g: e = ("ERR", g)
            elif fn in ("var_samp", "stddev_samp"):
                e = None if n_ < 2 else (m2 / (n_ - 1) if fn == "var_samp" else math.sqrt(m2 / (n_ - 1)))
            else:
                e = None if n_ == 0 else (m2 / n_ if fn == "var_pop" else math.sqrt(m2 / n_))
            C("shihu_%s(%s)" % (fn, short), key, "shihu_%s(%s)::text" % (fn, a), e)
        for prop in (0.0, 0.1, 0.2, 0.45):
            e = ("ERR", g) if g else trimmed(nn, prop)
            C("shihu_trimmed_mean(%s)" % short, key + "/t=%s" % prop, "shihu_trimmed_mean(%s, %s)::text" % (a, repr(prop)), e)
        for bins in (1, 3, 4):
            e = ("ERR", g) if g else hist(nn, bins)
            C("shihu_histogram(%s)" % short, key + "/b=%d" % bins, "coalesce((SELECT json_agg(h ORDER BY bin_index)::text FROM shihu_histogram(%s, %d) h), '[]')" % (a, bins), e, "hist")
        for bins, bnds in ((2, (0.0, 10.0)), (3, (1.0, 4.0))):
            e = ("ERR", g) if g else hist(nn, bins, bnds)
            C("shihu_histogram_bounded(%s)" % short, key + "/b=%d/%s" % (bins, bnds), "coalesce((SELECT json_agg(h ORDER BY bin_index)::text FROM shihu_histogram(%s, %d, %s, %s) h), '[]')" % (a, bins, repr(bnds[0]), repr(bnds[1])), e, "hist")
        # summary
        if g: e = ("ERR", g)
        else:
            nc = sum(1 for v in vals if v is None)
            if not nn: e = [0, nc, None, None, None, None, None, None, None, None]
            else:
                e = [n_, nc, total, mean, None if n_ < 2 else math.sqrt(m2 / (n_ - 1)), s[0], q7(s, .25), q7(s, .5), q7(s, .75), s[-1]]
        C("shihu_summary(%s)" % short, key, "(SELECT row_to_json(t)::text FROM shihu_summary(%s) t)" % a, e, "summary")
        # mode
        if short == "float8":
            e = ("ERR", g) if g else mode_f(nn)
            C("shihu_mode(float8)", key, "shihu_mode(%s)::text" % a, e, "float_signed")
        elif short in ("int8", "int4"):
            if not nn: e = None
            else:
                cnt = {}
                for x in nn: cnt[x] = cnt.get(x, 0) + 1
                best = min(cnt, key=lambda x: (-cnt[x], x)); e = str(int(best))
            C("shihu_mode(%s)" % short, key, "shihu_mode(%s)::text" % a, e, "exact")
        else:
            if g: e = ("ERR", g)
            elif not nn: e = None
            else:
                cnt = {}
                for v in [v for v in vals if v is not None]:
                    d = Decimal(v); 
                    hit = [k for k in cnt if Decimal(k) == d]
                    if hit: cnt[hit[0]] += 1
                    else: cnt[v] = 1
                best = min(cnt, key=lambda k: (-cnt[k], Decimal(k)))
                bd = Decimal(best)
                rep = next(v for v in vals if v is not None and Decimal(v) == bd)
                e = ("DEC", bd, rep)
            C("shihu_mode(numeric)", key, "shihu_mode(%s)::text" % a, e, "nummode")

# text mode
for name, vals in TEXTDS:
    a = arrlit(vals, "text", tlit)
    nn = [v for v in vals if v is not None]
    if not nn: e = None
    else:
        cnt = {}
        for x in nn: cnt[x] = cnt.get(x, 0) + 1
        e = min(cnt, key=lambda x: (-cnt[x], x.encode()))
    C("shihu_mode(text)", "text/" + name, "shihu_mode(%s)" % a, e, "text")

# weighted mean
WM = [
 ("float8", "double precision", flit, "float8", "double precision", flit, [([1.0, 2.0, 3.0], [1.0, 2.0, 3.0]), ([1.0, None, 3.0], [1.0, 5.0, 1.0]), ([1.0, 2.0], [0.0, 0.0]), ([1.0, 2.0], [1.0]), ([1.0, 2.0], [-1.0, 1.0]), ([], []), ([None], [None]), ([float("inf"), 2.0], [1.0, 1.0]), ([1.0, 2.0], [float("inf"), 1.0]), ([1.0, 2.0], [float("nan"), 1.0]), ([float("nan"), 2.0], [1.0, 0.0]), ([2.0, 4.0, 6.0, 8.0], [0.5, 1.5, 0.0, 2.0])]),
 ("int8", "bigint", ilit, "float8", "double precision", flit, [([1, 2, 3], [1.0, 2.0, 3.0]), ([1, None, 3], [1.0, 5.0, 1.0]), ([9223372036854775807, 1], [1.0, 1.0])]),
 ("int4", "integer", ilit, "float8", "double precision", flit, [([1, 2, 3], [1.0, 2.0, 3.0]), ([1, None, 3], [None, 5.0, 1.0])]),
 ("numeric", "numeric", nlit, "float8", "double precision", flit, [(["1.5", "2.5", "3"], [1.0, 2.0, 3.0]), (["1", "NaN"], [1.0, 1.0]), (["Infinity", "2"], [1.0, 1.0]), (["1", None], [1.0, 3.0]), (["1", "2"], [float("inf"), 1.0])]),
]
for vs, vt, vl, ws, wt_, wl, lst in WM:
    for i, (v, w) in enumerate(lst):
        a = arrlit(v, vt, vl); b = arrlit(w, wt_, wl)
        e = None
        if len(v) != len(w): e = ("ERR", "len")
        else:
            num = 0.0; den = 0.0; err = None
            for x, y in zip(v, w):
                if x is None or y is None: continue
                xf = to_float(x); yf = float(y)
                if vs == "numeric" and str(x) in ("NaN", "Infinity", "-Infinity"): err = "naninf_num"; break
                if vs != "numeric" and isnan(xf): err = "nan_f64"; break
                if isnan(yf) or math.isinf(yf): err = "naninf_w"; break
                if yf < 0: err = "negw"; break
                num += xf * yf; den += yf
            if err: e = ("ERR", err)
            elif den == 0.0: e = None
            else: e = num / den
        C("shihu_weighted_mean(%s,%s)" % (vs, ws), "wm/%s/%d" % (vs, i), "shihu_weighted_mean(%s, %s)::text" % (a, b), e)
WMN = [(["1", "2"], ["1", "3"]), (["1", None], ["1", "3"]), (["1", "2"], ["0", "0"]), (["1", "2"], ["-1", "1"]), (["1", "2"], ["1"]),
       (["1", "2"], ["Infinity", "1"]), (["1", "2"], ["NaN", "1"]), (["0.1", "0.2"], ["1", "2"]), ([], []), (["1.123456789012345678901234567890", "2"], ["3", "7"])]
for i, (v, w) in enumerate(WMN):
    a = arrlit(v, "numeric", nlit); b = arrlit(w, "numeric", nlit)
    if len(v) != len(w): e = ("ERR", "len")
    else:
        num = Decimal(0); den = Decimal(0); err = None
        for x, y in zip(v, w):
            if x is None or y is None: continue
            if x == "NaN" or y == "NaN": err = "nan_wm_num"; break
            if Decimal(y) < 0: err = "negw_num"; break
            if x in ("Infinity", "-Infinity") or y in ("Infinity", "-Infinity"):
                num = Decimal("NaN"); den = Decimal(1); continue
            num += Decimal(x) * Decimal(y); den += Decimal(y)
        if err: e = ("ERR", err)
        elif den == 0: e = None
        else: e = ("DEC", num / den)
    C("shihu_weighted_mean(numeric,numeric)", "wmn/%d" % i, "shihu_weighted_mean(%s, %s)::text" % (a, b), e, "dec")

# error / edge parameter cases
edge = [
 ("shihu_percentile(float8)", "edge/empty_invalid_p", "shihu_percentile('{}'::float8[], 1.5)::text", None, "float"),
 ("shihu_percentile(float8)", "edge/p_nan", "shihu_percentile('{1,2,3}'::float8[], 'NaN')::text", ("ERR", "p"), "float"),
 ("shihu_percentile(float8)", "edge/p_gt1", "shihu_percentile('{1,2,3}'::float8[], 1.5)::text", ("ERR", "p"), "float"),
 ("shihu_percentile(float8)", "edge/p_neg", "shihu_percentile('{1,2,3}'::int[], -0.1)::text", ("ERR", "p"), "float"),
 ("shihu_percentiles(float8)", "edge/ps_null_elem", "coalesce(shihu_percentiles('{1,2,3}'::float8[], '{NULL}'::float8[])::text,'NULL')", [None], "arr"),
 ("shihu_percentiles(float8)", "edge/ps_empty", "coalesce(shihu_percentiles('{1,2,3}'::float8[], '{}'::float8[])::text,'NULL')", [], "arr"),
 ("shihu_percentiles(float8)", "edge/ps_invalid", "coalesce(shihu_percentiles('{1,2,3}'::float8[], '{0.5,1.5}'::float8[])::text,'NULL')", ("ERR", "p"), "arr"),
 ("shihu_percentiles(float8)", "edge/empty_invalid", "coalesce(shihu_percentiles('{}'::float8[], '{1.5}'::float8[])::text,'NULL')", None, "arr"),
 ("shihu_trimmed_mean(float8)", "edge/prop_0.5", "shihu_trimmed_mean('{1,2,3}'::float8[], 0.5)::text", ("ERR", "trim"), "float"),
 ("shihu_trimmed_mean(float8)", "edge/prop_nan", "shihu_trimmed_mean('{1,2,3}'::float8[], 'NaN')::text", ("ERR", "trim"), "float"),
 ("shihu_trimmed_mean(float8)", "edge/empty_bad_prop", "shihu_trimmed_mean('{}'::float8[], 0.7)::text", ("ERR", "trim"), "float"),
 ("shihu_trimmed_mean(float8)", "edge/prop_neg", "shihu_trimmed_mean('{1,2,3}'::numeric[], -0.1)::text", ("ERR", "trim"), "float"),
 ("shihu_histogram(float8)", "edge/bins0", "coalesce((SELECT json_agg(h)::text FROM shihu_histogram('{1,2,3}'::float8[], 0) h), '[]')", ("ERR", "bins"), "hist"),
 ("shihu_histogram(float8)", "edge/empty_bins0", "coalesce((SELECT json_agg(h)::text FROM shihu_histogram('{}'::float8[], 0) h), '[]')", ("ERR", "bins"), "hist"),
 ("shihu_histogram_bounded(float8)", "edge/bad_bounds", "coalesce((SELECT json_agg(h)::text FROM shihu_histogram('{1,2,3}'::float8[], 2, 5, 1) h), '[]')", ("ERR", "bounds"), "hist"),
 ("shihu_histogram_bounded(float8)", "edge/empty_bad_bounds", "coalesce((SELECT json_agg(h)::text FROM shihu_histogram('{}'::float8[], 2, 5, 1) h), '[]')", [], "hist"),
 ("shihu_histogram_bounded(float8)", "edge/inf_bounds", "coalesce((SELECT json_agg(h)::text FROM shihu_histogram('{1,2,3}'::float8[], 2, 0, 'Infinity') h), '[]')", ("ERR", "bounds"), "hist"),
 ("shihu_histogram_bounded(float8)", "edge/nan_bounds", "coalesce((SELECT json_agg(h)::text FROM shihu_histogram('{1,2,3}'::int[], 2, 'NaN', 3) h), '[]')", ("ERR", "bounds"), "hist"),
 ("shihu_histogram(float8)", "edge/const", "coalesce((SELECT json_agg(h ORDER BY bin_index)::text FROM shihu_histogram('{7,7,7}'::float8[], 3) h), '[]')", hist([7.0]*3, 3), "hist"),
 ("shihu_histogram(float8)", "edge/inf_values", "coalesce((SELECT json_agg(h ORDER BY bin_index)::text FROM shihu_histogram('{-Infinity,0,Infinity}'::float8[], 2) h), '[]')", hist([float('-inf'), 0.0, float('inf')], 2), "hist"),
 ("shihu_sum(float8)", "edge/2d", "shihu_sum('{{1,2},{3,4}}'::float8[])::text", 10.0, "float"),
 ("shihu_median(float8)", "edge/2d", "shihu_median('{{1,2},{3,4}}'::float8[])::text", 2.5, "float"),
 ("shihu_null_count(float8)", "edge/2d", "shihu_null_count('{{1,NULL},{3,4}}'::float8[])::text", "1", "exact"),
 ("shihu_sum(float8)", "edge/lower_bound0", "shihu_sum('[0:1]={5,6}'::float8[])::text", 11.0, "float"),
 ("shihu_median(float8)", "edge/null_array", "coalesce(shihu_median(NULL::float8[])::text, 'NULL')", None, "float"),
 ("shihu_count(float8)", "edge/null_array", "coalesce(shihu_count(NULL::float8[])::text, 'NULL')", None, "exact"),
 ("shihu_mode(float8)", "edge/neg0_pos0", "shihu_mode('{0.0,-0.0}'::float8[])::text", -0.0, "float_signed"),
 ("shihu_min(float8)", "edge/pos0_neg0", "shihu_min('{0.0,-0.0}'::float8[])::text", 0.0, "float_signed"),
 ("shihu_min(float8)", "edge/neg0_pos0", "shihu_min('{-0.0,0.0}'::float8[])::text", -0.0, "float_signed"),
 ("shihu_max(float8)", "edge/pos0_neg0", "shihu_max('{0.0,-0.0}'::float8[])::text", 0.0, "float_signed"),
 ("shihu_weighted_mean(float8,float8)", "edge/2d", "shihu_weighted_mean('{{1,2},{3,4}}'::float8[], '{{1,1,1,1}}'::float8[])::text", 2.5, "float"),
 ("shihu_weighted_mean(float8,float8)", "edge/neg_inf_w", "shihu_weighted_mean('{1,2}'::float8[], '{-Infinity,1}'::float8[])::text", ("ERR", "naninf_w"), "float"),
 ("shihu_weighted_mean(float8,float8)", "edge/empty_mismatch", "shihu_weighted_mean('{}'::float8[], '{1}'::float8[])::text", ("ERR", "len"), "float"),
]
for fn, key, sql, e, cmp in edge:
    C(fn, key, sql, e, cmp)
# concat_agg
C("shihu_concat_agg", "agg/basic", "(SELECT coalesce(shihu_concat_agg(a)::text,'NULL') FROM (VALUES (ARRAY[1,2]), (ARRAY[3]), (NULL::int[])) t(a))", "{1,2,3}", "text")
C("shihu_concat_agg", "agg/nulls_inside", "(SELECT coalesce(shihu_concat_agg(a)::text,'NULL') FROM (VALUES (ARRAY[1,NULL,2]), (ARRAY[3])) t(a))", "{1,NULL,2,3}", "text")
C("shihu_concat_agg", "agg/all_null", "(SELECT coalesce(shihu_concat_agg(a)::text,'NULL') FROM (VALUES (NULL::int[])) t(a))", None, "text")
C("shihu_concat_agg", "agg/text", "(SELECT coalesce(shihu_concat_agg(a)::text,'NULL') FROM (VALUES (ARRAY['x','y']), (ARRAY['z'])) t(a))", "{x,y,z}", "text")

# ---------------- execute ----------------
def run_schema(schema):
    lines = ["SET statement_timeout = '120s';", "SET temp_file_limit = '1GB';", "SET search_path = %s, pg_catalog;" % schema]
    for i, c in enumerate(cases):
        lines.append("\\set ON_ERROR_STOP off")
        lines.append("SELECT '@@%d', (%s);" % (i, c["sql"]))
    out = subprocess.run([A.psql, "-X", "-q", "-A", "-t", "-h", A.host, "-p", A.port, "-d", A.db],
                         input="\n".join(lines) + "\n", capture_output=True, text=True).stdout
    res = {}; errs = {}
    last = None
    for line in out.splitlines():
        if line.startswith("@@"):
            idx, _, val = line.partition("|")
            last = int(idx[2:]); res[last] = val
        elif line.startswith("ERROR:") or "ERROR:" in line:
            if last is not None and last + 1 not in res:
                errs[last + 1] = line.split("ERROR:", 1)[1].strip()
    # error lines appear before the failed statement's output; map by order: an error belongs to the next @@? 
    return res, out

def run_schema2(schema):
    # robust: run each statement separately is slow; parse: ERROR line precedes nothing; track sequence
    lines = ["SET statement_timeout = '120s';", "SET temp_file_limit = '1GB';", "SET search_path = %s, pg_catalog;" % schema]
    for i, c in enumerate(cases):
        lines.append("SELECT '@@%d', (%s);" % (i, c["sql"]))
    out = subprocess.run([A.psql, "-X", "-q", "-A", "-t", "-h", A.host, "-p", A.port, "-d", A.db],
                         input="\n".join(lines) + "\n", capture_output=True, text=True)
    res = {}; pending_err = None; expected_idx = 0
    for line in (out.stdout + "\n" + out.stderr).splitlines():
        pass
    return out

def execute(schema):
    lines = ["SET statement_timeout = '120s';", "SET temp_file_limit = '1GB';", "SET search_path = %s, pg_catalog;" % schema]
    for i, c in enumerate(cases):
        lines.append("SELECT '@@%d', (%s);" % (i, c["sql"]))
    script = "\n".join(lines) + "\n"
    import shlex
    cmd = " ".join(shlex.quote(x) for x in [A.psql, "-X", "-q", "-A", "-t", "-h", A.host, "-p", A.port, "-d", A.db]) + " 2>&1"
    out = subprocess.run(cmd, shell=True, input=script, capture_output=True, text=True)
    res = {}
    joined = []
    for line in out.stdout.splitlines():
        if line.startswith("@@") or line.startswith("ERROR:") or not joined:
            joined.append(line)
        else:
            joined[-1] += " " + line
    nxt = 0
    for line in joined:
        if line.startswith("@@"):
            idx, _, val = line.partition("|"); idx = int(idx[2:])
            res[idx] = ("OK", val); nxt = idx + 1
        elif line.startswith("ERROR:"):
            res[nxt] = ("ERR", line.split("ERROR:", 1)[1].strip()); nxt += 1
    return res, out.stdout

# ---------------- comparison ----------------
def parse_float(t):
    if t is None or t == "NULL" or t == "": return None
    return float(t)

def fnum_eq(e, a):
    """returns (ok, abs_err) for floats"""
    if e is None and a is None: return True, 0.0
    if e is None or a is None: return False, float("inf")
    if math.isnan(e) or math.isnan(a): return math.isnan(e) and math.isnan(a), 0.0
    if math.isinf(e) or math.isinf(a): return e == a, 0.0 if e == a else float("inf")
    ae = abs(e - a)
    ok = ae <= 1e-12 * max(abs(e), abs(a)) or ae == 0.0
    return ok, ae

def signed_str(x):
    if x == 0.0 and math.copysign(1, x) < 0: return "-0"
    return None

def compare(c, got):
    try:
        return _compare(c, got)
    except Exception as ex:
        return False, None, 'compare exception %r got=%r' % (ex, got)

def _compare(c, got):
    """got: (OK, text) or (ERR, msg) or None. returns (ok, abs_err, note)"""
    exp = c["expected"]; cmp = c["cmp"]
    if got is None: return False, None, "no result"
    if isinstance(exp, tuple) and exp and exp[0] == "ERR":
        if got[0] == "ERR": return True, None, ""
        return False, None, "expected error %s, got %s" % (exp[1], got[1])
    if got[0] == "ERR": return False, None, "unexpected error: " + got[1]
    t = got[1]
    if cmp == "exact" or cmp == "text":
        a = None if t in ("NULL", "") else t
        ok = a == exp
        if not ok and a is not None and exp is not None and cmp == "exact":
            try: ok = Decimal(a) == Decimal(exp)
            except Exception: ok = False
        return ok, None, "" if ok else "exp %r got %r" % (exp, a)
    if cmp == "float":
        a = parse_float(t)
        ok, ae = fnum_eq(exp, a)
        return ok, ae, "" if ok else "exp %r got %r" % (exp, t)
    if cmp == "float_signed":
        a = parse_float(t)
        ok, ae = fnum_eq(exp, a)
        if ok and exp is not None and exp == 0.0:
            es = "-0" if math.copysign(1, exp) < 0 else "0"
            if t != es: ok = False
        return ok, ae, "" if ok else "exp %r got %r" % (exp, t)
    if cmp == "dec":
        if exp is None: return t in ("NULL", ""), None, ""
        d = Decimal(exp[1] if isinstance(exp, tuple) else exp)
        if t in ("NULL", ""): return False, None, "got NULL"
        a = Decimal(t)
        if d.is_nan() or a.is_nan():
            ok = d.is_nan() and a.is_nan()
            return ok, None, "" if ok else "exp %s got %s" % (d, t)
        if d.is_infinite() or a.is_infinite():
            ok = (d == a)
            return ok, None, "" if ok else "exp %s got %s" % (d, t)
        ae = abs(a - d)
        # numeric division in PostgreSQL rounds to its result scale; accept exact or <= 1e-12 relative
        ok = ae == 0 or ae <= Decimal("1e-12") * max(abs(a), abs(d))
        return ok, float(ae), "" if ok else "exp %s got %s" % (d, t)
    if cmp == "nummode":
        if exp is None: return t in ("NULL", ""), None, ""
        _, bd, rep = exp
        ok = t != "NULL" and Decimal(t) == bd
        return ok, None, "" if ok else "exp %s (repr %s) got %s" % (bd, rep, t)
    if cmp == "nummean":
        vals = c.get("vals")
        if not vals: return t == "NULL", None, ""
        # numeric mean exact value; PG avg may round to scale: compare within 1e-12 relative using Decimal
        if t == "NULL": return False, None, "got NULL"
        m = sum(Decimal(v) for v in vals) / len(vals)
        dd = Decimal(t)
        ae = abs(dd - m)
        ok = ae <= Decimal("1e-12") * max(abs(m), abs(dd))
        return ok, float(ae), "" if ok else "exp %s got %s" % (m, t)
    if cmp == "arr":
        if exp is None: return t == "NULL", None, ""
        if t == "NULL": return False, None, "got NULL"
        inner = t.strip("{}")
        parts = [] if inner == "" else inner.split(",")
        if len(parts) != len(exp): return False, None, "len exp %d got %s" % (len(exp), t)
        mx = 0.0
        for e, p in zip(exp, parts):
            a = None if p == "NULL" else float(p)
            ok, ae = fnum_eq(e, a)
            mx = max(mx, ae)
            if not ok: return False, mx, "exp %r got %s" % (exp, t)
        return True, mx, ""
    if cmp in ("hist", "summary"):
        if cmp == "hist":
            rows = json.loads(t) if t else []
            if isinstance(exp, tuple): return False, None, "expected error"
            if len(rows) != len(exp): return False, None, "rows exp %d got %d" % (len(exp), len(rows))
            mx = 0.0
            for r, e in zip(rows, exp):
                if r["bin_index"] != e[0] or r["count"] != e[3]: return False, mx, "bin/count mismatch %r vs %r" % (r, e)
                for k, ev in (("bin_low", e[1]), ("bin_high", e[2]), ("proportion", e[4])):
                    ok, ae = fnum_eq(ev, None if r[k] is None else float(r[k]))
                    mx = max(mx, ae)
                    if not ok: return False, mx, "hist %s exp %r got %r" % (k, ev, r[k])
            return True, mx, ""
        else:
            r = json.loads(t)
            cols = ["count", "null_count", "sum", "mean", "stddev_samp", "min", "q1", "median", "q3", "max"]
            mx = 0.0
            for i, k in enumerate(cols):
                ev = exp[i]; av = r[k]
                if i < 2:
                    if av != ev: return False, mx, "summary %s exp %r got %r" % (k, ev, av)
                else:
                    ok, ae = fnum_eq(ev, None if av is None else float(av))
                    mx = max(mx, ae)
                    if not ok: return False, mx, "summary %s exp %r got %r" % (k, ev, av)
            return True, mx, ""
    return False, None, "unknown cmp"

results = {}
outs = {}
schemas = []
if A.rust_schema: schemas.append(("rust", A.rust_schema))
schemas.append(("portable", A.port_schema))
for label, sch in schemas:
    results[label], outs[label] = execute(sch)

# aggregate per function
from collections import OrderedDict
agg = OrderedDict()
fails = []
def slot(fn):
    return agg.setdefault(fn, dict(cases=0, py_rust_pass=0, py_port_pass=0, rust_port_pass=0, max_abs_py_rust=0.0, max_abs_py_port=0.0, rust_err_cases=0))

def same_output(a, b):
    if a is None or b is None: return a is b
    return a == b

r_rows = []
for i, c in enumerate(cases):
    fn = c["fn"]; s = slot(fn); s["cases"] += 1
    pr = results["portable"].get(i)
    okp, aep, notep = compare(c, pr)
    if okp: s["py_port_pass"] += 1
    else: fails.append(("py_vs_portable", fn, c["key"], notep, c["sql"]))
    if aep is not None and math.isfinite(aep): s["max_abs_py_port"] = max(s["max_abs_py_port"], aep)
    if "rust" in results:
        rr = results["rust"].get(i)
        okr, aer, noter = compare(c, rr)
        if okr: s["py_rust_pass"] += 1
        else: fails.append(("py_vs_rust", fn, c["key"], noter, c["sql"]))
        if aer is not None and math.isfinite(aer): s["max_abs_py_rust"] = max(s["max_abs_py_rust"], aer)
        # rust vs portable: direct output text equality, or both errors with same message
        eq = same_output(rr, pr)
        if not eq and rr and pr and rr[0] == "OK" and pr[0] == "OK" and c["cmp"] in ("float", "arr", "hist", "summary"):
            eq = okr and okp  # tolerate? no: record separately
            eq_text = False
        if eq: s["rust_port_pass"] += 1
        else:
            # numeric tolerance check for float outputs
            if rr and pr and rr[0] == "OK" and pr[0] == "OK" and okr and okp and rr[1] != pr[1]:
                s["rust_port_tol_only"] = s.get("rust_port_tol_only", 0) + 1
                fails.append(("rust_vs_portable_text_diff_within_tol", fn, c["key"], "rust=%s portable=%s" % (rr[1], pr[1]), c["sql"]))
            else:
                fails.append(("rust_vs_portable", fn, c["key"], "rust=%r portable=%r" % (rr, pr), c["sql"]))
    r_rows.append((i, fn, c["key"], c["cmp"], json.dumps(c["expected"], default=str)))

os.makedirs(A.outdir, exist_ok=True)
with open(os.path.join(A.outdir, "oracle_%s_summary.tsv" % A.tag), "w") as f:
    f.write("function\tcases\tpy_vs_rust_pass\tpy_vs_portable_pass\trust_vs_portable_identical\tmax_abs_err_py_rust\tmax_abs_err_py_portable\trust_vs_portable_within_tol_only\n")
    for fn, s in agg.items():
        f.write("%s\t%d\t%s\t%d\t%s\t%s\t%.3e\t%s\n" % (fn, s["cases"], s["py_rust_pass"] if "rust" in results else "n/a", s["py_port_pass"],
                s["rust_port_pass"] if "rust" in results else "n/a", "%.3e" % s["max_abs_py_rust"] if "rust" in results else "n/a", s["max_abs_py_port"],
                s.get("rust_port_tol_only", 0) if "rust" in results else "n/a"))
with open(os.path.join(A.outdir, "oracle_%s_failures.tsv" % A.tag), "w") as f:
    f.write("comparison\tfunction\tcase\tnote\tsql\n")
    for r in fails: f.write("\t".join(str(x) for x in r) + "\n")
with open(os.path.join(A.outdir, "oracle_%s_cases.json" % A.tag), "w") as f:
    json.dump([dict(i=i, fn=c["fn"], key=c["key"], cmp=c["cmp"], sql=c["sql"], expected=str(c["expected"]),
                    rust=results.get("rust", {}).get(i), portable=results["portable"].get(i)) for i, c in enumerate(cases)], f, indent=0, default=str)
# dump raw outputs for R reference
with open(os.path.join(A.outdir, "oracle_%s_outputs.tsv" % A.tag), "w") as f:
    f.write("i\tfunction\tcase\trust_status\trust_value\tportable_status\tportable_value\n")
    for i, c in enumerate(cases):
        rr = results.get("rust", {}).get(i, ("n/a", ""))
        pr = results["portable"].get(i, ("none", ""))
        f.write("%d\t%s\t%s\t%s\t%s\t%s\t%s\n" % (i, c["fn"], c["key"], rr[0], rr[1].replace("\t", " "), pr[0], pr[1].replace("\t", " ")))
tot = len(cases)
print("cases:", tot, "failures:", len(fails))
for lab in outs:
    if outs[lab].strip():
        pass

