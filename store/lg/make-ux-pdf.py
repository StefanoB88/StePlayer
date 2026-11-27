# Builds the HTML of the UX scenario for LG (ux-scenario.md + the five store screenshots); Chrome prints it to PDF:
#   python3 -I make-ux-pdf.py ux-scenario.md images /tmp/ux.html
#   "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --disable-gpu --no-pdf-header-footer \
#     --print-to-pdf=StePlayer-UX-Scenario.pdf file:///tmp/ux.html
# Minimal Markdown -> HTML (headings, paragraphs, lists, tables, code blocks, bold, code).
import html, re, sys, base64, os
src, imgdir, out = sys.argv[1], sys.argv[2], sys.argv[3]
lines = open(src, encoding='utf-8').read().split('\n')
def inline(t):
    t = html.escape(t)
    t = re.sub(r'`([^`]+)`', r'<code>\1</code>', t)
    t = re.sub(r'\*\*([^*]+)\*\*', r'<b>\1</b>', t)
    return t
body, i = [], 0
while i < len(lines):
    l = lines[i]
    if l.startswith('```'):
        j = i + 1; buf = []
        while not lines[j].startswith('```'): buf.append(lines[j]); j += 1
        body.append('<pre>' + html.escape('\n'.join(buf)) + '</pre>'); i = j + 1; continue
    if l.startswith('|'):
        rows = []
        while i < len(lines) and lines[i].startswith('|'): rows.append(lines[i]); i += 1
        cells = lambda r: [c.strip() for c in r.strip().strip('|').split('|')]
        h = ''.join(f'<th>{inline(c)}</th>' for c in cells(rows[0]))
        b = ''.join('<tr>' + ''.join(f'<td>{inline(c)}</td>' for c in cells(r)) + '</tr>' for r in rows[2:])
        body.append(f'<table><thead><tr>{h}</tr></thead><tbody>{b}</tbody></table>'); continue
    m = re.match(r'^(#{1,3}) (.*)', l)
    if m: body.append(f'<h{len(m.group(1))}>{inline(m.group(2))}</h{len(m.group(1))}>'); i += 1; continue
    if l.startswith('- '):
        items = []
        while i < len(lines) and (lines[i].startswith('- ') or lines[i].startswith('  ')):
            if lines[i].startswith('- '): items.append(lines[i][2:])
            else: items[-1] += ' ' + lines[i].strip()
            i += 1
        body.append('<ul>' + ''.join(f'<li>{inline(x)}</li>' for x in items) + '</ul>'); continue
    if l.strip():
        buf = [l]; i += 1
        while i < len(lines) and lines[i].strip() and not re.match(r'^(#|\||- |```)', lines[i]): buf.append(lines[i]); i += 1
        body.append('<p>' + inline(' '.join(buf)) + '</p>'); continue
    i += 1
shots = [('screenshot-1-1920x1080.jpg', 'Home'), ('screenshot-2-1920x1080.jpg', 'Live: channel list with the current programme'),
         ('screenshot-3-1920x1080.jpg', 'TV Guide (programme guide)'), ('screenshot-4-1920x1080.jpg', 'Movies: poster grid'),
         ('screenshot-5-1920x1080.jpg', 'Series page with seasons and episodes')]
body.append('<h2 class="break">6. Screens</h2>')
for f, cap in shots:
    data = base64.b64encode(open(os.path.join(imgdir, f), 'rb').read()).decode()
    body.append(f'<figure><img src="data:image/jpeg;base64,{data}"><figcaption>{html.escape(cap)}</figcaption></figure>')
css = """@page{size:A4;margin:16mm 14mm}body{font:10.5pt/1.45 -apple-system,'Helvetica Neue',Arial,sans-serif;color:#111}
h1{font-size:20pt;margin:0 0 8pt}h2{font-size:14pt;margin:16pt 0 6pt;color:#0A0F26}h2.break{page-break-before:always}
table{border-collapse:collapse;width:100%;margin:6pt 0 10pt;font-size:9.5pt}th,td{border:1px solid #c9ccd6;padding:4pt 6pt;text-align:left;vertical-align:top}
th{background:#eef0f6}pre{background:#f4f5f9;border:1px solid #dde0ea;padding:8pt;font:8.5pt/1.35 Menlo,monospace;white-space:pre}
code{font:9pt Menlo,monospace;background:#f1f2f6;padding:0 2pt}figure{margin:0 0 12pt;page-break-inside:avoid}
img{width:100%;border:1px solid #c9ccd6}figcaption{font-size:9pt;color:#555;margin-top:3pt}ul{margin:4pt 0 8pt 16pt;padding:0}"""
open(out, 'w', encoding='utf-8').write(f'<!doctype html><html><head><meta charset="utf-8"><style>{css}</style></head><body>{"".join(body)}</body></html>')
