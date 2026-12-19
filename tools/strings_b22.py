# b22 strings (columns zh-Hans, en, ja, de, zh-Hant): 多份上传卡住修复 — 待补全 / 补跑大模型 / 强制跳过 / 大模型无响应 /
# 诊断“停在” (work/proposal-b22-multi-upload-hang.md P4–P6). Merged into strings_table.T and the zh-Hant table by strings_table.py.
B22 = {
    'extract.step.doneDeferred': ('已保留快速结果 · 待补全大模型', 'Quick result kept · model step pending', '速報結果を保持 · モデル処理は未完了', 'Schnellergebnis behalten · Modellschritt ausstehend', '已保留快速結果 · 待補全大模型'),
    'extract.forceSkip': ('大模型无响应 · 强制跳过', 'Model not responding · force skip', 'モデル応答なし · 強制スキップ', 'Modell reagiert nicht · Überspringen erzwingen', '大模型無回應 · 強制跳過'),
    'extract.unresponsive.banner': ('大模型无响应，已保留快速结果。从后台划掉后重新打开 App，可一键补跑大模型', 'The model is not responding; quick results are kept. Swipe the app away and open it again to re-run the model in one tap', 'モデルが応答しません。速報結果は保持されています。アプリを終了して開き直すと、ワンタップでモデル処理をやり直せます', 'Das Modell reagiert nicht; die Schnellergebnisse bleiben erhalten. App beenden und neu öffnen, dann den Modellschritt mit einem Tipp nachholen', '大模型無回應，已保留快速結果。從背景滑掉後重新開啟 App，可一鍵補跑大模型'),
    'extract.deferred.title': ('%lld 份病历待补全大模型', '%lld records still need the model step', '%lld 件の記録でモデル処理が未完了', '%lld Akten warten auf den Modellschritt', '%lld 份病歷待補全大模型'),
    'extract.deferred.resume': ('补跑大模型', 'Run the model now', 'モデル処理をやり直す', 'Modellschritt nachholen', '補跑大模型'),
    'extract.deferred.resumeCount': ('补跑大模型（%lld 份待补全）', 'Run the model (%lld pending)', 'モデル処理をやり直す（未完了 %lld 件）', 'Modellschritt nachholen (%lld ausstehend)', '補跑大模型（%lld 份待補全）'),
    'extract.deferred.footer': ('快速结果已保存，在“待核对”里。补跑时请停留在本 App 前台。', 'Quick results are saved and waiting for review. Stay in the app while the model runs.', '速報結果は保存済みで「要確認」にあります。やり直し中はこのアプリを前面に表示したままにしてください。', 'Die Schnellergebnisse sind gespeichert und warten auf Prüfung. Während des Modellschritts in der App bleiben.', '快速結果已儲存，在「待核對」裡。補跑時請停留在本 App 前景。'),
    'extract.deferred.deviceTest': ('大模型已连续两次无响应，建议先到 设置 → 设备测试 跑一次再补跑', 'The model stopped responding twice in a row: run Settings → Device test first', 'モデルが2回続けて応答しませんでした。先に 設定 → デバイステスト を実行してください', 'Das Modell hat zweimal nacheinander nicht reagiert: zuerst Einstellungen → Gerätetest ausführen', '大模型已連續兩次無回應，建議先到 設定 → 裝置測試 跑一次再補跑'),
    'extract.toast.unresponsive': ('大模型无响应，已保留快速结果（待补全）', 'Model not responding: quick results kept (model step pending)', 'モデル応答なし：速報結果を保持（モデル処理は未完了）', 'Modell reagiert nicht: Schnellergebnisse behalten (Modellschritt ausstehend)', '大模型無回應，已保留快速結果（待補全）'),
    'extract.diag.stuck': ('未答的块停在', 'Unanswered parts stopped at', '未回答のブロックの停止位置', 'Unbeantwortete Teile stoppten bei', '未答的塊停在'),
    'extract.diag.deferred': ('大模型无响应 · 待补全', 'Model not responding · pending', 'モデル応答なし · 未完了', 'Modell reagiert nicht · ausstehend', '大模型無回應 · 待補全'),
    'extract.trace.reaper': ('等旧引擎释放 %@', 'old engine released after %@', '旧エンジン解放待ち %@', 'Warten auf Freigabe der alten Engine %@', '等舊引擎釋放 %@'),
    'extract.trace.modelThread': ('模型线程', 'model thread', 'モデルスレッド', 'Modell-Thread', '模型執行緒'),
}
