# Right PDF Pro（凱信 / ZEON）

Right PDF Pro 的 AI Assistant 是唯一一個**不能直接填 shim 網址**的客戶端 —— 它會驗證
Azure 端點的主機名。這個目錄裡的東西就是繞過那個驗證用的。

執行 Right PDF 的機器和跑 shim 的機器可以不同台；這裡的檔案全部放在 **Right PDF 那台**。

## 為什麼不能直接填

反組譯 `bin\Plug-Ins\AIAssistant.zxt`（32-bit PE，位址 `0x100aad20`，同樣邏輯在
binary 裡有四份，chat / embeddings 各一組）：

```asm
push 8
push "https://"                  ; 前綴比對
call 0x1006cec0
test al, al ; je -> Bad endpoint

mov  eax, [esi+0xb8]             ; endpoint 字串長度
sub  eax, 0x12                   ; 減 18 = len(".openai.azure.com/")
call substr                      ; 取最後 18 個字元
push 0x12
push ".openai.azure.com/"        ; 後綴比對
call 0x1006cec0
test al, al ; je -> Bad endpoint
```

規則只有兩條：必須以 `https://` 開頭、必須以 `.openai.azure.com/` 結尾（**含結尾斜線**）。
中間那段主機名它完全不管。

這個檢查在**送出請求時**也會跑，不只是存設定的時候，所以沒有「只改 UI」的繞法。

## 為什麼這招會通

同一個外掛用 libcurl + OpenSSL，但編進去的 `OPENSSLDIR` 是 `C:/Windows/libressl/ssl`
—— 那個目錄不存在，整包也沒有內建 CA bundle，這個 libcurl build 甚至沒有
`CURL_CA_BUNDLE` 支援。沒有任何 CA 來源卻連得上，代表它設了
`CURLOPT_SSL_VERIFYPEER=0`。

所以 mitmproxy 自簽的憑證會被直接接受，**不需要安裝任何憑證**。

（順帶一提：這也表示這個外掛在任何網路上都可能被中間人讀走 API key 和你送出去的
PDF 內容。內部使用沒差，但值得知道。）

## 運作方式

```
Right PDF  --HTTPS_PROXY-->  mitmproxy  ---->  Cloudflare tunnel  ---->  shim  ---->  LM Studio
   填假的 Azure 網址            改寫 Host                              （另一台機器）
```

`rightpdf_rewrite.py` 只改連線目標和 `Host` header —— 因為 Right PDF 和 shim 兩邊
講的都是 Azure 方言，路徑、標頭、body 原封不動轉過去。

## 設定

### 1. 在 shim 那台

照根目錄 README 跑起來，記下 `start.sh` 印出的 endpoint：

```
endpoint  https://your-tunnel-name.trycloudflare.com
api key   sk-local-...
```

### 2. 在 Right PDF 這台

```cmd
copy config.example.bat config.bat
notepad config.bat
```

把 `SHIM_TARGET` 換成上面那個網址（只要主機名也可以），確認 `RIGHTPDF_EXE` 路徑正確。

需要 Python 3.11+；mitmproxy 會在第一次執行時自動 `pip install --user`，不需要
系統管理員權限。

### 3. 一鍵啟動

```cmd
rightpdf-ai.bat
```

它會拉起兩個東西：一個最小化的 `rightpdf-proxy` 視窗（mitmproxy），以及 Right PDF
本身。`HTTPS_PROXY` 只設在這個 process tree 裡，Right PDF 從這裡繼承，不會影響機器上
其他程式。

- **結束轉送** = 關掉 `rightpdf-proxy` 視窗。
- **不小心關掉 Right PDF** = 再跑一次 `rightpdf-ai.bat` 就好，它偵測到 proxy 還在就
  直接重用，只重開 Right PDF。
- **不要從開始選單開 Right PDF** —— 那樣不會帶到 `HTTPS_PROXY`，AI 功能會連線失敗。

### 4. Right PDF 內的設定（只需做一次）

偏好設定 → Generative AI → **Microsoft Azure OpenAI**：

| 欄位 | 值 |
| --- | --- |
| 端點 / Endpoint | `https://rightpdf-shim.openai.azure.com/` ←**結尾斜線不能少** |
| 金鑰 / API key | shim 的 `API_KEYS` 其中一個 |
| 聊天部署名稱 | `DEPLOYMENT_MAP` 裡的鍵，或直接寫真實 model id |
| 內嵌部署名稱 | 你的 embedding model |
| Azure RBAC | **不要勾** —— 勾了會去打 `login.windows.net` |

按測試。mitmproxy 視窗應該會出現一行
`rightpdf: rightpdf-shim.openai.azure.com -> <你的 shim>`。

### 主機名不要亂取

前綴標籤雖然不影響驗證，但**要挑一個真的不存在的**。`proxy.openai.azure.com` 看起來
像是隨便編的，實際上是微軟真實的 Azure API Management 閘道（日本東部）。

差別在失敗時的行為：只要 Right PDF 不是從 `rightpdf-ai.bat` 開的（例如從開始選單開），
它就沒有 `HTTPS_PROXY`，會直接照 DNS 連出去 —— 網址若指向真實主機，你的 `api-key` 和
送出去的內容就到了第三方手上。用 NXDOMAIN 的名字則是直接解析失敗，**fail closed**。

換名字前先確認：

```cmd
nslookup <你要用的名字>.openai.azure.com
```

查不到才用。改名字不需要動任何設定檔，addon 是比對 `.openai.azure.com` 後綴，
前面填什麼都會被轉走。

## Right PDF 實際會送出的請求

`api-version` 是寫死的 `2024-02-15-preview`：

```
POST /openai/deployments/{ChatDeployment}/chat/completions?api-version=2024-02-15-preview
POST /openai/deployments/{DocDeployment}/embeddings?api-version=2024-02-15-preview
api-key: <金鑰>
```

聊天走 SSE 串流。shim 的四條 Azure 路由都涵蓋到了，不用額外設定。

## 疑難排解

**還是跳 `Bad endpoint setting.`** — 結尾的斜線掉了，或前面不是 `https://`。這個檢查
發生在 Right PDF 內部，跟 mitmproxy 沒關係。

**`Network error, please check your network settings.`** — mitmproxy 沒在跑，或
`PROXY_PORT` 和 config.bat 對不上。

**mitmproxy 有看到請求，但回 502** — mitmproxy 連不到 tunnel。如果對外要走公司 proxy，
在 config.bat 填 `UPSTREAM_PROXY`。

**回 404 而且不是 shim 回的** — tunnel 網址過期了。Cloudflare quick tunnel 每次重啟
就換網址，更新 config.bat 的 `SHIM_TARGET`。

**AI 功能整個沒反應** — 確認 `rightpdf-proxy` 視窗還開著，而且 Right PDF 是用
`rightpdf-ai.bat` 開的。從開始選單直接開不會帶 `HTTPS_PROXY`。

**上游是 reasoning model，摘要回來是空的** — reasoning tokens 把 `max_tokens` 吃光了。
根目錄 README 疑難排解那條有說明；Right PDF 沒有調整 `max_tokens` 的介面，要處理的話
在 shim 端補一個下限比較實際。

## 版本

逆向的對象是 Right PDF Pro 6.6（`AIAssistant.zxt` 建置日期 2025-04-21）。改版之後
`0x100aad20` 這個位址會變，但只要驗證邏輯還是比對同樣兩個字串，這裡的作法就依然有效
—— 這個 addon 不依賴任何寫死的位址。
