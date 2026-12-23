#!/usr/bin/env python3
"""Design pass 03: collapse ad-hoc numbers into the Apple-minimal token set.

White-alpha tokens : 0.06 / 0.12 / 0.3 / 0.6 / 0.85   (was 34 different values)
Corner radii       : 10 / 14 / 22                    (was 12 different radii)
Font size scale    : 11 / 13 / 15 / 17 / 20 pt       (icons >= 21 pt stay as drawn)
Every mapping is a fixed point, so the script is idempotent and safe to re-run.
"""
import glob
import os
import re
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.getcwd()

WHITE_COLOR_RE = re.compile(r"Color\.white\.opacity\(([0-9]*\.?[0-9]+)\)")
WHITE_DOT_RE = re.compile(r"(?<!Color)\.white\.opacity\(([0-9]*\.?[0-9]+)\)")
RADIUS_RE = re.compile(r"RoundedRectangle\(cornerRadius:\s*([0-9]+(?:\.[0-9]+)?)(\s*[,)])")
FONT_RE = re.compile(r"\.font\(\.system\(size:\s*([0-9]+(?:\.[0-9]+)?)(\s*[,)])")

# (old, new) exact replacements for non-literal ternaries the regexes cannot touch.
SPECIAL = [
    (
        ".fill(Color.white.opacity(inRange ? (offset.isMultiple(of: 2) ? 0.68 : 0.36) : 0.10))",
        ".fill(Color.white.opacity(inRange ? (offset.isMultiple(of: 2) ? 0.6 : 0.3) : 0.06))",
    ),
]

stats = {"white": 0, "radius": 0, "font": 0, "special": 0}
files_changed = 0


def alpha_token(x: float) -> float:
    if x <= 0.001:
        return x
    if x <= 0.09:
        return 0.06
    if x <= 0.20:
        return 0.12
    if x <= 0.45:
        return 0.3
    if x <= 0.78:
        return 0.6
    if x <= 0.96:
        return 0.85
    return 1.0


def radius_token(r: float) -> int:
    if r <= 10:
        return 10
    if r <= 15:
        return 14
    return 22


def font_token(s: float) -> int:
    if s <= 11:
        return 11
    if s <= 13:
        return 13
    if s <= 15:
        return 15
    if s <= 17:
        return 17
    if s <= 20:
        return 20
    return int(round(s))


def fmt(v: float) -> str:
    if abs(v - round(v)) < 1e-9:
        return str(int(round(v)))
    return ("%.2f" % v).rstrip("0").rstrip(".")


def sub_count(pattern, repl, text):
    """Apply regex substitution and count only the matches whose text actually changed."""
    changed = [0]

    def wrapped(m):
        out = repl(m)
        if out != m.group(0):
            changed[0] += 1
        return out

    return pattern.sub(wrapped, text), changed[0]


def main():
    global files_changed
    files = sorted(glob.glob(os.path.join(ROOT, "DualCam", "**", "*.swift"), recursive=True))
    for path in files:
        with open(path, "r", encoding="utf-8") as fh:
            text = fh.read()
        original = text

        for old, new in SPECIAL:
            c = text.count(old)
            if c:
                text = text.replace(old, new)
                stats["special"] += c

        def repl_color(m):
            v = float(m.group(1))
            return "Color.white.opacity(%s)" % fmt(alpha_token(v))

        def repl_dot(m):
            v = float(m.group(1))
            return ".white.opacity(%s)" % fmt(alpha_token(v))

        def repl_radius(m):
            r = float(m.group(1))
            return "RoundedRectangle(cornerRadius: %d%s" % (radius_token(r), m.group(2))

        def repl_font(m):
            s = float(m.group(1))
            return ".font(.system(size: %d%s" % (font_token(s), m.group(2))

        text, n1 = sub_count(WHITE_COLOR_RE, repl_color, text)
        text, n2 = sub_count(WHITE_DOT_RE, repl_dot, text)
        text, n3 = sub_count(RADIUS_RE, repl_radius, text)
        text, n4 = sub_count(FONT_RE, repl_font, text)
        stats["white"] += n1 + n2
        stats["radius"] += n3
        stats["font"] += n4

        if text != original:
            with open(path, "w", encoding="utf-8", newline="\n") as fh:
                fh.write(text)
            files_changed += 1

    print(
        "03_design_tokens: white_alpha=%d radius=%d font=%d special=%d files=%d"
        % (stats["white"], stats["radius"], stats["font"], stats["special"], files_changed)
    )


if __name__ == "__main__":
    main()