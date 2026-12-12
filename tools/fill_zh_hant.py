#!/usr/bin/env python3
"""Generate strings_zh_hant.json from the zh-Hans column with OpenCC s2t (characters only) + overrides.
Run after editing strings_table.py:  pip install opencc-python-reimplemented && python3 tools/fill_zh_hant.py
The JSON is committed, so build_strings.py and CI do not need OpenCC."""
import json, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from strings_table import T, ZH_HANT_OVERRIDES
import opencc

cc = opencc.OpenCC("s2t")
# Character choices that read better in Hong Kong / Taiwan usage than plain s2t output.
FIX = {"裏": "裡", "併": "並", "爲": "為", "啓": "啟", "峯": "峰", "麪": "麵", "着": "著", "綫": "線", "衆": "眾", "僞": "偽",
       "數據庫": "資料庫", "文件夾": "資料夾", "默認": "預設", "設置": "設定", "鏈接": "連結", "程序": "程式", "上傳": "上傳",
       "信息": "資訊", "質控": "品管", "模板": "範本", "導出": "匯出", "導入": "匯入", "內存": "記憶體", "令牌": "權杖",
       "賬號": "帳號", "視頻": "影片", "支持": "支援", "覈": "核", "“": "「", "”": "」"}
out = {}
for k, row in T.items():
    s = ZH_HANT_OVERRIDES.get(k) or cc.convert(row[0])
    for a, b in FIX.items():
        s = s.replace(a, b)
    out[k] = s
path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "strings_zh_hant.json")
json.dump(out, open(path, "w", encoding="utf-8"), ensure_ascii=False, indent=1, sort_keys=True)
print(f"wrote {len(out)} zh-Hant strings")
