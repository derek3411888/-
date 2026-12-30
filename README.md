# 鳴潮自動鋤地

[下載 Windows 啟動器](https://github.com/derek3411888/-/raw/main/%E5%85%A8%E8%87%AA%E5%8B%95%E9%8B%A4%E5%9C%B0.exe)　·　[打開遠端控制台](https://derek3411888.github.io/-/)　·　[查看版本與 SHA-256](update_manifest.example.json)

## 開始使用

1. 將 `全自動鋤地.exe` 放在獨立資料夾，執行後依畫面指定鳴潮與 LRMCAI 的入口。
2. 使用官方啟動器或 Steam 捷徑。若啟用多服排程，腳本會先確認登入頁和目標區服。
3. 控制台的「開始」可恢復暫停的腳本。「停止」會結束腳本、遊戲及 LRMCAI，之後需從電腦重新啟動。

控制台目前未要求登入。請留意知道網址的人也可能查看狀態和操作已連線的裝置。路徑和郵件設定保留在電腦端。

## 檔案用途

| 位置 | 用途 |
| --- | --- |
| [主程式](payload/全自動.ahk) | 遊戲啟動、登入、驗服與任務監測 |
| [LRMCAI 管理腳本](payload/開啟LRMC.ahk) | 啟動及操作 LRMCAI |
| [啟動器原始碼](打包啟動器.ahk) 與 `Launcher*.ahk` | 版本檢查、更新及程序交接 |
| [原生工具](native-helper/) | 遊戲安裝偵測、版本維護與執行工具的 C# 原始碼 |
| [網頁](remote-control-web/) | GitHub Pages 控制台 |
| `payload.zip` | 主程式、文字偵測器、辨識字表與必要執行檔 |

## 第一次啟動的文字辨識模型

首次啟動需要連網，程式會從 [RapidAI 的 ModelScope 模型庫](https://www.modelscope.cn/models/RapidAI/RapidOCR) 下載約 77 MB 的 PP-OCRv6 Medium。模型通過 SHA-256 驗證後放在安裝目錄的 `tools\ocr`，更新時可重複使用。若下載失敗，請確認網路與目錄寫入權限，再重新啟動。

字典含 18,708 個項目，與模型輸出順序相符。請勿手動新增或重排文字。原始碼使用者需從同版 `payload.zip` 取得執行檔、DLL、偵測與方向模型、字表及授權文件，並保留原目錄結構。
