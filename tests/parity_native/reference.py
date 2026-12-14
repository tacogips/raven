"""Independent reference models for the native parity corpus.

These are written from the intended specification, NOT translated from the
Odin procedures: they use Python big integers with explicit range checks
(checked semantics, as the extractors will model them), math.gcd, slicing of
Python lists, dictionaries, etc.

  reference.py NN            -> expected stdout of runners/NN_*/main.odin
  reference.py NN --faults   -> lines "FAULT <id> <Fault_Kind> <native_trap yes|no>"
"""
import copy
import math
import sys

U32 = (0, 2**32 - 1)
I16 = (-(2**15), 2**15 - 1)
I32 = (-(2**31), 2**31 - 1)
U64 = (0, 2**64 - 1)


class Fault(Exception):
    def __init__(self, kind):
        self.kind = kind


def ck(v, rng):
    if not (rng[0] <= v <= rng[1]):
        raise Fault("Overflow")
    return v


def idx(i, n):
    if not (0 <= i < n):
        raise Fault("Index_OOB")
    return i


def sl(lo, hi, n):
    if not (0 <= lo <= hi <= n):
        raise Fault("Slice_OOB")
    return lo, hi


def b(x):
    return "true" if x else "false"


def lst(xs):
    return "[" + ", ".join(str(x) for x in xs) + "]"


# ---------------------------------------------------------------- 01
def p01():
    out = []
    cells = [[1, -2, 3], [100, 200, -300]]
    totals = [2, 0]
    assert all(sum(cells[r]) == totals[r] for r in range(2))
    out.append(f"get00 {cells[0][0]}")
    out.append(f"get12 {cells[1][2]}")

    def add(r, c, d):
        cells[idx(r, 2)][idx(c, 3)] = ck(cells[r][c] + d, I16)
        totals[r] = ck(totals[r] + d, I32)

    def show(tag):
        assert all(sum(cells[r]) == totals[r] for r in range(2)), "totals invariant"
        out.append(f"{tag} cells={lst([lst(r) for r in cells])} totals={lst(totals)}")

    add(0, 1, 5); show("add01+5")
    add(1, 2, -700); show("add12-700")
    add(1, 0, 32667); show("add10+32667")
    for r in range(2):
        for c in range(3):
            cells[r][c] = 0
        totals[r] = 0
    show("zero")
    return out


def f01():
    return [
        ("get_row_oob", "Index_OOB", "yes"),
        ("get_col_oob", "Index_OOB", "yes"),
        ("add_overflow_i16", "Overflow", "no"),  # cells[1][1]=200 + 32600
    ]


# ---------------------------------------------------------------- 02
def p02():
    out = []
    data = [5, 50, 7, 70, 9, 90]
    wsum = lambda lo, hi: sum(data[slice(*sl(lo, hi, 6))])
    out.append(f"window_sum[0,6) {wsum(0, 6)}")
    out.append(f"window_sum[2,4) {wsum(2, 4)}")
    out.append(f"window_sum[3,3) {wsum(3, 3)}")

    def clamp(lo, hi, cap):
        lo, hi = sl(lo, hi, 6)
        for i in range(lo, hi):
            data[i] = min(data[i], cap)

    clamp(1, 5, 10); out.append(f"clamp[1,5)<=10 {lst(data)}")
    clamp(0, 6, 8); out.append(f"clamp[0,6)<=8 {lst(data)}")
    clamp(4, 4, 0); out.append(f"clamp[4,4)<=0 {lst(data)}")
    out.append(f"slice_sum {sum([4, 5, 6])}")
    return out


def f02():
    return [("lo_gt_hi", "Slice_OOB", "yes"), ("hi_7", "Slice_OOB", "yes")]


# ---------------------------------------------------------------- 03
def p03():
    out = []
    a = [3, 0, 9, 4, 0, 12, 1, 7]
    z = [0] * 8
    m = [U32[1]] * 8
    for th in [0, 3, 8, 12, U32[1]]:
        out.append(f"count_above {th} {sum(1 for x in a if x > th)}")
        out.append(f"first_gt {th} {next((i for i, x in enumerate(a) if x > th), 8)}")
    out.append(f"count_above zeros {sum(1 for x in z if x > 0)}")
    out.append(f"first_gt zeros {next((i for i, x in enumerate(z) if x > 0), 8)}")
    out.append(f"count_above max {sum(1 for x in m if x > 0)}")

    def sum_until(arr, stop):
        pre = arr[: arr.index(stop)] if stop in arr else arr
        return sum(x for x in pre if x != 0)

    for st in [4, 9, 12, 99]:
        out.append(f"sum_until {st} {sum_until(a, st)}")
    out.append(f"sum_until max {sum_until(m, 5)}")
    out.append(f"sum_until zero-stop {sum_until(a, 0)}")
    return out


