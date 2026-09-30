# TEM gate 水平寬度／垂直距離量測

在此資料夾開啟終端機，執行：

```powershell
python tem_gate_measure.py
```

需要 Python 3.10 或更新版本，以及 OpenCV、NumPy、Pillow、Tkinter。目前工作環境已具備這些套件。其他電腦可使用 `python -m pip install opencv-python numpy Pillow`，並確保 Python 安裝包含 Tcl/Tk。

## MATLAB 版本

新增 `tem_gate_measure_matlab.m`，需要 **MATLAB R2025b 或更新版本**及 **Image Processing Toolbox**。使用 MATLAB 原生介面與影像函式，不需要安裝 Python、Computer Vision Toolbox 或 Statistics and Machine Learning Toolbox。

在 MATLAB 將目前資料夾切換到本專案後，於命令視窗執行：

```matlab
tem_gate_measure_matlab
```

也可以直接載入原圖並保留 app 物件：

```matlab
app = tem_gate_measure_matlab("TEM.jpg");
```

MATLAB 版的水平／垂直量測流程與下方說明一致：框選、檢查自動候選、拖曳或手動修正、Enter 確認、Esc 取消整筆。滾輪縮放，右鍵或中鍵拖曳平移。「重框橢圓」及「重框凹槽」可重新辨識指定位置。清單支援刪除，nm/pixel 共用，未完成的量測不能確認或切換模式。

MATLAB 版同樣以 **原圖左上角 `(0,0)`** 儲存及顯示座標；ROI 為 `[left top rightExclusive bottomExclusive]`，不是 MATLAB 常見的 `[x y width height]`。只有實際讀取陣列時轉成 MATLAB 的 1 起算索引，因此與 Python CSV 可直接比較，距離不加一個像素。

