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

## 憑證：一定要裝

外掛透過 `bin\libcurl.dll` 連線，而那個 libcurl 的匯入表裡只有 `CRYPT32.dll` 和
`bcrypt.dll`，沒有 `libcrypto-3.dll` / `libssl-3.dll` —— 也就是 **TLS 走 schannel
（Windows 內建），信任根來自 Windows 憑證存放區**。憑證驗證是開著的。

（`bin` 底下確實有 OpenSSL，`libcrypto-3.dll` 裡也有 `OPENSSLDIR:
"C:/Windows/libressl/ssl"` 這種看起來像壞掉的路徑，但那是 Right PDF 其他功能用的，
跟 curl 的信任來源無關。別被它誤導。）

所以 mitmproxy 的自簽 CA 必須加進存放區，否則 handshake 會被拒：

```
Client TLS handshake failed. The client does not trust the proxy's certificate
for <你的假網址> (tlsv1 alert unknown ca)
```

使用者層級即可，**不需要系統管理員權限**：

```cmd
certutil -user -addstore Root "%USERPROFILE%\.mitmproxy\mitmproxy-ca-cert.cer"
```

憑證檔在 mitmproxy 第一次執行時自動產生。移除：

```cmd
certutil -user -delstore Root mitmproxy
```

**代價**：裝上去之後，任何以你身分執行的程式都會信任這張 CA 簽發的憑證，而它的私鑰
就放在 `%USERPROFILE%\.mitmproxy\mitmproxy-ca.pem`，沒有額外保護。讀得到那個檔案的
人就能對你這個帳號的 TLS 做中間人。不用了就記得移除。

驗證裝好了沒（`curl` 在 Windows 上同樣走 schannel，所以是很好的代理測試）：

```cmd
curl --ssl-no-revoke -x http://127.0.0.1:8080 https://rightpdf-shim.openai.azure.com/health
```

**不加** `-k` 而且有回應，就代表信任鏈成立了。

## 運作方式

addon 支援兩種上游，用 `UPSTREAM_DIALECT` 切換。

**`openai`（預設）—— 直接連 OpenAI 相容的服務**，不需要 shim，也不需要第二台機器：

```
Right PDF  --HTTPS_PROXY-->  mitmproxy  ---->  你的 LLM 服務
   填假的 Azure 網址          改寫目標 + 翻譯協定      /v1/chat/completions
```

翻譯的內容：

| Right PDF 送出 | 轉成 |
| --- | --- |
| `/openai/deployments/<名稱>/chat/completions` | `<UPSTREAM_URL>/chat/completions` |
| `?api-version=2024-02-15-preview` | 丟掉 |
| `api-key: <金鑰>` | `Authorization: Bearer <金鑰>` |
| 路徑裡的部署名稱 | body 裡的 `model` |

**`azure` —— 上游已經會講 Azure**（例如本 repo 的 shim 經由 tunnel）。這時只改連線
目標和 `Host`，路徑、標頭、body 原封不動。

## 設定

### 1. 填 config.bat

```cmd
copy config.example.bat config.bat
notepad config.bat
```

| 變數 | 說明 |
| --- | --- |
| `UPSTREAM_URL` | 你的服務網址，含路徑前綴，例如 `https://llm.example.com/v1` |
| `UPSTREAM_DIALECT` | `openai` 或 `azure` |
| `UPSTREAM_API_KEY` | **留空**就沿用你在 Right PDF 裡填的金鑰（存在登錄檔、加密過）。只有在你寧願金鑰放檔案時才填 |
| `MODEL_MAP` | 選填。`{"gpt-4o":"真實模型id"}`。留空的話你在 Right PDF 填什麼就送什麼 |
| `RIGHTPDF_EXE` | Right PDF 執行檔路徑 |
| `UPSTREAM_PROXY` | 留空。**地端主機絕對不要**走公司 proxy |

需要 Python 3.11+；mitmproxy 會在第一次執行時自動 `pip install --user`，不需要
系統管理員權限。

### 2. 確認上游認得你的金鑰

```cmd
curl --ssl-no-revoke -H "Authorization: Bearer <你的金鑰>" https://llm.example.com/v1/models
```

