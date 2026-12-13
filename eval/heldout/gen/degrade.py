# -*- coding: utf-8 -*-
"""Held-out set — page images from the text-layer PDFs.  python3 degrade.py OUT_DIR
 scan : grey, 150–200 dpi, skew ±0.4–2.5°, shift, uneven illumination, Gaussian noise, dust, slight blur, JPEG q 35–65
 photo: colour, 200 dpi page placed on a desk, perspective (corners moved 2–7 %), soft shadow band, warm colour
        cast, defocus blur, long side 1500–2000 px, JPEG q 60–82
Pure PyMuPDF + numpy + Pillow (no OpenCV) so the CI macOS runner can regenerate byte-identical files; every image's
SHA-256 is listed in MANIFEST.  Randomness: numpy PCG64 seeded from the page id."""
import os, sys, json, glob, zlib, hashlib, io
import numpy as np
import pymupdf
from PIL import Image, ImageFilter

OUT = sys.argv[1] if len(sys.argv) > 1 else 'out'
ONLY = sys.argv[2] if len(sys.argv) > 2 else None   # 'scan' | 'photo' | None
SHARD = sys.argv[3] if len(sys.argv) > 3 else None  # 'k/n': every n-th document from k (merge with merge_manifest.py)


def rng_for(*k):
    return np.random.default_rng(zlib.crc32('|'.join(k).encode()) + 7919)


def render(page, dpi, gray):
    pix = page.get_pixmap(dpi=dpi, colorspace=pymupdf.csGRAY if gray else pymupdf.csRGB, alpha=False)
    mode = 'L' if gray else 'RGB'
    return Image.frombytes(mode, (pix.width, pix.height), pix.samples)


def jpeg(img, q):
    b = io.BytesIO(); img.save(b, 'JPEG', quality=int(q), optimize=False, subsampling=2 if img.mode == 'RGB' else 0)
    return b.getvalue()


def scan(page, pid):
    r = rng_for('scan', pid)
    dpi = int(r.choice([150, 170, 200]))
    im = render(page, dpi, True)
    ang = float(r.uniform(0.4, 2.5) * r.choice([-1, 1]))
    im = im.rotate(ang, resample=Image.BILINEAR, expand=False, fillcolor=255,
                   translate=(int(r.integers(-12, 13)), int(r.integers(-12, 13))))
    a = np.asarray(im).astype(np.float32)
    h, w = a.shape
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    illum = 1.0 - float(r.uniform(0.04, 0.16)) * ((xx / w) * float(r.uniform(-1, 1)) + (yy / h) * float(r.uniform(-1, 1))) ** 2
    a = a * illum - float(r.uniform(0, 18))
    a += r.normal(0, float(r.uniform(5, 13)), a.shape).astype(np.float32)
    n = int(r.integers(30, 160))
    ys, xs = r.integers(0, h, n), r.integers(0, w, n)
    a[ys, xs] = r.uniform(0, 90, n)
    im = Image.fromarray(np.clip(a, 0, 255).astype(np.uint8), 'L').filter(ImageFilter.GaussianBlur(float(r.uniform(0.3, 0.9))))
    q = int(r.integers(35, 66))
    return jpeg(im, q), dict(dpi=dpi, angle=round(ang, 2), jpeg_q=q)


def persp_coeffs(src, dst):
    """Coefficients for Image.transform(PERSPECTIVE): maps output (dst) → input (src)."""
    A, B = [], []
    for (x, y), (u, v) in zip(dst, src):
        A.append([x, y, 1, 0, 0, 0, -u * x, -u * y]); B.append(u)
        A.append([0, 0, 0, x, y, 1, -v * x, -v * y]); B.append(v)
    return [float(c) for c in np.linalg.solve(np.array(A, np.float64), np.array(B, np.float64))]


def photo(page, pid):
    r = rng_for('photo', pid)
    im = render(page, 200, False)
    w, h = im.size
    m = int(0.09 * max(w, h))
    W, H = w + 2 * m, h + 2 * m
    base = np.array([int(r.integers(90, 150)), int(r.integers(70, 120)), int(r.integers(50, 95))], np.float32)
    desk = base + r.normal(0, 9, (H, W, 3)).astype(np.float32)
    canvas = Image.fromarray(np.clip(desk, 0, 255).astype(np.uint8), 'RGB')
    canvas.paste(im, (m, m))
    j = lambda: float(r.uniform(0.02, 0.07))
    dst = [(m - j() * w, m - j() * h), (m + w + j() * w, m + j() * h), (m + w - j() * w, m + h - j() * h), (m + j() * w, m + h + j() * h)]
    src = [(m, m), (m + w, m), (m + w, m + h), (m, m + h)]
    # out image (W, H): corners of the page land on dst
    out = canvas.transform((W, H), Image.PERSPECTIVE, persp_coeffs(src, dst), resample=Image.BILINEAR, fillcolor=tuple(int(x) for x in base))
    a = np.asarray(out).astype(np.float32)
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
    # soft diagonal shadow band + vignette + warm cast
    ang = float(r.uniform(0, np.pi)); off = float(r.uniform(0.2, 0.8))
    d = (np.cos(ang) * xx / W + np.sin(ang) * yy / H) - off
    shadow = 1.0 - float(r.uniform(0.18, 0.42)) / (1 + np.exp(-d * float(r.uniform(8, 25))))
    vig = 1.0 - 0.25 * (((xx / W) - 0.5) ** 2 + ((yy / H) - 0.5) ** 2)
    a = a * (shadow * vig)[..., None] * np.array([1.04, 1.0, float(r.uniform(0.84, 0.95))], np.float32)
    a += r.normal(0, 4, a.shape).astype(np.float32)
    out = Image.fromarray(np.clip(a, 0, 255).astype(np.uint8), 'RGB').filter(ImageFilter.GaussianBlur(float(r.uniform(0.8, 1.8))))
    long_side = int(r.integers(1500, 2001))
    s = long_side / max(W, H)
    out = out.resize((int(W * s), int(H * s)), Image.BILINEAR)
    q = int(r.integers(60, 83))
    return jpeg(out, q), dict(long_side=long_side, jpeg_q=q, corners=[[round(x / W, 4), round(y / H, 4)] for x, y in dst])


def main():
    manifest = {}
    for gi, g in enumerate(sorted(glob.glob(os.path.join(OUT, 'gold', 'documents', '*.json')))):
        if SHARD and gi % int(SHARD.split('/')[1]) != int(SHARD.split('/')[0]): continue
        d = json.load(open(g))
        doc = pymupdf.open(os.path.join(OUT, 'pdf', d['patient_id'], d['file_text']))
        for i, page in enumerate(doc):
            pid = '%s_p%d' % (d['document_id'], i + 1)
            for mod, fn in (('scan', scan), ('photo', photo)):
                if ONLY and mod != ONLY: continue
                data, params = fn(page, pid)
                rel = os.path.join('img', mod, pid + '.jpg')
                os.makedirs(os.path.dirname(os.path.join(OUT, rel)), exist_ok=True)
                open(os.path.join(OUT, rel), 'wb').write(data)
                manifest[rel] = dict(sha256=hashlib.sha256(data).hexdigest(), bytes=len(data), **params)
    name = 'img_manifest%s%s.json' % ('_' + ONLY if ONLY else '', '_' + SHARD.replace('/', 'of') if SHARD else '')
    json.dump(manifest, open(os.path.join(OUT, name), 'w'), indent=1, sort_keys=True)
    print(len(manifest), 'images', sum(v['bytes'] for v in manifest.values()) // 1024, 'KiB')


if __name__ == '__main__':
    main()
