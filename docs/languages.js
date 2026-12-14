const translations = {
  "zh-Hant": {
    heading: "Mac 影音剪輯器",
    preview: "預覽版 1",
    lead: "在同一條時間軸上剪片、混音、調色，匯出成片。",
    download: "下載 Mac 版",
    guide: "使用說明",
    requirements: "Apple 晶片 · macOS 14 以上",
    signing: "未經 Apple 公證",
    image: "剪輯介面中的影片預覽、調色色輪與多軌時間軸",
    language: "選擇語言",
    install: "安裝預覽版",
    instructions: "開啟 DMG，將 TheOne 拖進「應用程式」。此版本採本機簽署，未經 Apple 公證，首次開啟時 macOS 可能會攔截。",
    notes: "查看版本說明 ↗",
    projects: "開啟舊專案",
    compatibility: "TheOne 可開啟 Editroom 的 .room 和 Cut and Play 的 .cutplay 專案。TheOne 與 Editroom 可並存，設定各自獨立。新版需手動下載。",
    releases: "所有版本 ↗",
    checksum: "下載校驗檔 ↓",
  },
  "zh-Hans": {
    heading: "Mac 音视频剪辑器",
    preview: "预览版 1",
    lead: "在同一条时间线上剪辑视频、混音、调色，导出成片。",
    download: "下载 Mac 版",
    guide: "使用说明",
    requirements: "Apple 芯片 · macOS 14 及以上",
    signing: "未经 Apple 公证",
    image: "剪辑界面中的视频预览、调色色轮和多轨时间线",
    language: "选择语言",
    install: "安装预览版",
    instructions: "打开 DMG，将 TheOne 拖入“应用程序”文件夹。此版本采用本地签名，未经 Apple 公证，首次打开时 macOS 可能会阻止运行。",
    notes: "查看版本说明 ↗",
    projects: "打开旧项目",
    compatibility: "TheOne 可打开 Editroom 的 .room 和 Cut and Play 的 .cutplay 项目。TheOne 与 Editroom 可同时安装，设置相互独立。新版本需手动下载。",
    releases: "所有版本 ↗",
    checksum: "下载校验文件 ↓",
  },
  ja: {
    heading: "Mac 向け動画・音声エディター",
    preview: "プレビュー版 1",
    lead: "動画のカット、音声のミックス、色調整から書き出しまで、ひとつのタイムラインで。",
    download: "Mac 版をダウンロード",
    guide: "使い方",
    requirements: "Apple シリコン · macOS 14 以降",
    signing: "Apple の公証なし",
    image: "動画プレビュー、カラーホイール、マルチトラックタイムラインが並ぶ編集画面",
    language: "言語を選択",
    install: "プレビュー版のインストール",
    instructions: "DMG を開き、TheOne を「アプリケーション」にドラッグします。このビルドはローカル署名のみで Apple の公証を受けていないため、初回起動時に macOS が実行をブロックする場合があります。",
    notes: "リリースノート ↗",
    projects: "既存のプロジェクトを開く",
    compatibility: "Editroom の .room と Cut and Play の .cutplay を開けます。TheOne と Editroom は同じ Mac にインストールでき、設定は別々に保存されます。更新は手動です。",
    releases: "すべてのリリース ↗",
    checksum: "チェックサムをダウンロード ↓",
  },
  vi: {
    heading: "Trình chỉnh sửa video và âm thanh cho Mac",
    preview: "Bản xem trước 1",
    lead: "Cắt dựng video, trộn âm thanh, chỉnh màu và xuất phim trên cùng một dòng thời gian.",
    download: "Tải cho Mac",
    guide: "Hướng dẫn",
    requirements: "Chip Apple · macOS 14 trở lên",
    signing: "Chưa được Apple công chứng",
    image: "Giao diện chỉnh sửa với khung xem trước, bánh xe màu và dòng thời gian nhiều rãnh",
    language: "Chọn ngôn ngữ",
    install: "Cài đặt bản xem trước",
    instructions: "Mở tệp DMG rồi kéo TheOne vào thư mục Ứng dụng. Bản này được ký cục bộ và chưa được Apple công chứng nên macOS có thể chặn ứng dụng khi mở lần đầu.",
    notes: "Ghi chú phát hành ↗",
    projects: "Mở dự án cũ",
    compatibility: "TheOne mở được dự án .room của Editroom và .cutplay của Cut and Play. Bạn có thể cài TheOne và Editroom trên cùng một máy Mac với các cài đặt riêng. Bạn cần tải bản cập nhật theo cách thủ công.",
    releases: "Tất cả phiên bản ↗",
    checksum: "Tải tệp kiểm tra SHA-256 ↓",
  },
};

const picker = document.querySelector("select");
const fields = document.querySelectorAll("[data-text]");
const screenshot = document.querySelector(".editor img");
// Keep the English page usable without JavaScript.
translations.en = { language: picker.getAttribute("aria-label"), image: screenshot.alt };
for (const field of fields) translations.en[field.dataset.text] = field.textContent;

function supportedLanguage(tag) {
  if (!tag) return;
  if (Object.hasOwn(translations, tag)) return tag;
  const base = tag.split("-")[0].toLowerCase();
  if (base === "zh") {
    if (/-hant\b/i.test(tag)) return "zh-Hant";
    if (/-hans\b/i.test(tag)) return "zh-Hans";
    return /-(tw|hk|mo)\b/i.test(tag) ? "zh-Hant" : "zh-Hans";
  }
  if (Object.hasOwn(translations, base)) return base;
}

function displayLanguage(lang) {
  const copy = translations[lang];
  document.documentElement.lang = lang;
  document.title = "TheOne — " + copy.heading;
  document.querySelector('meta[name="description"]').content = copy.lead;
  for (const field of fields) field.textContent = copy[field.dataset.text];
  screenshot.alt = copy.image;
  picker.setAttribute("aria-label", copy.language);
  picker.value = lang;
  const suffix = lang === "en" ? "" : "." + lang;
  document.querySelector("#readme").href =
    "https://github.com/JianYinLyu/Editroom/blob/main/README" + suffix + ".md";
}

const url = new URL(location.href);
let preferred;
try { preferred = localStorage.getItem("theone.language"); } catch {}
displayLanguage(supportedLanguage(url.searchParams.get("lang")) || supportedLanguage(preferred)
  || navigator.languages.map(supportedLanguage).find(Boolean) || "en");
picker.parentElement.hidden = false;
picker.addEventListener("change", () => {
  displayLanguage(picker.value);
  try { localStorage.setItem("theone.language", picker.value); } catch {}
  const current = new URL(location.href);
  current.searchParams.set("lang", picker.value);
  history.replaceState(null, "", current);
});
