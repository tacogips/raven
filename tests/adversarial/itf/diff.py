"""Differential oracles for quint-odin's strict JSON parser and Big_Int
conversions. Deterministic (fixed PRNG seed, no clock, no environment).

    python diff.py gen   DIR   write json.cases int.cases
    python diff.py check DIR   compare json.out / int.out (from the Odin probe)

Exit: 0 agreement, 1 the implementation disagrees with the oracle,
      2 the oracle itself is inconsistent (harness bug, not a finding).

JSON oracle: an independent strict reference parser written here (integers
only, no duplicate keys, no "-0", no lone surrogates, strict UTF-8, depth
bound). The reference is itself cross-checked against Python's json.loads and
a strict UTF-8 decode on every case: whatever the reference accepts the
standard parser must accept with the same value, so a bug in the reference
cannot silently turn into an expectation.
"""

import json
import os
import re
import sys

sys.set_int_max_str_digits(0)

MAX_DEPTH = 256  # mirrors json_strict.odin; only the far-away depth cases depend on it
A = re.ASCII


class Reject(Exception):
    pass


class OracleError(Exception):
    pass


def utf8_len(buf: bytes, pos: int) -> int:
    b0 = buf[pos]
    if 0xC2 <= b0 <= 0xDF:
        n, cp, mn = 2, b0 & 0x1F, 0x80
    elif (b0 & 0xF0) == 0xE0:
        n, cp, mn = 3, b0 & 0x0F, 0x800
    elif 0xF0 <= b0 <= 0xF4:
        n, cp, mn = 4, b0 & 0x07, 0x10000
    else:
        return 0
    if pos + n > len(buf):
        return 0
    for i in range(1, n):
        b = buf[pos + i]
        if (b & 0xC0) != 0x80:
            return 0
        cp = cp * 64 + (b & 0x3F)
    if cp < mn or cp > 0x10FFFF or 0xD800 <= cp <= 0xDFFF:
        return 0
    return n


SIMPLE = {
    ord('"'): 0x22, ord("\\"): 0x5C, ord("/"): 0x2F,
    ord("b"): 8, ord("f"): 12, ord("n"): 10, ord("r"): 13, ord("t"): 9,
}