def f03():
    return []


# ---------------------------------------------------------------- 04
def trips_bsearch(arr, target):
    """Trips of the loop before it returns (independent of the Odin text:
    counts halving steps of the candidate interval)."""
    lo, hi, trips = 0, 8, 0
    while lo < hi:
        trips += 1
        mid = (lo + hi) // 2
        if arr[mid] == target:
            return trips
        lo, hi = (mid + 1, hi) if arr[mid] < target else (lo, mid)
    return trips


def p04():
    out = []
    a = [1, 3, 5, 7, 9, 11, 13, 15]
    pos = {v: i for i, v in enumerate(a)}
    for t in [1, 3, 5, 7, 9, 11, 13, 15, 0, 4, 16]:
        out.append(f"bsearch {t} {pos.get(t, 8)}")
    assert trips_bsearch(a, 9) <= 2 and trips_bsearch(a, 5) <= 2
    out.append(f"tight hit {pos[9]}")
    out.append(f"tight hit2 {pos[5]}")
    for s in [1, 2, 3, 7, 8, 100, U32[1]]:
        out.append(f"strided_sum {s} {sum(a[::s])}")
    return out


def f04():
    a = [1, 3, 5, 7, 9, 11, 13, 15]
    assert trips_bsearch(a, 0) > 2  # absent target needs 4 trips
    return [
        ("strided_zero", "Measure_Not_Decreasing", "no"),
        ("tight_bound_absent", "Bound_Exceeded", "no"),
    ]


# ---------------------------------------------------------------- 05
def gcd_depth(a, b):
    d = 0
    while b:
        a, b = b, a % b
        d += 1
    return d  # number of recursive calls


def p05():
    out = []
    pairs = [(48, 18), (18, 48), (0, 0), (7, 0), (0, 9), (17, 5), (832040, 514229), (U32[1], U32[1] - 1)]
    for x, y in pairs:
        assert gcd_depth(x, y) <= 32
        out.append(f"gcd {x} {y} {math.gcd(x, y)}")
    for n in [0, 1, 2, 7, 10, 15, 16]:
        assert n <= 16  # n recursive calls
        out.append(f"even/odd {n} {b(n % 2 == 0)} {b(n % 2 == 1)}")
    return out


def f05():
    assert 20 > 16 and gcd_depth(1836311903, 1134903170) > 32
    return [
        ("even_20", "Bound_Exceeded", "no"),
        ("gcd_fib46_45", "Bound_Exceeded", "no"),
    ]


# ---------------------------------------------------------------- 06
def p06():
    pairs = [(48, 18), (0, 0), (7, 0), (2971215073, 1836311903), (U32[1], U32[1] - 1), (4294967295, 1), (1000000007, 998244353)]
    return [f"gcd_unbounded {x} {y} {math.gcd(x, y)}" for x, y in pairs]


def f06():
    return []


# ---------------------------------------------------------------- 07
def p07():
    out = []
    cl = lambda x, lo, hi: min(max(x, lo), hi)
    out.append(f"clamp_u32 {cl(5, 10, 20)} {cl(15, 10, 20)} {cl(25, 10, 20)}")
    out.append(f"clamp_i16 {cl(-5, -3, 3)} {cl(0, -3, 3)} {cl(32767, -3, 3)}")

    def pushes(vals, n, rng, name):
        buf = []
        for v in vals:
            ok = len(buf) < n
            if ok:
                buf.append(ck(v, rng))
            out.append(f"{name} {v} {b(ok)} {len(buf)}")
        return buf

    def total(buf, rng):
        acc = 0
        for v in buf:
            acc = ck(acc + v, rng)
        return acc

    bu = pushes([4000000000, 200000000, 7, 9, 11], 4, U32, "push_u32")
    out.append(f"buf4 {lst(bu + [0] * (4 - len(bu)))} {len(bu)}")
    out.append(f"total_u32 {total([4000000000, 200000000, 94967295], U32)}")
    bi = pushes([30000, -30000, 123, 5], 3, I16, "push_i16")
    out.append(f"buf3 {lst(bi + [0] * (3 - len(bi)))} {len(bi)}")
    out.append(f"total_i16 {total(bi, I16)}")
    return out