列得出模型就對了。那串 model id 就是下面「部署名稱」要填的東西。

### 3. 裝 CA 憑證

先跑一次 `rightpdf-ai.bat` 讓 mitmproxy 產生憑證，然後：

```cmd
certutil -user -addstore Root "%USERPROFILE%\.mitmproxy\mitmproxy-ca-cert.cer"
```

細節和代價見上面「憑證：一定要裝」。**跳過這步的話後面一定會失敗**，而且 Right PDF
只會說「網路錯誤或錯誤的端點設定」，看不出真正原因。

### 4. 一鍵啟動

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

### 5. Right PDF 內的設定（只需做一次）

偏好設定 → Generative AI → **Microsoft Azure OpenAI**：

| 欄位 | 值 |
| --- | --- |
| 端點 / Endpoint | `https://rightpdf-shim.openai.azure.com/` ←假的，**結尾斜線不能少** |
| 金鑰 / API key | 你上游的金鑰（`UPSTREAM_API_KEY` 留空時 addon 會原樣轉成 Bearer） |
| 聊天部署名稱 | 真實的 chat model id，或 `MODEL_MAP` 裡的鍵 |
| 內嵌部署名稱 | 真實的 embedding model id |
| 模型 / Model | Azure 模式下被忽略，部署名稱優先，隨便填 |
| Azure RBAC | **不要勾** —— 勾了會去打 `login.windows.net` |

端點那欄跟你的上游位址完全無關，它只是用來騙過 Right PDF 的主機名檢查。真正的位址
在 `config.bat` 的 `UPSTREAM_URL`。

按測試。mitmproxy 視窗應該會出現一行
`rightpdf: rightpdf-shim.openai.azure.com -> <你的主機>  POST /v1/chat/completions`。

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

## 金鑰檔 secrets.env

一行一把，`名稱=金鑰`（等號兩邊不要空白、不要加引號），`#` 開頭是註解：

```
MM_API_KEY=sk-...
MAIAGENT_API_KEY=...
```

`config.bat` 用 `UPSTREAM_API_KEY_NAME` 指定要用哪一把。沒設名稱時，整個檔案第一行就是金鑰
（舊格式仍然可用）。

## 聊天與內嵌分送不同主機

聊天用的閘道如果沒有內嵌模型，可以讓內嵌另外走一台：

```
set "UPSTREAM_URL=https://buddy-api.twse.com.tw/api/v1"
set "UPSTREAM_API_KEY_NAME=MAIAGENT_API_KEY"
set "EMBED_UPSTREAM_URL=https://mm-api.twse.com.tw/v1"
set "EMBED_UPSTREAM_API_KEY_NAME=MM_API_KEY"
set "MODEL_MAP={"gpt-4o":"google/gemma-4-31B-it","text-embedding-ada-002":"harrier-oss-v1-270m:1"}"
```

路徑結尾是 `/embeddings` 的請求送 `EMBED_UPSTREAM_URL`，其他都送 `UPSTREAM_URL`。兩邊的金鑰都從
`secrets.env` 依名稱讀取；`EMBED_UPSTREAM_URL` 留空就全部送 `UPSTREAM_URL`。

## 打包給同仁（免安裝）

同仁的電腦**不需要 Python、不需要 pip**。把官方的 Windows 獨立執行檔放進
`mitmproxy\` 子資料夾，`proxy.bat` 會優先用它（它內建自己的 Python）：

```
文電通-ai助理\
  rightpdf-ai.bat        ← 同仁只要雙擊這個
  proxy.bat
  rightpdf_rewrite.py
  config.bat
  secrets.env            ← 金鑰，每行一把 NAME=value
  mitmproxy\mitmdump.exe ← 官方獨立執行檔，約 26 MB
```

`mitmdump.exe` 取自 `https://downloads.mitmproxy.org/<版本>/mitmproxy-<版本>-windows-x86_64.zip`
（zip 裡三支 exe，只需要 `mitmdump.exe`）。太大不進版控，已列在 `.gitignore`。

找不到內建執行檔時才會退回系統 Python，再不行就叫你裝 Python 3.11+。

