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
| `payload.zip` | 自動更新使用的主程式、OCR 模型與必要執行檔 |
| `self-hosted-server.zip` | 更新清單仍引用的既有伺服器套件，一般電腦端不需下載 |

查閱程式碼可直接使用以上連結。手動執行原始碼時，需另取同版 `payload.zip` 內的執行檔、DLL 與模型。請保留原有目錄結構。