def ref_parse(buf: bytes):
    """Returns a tree: ('n',) ('b',v) ('i',t) ('s',hex) ('a',items) ('o',[(hexKey,node)])."""
    n_buf = len(buf)
    pos = 0

    def at(p: int) -> int:
        return buf[p] if 0 <= p < n_buf else -1

    def ws() -> None:
        nonlocal pos
        while pos < n_buf and buf[pos] in (0x20, 0x09, 0x0A, 0x0D):
            pos += 1

    def lit(word: str) -> None:
        nonlocal pos
        if buf[pos:pos + len(word)].decode("latin1") != word:
            raise Reject()
        pos += len(word)

    def hex4() -> int:
        nonlocal pos
        s = buf[pos:pos + 4].decode("latin1")
        if not re.fullmatch(r"[0-9a-fA-F]{4}", s, A):
            raise Reject()
        pos += 4
        return int(s, 16)

    def string() -> str:
        nonlocal pos
        pos += 1
        out = bytearray()
        while True:
            if pos >= n_buf:
                raise Reject()
            c = buf[pos]
            if c == 0x22:
                pos += 1
                return bytes(out).hex()
            if c < 0x20:
                raise Reject()
            if c == 0x5C:
                pos += 1
                if pos >= n_buf:
                    raise Reject()
                e = buf[pos]
                pos += 1
                if e in SIMPLE:
                    out.append(SIMPLE[e])
                    continue
                if e != ord("u"):
                    raise Reject()
                cp = hex4()
                if 0xDC00 <= cp <= 0xDFFF:
                    raise Reject()
                if 0xD800 <= cp <= 0xDBFF:
                    if at(pos) != 0x5C or at(pos + 1) != 0x75:
                        raise Reject()
                    pos += 2
                    lo = hex4()
                    if lo < 0xDC00 or lo > 0xDFFF:
                        raise Reject()
                    cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00)
                out.extend(chr(cp).encode("utf-8"))
                continue
            if c < 0x80:
                out.append(c)
                pos += 1
                continue
            n = utf8_len(buf, pos)
            if not n:
                raise Reject()
            out.extend(buf[pos:pos + n])
            pos += n

    def num():
        nonlocal pos
        start = pos
        if at(pos) == 0x2D:
            pos += 1
        digits = pos
        while pos < n_buf and 0x30 <= buf[pos] <= 0x39:
            pos += 1
        n = pos - digits
        if n == 0:
            raise Reject()
        if at(digits) == 0x30 and n > 1:
            raise Reject()
        if pos < n_buf and buf[pos] in (0x2E, 0x65, 0x45):
            raise Reject()
        t = buf[start:pos].decode("latin1")
        if t == "-0":
            raise Reject()
        return ("i", t)

    def value(depth: int):
        nonlocal pos
        if depth > MAX_DEPTH:
            raise Reject()
        if pos >= n_buf:
            raise Reject()
        c = buf[pos]
        if c == 0x7B:
            pos += 1
            members = []
            ws()
            if at(pos) == 0x7D:
                pos += 1
                return ("o", members)
            while True:
                ws()
                if at(pos) != 0x22:
                    raise Reject()
                key = string()
                if any(m[0] == key for m in members):
                    raise Reject()
                ws()
                if at(pos) != 0x3A:
                    raise Reject()
                pos += 1
                ws()
                members.append((key, value(depth + 1)))
                ws()
                if at(pos) == 0x2C:
                    pos += 1
                    continue
                if at(pos) == 0x7D:
                    pos += 1
                    return ("o", members)
                raise Reject()
        if c == 0x5B:
            pos += 1
            items = []
            ws()
            if at(pos) == 0x5D:
                pos += 1
                return ("a", items)
            while True:
                ws()
                items.append(value(depth + 1))
                ws()
                if at(pos) == 0x2C:
                    pos += 1
                    continue
                if at(pos) == 0x5D:
                    pos += 1
                    return ("a", items)
                raise Reject()
        if c == 0x22:
            return ("s", string())
        if c == 0x74:
            lit("true")
            return ("b", True)
        if c == 0x66:
            lit("false")
            return ("b", False)
        if c == 0x6E:
            lit("null")
            return ("n",)
        if c == 0x2D or 0x30 <= c <= 0x39:
            return num()
        raise Reject()

    ws()
    root = value(0)
    ws()
    if pos != n_buf:
        raise Reject()
    return root


def canon(n) -> str:
    k = n[0]
    if k == "n":
        return "n"
    if k == "b":
        return "t" if n[1] else "f"
    if k == "i":
        return "i" + n[1]
    if k == "s":
        return "s" + n[1]
    if k == "a":
        return "[" + ",".join(canon(x) for x in n[1]) + "]"
    return "{" + ",".join(m[0] + ":" + canon(m[1]) for m in n[1]) + "}"


def same_as_std(n, v) -> bool:
    """Does the reference tree denote the same value json.loads produced?"""
    k = n[0]
    if k == "n":
        return v is None
    if k == "b":
        return v is n[1]
    if k == "i":
        return type(v) is int and str(v) == n[1]
    if k == "s":
        return isinstance(v, str) and v.encode("utf-8", errors="surrogatepass").hex() == n[1]
    if k == "a":
        return isinstance(v, list) and len(v) == len(n[1]) and all(same_as_std(c, x) for c, x in zip(n[1], v))
    if not isinstance(v, dict) or len(v) != len(n[1]):
        return False
    for hk, child in n[1]:
        key = bytes.fromhex(hk).decode("utf-8")
        if key not in v or not same_as_std(child, v[key]):
            return False
    return True


