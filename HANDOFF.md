# Squirrel 可展开候选面板 — 交接文档

定制目标：鼠须管（Squirrel）横排候选面板支持"展开成网格"模式，以及收起/展开双向的弹性动画。本文档记录当前架构、已修根因、验证状态与工具链。

主要文件：`sources/SquirrelPanel.swift`（全部面板逻辑）、`sources/SquirrelInputController.swift`（按键路由）、`sources/SquirrelView.swift`（白色圆角面板绘制）。

## 一、功能架构（现状）

### 统一滚动列表（Plan A）
- `customRoot`（FlippedView）常驻不销毁，内含 `stripRow`（第 0 行）+ `gridClipView`（网格行容器）。
- 网格 = 固定 7 列（列数 = page size），引擎频率顺序逐行顺接，**不做重排**。条带候选 i 居中于第 i 列，与下方网格逐列对齐。
- `scrollOffset` 统一滚动一切：下钻时首行跟着滚上去、滚出视野。
- 行距统一：`stripLineHeight = ceil(测量行高) + 8`；pill 距面板四边各 2pt 余量。
- 数字标签 = 独立兄弟 view（`isDigitLabel`），贴在候选字左侧，pill 通过 `labelExtent` 左扩包住它；pill 在哪行哪行显示编号，数字键上屏该行候选；`labelGap = 4`。
- eStyle = `instant`：网格行瞬时入场，无级联动画。
- 收起态候选间距 ≥ 一个字宽（`collapsedGap`）；末候选后无间距防 chevron 溢出。

### 转场动画（当前实现）
- `SpringPositionAnimator`：CADisplayLink 驱动，三通道——位置(x + 顶边y)、宽度、高度，全部近临界阻尼（45/40/38，刚度 500/400/350），cap 0.4/0.45s。
- 顶边在屏幕坐标钉住：位置通道追踪的是**顶边**，窗口底边弹下/弹上。
- 弹簧输出对齐 backingScaleFactor 像素网格，收敛阈值 5/4。
- FLIP：条带 cell + 数字标签整体水平滑动（0.18s easeOut `transform.translation.x`），**边缘守卫**：滑动路径两端都在最终条宽内才滑，否则瞬切。
- 收起网格行**不做淡出**：行保持满透明度，窗口底边上升卷帘裁切；0.45s 延迟销毁（generation 守卫）。

### 布局架构（最新重构，关键）
```
window
└─ contentView = 永远充满窗口，origin 恒 (0,0)，bounds==frame（customStrip 下）
    ├─ view (SquirrelView)  = 永远充满窗口 → 白色圆角面板跟随窗口边缘
    ├─ textView（customStrip 下隐藏）
    └─ customRoot = max(窗口, 目标) 尺寸，顶边钉窗口顶（origin.y = winH - rootH）
        ├─ stripRow（翻转坐标 y=0 = root 顶）
        └─ gridClipView（行在 root 坐标系内绝对定位）
```
装配时 `assembleCustomUI(theme:transition:panelSize:)` 的 `bounds` 用**显式传入的目标尺寸**，绝不读 `view.bounds`（它在弹簧期间被逐帧改写）。

## 二、已定位并修复的根因（按发现顺序）