同仁第一次雙擊時會發生的事：

1. proxy 啟動，mitmproxy 在 `%USERPROFILE%\.mitmproxy\` 產生 CA
2. 啟動器說明用途後問一次 `[Y/N]` 要不要把 CA 加進**他自己的**憑證存放區
   （使用者層級，不需要系統管理員）
3. 開 Right PDF，並在視窗印出介面要填的值，停留 30 秒

CA 的詢問刻意放在 proxy 起來**之後**：憑證要 mitmproxy 跑過一次才存在，先問就會叫人
去裝一個還不存在的檔案。

**分享前注意**：`secrets.env` 跟著資料夾走就等於把金鑰一起給出去。如果那把金鑰是你
個人的，複製給別人前先換成對方自己的，或拿掉讓他在 Right PDF 介面裡填。

## Right PDF 實際會送出的請求

`api-version` 是寫死的 `2024-02-15-preview`：

```
POST /openai/deployments/{ChatDeployment}/chat/completions?api-version=2024-02-15-preview
POST /openai/deployments/{DocDeployment}/embeddings?api-version=2024-02-15-preview
api-key: <金鑰>
```

實測 Right PDF **不用串流** —— 所有回應都是單一完整的 `application/json`，`stream`
從來沒被設成 true。

這件事有個後果：模型生成期間連線上完全沒有資料流動。中間若隔著會算閒置時間的設備
（公司 proxy 常見 60 秒），超時就會被掐斷，而 Right PDF 只會說「網路錯誤」。地端主機
走內網直連通常不會遇到；若上游在外網，本 repo 的 shim 有做保活可以墊在中間
（`UPSTREAM_DIALECT=azure`）。

## 疑難排解

**還是跳 `Bad endpoint setting.`** — 結尾的斜線掉了，或前面不是 `https://`。這個檢查
發生在 Right PDF 內部，跟 mitmproxy 沒關係。

**`網路錯誤或錯誤的端點設定。`（Network error or bad endpoint setting）** — 端點格式是
過的，掛在連線階段。最常見是 CA 憑證沒裝：去看 mitmproxy 視窗，如果有
`Client TLS handshake failed ... (tlsv1 alert unknown ca)`，就是它。其次是 mitmproxy
沒在跑，或 `PROXY_PORT` 和 config.bat 對不上。

注意這跟 `Bad endpoint setting.` 是**不同**的訊息 —— 後者才是主機名格式不合。

**mitmproxy 有看到請求，但回 502** — mitmproxy 連不到上游。檢查 `UPSTREAM_URL`。
對外的服務若要走公司 proxy 才出得去，在 config.bat 填 `UPSTREAM_PROXY`；**地端主機
反而不能填**，填了會被繞去外網找不到。

**回 401 `Invalid API Key`** — 金鑰錯。這個錯訊代表標頭形狀是對的，上游收到了
`Authorization: Bearer`，只是值不被接受。

**回 401 `Not authenticated`** — 完全沒帶金鑰。`UPSTREAM_API_KEY` 留空時 addon 會沿用
Right PDF 送來的 `api-key`，所以 Right PDF 的金鑰欄位不能是空的。

**回 404 而且是上游回的** — `UPSTREAM_URL` 的路徑前綴不對（少了 `/v1` 之類），或
模型名稱不存在。

**AI 功能整個沒反應** — 確認 `rightpdf-proxy` 視窗還開著，而且 Right PDF 是用
`rightpdf-ai.bat` 開的。從開始選單直接開不會帶 `HTTPS_PROXY`。

**上游是 reasoning model，摘要回來是空的** — reasoning tokens 把 `max_tokens` 吃光了。
根目錄 README 疑難排解那條有說明；Right PDF 沒有調整 `max_tokens` 的介面，要處理的話
在 shim 端補一個下限比較實際。

## 版本

逆向的對象是 Right PDF Pro 6.6（`AIAssistant.zxt` 建置日期 2025-04-21）。改版之後
`0x100aad20` 這個位址會變，但只要驗證邏輯還是比對同樣兩個字串，這裡的作法就依然有效
—— 這個 addon 不依賴任何寫死的位址。
