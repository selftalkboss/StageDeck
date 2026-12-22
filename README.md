# StageDeck — 多屏前台可视化调度台（macOS 原生开源版）

> **「总裁的办公桌 · 手搓工具系列 #01」**  
> 嫌 macOS 多屏开几十个窗口来回切太痛苦？直接手搓了一个 **~1.1 MB 纯原生 Swift** 小工具，把多出来的那块小副屏（或笔记本自带屏）变成你的**可视化窗口中控台 + 翻译生词本 + 待办记事台**，免费开源送给大家！

[English Documentation →](./README_EN.md)

---

## 🖼️ 真实办公桌实拍（三屏堆叠＋底屏中控台）

> 最下面那块副屏下半截直接放机械键盘，上半截露出来专门跑 **StageDeck**——上面两块大屏专心干活，底下小屏一眼看清所有窗口实时画面 + 翻译生词本 + 待办记事夹。*(屏幕私密内容已打码)*

<table>
  <tr>
    <td width="44%" align="center">
      <img src="./assets/desk_hero.jpg" alt="三屏办公桌全景" /><br/>
      <sub><b>三屏竖排办公桌全景</b>（顶屏＋中屏＋底屏中控台）</sub>
    </td>
    <td width="56%" align="center">
      <img src="./assets/desk_keyboard_deck.jpg" alt="底屏键盘与StageDeck控制台" /><br/>
      <sub><b>机械键盘直接架在底屏下半部</b>，上半部变身物理级中控台</sub>
    </td>
  </tr>
</table>

### 🎛️ 界面实拍：分区窗口调度台 ＋ 右侧三合一工具台

<p align="center">
  <img src="./assets/stagedeck_cards.jpg" alt="StageDeck 窗口调度卡片" width="100%" /><br/>
  <sub>左半区「顶屏窗口」＋ 右半区「中屏窗口」，实时缩略图＋桌面标记＋活跃高亮＋自定义窗口命名</sub>
</p>

<table>
  <tr>
    <td width="33%" align="center">
      <img src="./assets/panel_translate.jpg" alt="内置翻译与生词本" /><br/>
      <sub><b>翻译＋美/英音朗读＋生词本</b></sub>
    </td>
    <td width="33%" align="center">
      <img src="./assets/panel_todo.jpg" alt="内置待办同步Notion" /><br/>
      <sub><b>待办清单（可选同步 Notion）</b></sub>
    </td>
    <td width="33%" align="center">
      <img src="./assets/panel_notes.jpg" alt="内置灵感记事夹" /><br/>
      <sub><b>灵感记事夹（一键存剪贴板）</b></sub>
    </td>
  </tr>
</table>

---

## ✨ 为什么做 StageDeck？

平时写稿、查资料、剪片、看数据，桌面上三块屏经常同时开着二三十个窗口：
- macOS 原生的 `Command + Tab` 只能按 App 切，同一个 Chrome 开 8 个窗口根本分不清谁是谁；
- 原生台前调度（Stage Manager）占侧边栏空间，跨物理屏/跨虚拟桌面来回找窗口非常打断心流。

于是我把**最下面那块小副屏**改造成了专用**前台调度控制台**：上面大屏专心干活，下面小屏一眼看清所有窗口实时画面，点谁切谁，顺手把**查词翻译、随手记灵感、待办清单**也塞进了同一块控制台里。

---

## 🚀 核心功能

1. **实时缩略图窗口调度台**
   - 自动识别双屏 / 三屏布局（支持自定义哪块屏当控制底屏），按物理屏幕分区展示所有打开的窗口实时缩略图。
   - **两种切换模式**：
     - **A 模式（台前独占）**：点击卡片，目标窗口精准原位弹回，同时自动收起同一块屏的其他干扰窗口，不打扰另一块大屏。
     - **B 模式（原位置顶）**：点击即跨屏/跨虚拟桌面定位并置顶目标窗口。
   - **跨虚拟桌面精准跳转**：点击其他 Space（如桌面 2 / 桌面 3）的窗口卡片，自动切过去并聚焦，告别满屏幕找窗口。
   - **自定义窗口金色命名**：给杂乱的浏览器/文档窗口起自己的名字（如「写稿」「查资料」「后台数据」），一眼识别不抓瞎。
