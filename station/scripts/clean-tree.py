#!/usr/bin/env python3
"""Clean-tree check: fails when a denylisted term appears in the shippable tree, in a file's
CONTENTS or its PATH. The denylist is private and lives OUTSIDE the repo:
  $OBSERVATORY_DENYLIST, else <config dir>/denylist.txt
  <config dir> = $OBSERVATORY_CONFIG_DIR, else $XDG_CONFIG_HOME/observatory, else ~/.config/observatory
One term per line; blank lines and lines starting with `#` are ignored. A term written `=term`
matches as a WHOLE WORD only (see below); a plain term matches anywhere.

Matching is on NORMALIZED text, so a term cannot hide behind spelling:
  - case is ignored; the joiners `_ - . / \\ : = @` are dropped, and so is a line break with the
    indentation after it: `Some_Name`, `some-name`, `some.name`, `SomeName` and a term split
    across two lines all match the term `some-name`. Spaces and other punctuation stay boundaries
    (`some name` and `some, name` do not match `somename`);
  - a term glued to other text matches (`xSomeNamey`): it is a substring search, unless it is
    written `=term`: then it must stand as a word, i.e. a space, punctuation, a joiner, a line
    break or the start/end on both sides (`=ab` catches `Ab`, `AB's`, `(ab)`, `ab-1`, `ab_c`,
    `x/ab/y`, and `ab` at the end of a line; not `abc` or `JAB=3`). Joiners inside an `=term`
    count as edges too (`=a-b` catches `a_b`, not `ab`);
  - JSON / Rust / JS escapes (`\\u0073`, `\\u{73}`, `\\x73`) are decoded first, and a file that
    looks like UTF-16 is also read as UTF-16 (LE and BE);
  - uuids and dash-free hex runs of 16+ characters (hashes) are opaque: a term that happens to
    be spelled by random hex digits is not a leak (`ab12-cd34` and short SHAs are still read);
  - file paths are checked the same way (`=ab` catches `ab/x`, `ab.txt` and `ab-notes.txt`).
Hits print as `file:line: term #N` (N = the term's line in the denylist), so the terms themselves
never reach a log.

Shapes (public, no denylist needed, always on): board row ids: `V` or `O` (either case) and one
digit 1-9, or `DOC` (upper case only: `doc-1` is ordinary text); then `-`, an optional `R`, digits and at most one letter (the shapes `V<d>-<n>`,
`v<d>-<n>`, `V<d>-R<n>`, `V<d>-<n>b`, `DOC-<n>`), also when a line break follows the dash. A letter
or digit glued on either side makes it something else (`XV<d>-<n>`, `V<d>-<n>ab`, `V<d><d>-<n>`), so
`UTF-8`, `SHA-256`, `x86-64` and `o1-preview` pass. Hits print as `file:line: shape row-id`.

Strict mode (a missing denylist FAILS instead of SKIPPING): OBSERVATORY_STRICT_CHECKS=1, or a file
named `strict-checks` in the config dir. A stranger's checkout has neither, so its gate
SKIPs the denylist and still runs the shapes.

Usage: python3 scripts/clean-tree.py [<repo dir>]
  exit 0 = clean (with no denylist and not strict: the shapes only) · 1 = hits · 2 = unusable denylist / tree
"""
import os, re, subprocess, sys

SHIP = ['crates', 'scripts', 'Cargo.toml', 'Cargo.lock', 'docs/BRIEF.md', 'README.md', '.claude', ':(glob)*']
ESC = re.compile(r'\\u\{([0-9a-fA-F]{1,6})\}|\\u([0-9a-fA-F]{4})|\\x([0-9a-fA-F]{2})')


def config_dir():
    if os.environ.get('OBSERVATORY_CONFIG_DIR'):
        return os.environ['OBSERVATORY_CONFIG_DIR']
    if os.environ.get('XDG_CONFIG_HOME'):
        return os.path.join(os.environ['XDG_CONFIG_HOME'], 'observatory')
    return os.path.expanduser('~/.config/observatory')


def strict(cfg):
    return os.environ.get('OBSERVATORY_STRICT_CHECKS') == '1' or os.path.exists(os.path.join(cfg, 'strict-checks'))


JOIN = set('_-./\\:=@')
HEX = re.compile(r'(?<![0-9A-Za-z-])(?:[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
                 r'|[0-9a-fA-F]{16,})(?![0-9A-Za-z-])')


ROW_ID = r'(?:[VvOo][1-9]|DOC)-[Rr]?[0-9]+[A-Za-z]?'   # DOC upper case only (`doc-1` is ordinary text)
SHAPES = [('row-id', re.compile(r'(?<![A-Za-z0-9])' + ROW_ID + r'(?![A-Za-z0-9])'))]
# a row id cut by a line break after its dash: `<prefix>-` ends a line, the digits start the next one
# (after indentation and comment marks)
SPLIT_HEAD = re.compile(r'(?<![A-Za-z0-9])(?:[VvOo][1-9]|DOC)-[Rr]?$')
SPLIT_TAIL = re.compile(r'^[\s/#*!-]*[0-9]+[A-Za-z]?(?![A-Za-z0-9])')