def f07():
    assert 30000 + 30000 + 1 > I16[1] and 30000 + 30000 + 1 <= U32[1]
    return [("total_i16_overflow", "Overflow", "no")]  # [30000,30000,1]; u32 total succeeds


# ---------------------------------------------------------------- 08
def p08():
    out = []
    base = {"arr": [10, 20, 30, 40], "a": 1, "b": 2}

    def show(tag, s):
        out.append(f"{tag} arr={lst(s['arr'])} a={s['a']} b={s['b']} checksum={sum(s['arr']) + s['a'] + s['b']}")

    s = copy.deepcopy(base)
    show("init", s)
    s["a"], s["b"] = s["b"], s["a"]
    show("swap_fields", s)

    def swap_guarded(s, i, j):
        if i != j:
            ai, aj = s["arr"][idx(i, 4)], s["arr"][idx(j, 4)]
            s["arr"][i], s["arr"][j] = aj, ai
            return True
        return False

    out.append(f"swap_guarded(0,3) {b(swap_guarded(s, 0, 3))}")
    show("after", s)
    out.append(f"swap_guarded(2,2) {b(swap_guarded(s, 2, 2))}")
    show("noop", s)

    def add_halves(s, mid):
        lo, hi = sl(0, mid, 4)
        dst, src = s["arr"][:mid], s["arr"][mid:]
        for i in range(len(dst)):
            if i < len(src):
                dst[i] = ck(dst[i] + src[i], U32)
        s["arr"] = dst + src

    for mid, tag in [(2, "add_halves2"), (0, "add_halves0"), (4, "add_halves4"), (1, "add_halves1")]:
        t = copy.deepcopy(base)
        add_halves(t, mid)
        show(tag, t)
    out.append("swap_u32 9 7")
    out.append("swap_u32 twice 7 9")
    return out


def f08():
    return [("swap_oob", "Index_OOB", "yes"), ("mid_gt_len", "Slice_OOB", "yes")]


# ---------------------------------------------------------------- 09
def p09():
    out = []
    base = [[5, False], [0, False], [9, True], [1, False]]
    t = copy.deepcopy(base)

    def show(tag, t):
        out.append(tag + "".join(f" ({h},{b(a)})" for h, a in t))

    def bump(t, i, lim):
        slot = t[idx(i, 4)]
        slot[0] = ck(slot[0] + 1, U32)
        if slot[0] > lim:
            return False
        slot[1] = True
        return True

    out.append(f"bump(0,lim5) {b(bump(t, 0, 5))}"); show("early_return", t)
    out.append(f"bump(1,lim5) {b(bump(t, 1, 5))}"); show("normal", t)
    out.append(f"bump(2,lim10) {b(bump(t, 2, 10))}"); show("exact_lim", t)

    org = {"tables": [[[0, False] for _ in range(4)] for _ in range(2)], "total": 0}
    for g, i in [(1, 2), (1, 2), (0, 3)]:
        sl_ = org["tables"][g][i]
        sl_[0] += 1
        sl_[1] = True
        org["total"] += 1
    a, c = org["tables"][1][2], org["tables"][0][3]
    out.append(f"org total {org['total']} t1s2 {a[0]} {b(a[1])} t0s3 {c[0]} {b(c[1])}")

    left, right = [2, False], [10, False]
    left[0] += 1
    right[0] += left[0]
    right[1] = True
    out.append(f"sibling {left[0]} {b(left[1])} {right[0]} {b(right[1])}")

    u = copy.deepcopy(base)
    u[3][0] = 1000 // 7
    show("mid_ok", u)
    return out


def f09():
    # atomic rollback: the faulting call leaves the pre-state untouched
    pre = [[5, False], [0, False], [9, True], [1, False]]
    work = copy.deepcopy(pre)
    try:
        work[0][0] += 1
        _ = 1000 // 0
    except ZeroDivisionError:
        work = pre  # rollback: result discarded
    assert work == [[5, False], [0, False], [9, True], [1, False]]
    return [("div_zero_mid_borrow", "Div_By_Zero", "yes"), ("borrow_oob", "Index_OOB", "yes")]