2. **右侧一体工具台（可折叠）**
   - **多引擎中英翻译 + 音标朗读**：内置词典与发音，支持可选自动沉淀到 Notion 生词本。
   - **待办清单 & 灵感记事夹**：零配置即可纯本地离线使用；填上自己的 Notion 配置即可实现云端双向同步。
3. **极简轻量 & 绝对隐私**
   - **100% 原生 Swift / SwiftUI**，无 Electron、无后台挖矿、无任何遥测上报；
   - **Universal Binary** 原生同时支持 Apple Silicon（M1/M2/M3/M4）与 Intel Mac，整包仅 **~1.1 MB**。

---

## 📦 10 秒快速安装（macOS 13.0+）

### 方式一：直接下载成品包（推荐）
1. 前往右侧 **[Releases](../../releases)** 页面，下载最新的 `StageDeck-v2.5.0-macOS-Universal.zip` 并解压。
2. 双击或终端运行解压目录里的 `install.sh`（一键复制到 `/Applications` 并自动清除首次隔离属性）：
   ```zsh
   chmod +x install.sh && ./install.sh
   ```
   > **为什么建议用 `install.sh` 或执行 `xattr -cr`？**  
   > 本项目为个人免费开源工具，采用本地自签名（未走 Apple $99/年公证）。若直接把 `.app` 拖进「应用程序」双击，macOS 会提示“无法验证开发者”。只需在终端运行一次：
   > ```zsh
   > xattr -cr /Applications/StageDeck.app && open /Applications/StageDeck.app
   > ```
   > 即可正常打开，所有源码完全公开可自行审计编译。

### 方式二：从源码自己编译（30 秒）
仅需安装 Xcode Command Line Tools（`xcode-select --install`）：
```zsh
git clone https://github.com/selftalkboss/StageDeck.git
cd StageDeck
chmod +x build.sh && ./build.sh
./dist/install.sh
```

---

## 🔐 首次运行权限说明

打开后请在 **系统设置 → 隐私与安全性** 中勾选 `StageDeck` 以下两项系统权限（本地运行，绝不上传任何画面或数据）：
1. **辅助功能（Accessibility）**：用于点击卡片时将目标窗口置顶、收起同屏其他窗口及跨桌面聚焦。
2. **录屏与系统录音（Screen Recording）**：仅用于捕获本机窗口的实时预览缩略图。

---

## 🗒️ 可选：接入你自己的 Notion（不配也能直接本地用）

如果你想让右侧「待办」「记事夹」「生词本」双向同步到自己的 Notion：
1. 在 Notion 后台创建一个 Internal Integration 获取 `token`，并将目标数据库分享给该 Integration。
2. 参考 [`config/notion.example.json`](./config/notion.example.json)，将配置文件保存为 `~/.config/stagedeck/notion.json`：
   ```json
   {
     "token": "ntn_你的Notion_Token",
     "database_id": "你的待办与记事数据库ID",
     "vocab_database_id": "可选_你的生词本数据库ID"
   }
   ```
3. **待办/记事数据库建议字段**：`内容`（Title）、`详情`（Text）、`完成`（Checkbox）、`类型`（Select：`待办` / `记事`）、`优先级`（Select：`高` / `中` / `低`）。
4. **生词本数据库建议字段（可选）**：`词语`（Title）、`释义`（Text）、`音标`（Text）、`方向`（Select）、`查词次数`（Number）、`最近查词时间`（Date）、`掌握状态`（Select）、`原文`（Text）。

---

## 💬 交流与反馈

- 适配建议：专为**双屏 / 竖排三屏**桌面（尤其是底部小副屏或外接显示器 + 笔记本屏）设计；单屏也可以当作悬浮中控台使用。
- 欢迎提 Issue / PR，或者到社交媒体评论区告诉我你的办公桌痛点，下一期继续手搓！

## 📄 开源协议

基于 [MIT License](./LICENSE) 开源，欢迎自由使用、二次开发与分享。