def norm(s):
    return squash(s)[0]


def unescape(s):
    def one(m):
        try:
            return chr(int(m.group(1) or m.group(2) or m.group(3), 16))
        except ValueError:
            return m.group(0)
    return ESC.sub(one, s)


def texts(data):
    yield data.decode('utf-8', 'replace')
    if data.count(b'\0') * 8 > len(data):  # many NULs: UTF-16 (either order)
        yield data.decode('utf-16-le', 'replace')
        yield data.decode('utf-16-be', 'replace')


def squash(text, edges=False):
    """The normalized stream of `text` and, per kept char, the 1-based line it came from.
    edges=True (for `=term`): a joiner or a line break is a word edge (a space), not dropped."""
    text = HEX.sub(' ', unescape(text))
    out, lines, ln, join = [], [], 1, False
    for c in text:
        if c == '\n':
            ln += 1
            if edges:
                if out and out[-1] != ' ':
                    out.append(' ')
                    lines.append(ln - 1)
                continue
            join = True  # the line break and the indentation after it vanish
            continue
        if join and c in ' \t\r':
            continue
        join = False
        lc = c.lower()
        if lc.isalnum():
            out.append(lc)
            lines.append(ln)
        elif c in JOIN and not edges:
            continue
        elif out and out[-1] != ' ':
            out.append(' ')
            lines.append(ln)
    return ''.join(out), lines


def main():
    repo = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')
    cfg = config_dir()
    path = os.environ.get('OBSERVATORY_DENYLIST') or os.path.join(cfg, 'denylist.txt')
    terms = []  # (line number, normalized term, whole word only)
    if not os.path.exists(path):
        if strict(cfg):
            print('clean-tree: FAIL (strict: no denylist at %s)' % path)
            sys.exit(2)
        print('clean-tree: SKIPPED the denylist (none at %s); the shapes still run' % path)
    else:
        for n, raw in enumerate(open(path, encoding='utf-8', errors='replace'), 1):
            t = raw.strip()
            if t and not t.startswith('#'):
                word = t.startswith('=')
                t = (squash(t[1:], True)[0] if word else norm(t)).strip()
                if not t:
                    print('clean-tree: FAIL (denylist line %d has no letters or digits)' % n)
                    sys.exit(2)
                terms.append((n, t, word))
        if not terms:
            print('clean-tree: FAIL (denylist %s has no terms: it could never fail)' % path)
            sys.exit(2)
    r = subprocess.run(['git', '-C', repo, 'ls-files', '-z', '--'] + SHIP, capture_output=True)
    files = sorted(set(p for p in r.stdout.decode().split('\0') if p))
    if r.returncode or not files:
        print('clean-tree: FAIL (no files listed: not a git checkout?)')
        sys.exit(2)
    hits = 0
    for f in files:
        found = set()
        pn = norm(f)
        pw = squash(f, True)[0]
        for n, t, word in terms:
            if (find_all(pw, t, True) if word else t in pn):
                found.add(('(path)', 'term #%d' % n))
        for name, rx in SHAPES:
            if rx.search(f):
                found.add(('(path)', 'shape ' + name))

        p = os.path.join(repo, f)
        if os.path.isfile(p) and not os.path.islink(p):
            data = open(p, 'rb').read()
            for text in texts(data):
                s, lines = squash(text)
                sw, linesw = squash(text, True)
                for n, t, word in terms:
                    for i in (find_all(sw, t, True) if word else find_all(s, t, False)):
                        found.add(((linesw if word else lines)[i], 'term #%d' % n))
                tl = unescape(text).split('\n')
                for ln, line in enumerate(tl, 1):
                    for name, rx in SHAPES:
                        if rx.search(line):
                            found.add((ln, 'shape ' + name))
                    if ln < len(tl) and SPLIT_HEAD.search(line.rstrip()) and SPLIT_TAIL.match(tl[ln]):
                        found.add((ln, 'shape row-id (split)'))
        for where, what in sorted(found, key=lambda x: (str(x[0]), x[1])):
            print('%s:%s: %s' % (f, where, what))
            hits += 1
    if hits:
        print('clean-tree: FAIL (%d hits; %d terms + %d shapes over %d files)' % (hits, len(terms), len(SHAPES), len(files)))
        sys.exit(1)
    print('clean-tree: PASS (%d terms + %d shapes over %d files)' % (len(terms), len(SHAPES), len(files)))


def find_all(s, t, word):
    """Start indexes of `t` in the normalized stream `s`; with `word`, only where a space or an end
    of the stream is on both sides."""
    out, i = [], s.find(t)
    while i >= 0:
        j = i + len(t)
        if not word or ((i == 0 or s[i - 1] == ' ') and (j == len(s) or s[j] == ' ')):
            out.append(i)
        i = s.find(t, i + 1)
    return out


if __name__ == '__main__':
    main()
