# -*- coding: utf-8 -*-
"""Held-out set — reportlab drawing helpers (fonts: Noto Sans SC variable TTF + ZCOOL XiaoWei, both SIL OFL 1.1)."""
import os
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.pdfbase import pdfmetrics
from fontTools.ttLib import TTFont as FT

FONT_DIR = os.environ.get('HO_FONTS', os.path.join(os.path.dirname(__file__), 'fonts'))
FONTS = {'NS': 'NotoSansSC-VF.ttf', 'ZC': 'ZCOOLXiaoWei-Regular.ttf'}
FONT_SHA = {'NotoSansSC-VF.ttf': None, 'ZCOOLXiaoWei-Regular.ttf': None}
PAGE = {'A4': (595.28, 841.89), 'A4L': (841.89, 595.28), 'A5': (419.53, 595.28), 'A5L': (595.28, 419.53)}
_cov = {}
for k, f in FONTS.items():
    pdfmetrics.registerFont(TTFont(k, os.path.join(FONT_DIR, f)))
    _cov[k] = set(FT(os.path.join(FONT_DIR, f)).getBestCmap())


def runs(s, font):
    """Split into runs the font can draw; other characters fall back to NS."""
    out = []
    for ch in s:
        f = font if (ord(ch) in _cov[font] or ch == ' ') else 'NS'
        if out and out[-1][0] == f: out[-1][1] += ch
        else: out.append([f, ch])
    return out


def width(s, font, size):
    return sum(pdfmetrics.stringWidth(t, f, size) for f, t in runs(s, font))


def T(c, x, y, s, font, size, center=False, right=False):
    if not s: return
    w = width(s, font, size)
    if center: x -= w / 2
    elif right: x -= w
    rs = runs(s, font)
    if len(rs) == 1:
        c.setFont(rs[0][0], size); c.drawString(x, y, s); return
    t = c.beginText(x, y)
    for f, part in rs:
        t.setFont(f, size); t.textOut(part)
    c.drawText(t)


def line(c, x0, y0, x1, y1, w=0.5):
    c.setLineWidth(w); c.line(x0, y0, x1, y1)


def rect(c, x, y, w, h, lw=0.5):
    c.setLineWidth(lw); c.rect(x, y, w, h, stroke=1, fill=0)


def wrap(s, font, size, maxw):
    lines, cur = [], ''
    for ch in s:
        if ch == '\n':
            lines.append(cur); cur = ''; continue
        if width(cur + ch, font, size) > maxw:
            lines.append(cur); cur = ch
        else:
            cur += ch
    if cur: lines.append(cur)
    return lines