CSV 欄位順序、UTF-8 BOM、兩種量測的空白欄位、nm 換算與流水號檔名均沿用 Python 格式。PNG 透過 [`exportgraphics`](https://www.mathworks.com/help/matlab/ref/exportgraphics.html) 指定原圖像素寬高並檢查尺寸。兩個版本使用相同輸出檔名規則，遇到既有 CSV 或 PNG 會使用下一個流水號；只輸出已確認項目。關閉後不保留可繼續編輯的工作階段。

MATLAB 的 CLAHE 使用 `adapthisteq`（4 × 4 區塊、正規化 `ClipLimit=0.01`），與 OpenCV 的 CLAHE 實作不完全相同。辨識候選可能相差數個 pixel，模糊區域也可能需要手動補點，請以畫面上的 A／B 線確認量測位置。本機以以下固定框選測試 `TEM.jpg`，MATLAB 得到 A=`120`、B=`123`、距離 `3 pixel`；Python 得到 A=`119`、B=`123`、距離 `4 pixel`，差異來自橢圓底緣候選的一個像素。這些都是待人工檢查的辨識值，不代表已校正的物理真值。

可獨立呼叫的計算介面：

```matlab
image = tem_gate_measure_matlab.readImage("TEM.jpg");
ring = tem_gate_measure_matlab.detectRing(image, [202 92 259 128], true);
groove = tem_gate_measure_matlab.detectGroove(image, [263 102 292 138]);
if ~isempty(ring) && ~isempty(groove)
    referenceY = max(ring.contour(:,2));
    distancePixel = abs(groove.y-referenceY)
end
```

`detectRing`／`detectGroove` 找不到可靠候選時回傳 `[]`。`app.Measurements` 可讀取已確認資料；`app.exportConfirmed(folder)` 匯出清單。`delete(app)` 用於程式控制關閉；視窗右上角關閉按鈕則會詢問是否放棄尚未匯出的變更。

MATLAB 驗證命令：

```matlab
results = runtests('test_tem_gate_measure_matlab.m');
assertSuccess(results);
```

測試涵蓋合成特徵、U 形線干擾、低對比／截斷／雙重明暗變化、TEM 原圖、零起算座標、比例、TIFF／索引色／EXIF、視窗流程、手動修正、縮放平移、混合匯出及重名保護。測試視窗以 `Visible='off'` 建立；仍需要 MATLAB 的圖形與 UI 執行環境。靜態檢查可另外執行 `checkcode('tem_gate_measure_matlab.m','-id')`，其結果不等同功能測試。

本機 MATLAB R2025b 已實跑 **17 項 MATLAB 測試，全部通過**；兩個 MATLAB 檔案的 Code Analyzer 檢查無警告，原有 **22 項 Python 測試也全部通過**。

本次在受限執行環境中，MATLAB 會於程式載入前回報 `System Error: File system inconsistency`；改用一般系統環境後可正常啟動並完成上述測試。若遇到同一訊息，請先確認一般 MATLAB 命令視窗／批次啟動可用。

## 水平寬度

1. 按「開啟圖片」，選擇 JPG、PNG 或單頁 TIFF。
2. 模式選「水平寬度」（預設）。左鍵拖曳框選**單一橢圓**，橢圓置中，四周保留少量背景，避免相鄰結構。
3. 檢查綠色外輪廓及黃色左右尺寸線。可拖曳左右線修正，或按「手動指定兩邊」後在框內點選兩側邊界。
4. 按「確認量測」（Enter），將結果加入右側清單，再框選下一個。Esc 取消待確認內容；清單選取後可刪除重測。
5. 選填 nm/pixel，比例會套用到當前圖片的全部量測；留白只輸出 pixel。開啟其他圖片會重設比例。
6. 按「匯出」選擇資料夾，產生 CSV 與原始解析度標註 PNG。待確認項目不會輸出。

滾輪以滑鼠所在位置縮放；右鍵或中鍵拖曳平移；「符合視窗」重設視野。

## 橢圓底緣至黑色凹槽底端的垂直距離

1. 模式選「垂直距離」。先框選**由上往下第三個完整橢圓**，四周留白。程式找出黑色外圈最下緣，作為 **A**。
2. 再框選相鄰的**黑色凹槽底端**，黑槽置中，框的上緣切過黑色槽體，下緣包含由黑轉灰之後的背景。程式定位由暗轉亮的底部邊界，作為 **B**。框選應避開更下方的 U 形黑色界面。
3. 檢查綠色辨識輪廓、A／B 黃色水平線與垂直尺寸箭頭。兩處都完成後，可在**各自框內**上下拖曳水平線修正。距離很小時先放大，兩條線會比較容易操作。
4. 辨識失敗會要求在對應框內點一下指定高度，也可按「重框橢圓」或「重框凹槽」重新辨識。已有自動候選時，可按「手動橢圓底緣」／「手動凹槽底端」改為點選高度。
5. 兩處都定位完成後按「確認量測」（Enter），結果加入共用清單。Esc 取消**整筆**垂直量測。重框或手動指定尚未完成時不能確認；待確認時也不能切換模式。
6. 可混合量測水平寬度與垂直距離，再一起匯出。nm/pixel 套用到兩種類型；留白時只顯示 pixel。

**B 是柱子之間黑色區域結束的位置，不是下方 U 形黑線的中心。** 第三個橢圓及要搭配的左／右凹槽由使用者框選指定，不會自動替整張圖編號或配對。

原圖 `TEM.jpg` 的左起第 3 柱可用橢圓框 `(202, 92, 259, 128)`、其右側黑槽框 `(263, 102, 292, 138)` 作為參考。現在的自動候選約為 A=`119`、B=`123`、距離 `4 pixel`。這是指定框內的辨識結果，並非人工標定的真值；小幅改動框選／取樣位置可能影響數個 pixel。最右側模糊橢圓尤其需要放大檢查。

## 量測與輸出定義

- 水平寬度為深色環**外緣的水平座標差** `right_x - left_x`，不是斜向長度或擬合橢圓長軸，不加一個像素。
- 垂直距離為 `abs(groove_y - reference_y)`，不受兩個框的水平間隔、顯示縮放或平移影響。可為零；修正時不強制交換 A／B 身分。
- 水平辨識維持輕度去噪、CLAHE、反向 Otsu 閾值與閉運算，選取包圍框選中心、未碰邊的最大外輪廓。垂直模式的橢圓另有「CLAHE 不做閉運算」與「原灰階 Otsu 不做閉運算」兩個備援，取成功輪廓的最大 y。
- 黑槽辨識先選出連到框上緣、位於中央的暗色連通區，再從其中央帶灰階剖面找由暗轉亮的主要梯度峰；搜尋止於第一次離開槽體附近，避免下方 U 形線的邊界干擾。對比不足、槽體碰到框底、兩段相近強度的明暗變化等情形會要求手動定位或重框。這是局部影像辨識，所有候選都需人工確認。
- CSV 座標以讀取後原圖左上角為原點，x 向右、y 向下，單位 pixel；框選右端及下端是排除邊界。`line_y` 是水平標註線位置。人工修正支援小數像素，但不表示已取得對應的物理精度。
- `source`：`auto` 自動候選經人工確認、`manual_corrected` 自動候選經人工修正（垂直資料也包括一處自動、一處手動）、`manual` 全部手動指定。垂直資料另保存 `reference_source` 與 `groove_source`。
- CSV 保留數值精度；介面和標註圖顯示小數點後兩位。CSV 使用 UTF-8 BOM，方便 Excel 開啟中文檔名。
- CSV 原有 13 欄的名稱與順序不變。水平資料維持原本數值；垂直資料的舊 ROI、左右邊界、`line_y`、`width_pixel`、`width_nm` 留白。新增欄位如下：

  | 欄位 | 定義 |
  | --- | --- |
  | `measurement_type` | `horizontal_width` 或 `vertical_distance` |
  | `reference_y`, `groove_y` | 垂直量測 A／B 的原圖高度；水平資料留白 |
  | `reference_roi_*`, `groove_roi_*` | 兩個框各自的 `left`、`top`、`right_exclusive`、`bottom_exclusive`；水平資料留白 |
  | `distance_pixel`, `distance_nm` | 兩種類型共用的尺寸值；未填比例時 nm 留白 |
  | `reference_source`, `groove_source` | A／B 各自的來源；水平資料留白 |

- PNG 以原始影像尺寸輸出；標籤的 `H` 表示水平寬度、`V` 表示垂直距離。垂直量測顯示兩條水平基準線及垂直雙箭頭。
- 檔名為 `原檔名_measurements.csv` 與 `原檔名_annotated.png`；重名加 `_1`、`_2` 等流水號。原圖不會被修改。
- 圖片 EXIF 方向會先正規化。高位元深度灰階 TIFF 會轉為 8-bit 對比影像供辨識和標註，空間解析度不變；不支援多頁 TIFF。

`TEM.jpg` 沒有可見比例尺，因此不會自動推估 nm。模糊、不完整或對比不足的邊界需要人工判斷；未有人工標定參考值前，不宣稱 TEM 實際量測準確度。關閉後不保留可繼續編輯的工作階段，請先匯出結果。

## 驗證

```powershell
python -m unittest -v test_tem_gate_measure.py
```

包含原有 8 項測試與新增的垂直量測測試：已知底緣與槽底的合成圖（含雜訊）、下方 U 形線干擾、低對比／截斷／雙重明暗變化、TEM 原圖備援辨識、分步操作與模式保護、手動補點／拖曳／重框、零距離與反向高度、縮放平移、待確認排除及混合 CSV／PNG 匯出。視窗測試需要可用的桌面 Tk 環境。
