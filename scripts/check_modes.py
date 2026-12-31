"""Which optimization modes a check compiles.

ODIN_CHECK_RELEASE unset or empty: unoptimized only. "1": the release check, which adds
-o:speed. Anything else is an error. All four repositories use the same convention, and
this file is the only reader of the variable.

In Python: check_modes.modes(), select(), binary_mode(), describe(), release().
In shell:  modes=$(python3 -B scripts/check_modes.py modes) || exit 2
"""

import os
import sys

VARIABLE = "ODIN_CHECK_RELEASE"
CONTROLS_VARIABLE = "ODIN_CHECK_CONTROLS"


def release(env=None):
    return _enabled(VARIABLE, env)


def _enabled(variable, env):
    value = (os.environ if env is None else env).get(variable, "")
    if value not in ("", "1"):
        raise ValueError(f"{variable} must be 1, empty or unset, not {value!r}")
    return value == "1"


def controls(env=None):
    requested = _enabled(CONTROLS_VARIABLE, env)
    released = release(env)
    return requested or released


def select(first, speed, env=None):
    """The unoptimized choice, followed by the optimized one in the release check."""
    return (first, speed) if release(env) else (first,)


def modes(env=None):
    return select("none", "speed", env)


def binary_mode(env=None):
    """The mode of a check's single build."""
    return modes(env)[-1]


def describe(env=None):
    chosen = modes(env)
    return f"{len(chosen)} mode{'s' if len(chosen) > 1 else ''} ({', '.join(chosen)})"


def main(argv):
    try:
        if argv == ["modes"]:
            line = " ".join(modes())
        elif len(argv) == 3 and argv[0] == "select":
            line = " ".join(select(argv[1], argv[2]))
        elif argv == ["extra"]:
            line = " ".join(modes()[1:])
        elif argv == ["binary"]:
            line = binary_mode()
        elif argv == ["describe"]:
            line = describe()
        elif argv == ["controls"]:
            line = str(int(controls()))
        else:
            raise ValueError("usage: check_modes.py modes | select FIRST SPEED | extra | binary | describe | controls")
    except ValueError as error:
        print(error, file=sys.stderr)
        return 2
    print(line)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
