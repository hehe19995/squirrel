# Squirrel Grid Fork

> 本仓库是 [rime/squirrel(鼠须管)](https://github.com/rime/squirrel) 的个人 fork,
> 在原版基础上增加了一个**可展开的网格候选面板**及配套的动画管线。
> 以下为相对上游的全部改动;上游原始 README 见下方。

## 相对鼠须管的改动

### 可展开候选网格

- **↕ 展开/收起**:输入时按 `↓` 把单行候选条展开为多行网格面板,`↑` 收起。
  候选按引擎原始顺序排入固定列数的流水网格,**不重排、不打乱**,展开期间
  候选更新原位刷新。
- **统一滚动列表**:首行(strip)与网格行共享同一滚动区域,`↓` 深入网格后
  首行自然滚出视野,`scrollOffset` 统一管理。
- **数字标签外置**:候选序号渲染为文字单元格的兄弟 view,随单元格耦合
  FLIP 滑动,选中高亮 pill 向左延伸包住序号。
- **键盘导航**:`↓` 在首行末尾展开;网格内四向移动;光标回到顶部行时
  `↑` 收起;数字键/鼠标行为与原版一致。

### 动画管线

- **三通道弹簧**:窗口高/宽/位置各自独立的临界阻尼半隐式欧拉弹簧
  (350/38、400/40、500/45),顶边钉住、底边生长/收卷,超调为零。
- **子步进积分**:每个 display-link tick 按 ≤4ms 子步积分,主线程卡顿
  (如装配网格)不再把超大 dt² 放大成单帧跳变。
- **卷帘式收起**:网格行不淡出、保持满透明度原地不动,窗口底边上升将其
  裁切——无白窗期、无残影。
- **FLIP 重排 + 边缘守卫**:展开/收起时单元格水平滑动重排,滑动路径两端
  都在面板宽度内才滑动,否则直接落位,杜绝"从容器外滑入"。
- **边缘策略**:按展开后高度预判翻转,面板贴近屏幕底边时向上展开。

### 渲染管线修复(相对上游的底层差异)

- **contentView 窗口填充架构**:实测证实 `window.setFrame` 每次调用都会
  把 contentView 的 size/bounds 强制覆写为充满窗口。本 fork 不再对抗——
  contentView 恒定充满窗口,定位职责下放到 `customRoot`(钉窗口顶边)与
  `view`(白色面板,随窗口尺寸走,白色边缘即裁切边缘)。
- **全量禁用隐式动画**:所有程序化 frame 突变(`resizeObserver`、装配、
  滚动、选中刷新、show() 布局段)均包在 `CATransaction.setDisableActions`
  内;inner-view 布局与 `setFrame` 在同一事务提交,消除 layer 树与
  view 树脱节的渲染漂移。
- **转场状态机**:`expandTransitioning` 在弹簧收敛(`onSettle`)时才消耗,
  飞行中的重入更新走正确过渡路径,不再引发衰减振荡。

### 开发说明

- 调试埋点:`SquirrelPanel.dbg()` 向 `/tmp/paneldbg.log` 写逐 tick 几何日志
  (setExpanded/assemble/winF/stripWin/rootF/viewF),**发布前应移除**。
- 架构与排障手册见 [HANDOFF.md](HANDOFF.md)。

---

    鼠鬚管
    爲物雖微情不淺
    新詩醉墨時一揮
    別後寄我無辭遠

    　　　——歐陽修

今由　[中州韻輸入法引擎／Rime Input Method Engine](https://rime.im)
及其他開源技術強力驅動

【鼠鬚管】輸入法
===
[![Download](https://img.shields.io/github/v/release/rime/squirrel)](https://github.com/rime/squirrel/releases/latest)
[![Build Status](https://github.com/rime/squirrel/actions/workflows/commit-ci.yml/badge.svg)](https://github.com/rime/squirrel/actions/workflows)
[![GitHub Tag](https://img.shields.io/github/tag/rime/squirrel.svg)](https://github.com/rime/squirrel)

式恕堂 版權所無

授權條款：[GPL v3](https://www.gnu.org/licenses/gpl-3.0.en.html)

項目主頁：[rime.im](https://rime.im)

您可能還需要 Rime 用於其他操作系統的發行版：

  * 【中州韻】（ibus-rime、fcitx-rime）用於 Linux
  * 【小狼毫】用於 Windows

安裝輸入法
---

本品適用於 macOS 13.0+

初次安裝，如果在部份應用程序中打不出字，請註銷並重新登錄。

使用輸入法
---

選取輸入法指示器菜單裏的【ㄓ】字樣圖標，開始用鼠鬚管寫字。
通過快捷鍵 `` Ctrl+` `` 或 `F4` 呼出方案選單、切換輸入方式。

定製輸入法
---

定製方法，請參考線上 [幫助文檔](https://rime.im/docs/)。

使用系統輸入法菜單：

  * 選中「在線文檔」可打開以上網址
  * 編輯用戶設定後，選擇「重新部署」以令修改生效

安裝輸入方案
---

使用 [/plum/](https://github.com/rime/plum) 配置管理器獲取更多輸入方案。

致謝
---

輸入方案設計：

  * 【朙月拼音】系列

    感謝 CC-CEDICT、Android 拼音、新酷音、opencc 等開源項目

程序設計：

  * 佛振
  * Linghua Zhang
  * Chongyu Zhu
  * 雪齋
  * faberii
  * Chun-wei Kuo
  * Junlu Cheng
  * Jak Wings
  * xiehuc

美術：

  * 圖標設計 佛振、梁海、雨過之後
  * 配色方案 Aben、Chongyu Zhu、skoj、Superoutman、佛振、梁海

本品引用了以下開源軟件：

  * Boost C++ Libraries  (Boost Software License)
  * capnproto (MIT License)
  * darts-clone  (New BSD License)
  * google-glog  (New BSD License)
  * Google Test  (New BSD License)
  * LevelDB  (New BSD License)
  * librime  (New BSD License)
  * OpenCC / 開放中文轉換  (Apache License 2.0)
  * plum / 東風破 (GNU Lesser General Public License 3.0)
  * Sparkle  (MIT License)
  * UTF8-CPP  (Boost Software License)
  * yaml-cpp  (MIT License)

感謝王公子捐贈開發用機。

問題與反饋
---

發現程序有 BUG，或建議，或感想，請反饋到 [Rime 代碼之家討論區](https://github.com/rime/home/discussions)

聯繫方式
---

技術交流，歡迎光臨 [Rime 代碼之家](https://github.com/rime/home)，
或致信 Rime 開發者 <rimeime@gmail.com>。

謝謝
