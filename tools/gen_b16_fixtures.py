#!/usr/bin/env python3
"""b16 test fixtures (synthetic only): zip archives for the archive importer and the page text of the synthetic
complex60 chart (59 pages, 5 admissions) for the admission splitter.
  python3 tools/gen_b16_fixtures.py [path/to/complex60.pdf]"""
import io, json, os, subprocess, sys, zipfile

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Packages", "CohortCore", "Tests", "CohortCoreTests", "Fixtures", "b16")
os.makedirs(OUT, exist_ok=True)


def pdf(tag):
    return ("%%PDF-1.4\n%% synthetic %s\n1 0 obj<<>>endobj\ntrailer<<>>\n%%%%EOF\n" % tag).encode()


def write(name, entries, patch=None):
    """entries: (arcname, bytes, deflate?, utf8_flag?)"""
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        for arc, data, deflate, *rest in entries:
            info = zipfile.ZipInfo(arc, date_time=(2026, 12, 16, 10, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED if deflate else zipfile.ZIP_STORED
            z.writestr(info, data)
    b = bytearray(buf.getvalue())
    if patch:
        b = patch(b)
    open(os.path.join(OUT, name), "wb").write(bytes(b))
    return bytes(b)


def gbk_patch(b, placeholder, real_gbk):
    """Replace an ASCII placeholder name with GBK bytes of the same length and clear the UTF-8 flag of those entries."""
    assert len(placeholder) == len(real_gbk), (placeholder, len(real_gbk))
    i = 0
    while True:
        j = b.find(placeholder, i)
        if j < 0:
            break
        b[j:j + len(placeholder)] = real_gbk
        i = j + 1
    return b


def clear_flag_bit(b, bit, name_bytes):
    """Set or clear a general-purpose flag bit in the local + central headers of the entry named name_bytes."""
    for sig, flag_off, name_off in ((b"PK\x03\x04", 6, 30), (b"PK\x01\x02", 8, 46)):
        i = 0
        while True:
            j = b.find(sig, i)
            if j < 0:
                break
            n = int.from_bytes(b[j + (26 if sig == b"PK\x03\x04" else 28):j + (28 if sig == b"PK\x03\x04" else 30)], "little")
            if bytes(b[j + name_off:j + name_off + n]) == name_bytes:
                f = int.from_bytes(b[j + flag_off:j + flag_off + 2], "little")
                f = f | (1 << bit) if bit >= 0 else f
                b[j + flag_off:j + flag_off + 2] = f.to_bytes(2, "little")
            i = j + 4
    return b


# 1. GBK names (no UTF-8 flag) + UTF-8 names (flag) + junk to skip.
gbk1 = "病历/张三/化验单.pdf".encode("gbk")
gbk2 = "病历/张三/出院小结.pdf".encode("gbk")
ph1 = b"A" * len(gbk1)
ph2 = b"B" * len(gbk2)
write("gbk_names.zip", [
    (ph1.decode(), pdf("zhangsan lab"), True),
    (ph2.decode(), pdf("zhangsan discharge"), False),
    ("病历/李四/入院记录.pdf", pdf("lisi admission"), True),
    ("__MACOSX/病历/._入院记录.pdf", b"\x00\x05\x16\x07mac", False),
    ("病历/.DS_Store", b"\x00\x00\x00\x01Bud1", False),
    ("病历/Thumbs.db", b"thumbs", False),
    ("病历/说明.txt", "合成说明".encode(), True),
    ("病历/扫描.JPG", b"\xff\xd8\xff\xe0synthetic-jpeg", False),
    ("病历/空.pdf", b"", False),
    ("病历/假的.pdf", b"not a pdf at all", False),
], patch=lambda b: gbk_patch(gbk_patch(b, ph1, gbk1), ph2, gbk2))

# 2. Nested: outer → inner.zip (one level opened) → deep.zip (not opened); a duplicate file.
deep = io.BytesIO()
with zipfile.ZipFile(deep, "w") as z:
    z.writestr("b.pdf", pdf("deep b"))
inner = io.BytesIO()
with zipfile.ZipFile(inner, "w", zipfile.ZIP_DEFLATED) as z:
    z.writestr("患者A/a.pdf", pdf("inner a"))
    z.writestr("患者A/a2.png", b"\x89PNG\r\n\x1a\nsynthetic")
    z.writestr("deep.zip", deep.getvalue())
write("nested.zip", [
    ("外层.pdf", pdf("outer"), True),
    ("副本.pdf", pdf("outer"), True),
    ("inner.zip", inner.getvalue(), False),
])

# 3. Encrypted (traditional PKWARE flag set; content irrelevant).
write("encrypted.zip", [("加密/a.pdf", pdf("enc"), False)], patch=lambda b: clear_flag_bit(b, 0, "加密/a.pdf".encode()))

# 4. Zip bomb: 40 MB of zeros behind a PDF header (ratio ≈ 1000).
write("bomb.zip", [("big.pdf", b"%PDF-1.4\n" + b"\x00" * (40 * 1024 * 1024), True), ("ok.pdf", pdf("ok"), True)])

# 5. Path traversal / absolute names.
write("traversal.zip", [
    ("../evil.pdf", pdf("evil"), False),
    ("ok/../../evil2.pdf", pdf("evil2"), False),
    ("/abs.pdf", pdf("abs"), False),
    ("C:/win.pdf", pdf("win"), False),
    ("ok/fine.pdf", pdf("fine"), False),
])

# 6. complex60 page text (synthetic chart; poppler pdftotext, one list of non-empty lines per page).
src = sys.argv[1] if len(sys.argv) > 1 else None
if src and os.path.exists(src):
    n = int(subprocess.check_output(["pdfinfo", src]).decode().split("Pages:")[1].split()[0])
    pages = []
    for p in range(1, n + 1):
        t = subprocess.check_output(["pdftotext", "-f", str(p), "-l", str(p), src, "-"]).decode("utf-8")
        pages.append([l.strip() for l in t.splitlines() if l.strip()])
    json.dump({"source": "complex60 (synthetic, 合成数据 SYNTHETIC)", "pages": pages}, open(os.path.join(OUT, "complex60_pages.json"), "w"),
              ensure_ascii=False, indent=0)
print("fixtures in", os.path.abspath(OUT))
