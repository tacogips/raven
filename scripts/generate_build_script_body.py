"""Regenerate the Odin raw string after an intentional bootstrap script edit."""

from pathlib import Path


def main() -> None:
    support = Path(__file__).resolve().parents[1] / "support"
    body = (support / "build_raven.py").read_bytes()
    if any(byte in body for byte in (b"`", b"\r", b"\0")) or not body.endswith(b"\n"):
        raise SystemExit("build_raven.py must end with LF and contain no backticks, CRs or NULs")
    body.decode("utf-8")  # Validate source encoding without changing the bytes.
    prefix = (
        b"// Generated from support/build_raven.py. DO NOT EDIT.\n"
        b"// Regenerate: mise exec -- python scripts/generate_build_script_body.py\n"
        b"package support\n\n"
        b"BUILD_SCRIPT_BODY :: `"
    )
    (support / "build_script_body.gen.odin").write_bytes(prefix + body + b"`\n")


if __name__ == "__main__":
    main()