M32 = 0xFFFFFFFF


def mulberry32(a: int):
    state = [a & M32]

    def imul(x: int, y: int) -> int:
        return (x * y) & M32

    def rnd() -> float:
        a = (state[0] + 0x6D2B79F5) & M32
        state[0] = a
        t = imul(a ^ (a >> 15), 1 | a)
        t = ((t + imul(t ^ (t >> 7), 61 | t)) & M32) ^ t
        return ((t ^ (t >> 14)) & M32) / 4294967296

    return rnd


def B(*parts) -> bytes:
    return b"".join(p.encode("utf-8") if isinstance(p, str) else bytes(p) for p in parts)


def nest(open_: str, close: str, n: int) -> bytes:
    return (open_ * n + close * n).encode("latin1")


# [document, expected] where expected is 'A' or the Error_Kind the parser must report.
_HAND = [
    ['{"a":1,"a":2}', "Duplicate_Key"],
    [r'{"a":1,"\u0061":2}', "Duplicate_Key"],
    [B('{"' + chr(0xE9) + '":1,"' + r"\u00e9" + '":2}'), "Duplicate_Key"],
    ['{"a":{"b":1,"b":1}}', "Duplicate_Key"],
    ['{"":1,"":2}', "Duplicate_Key"],
    ['{"a":1,"A":2}', "A"],
    ['{"":1}', "A"],
    ["1.0", "Bad_Number"], ["1e3", "Bad_Number"], ["1E3", "Bad_Number"], ["-", "Bad_Number"],
    ["01", "Bad_Number"], ["-01", "Bad_Number"], ["-0", "Bad_Number"], ["[-0]", "Bad_Number"],
    ["00", "Bad_Number"], ["-a", "Bad_Number"], ["0.", "Bad_Number"], ["-0.0", "Bad_Number"],
    ["+1", "Syntax"], [".5", "Syntax"], ["0x10", "Trailing_Data"], ["1_000", "Trailing_Data"],
    ["0", "A"], ["-1", "A"], ["10", "A"], ["1234567890123456789012345678901234567890", "A"],
    ["-9223372036854775809", "A"],
    [r'"\ud83d\ude00"', "A"], [r'"\uD83D\uDE00"', "A"], [r'"\u0000"', "A"], [r'"\u00e9\u20ac"', "A"],
    [r'"\"\\\/\b\f\n\r\t"', "A"], [r'"\uffff"', "A"], [r'"\udbff\udfff"', "A"],
    [r'"\ud83d"', "Bad_Escape"], [r'"\ude00"', "Bad_Escape"], [r'"\ud83d\u0041"', "Bad_Escape"],
    [r'"\ud83dx"', "Bad_Escape"], [r'"\ud83d\ud83d"', "Bad_Escape"], [r'"\ud83d\n"', "Bad_Escape"],
    [r'"\u12"', "Bad_Escape"], [r'"\x41"', "Bad_Escape"], [r'"\u00zz"', "Bad_Escape"],
    [r'"\a"', "Bad_Escape"], [r'"\'"', "Bad_Escape"], [r'"\u+123"', "Bad_Escape"], [r'"\U0041"', "Bad_Escape"],
    [B('"', [0xC0, 0x80], '"'), "Bad_Utf8"], [B('"', [0xED, 0xA0, 0x80], '"'), "Bad_Utf8"],
    [B('"', [0xF4, 0x90, 0x80, 0x80], '"'), "Bad_Utf8"], [B('"', [0xE2, 0x82], '"'), "Bad_Utf8"],
    [B('"', [0xE0, 0x80, 0x80], '"'), "Bad_Utf8"], [B('"', [0xF0, 0x80, 0x80, 0x80], '"'), "Bad_Utf8"],
    [B('"', [0x80], '"'), "Bad_Utf8"], [B('"', [0xF8, 0x88, 0x80, 0x80, 0x80], '"'), "Bad_Utf8"],
    [B('"', [0xC1, 0xBF], '"'), "Bad_Utf8"], [B('"', [0xFF], '"'), "Bad_Utf8"],
    [B('"', [0xEF, 0xBF, 0xBD], '"'), "A"], [B('"', [0xF0, 0x9F, 0x98, 0x80], '"'), "A"],
    [B('"', [0xED, 0x9F, 0xBF], '"'), "A"], [B('"', [0xEE, 0x80, 0x80], '"'), "A"],
    [B('"', [0xF4, 0x8F, 0xBF, 0xBF], '"'), "A"], [B('"', [0x7F], '"'), "A"],
    [B('"', [0x1F], '"'), "Syntax"], [B('"', [0x00], '"'), "Syntax"], [B('"a', [0x0A], 'b"'), "Syntax"],
    ["[1,]", "Syntax"], ["[,1]", "Syntax"], ['{"a":1,}', "Syntax"], ["{,}", "Syntax"], ['{"a"}', "Syntax"],
    ["{a:1}", "Syntax"], ["'a'", "Syntax"], ["[1 2]", "Syntax"], ["tru", "Syntax"], ["nul", "Syntax"],
    ["True", "Syntax"], ["NaN", "Syntax"], ["Infinity", "Syntax"], ["", "Syntax"], ["  \n", "Syntax"],
    ["[", "Syntax"], ["{", "Syntax"], ['"abc', "Syntax"], ['{"a":', "Syntax"], ["[1", "Syntax"], ['{"a":1', "Syntax"],
    [B([0xEF, 0xBB, 0xBF], "[]"), "Syntax"], [B([0x0C], "[]"), "Syntax"], [B([0xC2, 0xA0], "[]"), "Syntax"],
    ["/*c*/[]", "Syntax"], ["[1,/*c*/2]", "Syntax"],
    ["[] []", "Trailing_Data"], ["[]x", "Trailing_Data"], ["1 2", "Trailing_Data"], ["[] //c", "Trailing_Data"],
    ["{}{}", "Trailing_Data"], ["null null", "Trailing_Data"], [B("[]", [0x00]), "Trailing_Data"], ["truefalse", "Trailing_Data"],
    [" \t\r\n[ 1 , 2 ]\r\n ", "A"], ["null", "A"], ["true", "A"], ["false", "A"], ["{}", "A"], ["[]", "A"],
    [nest("[", "]", 100), "A"], [nest("[", "]", 5000), "Depth"],
    [('{"a":' * 5000 + "1" + "}" * 5000).encode("latin1"), "Depth"],
]
HAND = [[d.encode("utf-8") if isinstance(d, str) else d, e] for d, e in _HAND]

