# b24 strings (columns zh-Hans, en, ja, de, zh-Hant): 修改化验行 — the 核对卡 lets a lab row's result be typed by hand
# (prefilled with the reading, unit beside it, a candidate from the same page, censored values like <0.5 / >2500);
# saved as 已修改 with the old → new value in the audit log. Merged into strings_table.T and the zh-Hant table by strings_table.py.
B24 = {
    'fix.lab.edit': ('修改', 'Edit', '修正', 'Ändern', '修改'),
    'fix.lab.editTitle': ('修改化验结果', 'Edit lab result', '検査結果を修正', 'Laborwert ändern', '修改檢驗結果'),
    'fix.lab.pickCandidate': ('这一页有多个读数，可先点选一个，再按需修改', 'This page has more than one reading: tap one to start from it, then change it if needed', 'このページには複数の読み取り値があります。一つを選んでから、必要なら修正してください', 'Auf dieser Seite gibt es mehrere Werte: einen antippen und bei Bedarf ändern', '這一頁有多個讀數，可先點選一個，再依需要修改'),
    'fix.lab.placeholder': ('结果', 'Result', '結果', 'Ergebnis', '結果'),
    'fix.lab.invalid': ('这一项是数值，请输入数字，如 80、<0.5、>2500', 'This item is a number: enter e.g. 80, <0.5 or >2500', 'この項目は数値です。80、<0.5、>2500 のように入力してください', 'Dieser Wert ist eine Zahl: z. B. 80, <0.5 oder >2500 eingeben', '這一項是數值，請輸入數字，如 80、<0.5、>2500'),
    'fix.lab.was': ('原读数：%@', 'Reading was: %@', '元の読み取り値：%@', 'Bisher gelesen: %@', '原讀數：%@'),
    'fix.lab.hint': ('可输入 <0.5、>2500、1:320、阴性。保存后记为“已修改”，原值→新值写入审计日志，5 秒内可撤销。', 'You can enter <0.5, >2500, 1:320 or negative. Saved as Edited; the old → new value goes into the audit log, and you can undo for 5 seconds.', '<0.5、>2500、1:320、陰性も入力できます。保存すると「修正済み」になり、元の値→新しい値が監査ログに記録されます。5 秒以内なら取り消せます。', 'Auch <0.5, >2500, 1:320 oder negativ möglich. Wird als „Geändert“ gesichert; alter → neuer Wert steht im Prüfprotokoll, 5 Sekunden lang rückgängig zu machen.', '可輸入 <0.5、>2500、1:320、陰性。儲存後記為「已修改」，原值→新值寫入稽核日誌，5 秒內可復原。'),
}
