"""Render native call tables as one Lean check per input row."""
import re
import sys
from pathlib import Path


WS = " \t\n\r\f\v"


def ident(name):
    if re.fullmatch(r"[a-zA-Z_]\w*", name, re.ASCII):
        return name
    return f"«{name}»"


def split_top(text):
    start = 0
    stack = []
    for i, ch in enumerate(text):
        if ch in '({':
            stack.append({'(': ')', '{': '}'}[ch])
        elif ch in ')}':
            if not stack or stack.pop() != ch:
                raise ValueError(f"unbalanced delimiter in {text}")
        elif ch == ',' and not stack:
            yield text[start:i].strip(WS)
            start = i + 1
    if stack:
        raise ValueError(f"unclosed delimiter in {text}")
    if text[start:].strip(WS):
        yield text[start:].strip(WS)


def fields(text):
    if not text.startswith('{') or not text.endswith('}'):
        raise ValueError(f"not a record: {text}")
    result = {}
    for item in split_top(text[1:-1]):
        key, sep, rhs = item.partition(':')
        key = key.strip(WS)
        if not sep or not re.fullmatch(r"[^\s:{}(),]+", key, re.ASCII):
            raise ValueError(f"not a field: {item}")
        key = ident(key)
        if key in result:
            raise ValueError(f"bad field: {item}")
        result[key] = rhs.strip(WS)
    return result


def value(s):
    if s.startswith("lean:"):
        return s[5:]
    if re.fullmatch(r"-?[0-9]+", s):
        return f"({s})"
    if s in ('true', 'false'):
        return s
    if s.startswith('{'):
        return '{ ' + ', '.join(f'{k} := {value(v)}' for k, v in fields(s).items()) + ' }'
    match = re.fullmatch(r'[A-Z][A-Za-z0-9]*_([a-zA-Z_][a-zA-Z_0-9]*)', s)
    if match:
        return '.' + match[1]
    raise ValueError(f"cannot convert value: {s}")


def check(ns, n, line):
    expr, want, *_ = line.rstrip('\n').split('\t')
    m = re.fullmatch(r'([^\s(){},:]+)\((.*)\)(\.fault)?', expr)
    if not m:
        raise ValueError(f"not a call: {expr}")
    name, args, fault = m.groups()
    call = ' '.join([ns + '.' + ident(name), *map(value, split_top(args))])
    if fault:
        op = {'true': 'chkFault', 'false': 'chkNoFault'}[want]
        return f'#eval {op} {n} ({call})'
    record = fields(want)
    if record.pop('fault', None) != 'false' or not record or record.keys() - {'st', 'ret'}:
        raise ValueError(f"invalid expected result: {want}")
    values = [value(record[k]) for k in ('st', 'ret') if k in record]
    result = values[0] if len(values) == 1 else '(' + ', '.join(values) + ')'
    return f'#eval chk {n} ({call}) ({result})'


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit('usage: q2l.py NAMESPACE')
    print(Path(__file__).with_name('CheckHeader.lean.in').read_text(), end='')
    for n, line in enumerate(sys.stdin, 1):
        try:
            print(check(sys.argv[1], n, line))
        except (ValueError, KeyError) as exc:
            sys.exit(f'line {n}: {exc}')
