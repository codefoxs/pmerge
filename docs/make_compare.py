"""Build the pmerge / SQL cards in docs/img and the matching section of README.md.

Usage: python docs/make_compare.py
In CASES, [[x:text]] marks a part of the query; the same letter gets the same color on both sides.
"""
import re
from html import escape
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
IMG = ROOT / "docs" / "img"
START, END = "<!-- compare:start -->", "<!-- compare:end -->"

# (file name, title, note, pmerge, SQL)
CASES = [
    ("left", "Left join", "Keep every master row and add `roa`.",
     '''use [[m:firms]], clear
pmerge "[[o:a.id=b.id AND a.year=b.year]]" ///
    using "[[u:roa]].dta", ///
    keepusing([[k:roa]]) join([[j:LEFT]]) nogen''',
     '''SELECT a.*, [[k:b.roa]]
FROM [[m:firms]] a
[[j:LEFT JOIN]] [[u:roa]] b
  ON [[o:a.id=b.id AND a.year=b.year]]'''),
    ("range", "Range join", "Find the link that was valid on each date.",
     '''use [[m:events]], clear
pmerge "[[o:a.id=b.id AND a.d BETWEEN b.d1 AND b.d2]]" ///
    using "[[u:links]].dta", ///
    keepusing([[k:permno]]) join([[j:LEFT]]) nogen''',
     '''SELECT a.*, [[k:b.permno]]
FROM [[m:events]] a
[[j:LEFT JOIN]] [[u:links]] b
  ON [[o:a.id=b.id AND a.d BETWEEN b.d1 AND b.d2]]'''),
    ("full", "Full join with combined keys", "Keys are filled from whichever side has them.",
     '''use [[m:sa]], clear
pmerge "[[o:a.id=b.id AND a.year=b.year]]" ///
    using "[[u:ww]].dta", ///
    keepcase([[c:a.id b.id id | a.year b.year year]]) ///
    keepusing([[k:a.sa b.ww]]) join([[j:FULL]]) nogen''',
     '''SELECT [[c:COALESCE(a.id, b.id) AS id]],
  [[c:COALESCE(a.year, b.year) AS year]],
  [[k:a.sa, b.ww]]
FROM [[m:sa]] a
[[j:FULL JOIN]] [[u:ww]] b
  ON [[o:a.id=b.id AND a.year=b.year]]'''),
    ("where", "Inner join with a filter", "Matched rows from 2010 onwards.",
     '''use [[m:firms]], clear
pmerge "[[o:a.id=b.id AND a.year=b.year]]" ///
    using "[[u:roa]].dta", ///
    keepusing([[k:roa]]) join([[j:INNER]]) nogen ///
    where([[w:a.year >= 2010]])''',
     '''SELECT a.*, [[k:b.roa]]
FROM [[m:firms]] a
[[j:INNER JOIN]] [[u:roa]] b
  ON [[o:a.id=b.id AND a.year=b.year]]
WHERE [[w:a.year >= 2010]]'''),
    ("asof", "Nearest earlier match", "The latest rating on or before each date.",
     '''use [[m:events]], clear
pmerge "[[o:a.id=b.id AND a.d>=b.rdate]]" ///
    using "[[u:ratings]].dta", ///
    keepusing([[k:rating]]) join([[j:ASOF LEFT]]) nogen''',
     '''SELECT a.*, [[k:b.rating]]
FROM [[m:events]] a
[[j:ASOF LEFT JOIN]] [[u:ratings]] b
  ON [[o:a.id=b.id AND a.d>=b.rdate]]'''),
    ("cross", "Cross join", "Every firm paired with every date.",
     '''use [[m:ids]], clear
pmerge using "[[u:dates]].dta", ///
    keepusing([[k:date]]) join([[j:CROSS]]) nogen''',
     '''SELECT a.*, [[k:b.date]]
FROM [[m:ids]] a
[[j:CROSS JOIN]] [[u:dates]] b'''),
]

THEMES = {
    "light": dict(bg="#ffffff", line="#d1d9e0", head="#f6f8fa", text="#59636e", title="#1f2328", tint=.09,
                  m="#59636e", u="#0a7075", o="#0969da", k="#1a7f37", j="#8250df", c="#a04100", w="#bf3989"),
    "dark": dict(bg="#0d1117", line="#3d444d", head="#151b23", text="#9198a1", title="#f0f6fc", tint=.16,
                 m="#b1bac4", u="#56d4dd", o="#79c0ff", k="#7ee787", j="#d2a8ff", c="#ffa657", w="#ff9bce"),
}