_SEEDS = [
    '{"#meta":{"format":"ITF","source":"x.qnt"},"vars":["a","b"],"states":[{"#meta":{"index":0},"a":{"#bigint":"-12"},"b":{"#set":[1,2,{"#tup":["x",true]}]}},{"a":0,"b":{"#map":[["k",[false,null]]]}}],"loop":0}',
    '[0,-1,10,123456789012345678901234567890,-9007199254740993,true,false,null,"",[],{}]',
    r'{"esc":"q\"b\\s\/\b\f\n\r\t\u0041\u00e9\u20ac\ud83d\ude00","\u006b":"' + chr(0xE9) + chr(0x20AC) + chr(0x1F600) + '"}',
    '{"a":{"b":{"c":[[[1,[2,[3]]]],{"d":{"e":"f"}}]}},"g":[{"h":1},{"h":2},{"i":-3}]}',
    ' [ 1 ,\t2 ,\n"x" , { "k" : [ ] } ]\r\n',
    '{"tag":"Put","value":{"k":"a","v":2,"ttl":3}}',
]
SEEDS = [s.encode("utf-8") for s in _SEEDS]

ALPHABET = list('{}[]",:\\0123456789eE.+- \t\nud8cfalsnr/'.encode("latin1")) + [
    0x00, 0x1F, 0x7F, 0x80, 0xBF, 0xC0, 0xC2, 0xE0, 0xED, 0xA0, 0xEF, 0xF0, 0xF4, 0x90, 0xFF,
]


