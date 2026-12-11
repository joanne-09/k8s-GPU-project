# 簡報（Slidev）

需要 Node.js 22.22 以上。

```bash
cd slides
npm install
npx playwright install chromium   # 只有匯出 PDF 才需要，第一次執行一次即可
```

| 指令 | 用途 |
|---|---|
| `npm run dev` | 開本機預覽（預設 http://localhost:3030），存檔後自動更新；按 `p` 進簡報者模式（看講者備註與計時） |
| `npm run export` | 匯出 `gpu-sharing-k8s.pdf`，當備份或上傳用 |
| `npm run build` | 產生可部署的靜態網站到 `dist/` |

## 編輯

- 所有投影片都在 `slides.md`，每頁用一行 `---` 分隔。
- 圖片放在 `public/`，在投影片中用 `![](/圖檔.png)` 引用；E 的圖表可直接輸出到這裡。
- 講者備註寫在每頁最後的 `<!-- -->` 中，只在簡報者模式顯示。
- 標 `TODO（成員）` 的頁面等該成員的結果補上。

## 版面與樣式

風格仿照 `2026-12-10-weekly.pdf`：白底、襯線標題下接細線、無彩色。樣式在 `style.css`，版面在 `layouts/`。

| 用途 | 寫法 |
|---|---|
| 一般頁 | `# 標題` 之後放表格、清單或下列區塊；右下自動加頁碼 |
| 章節頁 | frontmatter 寫 `layout: section`、`part: Part 1` |
| 列入目錄 | frontmatter 加 `toc: true`；目錄頁的 `<Toc />` 會自動列出標題與頁碼 |
| 灰色卡片 | `<div class="cards">` 內放多個 `<div class="card">`，卡片內用 `### 標題` 加一段文字 |
| 左右兩欄 | `<div class="cols">` 內放兩個 `<div>` |
| 表格下的灰色說明 | `<div class="note">` |
| 頁尾結論（上方細線） | `<div class="takeaway">` |
| 未完成內容（淡灰） | 在上述區塊加 `todo` class，例如 `<div class="note todo">` |

HTML 區塊內要寫 Markdown 時，開頭與結尾標籤和內容之間要空一行，例如：

```html
<div class="takeaway">

Time-slicing 下任一 Pod 都能吃光整張卡。

</div>
```

報告限時 10 分鐘，目前 17 頁（含 4 張章節頁）。
