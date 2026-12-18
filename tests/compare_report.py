# Per-function comparison report: Python reference, Base R reference, Rust shihu, shihu_portable.
# usage: compare_report.py TAG [TAG...]
import csv, json, sys, collections
from decimal import Decimal

def strip(v):
    return (v or '').split(' CONTEXT:')[0]

def load_outputs(tag):
    return list(csv.reader(open(f'results/oracle_{tag}_outputs.tsv', newline=''), delimiter='\t'))[1:]

for tag in sys.argv[1:]:
    cases = json.load(open(f'results/oracle_{tag}_cases.json'))
    outs = {int(r[0]): r for r in load_outputs(tag)}
    pyfail = collections.Counter(); pytot = collections.Counter()
    for r in csv.DictReader(open(f'results/oracle_{tag}_failures.tsv'), delimiter='\t'):
        if r['comparison'].startswith('py_vs_'):
            pyfail[(r['comparison'], r['function'])] += 1
    rfail = collections.Counter()
    for r in csv.DictReader(open(f'results/r_oracle_{tag}_failures.tsv'), delimiter='\t'):
        rfail[(r['side'], r['function'])] += 1
    rsum = {r['function']: r for r in csv.DictReader(open(f'results/r_oracle_{tag}_summary.tsv'), delimiter='\t')}
    psum = {r['function']: r for r in csv.DictReader(open(f'results/oracle_{tag}_summary.tsv'), delimiter='\t')}
    agg = collections.OrderedDict()
    for c in cases:
        fn = c['fn']; i = c['i']; o = outs[i]
        a = agg.setdefault(fn, dict(cases=0, rp_identical=0, rp_ctx=0, rp_tol=0, rp_diff=0, max_rel=0.0))
        a['cases'] += 1
        rs = (o[3], o[4]); ps = (o[5], o[6])
        if rs == ps:
            a['rp_identical'] += 1
        elif rs[0] == ps[0] and strip(rs[1]) == strip(ps[1]):
            a['rp_ctx'] += 1
        else:
            # tolerance: numeric fields within 1e-12 relative (compare python floats of numbers)
            import re
            na = re.findall(r'-?\d+\.?\d*(?:[eE][-+]?\d+)?', strip(rs[1]))
            nb = re.findall(r'-?\d+\.?\d*(?:[eE][-+]?\d+)?', strip(ps[1]))
            ta = re.sub(r'-?\d+\.?\d*(?:[eE][-+]?\d+)?', '#', strip(rs[1]))
            tb = re.sub(r'-?\d+\.?\d*(?:[eE][-+]?\d+)?', '#', strip(ps[1]))
            ok = rs[0] == ps[0] == 'OK' and ta == tb and len(na) == len(nb)
            mr = 0.0
            if ok:
                for x, y in zip(na, nb):
                    fx, fy = float(x), float(y)
                    if fx == fy: continue
                    rel = abs(fx - fy) / max(abs(fx), abs(fy))
                    mr = max(mr, rel)
                    if rel > 1e-12: ok = False
            if ok:
                a['rp_tol'] += 1; a['max_rel'] = max(a['max_rel'], mr)
            else:
                a['rp_diff'] += 1
    with open(f'results/compare_{tag}_by_function.tsv', 'w') as f:
        f.write('function\tcases\tpy_vs_rust_pass\tpy_vs_portable_pass\tr_vs_rust_pass\tr_vs_portable_pass\tr_compared\trust_portable_identical\trust_portable_context_only\trust_portable_within_1e-12\trust_portable_other_diff\tmax_rel_diff_within_tol\tmax_abs_err_py_portable\n')
        T = collections.Counter()
        for fn, a in agg.items():
            p = psum.get(fn, {}); r = rsum.get(fn, {})
            row = [fn, a['cases'], int(p.get('py_vs_rust_pass', 0)), int(p.get('py_vs_portable_pass', 0)),
                   r.get('r_vs_rust_pass', 'n/a'), r.get('r_vs_portable_pass', 'n/a'), r.get('r_vs_portable_compared', 'n/a'),
                   a['rp_identical'], a['rp_ctx'], a['rp_tol'], a['rp_diff'], '%.3e' % a['max_rel'], p.get('max_abs_err_py_portable', '')]
            f.write('\t'.join(str(x) for x in row) + '\n')
            T['cases'] += a['cases']; T['py_rust'] += int(p.get('py_vs_rust_pass', 0)); T['py_port'] += int(p.get('py_vs_portable_pass', 0))
            if r.get('r_vs_portable_compared', '0') not in ('', None):
                T['r_rust'] += int(r['r_vs_rust_pass']); T['r_port'] += int(r['r_vs_portable_pass']); T['r_cmp'] += int(r['r_vs_portable_compared']); T['r_cmp_rust'] += int(r['r_vs_rust_compared'])
            for k in ('rp_identical', 'rp_ctx', 'rp_tol', 'rp_diff'): T[k] += a[k]
        f.write('\t'.join(str(x) for x in ['TOTAL', T['cases'], T['py_rust'], T['py_port'], T['r_rust'], T['r_port'], T['r_cmp'], T['rp_identical'], T['rp_ctx'], T['rp_tol'], T['rp_diff'], '', '']) + '\n')
    print(tag, dict(T))