def css(t):
    fills = "".join(f".{k}{{fill:{v}}}" for k, v in t.items() if k not in ("line", "tint"))
    return f"{fills}.line{{stroke:{t['line']}}}rect.tint{{fill-opacity:{t['tint']}}}"


# One file holds both themes. <picture> is avoided: Typora does not resolve relative srcset paths.
STYLE = f"{css(THEMES['light'])}@media (prefers-color-scheme:dark){{{css(THEMES['dark'])}}}"
FS, CW, LH, PAD, HEAD = 13, 7.4, 23, 18, 36
TOKEN = re.compile(r"\[\[(\w):(.*?)\]\]")


def plain(code):
    return TOKEN.sub(r"\2", code)


def segments(line):
    """Yield (column, text, role); role is None for unmarked text."""
    pos = col = 0
    for m in TOKEN.finditer(line):
        if m.start() > pos:
            yield col, line[pos:m.start()], None
            col += m.start() - pos
        yield col, m[2], m[1]
        col += len(m[2])
        pos = m.end()
    if pos < len(line):
        yield col, line[pos:], None


def panel(code, x):
    out = []
    for i, line in enumerate(code.split("\n")):
        y = HEAD + 14 + i * LH
        for col, text, role in segments(line):
            lead = len(text) - len(text.lstrip())
            col, text = col + lead, text.strip()
            if not text:
                continue
            px, w = x + PAD + col * CW, len(text) * CW
            if role and role != "m":
                out.append(f'<rect x="{px - 3:.1f}" y="{y}" width="{w + 6:.1f}" height="{LH - 4}" rx="4" '
                           f'class="{role} tint"/>')
            # textLength keeps the columns aligned whatever monospace font is installed
            out.append(f'<text x="{px:.1f}" y="{y + 14}" textLength="{w:.1f}" '
                       f'class="{role or "text"}"'
                       f'{" font-weight=\"600\"" if role in ("j",) else ""}>{escape(text)}</text>')
    return "\n".join(out)


def card(left, right):
    n = max(left.count("\n"), right.count("\n")) + 1
    wl = 2 * PAD + CW * 54
    w = wl + 2 * PAD + CW * 47
    h = HEAD + 28 + n * LH - 4
    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w:.0f} {h}" width="{w:.0f}" height="{h}" font-family="ui-monospace, SFMono-Regular, Menlo, Consolas, 'Liberation Mono', monospace" font-size="{FS}">
<style>{STYLE}</style>
<clipPath id="r"><rect width="{w:.0f}" height="{h}" rx="10"/></clipPath>
<g clip-path="url(#r)"><rect width="{w:.0f}" height="{h}" class="bg"/><rect width="{w:.0f}" height="{HEAD}" class="head"/></g>
<rect x=".5" y=".5" width="{w - 1:.0f}" height="{h - 1}" rx="9.5" fill="none" class="line"/>
<path d="M0 {HEAD}H{w:.0f}M{wl:.0f} 0V{h}" class="line"/>
<g font-family="-apple-system, 'Segoe UI', Helvetica, Arial, sans-serif" font-weight="600" class="title"><text x="{PAD}" y="23">pmerge</text><text x="{wl + PAD:.0f}" y="23">SQL</text></g>
{panel(left, 0)}
{panel(right, wl)}
</svg>
'''


def main():
    md = []
    for name, title, note, left, right in CASES:
        (IMG / f"{name}.svg").write_text(card(left, right), encoding="utf-8", newline="\n")
        md.append(f'''**{title}.** {note}

<img src="docs/img/{name}.svg" width="100%" alt="{title}: pmerge code next to the equivalent SQL">

<details>
<summary>Copy the code</summary>

```stata
{plain(left)}
```

```sql
{plain(right)}
```

</details>
''')
    path = ROOT / "README.md"
    text = path.read_text(encoding="utf-8")
    i, j = text.index(START) + len(START), text.index(END)
    path.write_text(text[:i] + "\n\n" + "\n".join(md) + "\n" + text[j:], encoding="utf-8")


if __name__ == "__main__":
    main()
