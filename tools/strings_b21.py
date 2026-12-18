# b21 strings (columns zh-Hans, en, ja, de, zh-Hant): 模型答案“值 + 缺失标记”/ 标本不符 的核对卡提示
# (work/proposal-b21-missing-marker.md R2, 风险 2). Merged into strings_table.T and the zh-Hant table by strings_table.py.
B21 = {
    'review.modelFlag.alsoMissing': ('模型同时标了缺失：已保留这个值，请对照原文确认', 'The model also marked this as missing: the value is kept — check it against the original', 'モデルは欠測とも記していました。値は残してあります。原本と照らして確認してください', 'Das Modell hat dies zugleich als fehlend markiert: Der Wert bleibt erhalten – bitte mit dem Original prüfen', '模型同時標了缺失：已保留這個值，請對照原文確認'),
    'review.modelFlag.specimen': ('标本可能不符：原文这一段的标本类型与本变量不同（如血清值填进胸水变量）', 'Specimen may not match: this part of the original is for another specimen (e.g. a serum value in a pleural-fluid variable)', '検体が合わない可能性：原本のこの部分は別の検体です（例：血清の値が胸水の変数に）', 'Probenart passt evtl. nicht: Dieser Teil des Originals gehört zu einer anderen Probe (z. B. Serumwert in einer Pleura-Variable)', '標本可能不符：原文這一段的標本類型與本變數不同（如血清值填進胸水變數）'),
}
