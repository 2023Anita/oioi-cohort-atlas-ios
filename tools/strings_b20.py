# b20 strings (columns zh-Hans, en, ja, de, zh-Hant): 抽取卡住修复 (A5 等待上一块结束 / 诊断), 模板设计提速 (A6 已列出 n 条 /
# 用已列出的继续 / 估时), 新增患者姓名 + 住院号 (A4), 全面审查 A1–A32. Merged into strings_table.T and the zh-Hant table by
# strings_table.py; a key that already exists is replaced.
B20 = {
    # A5 extraction
    'extract.phase.waitingForEngine': ('等待上一块结束', 'Waiting for the previous part', '前のブロックの終了待ち', 'Wartet auf den vorigen Teil', '等待上一塊結束'),
    'extract.phase.waitingForDesigner': ('等待模板设计结束', 'Waiting for the template designer', 'テンプレート設計の終了待ち', 'Wartet auf den Vorlagen-Entwurf', '等待模板設計結束'),
    'extract.trace.call': ('调用 %1$lld（%2$@）', 'Call %1$lld (%2$@)', '呼び出し %1$lld（%2$@）', 'Aufruf %1$lld (%2$@)', '調用 %1$lld（%2$@）'),
    'extract.trace.kind.extraction': ('抽取', 'extraction', '抽出', 'Extraktion', '抽取'),
    'extract.trace.kind.design': ('模板设计', 'designer', 'テンプレート設計', 'Vorlagen-Entwurf', '模板設計'),
    'extract.trace.kind.deviceTest': ('本机测试', 'device test', '端末テスト', 'Gerätetest', '本機測試'),
    'extract.trace.queue': ('排队 %@', 'queued %@', '待機 %@', 'Warteschlange %@', '排隊 %@'),
    'extract.trace.load': ('加载 %@', 'load %@', '読込 %@', 'Laden %@', '載入 %@'),
    'extract.trace.create': ('建会话 %@', 'session %@', 'セッション作成 %@', 'Sitzung %@', '建會話 %@'),
    'extract.trace.run': ('运行 %@', 'run %@', '実行 %@', 'Lauf %@', '運行 %@'),
    'extract.trace.stop': ('取消后 %@ 停止', 'stopped %@ after cancel', '取消後 %@ で停止', '%@ nach Abbruch gestoppt', '取消後 %@ 停止'),
    'extract.trace.cancelled': ('已取消', 'cancelled', '取消済み', 'abgebrochen', '已取消'),
    'extract.trace.resends': ('重发取消 %lld 次', 'cancel resent %lld×', '取消を %lld 回再送', 'Abbruch %lld× erneut gesendet', '重發取消 %lld 次'),
    'extract.trace.reset': ('已重置模型', 'model reset', 'モデルをリセット', 'Modell zurückgesetzt', '已重置模型'),
    'extract.trace.designer': ('当时模板设计在用', 'designer was running', 'テンプレート設計が実行中', 'Vorlagen-Entwurf lief', '當時模板設計在用'),
    'extract.trace.outcome.ok': ('完成', 'ok', '完了', 'ok', '完成'),
    'extract.trace.outcome.cancelled': ('已取消', 'cancelled', '取消', 'abgebrochen', '已取消'),
    'extract.trace.outcome.error': ('出错', 'error', 'エラー', 'Fehler', '出錯'),
    'extract.trace.outcome.busy': ('前一调用无响应，已跳过', 'previous call unresponsive, skipped', '前の呼び出しが無応答のためスキップ', 'voriger Aufruf reagiert nicht, übersprungen', '前一調用無回應，已跳過'),
    # A6 designer
    'designer.estimate.b20': ('预计约 %@（按本机模板设计实测的生成速度）', 'About %@ (from this device\'s measured writing speed)', '約 %@（この端末で実測した生成速度から）', 'Etwa %@ (gemessene Schreibgeschwindigkeit dieses Geräts)', '預計約 %@（按本機模板設計實測的生成速度）'),
    'designer.estimate.first': ('首次估计约 %@（按保守速度，用过一次后会更准）', 'First estimate about %@ (conservative; more accurate after one run)', '初回の見積もり 約 %@（控えめな速度。一度使うと正確になります）', 'Erste Schätzung etwa %@ (vorsichtig; nach einem Lauf genauer)', '首次估計約 %@（按保守速度，用過一次後會更準）'),
    'designer.listed': ('已列出 %lld 条', '%lld listed so far', 'これまでに %lld 件', 'Bisher %lld aufgeführt', '已列出 %lld 條'),
    'designer.continuePartial': ('用已列出的 %lld 条继续', 'Continue with the %lld listed', '挙がった %lld 件で続ける', 'Mit den %lld aufgeführten weitermachen', '用已列出的 %lld 條繼續'),
    # A4 new patient: name + admission number
    'identity.error.numberTaken': ('住院号 %@ 已属于另一位患者', 'Admission number %@ already belongs to another patient', '入院番号 %@ は別の患者に登録済みです', 'Aufnahmenummer %@ gehört bereits zu einem anderen Patienten', '住院號 %@ 已屬於另一位患者'),
    'patients.add.needIdentifier': ('请至少填写姓名、住院号或身份证号中的一项，日后才能搜到并归档', 'Enter at least a name, admission number or ID number so the patient can be found and filed later', '後で検索・振り分けできるよう、氏名・入院番号・身分証番号のいずれかを入力してください', 'Bitte mindestens Name, Aufnahmenummer oder Ausweisnummer angeben, damit der Patient später gefunden und zugeordnet werden kann', '請至少填寫姓名、住院號或身分證號中的一項，日後才能搜到並歸檔'),
}