def mutate(buf: bytes, rnd) -> bytes:
    b = list(buf)
    steps = 1 + int(rnd() * 3)
    for _ in range(steps):
        i = int(rnd() * (len(b) + 1))

        def pick() -> int:
            return ALPHABET[int(rnd() * len(ALPHABET))]

        kind = int(rnd() * 6)
        if kind == 0:
            if b:
                del b[min(i, len(b) - 1)]
        elif kind == 1:
            b.insert(i, pick())
        elif kind == 2:
            if b:
                b[min(i, len(b) - 1)] = pick()
        elif kind == 3:  # duplicate a slice in place (creates duplicate keys / elements)
            length = 1 + int(rnd() * 12)
            b[i:i] = b[i:i + length]
        elif kind == 4:
            b = b[:i]
        else:  # swap two bytes
            j = int(rnd() * len(b))
            k = min(i, len(b) - 1)
            if b:
                b[k], b[j] = b[j], b[k]
    return bytes(b)


def json_cases() -> list[dict]:
    rnd = mulberry32(0xF4B1E)
    cases = [{"doc": doc, "hand": expect} for doc, expect in HAND]
    for seed in SEEDS:
        cases.append({"doc": seed, "hand": "A"})
        for _ in range(500):
            cases.append({"doc": mutate(seed, rnd), "hand": None})
    return cases


def oracle(doc: bytes, ident: int) -> str:
    """Reference verdict plus cross-check against json.loads. Raises on oracle inconsistency."""
    try:
        tree = ref_parse(doc)
    except Reject:
        tree = None
    std_ok = True
    std_value = None
    try:
        std_value = json.loads(doc.decode("utf-8"))
    except Exception:
        std_ok = False
    if tree and not std_ok:
        raise OracleError(f"oracle: case {ident}: reference accepts a document the standard parser rejects: {doc.hex()}")
    if tree and not same_as_std(tree, std_value):
        raise OracleError(f"oracle: case {ident}: reference value differs from json.loads: {doc.hex()}")
    return "A " + canon(tree) if tree else "R"


INT_TYPES = {
    "i8": (-(2**7), 2**7 - 1), "i16": (-(2**15), 2**15 - 1), "i32": (-(2**31), 2**31 - 1),
    "i64": (-(2**63), 2**63 - 1), "int": (-(2**63), 2**63 - 1), "i128": (-(2**127), 2**127 - 1),
    "u8": (0, 2**8 - 1), "u16": (0, 2**16 - 1), "u32": (0, 2**32 - 1), "u64": (0, 2**64 - 1),
    "uint": (0, 2**64 - 1),
}


def int_cases() -> list[tuple[str, str]]:
    texts: dict[str, None] = {}
    for lo, hi in INT_TYPES.values():
        for edge in (lo, hi):
            for d in (-2, -1, 0, 1, 2):
                texts[str(edge + d)] = None
    for v in [0, 1, -1, 9, 10, -10, 2**128 - 1, 2**128, 2**128 + 1, -(2**128), 10**38,
              10**39, 10**40, -(10**40), 340282366920938463463374607431768211455, 340282366920938463463374607431768211456,
              3402823669209384634633746074317682114550, 18446744073709551621]:
        texts[str(v)] = None
    for bad in ["", "-", "+1", "01", "-0", "00", "-00", " 1", "1 ", "1_000", "0x10", "1e3", "1.0", "--1", "-+1",
                chr(0xFF11) + chr(0xFF12), chr(0x663), "1\x00", "0\n", "abc", "-a", chr(0x661)]:
        texts[bad] = None
    cases = []
    for t in texts:
        cases.append(("valid", t))
        for ty in INT_TYPES:
            cases.append((ty, t))
    return cases