# ---------------------------------------------------------------- 10
class Sched:
    def __init__(self):
        self.tasks = []  # list of dict (count == len)
        self.ticks = 0
        self.active = 0

    def admit(self, id_, prio):
        if len(self.tasks) >= 4:
            return False
        self.tasks.append({"id": id_, "prio": prio, "runs": 0, "act": True})
        self.active += 1
        return True

    def run(self, pol, i):
        if not (0 <= i < 4):
            raise Fault("Index_OOB")
        if i >= len(self.tasks):
            return False  # zero-valued slot beyond count is inactive
        t = self.tasks[i]
        if not t["act"]:
            return False
        t["runs"] = ck(t["runs"] + pol[1], U32)
        if t["runs"] >= pol[0]:
            t["act"] = False
            self.active -= 1
            return False
        self.ticks += 1
        return True

    def run_all(self, pol):
        for i in range(len(self.tasks)):
            self.run(pol, i)

    def drain(self, pol, rounds):
        trips = 0
        while rounds > 0 and self.active > 0:
            if trips == 8:
                raise Fault("Bound_Exceeded")
            self.run_all(pol)
            rounds -= 1
            trips += 1

    def compact(self, lo, hi):
        lo, hi = sl(lo, hi, 4)
        killed = 0
        for i in range(lo, min(hi, len(self.tasks))):
            if self.tasks[i]["act"]:
                self.tasks[i]["act"] = False
                killed += 1
        self.active -= killed

    def check(self):
        assert self.active == sum(1 for t in self.tasks if t["act"]) and self.active <= 4

    def max_prio(self):
        return max([t["prio"] for t in self.tasks] + [0])

    def show(self, tag):
        self.check()
        s = f"{tag} count={len(self.tasks)} active={self.active} ticks={self.ticks}"
        for t in self.tasks:
            s += f" [id={t['id']} prio={t['prio']} runs={t['runs']} act={b(t['act'])}]"
        return s


def fresh():
    s = Sched()
    for id_, prio in [(1, 5), (2, 9), (3, 2)]:
        s.admit(id_, prio)
    return s


def p10():
    out = []
    s = fresh()
    out.append(s.show("admit3"))
    out.append(f"admit4 {b(s.admit(4, 7))}")
    out.append(f"admit5 {b(s.admit(5, 1))}")
    out.append(s.show("full"))
    out.append(f"max_prio {s.max_prio()}")
    pol = (3, 1)
    out.append(f"run0 {b(s.run(pol, 0))}"); out.append(s.show("run0"))
    s.run_all(pol); out.append(s.show("run_all"))
    s.drain(pol, 8); out.append(s.show("drain8"))
    u = fresh()
    out.append(f"early_finish {b(u.run((2, 2), 1))}"); out.append(u.show("early_finish"))
    u.compact(0, 2); out.append(u.show("compact[0,2)"))
    u.compact(2, 2); out.append(u.show("compact[2,2)"))
    u.compact(0, 4); out.append(u.show("compact[0,4)"))
    out.append(f"max_prio after {u.max_prio()}")
    return out


def f10():
    s = fresh()
    try:
        s.run((10, 1), 10)
        raise SystemExit("run_oob did not fault")
    except Fault as e:
        assert e.kind == "Index_OOB"
    s = fresh()
    try:
        s.drain((100, 0), 9)  # quantum 0: tasks never finish, 9 > bound 8
        raise SystemExit("drain bound did not fault")
    except Fault as e:
        assert e.kind == "Bound_Exceeded"
    return [
        ("run_oob", "Index_OOB", "yes"),
        ("compact_slice_oob", "Slice_OOB", "yes"),
        ("drain_bound", "Bound_Exceeded", "no"),
        ("run_overflow", "Overflow", "no"),  # runs=1 then quantum=u32 max
    ]


PKG = {
    "01": (p01, f01), "02": (p02, f02), "03": (p03, f03), "04": (p04, f04), "05": (p05, f05),
    "06": (p06, f06), "07": (p07, f07), "08": (p08, f08), "09": (p09, f09), "10": (p10, f10),
}

if __name__ == "__main__":
    n = sys.argv[1]
    if len(sys.argv) > 2 and sys.argv[2] == "--faults":
        for i, k, t in PKG[n][1]():
            print(f"FAULT {i} {k} {t}")
    else:
        print("\n".join(PKG[n][0]()))