1. **重入状态损坏**：`expandTransitioning` 过早被消费，弹簧飞行中的后续 update 走非过渡路径瞬时 resize 与弹簧对抗 → 衰减振荡。修法：`frameAnimator.onSettle` 回调在弹簧收敛时才消费。
2. **锚边错误**（多轮）：contentView 曾钉底边 → 改钉顶边；root 曾钉 contentView 底边 → 改钉窗口顶。
3. **`root.frame = bounds` 装配瞬间裁剪**：收起第一帧把网格行裁掉 → 白窗空闪。修法：行不淡出、窗口边缘卷帘。
4. **Core Animation 隐式动画**：layer-backed 层级里 frame 突变派生 0.25s 隐式动画；加上后不会随后续 model 修正消失。修法：所有程序化 frame 突变包 `CATransaction.setDisableActions(true)`（resizeObserver、assembleCustomUI、applyScroll、refreshGridSelection、show() 布局段）。
5. **白色面板瞬缩 → 悬浮文字**：白色面板画在 `SquirrelView.draw()` 的 `self.bounds` 内，曾从收起第一帧即目标尺寸 → 文字在透明窗口区悬浮 0.45s 才销毁。修法：view 逐帧充满窗口，白色边缘=裁切边缘。
6. **最终根因（独立 Swift 测试实证）**：`window.setFrame` **每次都强制覆写 contentView 的 size+bounds 充满窗口**（只留 origin）。之前所有"钉 contentView"的代码在渲染时无效——日志正确、像素漂移。修法：contentView 永驻窗口填充态，钉位逻辑全部下放 root/view 层（见架构图）。这也让每 tick 的不可控突变从 5 处减到 2 处。
7. **~14px 下陷回弹的真正根因（18:55 视频复核，独立探针实证）**：图层 commit 与 `window.setFrame` 的窗口几何落在**不同显示周期**时，合成器会把「上一帧的窗口原点(y) + 新一帧的图层高度」拼进同一帧 → 顶边每 tick 滞后一个高度差（收起时下陷、展开时上冲，逐帧 = 当 tick 的 Δh，随弹簧减速衰减到 0）。日志 model 顶边恒定 159，像素却漂——与 6 号无关。修法：把 resizeObserver 的图层改动和 `window.setFrame` 包进**同一个**禁用隐式动画的 CATransaction（`SpringPositionAnimator.apply(frame:to:)`，三处调用点：step / settle / 无 displayLink 回退），同一事务提交后混合帧消失（探针：修前 20 帧中 9-14 帧下陷 20pt，修后 0/20）。注意：`window.invalidateShadow()` 留在事务外。

## 三、待验证 / 待办

- [x] **上一版(18:53 构建)的用户实测**：18:55 视频复核——白色跟随窗口、边缘连续已生效，但 **~14px 下陷回弹仍在**（与 6 号无关，根因是 7 号：CATransaction 被 setFrame 拆开的混合帧）。已修（`apply(frame:to:)`），19:36 构建成功，待装机复测。
- [ ] 复测：重装后录屏，确认收起/展开全程白板顶边钉在 159 不动（可用 `vidscan`/PIL 量 top 是否恒定）。
- [ ] 确认无回归：快速连切展开/收起、滚动深入网格后收起、弹出动画、数字导航。
- [ ] **移除调试埋点**：`SquirrelPanel.dbg(_:)`（写 `/tmp/paneldbg.log`）+ setExpanded/assemble/tick 三处调用。
- [ ] 直角闪帧回归确认（之前修了顺序：先布局再 setFrame + 逐帧 invalidateShadow）。

## 四、工具链

### 构建/装机
- 构建：`cd ~/Code/squirrel && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer make release`
- 装机（用户执行）：`sudo rm -rf "/Library/Input Methods/Squirrel.app" && sudo cp -R ... && killall Squirrel`

### 视频分析管线（全部在 /tmp，swift 单文件脚本直接跑）
- `vidscan.swift <video>`：逐帧亮内容包围盒
- `pillscan.swift <video>`：逐帧追踪绿色 pill（测量首行运动最可靠）
- `vidrange.swift <video> <outdir> <start> <end>`：时间段逐帧抽 PNG
- `vidframes.swift`：离散采样抽帧
- `vidfull.swift`：差分法（参照帧背景相减）测悬浮文字
- `vidfull2.swift`：限区白色面板边缘测量
- `vidline.swift <video> <start> <end> <cols>`：固定 x 列白色轮廓
- `cropzoom.swift`、`pixsample.swift`：裁剪放大 / 单点像素采样
- 用户用 Cmd+Shift+5 或 PixPin 录屏放桌面（60fps 最好）

### 调试埋点（当前在代码里）
`SquirrelPanel.dbg()` → `/tmp/paneldbg.log`，记 setExpanded/assemble/逐 tick 几何（winF、stripWin、rootF、cvF、viewF、scrollOffset）。复现后读日志对照视频时间线。

## 五、踩坑备忘

- **诊断方法论**：模型对≠像素对。视图树几何正确但 layer presentation 可脱节——区分靠逐帧像素测量（pill 绿块 bbox 是最可靠探针）。
- `convert(_:to:nil)` 给的是**视图层**窗口坐标，不是渲染层。
- 位置弹簧追踪顶边 + `origin.y = top - height` 代数钉位——窗口不可能漂；看到漂移必是内容层。
- 白色面板由 `SquirrelView.draw()` 绘制——改它几何=改白色面板。
- `isFlipped`：SquirrelView/customRoot 等容器都是翻转坐标（y 向下）；frame 的 y 是在**父视图**坐标系里表达的。
- 用户对 UX 的精确要求：首行水平方向 FLIP 滑动要保留（别删动画），但滑入路径不得穿越容器边缘。