def int_expect(ty: str, text: str) -> str:
    canonical = re.fullmatch(r"0|-?[1-9][0-9]*", text, A) is not None
    if ty == "valid":
        return "ok 1" if canonical else "fail"
    if not canonical:
        return "fail"
    v = int(text)
    lo, hi = INT_TYPES[ty]
    return f"ok {v}" if lo <= v <= hi else "fail"


def dumps(s: str) -> str:
    return json.dumps(s, ensure_ascii=False)


def read_lines(path: str) -> list[str]:
    with open(path, "rb") as handle:
        return handle.read().decode("utf-8", errors="replace").split("\n")[:-1]


def main(argv: list[str]) -> int:
    cmd = argv[0] if argv else None
    directory = argv[1] if len(argv) > 1 else None
    if cmd not in ("gen", "check") or not directory:
        print("usage: diff.py gen|check DIR", file=sys.stderr)
        return 2
    try:
        jc = json_cases()
        ic = int_cases()
        if cmd == "gen":
            os.makedirs(directory, exist_ok=True)
            # Every case line starts with ':' so the empty document is not an empty line.
            with open(os.path.join(directory, "json.cases"), "wb") as handle:
                handle.write(("\n".join(":" + c["doc"].hex() for c in jc) + "\n").encode("ascii"))
            with open(os.path.join(directory, "int.cases"), "wb") as handle:
                handle.write(("\n".join(f"{t} {s.encode('utf-8').hex()}" for t, s in ic) + "\n").encode("ascii"))
            print(f"generated {len(jc)} JSON cases ({len(HAND)} hand-written with exact error kinds) and {len(ic)} integer cases")
            return 0
        jout = read_lines(os.path.join(directory, "json.out"))
        iout = read_lines(os.path.join(directory, "int.out"))
        if len(jout) != len(jc) or len(iout) != len(ic):
            raise OracleError(f"oracle: probe produced {len(jout)}/{len(iout)} lines, expected {len(jc)}/{len(ic)}")
        bad = accepted = rejected = 0
        for i, c in enumerate(jc):
            doc, hand = c["doc"], c["hand"]
            want = oracle(doc, i)
            got = jout[i]
            if want.startswith("A"):
                accepted += 1
            else:
                rejected += 1
            if hand is not None and (hand == "A") != want.startswith("A"):
                raise OracleError(f"oracle: hand-written case {i} expects {hand} but the reference says {want[:1]}: {doc.hex()}")
            ok = got == want if want.startswith("A") else got.startswith("R ")
            if ok and hand is not None and hand != "A":
                ok = got == f"R {hand}"
            if not ok:
                bad += 1
                shown = doc[:120].decode("latin1") + "..." if len(doc) > 120 else doc.decode("latin1")
                print(f"JSON MISMATCH case {i}: doc={dumps(shown)} hex={doc[:200].hex()}")
                print(f"  expected {'R ' + hand if hand and hand != 'A' else want[:200]}")
                print(f"  observed {got[:200]}")
        iok = ifail = 0
        for i, (ty, text) in enumerate(ic):
            want = int_expect(ty, text)
            if want == "fail":
                ifail += 1
            else:
                iok += 1
            if iout[i] != want:
                bad += 1
                print(f"INT MISMATCH {ty} {dumps(text)}: expected {want} observed {iout[i]}")
        print(f"json: {len(jc)} cases (oracle accepts {accepted}, rejects {rejected}); int: {len(ic)} cases (ok {iok}, fail {ifail}); mismatches {bad}")
        if accepted < 50 or rejected < 50 or iok < 50 or ifail < 50:
            raise OracleError("oracle: corpus is degenerate (too few accepted or rejected cases)")
        return 1 if bad else 0
    except Exception as exc:
        print(str(exc), file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.exit(main(sys.argv[1:]))
