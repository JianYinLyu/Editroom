# TheOne Mastering · P1 / P2 / P3 / P4

首個原生離線實作。使用 [Swift 處理鏈](../Editroom/Engine/Mastering/MasteringChain.swift) 和[總線校準](../Editroom/Engine/Mastering/OfflineMaster.swift)。[P2 整合與實測](Reports/P2.md)已接入時間軸及匯出，[P3 音訊工作室](Reports/P3.md)提供分軌及總線控制與等響度試聽。原有 EQ 係數和響度演算法已抽出供兩邊共用。

[P4 自動調音與音色預設庫](Reports/P4.md) · [本次量測報告](Reports/P1.md) · [逐檔數據](Reports/measurements.csv) · [後續規劃](../planning/MASTERING_ROADMAP.md)

## 程式契約

- 只接受 48 kHz 雙聲道交錯 Float32。呼叫端負責解碼與取樣率轉換。每個連續來源使用獨立 MasteringChain。初始化固定參數，process 接受任意完整幀數。flush 只可排出一次，跳轉或重用前 reset。
- 每軌與總線可分別運行處理鏈。OfflineMaster.render 切塊後補尾、裁去延遲。OfflineMaster.calibrate 僅用在最終總線，每次從原始浮點混音重算，最多三輪。關閉目標響度但仍需限幅時使用 limit。完全旁路不經限幅。
- P1 離線參考工具會把整段 PCM 載入記憶體。尚未保證即時執行、執行緒安全、參數平滑或長檔記憶體上限。不可在音訊回呼內直接調用整檔工具。
- 非法設定、不完整幀與非有限樣本直接報錯。靜音與量測窗不足時不推算增益，目標無法達成時回報失敗。原始檔不被改寫。

## 參數與移植對照

AudioBox v0.4.5 的 Standard 與 Super 都產出比對檔。單一原生鏈以 Super 的動態與刺耳抑制參數為起點。保留兩者不同的歷史輸出供調音。未承諾達到瀏覽器逐樣本一致性。

| AudioBox → Swift | 範圍、預設 | 原生運算 |
|---|---|---|
| bass → bass | ±12 dB，0 | 180 Hz 低架 |
| warmth → warmth | ±6 dB，0 | 320 Hz、Q 0.85，正值另加非線性混合，最高 28%。使用兩倍內插與三點降採樣，濾波器與瀏覽器不同 |
| clarity → clarity | ±12 dB，0 | 7.5 kHz 高架 |
| width → width | 0–200%，100 | Mid 保留，Side 100 Hz 高通後乘上百分比。100 完全旁路 |
| loudness → density | −6 到 +12 dB，0 | 非正值只做輸入衰減。正值 d 採 0.14d 前級、0.72d 補償、0.05 + 0.01d 並聯比例，串聯兩個立體聲連動軟膝壓縮器 |
| harshness → harshness | 0–100%，0 | 3.2、6.5、10.5 kHz 輕削；3.4 kHz 殘差分頻，只動態衰減高頻 Mid |
| targetIntegratedLufs → target | 由預設或呼叫端傳入 | K 加權、400 ms 視窗、100 ms 步進、雙閘門。前視限幅與真峰值估算沿用 TheOne |
| 新增 midDB、midHz | ±12 dB，0；20–20,000 Hz，1,000 | Q 1 的中頻鐘形濾波器 |
| 新增 multiband | 預設關閉 | 密度正值時可用 180 Hz 分頻，兩組獨立包絡，差分重組，分頻點為待調參數 |

## 重現入口

在專案根目錄執行。基本測試只需要 macOS 與 Swift 編譯器。完整比較另需 Xcode、Python 3、FFmpeg、ffprobe、Node、AudioBox 本機原始碼與該專案安裝的 Playwright Chromium。所有產出在被 Git 忽略的 build/p1，重跑會更新同名測試素材，每批原版匯出使用獨立資料夾。

| 工作 | 命令 |
|---|---|
| 純 Swift 合成測試 | `bash Mastering/Tools/test.sh` |
| 舊引擎測試 | 在 AudioBox 專案執行 `npm run test:graph` |
| 重建兩套瀏覽器參考檔案及參數清單 | `node Mastering/Tools/reference.mjs /path/to/PipoToy-AudioBox` |
| 原版五次匯出 | `bash Mastering/Tools/baseline.sh original` |
| 共用程式抽取後五次匯出 | `bash Mastering/Tools/baseline.sh refactor` |
| 逐檔複測與比對 | `python3 Mastering/Tools/compare.py <原版輸出目錄> --refactor <抽取後輸出目錄>` |

比較工具依賴剛產生的 source.wav、presets.json、兩套瀏覽器參考與原版五份 WAV。基準驅動程式從 Git 取出指定版本到獨立目錄，啟動測試版 TheOne，需要可登入的 macOS 圖形工作階段。測試失敗會回傳非零狀態。量測 CSV 使用解碼後的 f32le 雜湊，避免容器中繼資料干擾。
