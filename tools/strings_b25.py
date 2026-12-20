# b25 strings (columns zh-Hans, en, ja, de, zh-Hant): 化验行卡直接修改（与字段卡一致，不必先点「修改」）、收起键盘；
# 冲突卡（同一时间有不同结果）逐条列出、点一行就地修改、保留这个其余不采用. Merged into strings_table.T and the zh-Hant
# table by strings_table.py.
B25 = {
    'fix.lab.inlineHint': ('可直接修改；可输入 <0.5、>2500、1:320、阴性', 'You can change it here; <0.5, >2500, 1:320 or negative also work', 'ここで直接修正できます。<0.5、>2500、1:320、陰性も入力できます', 'Direkt hier änderbar; auch <0.5, >2500, 1:320 oder negativ möglich', '可直接修改；可輸入 <0.5、>2500、1:320、陰性'),
    'fix.hideKeyboard': ('收起键盘', 'Hide keyboard', 'キーボードを閉じる', 'Tastatur ausblenden', '收起鍵盤'),
    'fix.dup.title': ('冲突的结果', 'Conflicting results', '食い違う結果', 'Widersprüchliche Ergebnisse', '衝突的結果'),
    'fix.dup.tapHint': ('点一条：上方显示它的原件，并可在这里直接修改', 'Tap one: its original shows above and you can change it right here', '一つをタップすると上に原本が表示され、ここで直接修正できます', 'Einen antippen: oben erscheint das Original, hier direkt änderbar', '點一條：上方顯示它的原件，並可在這裡直接修改'),
    'fix.dup.keepOnly': ('保留这个，其余不采用', 'Keep this, reject the others', 'これを残し、他は不採用', 'Diesen behalten, andere verwerfen', '保留這個，其餘不採用'),
    'fix.dup.save': ('保存修改', 'Save change', '修正を保存', 'Änderung sichern', '儲存修改'),
    'fix.dup.note': ('把结果改成一致，或只保留一条，冲突即解决；改动记为“已修改”，原值→新值写入审计日志。', 'Make the results agree, or keep only one, and the conflict is resolved; changes are saved as Edited with old → new in the audit log.', '結果を一致させるか一つだけ残すと競合は解消します。変更は「修正済み」となり、元の値→新しい値が監査ログに記録されます。', 'Ergebnisse angleichen oder nur eines behalten, dann ist der Konflikt gelöst; Änderungen gelten als „Geändert“, alt → neu steht im Prüfprotokoll.', '把結果改成一致，或只保留一條，衝突即解決；改動記為「已修改」，原值→新值寫入稽核日誌。'),
    'fix.dup.kept': ('已保留一条，其余不采用', 'Kept one, rejected the others', '一つを残し、他は不採用にしました', 'Einer behalten, andere verworfen', '已保留一條，其餘不採用'),
}
