# 让 AI 帮你绘制并替换自定义手写笔

并不是所有人都使用默认的 **OPPO Pencil 2 Pro**。PencilBanner 支持三种替换方式：

1. **免绘图快换**：在「设置 → 手写笔」中直接切换内置 3D 配色（`曜石黑` / `珍珠白` / `星空银`）与标识文字（支持留空自动或填 `none` 隐藏）。
2. **替换 2D 图片**：用 AI 生成或自制一支**水平透明底 PNG**，在「设置 → 手写笔 → 自定义 2D 图片」中选择即可即时生效（无须重编译）。
3. **替换 3D 模型**：导入 `.usdz` / `.scn` / `.dae` / `.obj` 3D 模型（程序会自动居中并归一化缩放），或让 Coding AI 直接按文末约束重写 `Sources/Stylus3DView.swift`。

---

## 提示词 A：2D 高清透明底手写笔 PNG（生图 / 绘图 AI）

> 适合交给支持输出**透明底 PNG** 的图像生成/编辑 AI（或在让 AI 写矢量/SVG/Pillow 脚本精确绘制时使用）。把 `{...}` 替换为你的手写笔信息后直接发送：

```text
请绘制一支用于 macOS 顶部悬浮充电弹窗的高清产品级 2D 手写笔素材，严格遵守以下所有约束：

【目标型号】
- 品牌与型号：{例如：Apple Pencil Pro / 小米灵感触控笔 2 / 华为 M-Pencil 3 / 三星 S Pen}
- 真实长度与直径：{例如：166 mm × 8.9 mm，长径比约 18.65:1}
- 外观配色与材质：{例如：哑光珍珠白一体笔身 / 磨砂曜石黑带扁平磁吸面 / 金属拉丝银色笔尾环}
- 细节特征：{例如：扁平磁吸面朝向镜头，笔尾带圆角金属环或按键，笔尖为微锥形可替换白色/黑色笔尖，笔身左侧微印极简品牌字样}

【构图与朝向硬约束】
1. 必须完全水平放置（0° 倾角），笔尾在左，笔尖严格朝右。
2. 正交平视侧面视角（orthographic front-side view），禁止透视畸变、禁止斜向透视或近大远小。
3. 笔身长径比必须贴合真实产品比例（参考：OPPO Pencil 2 Pro 约 18.45:1，Apple Pencil 2/Pro 约 18.65:1），不要画得过短、过粗或卡通化。
4. 四周必须紧贴笔身不透明像素裁切，上下左右透明留白控制在笔高/笔宽的 2%~4% 以内，避免留白过大导致弹窗中笔身显得过小。

【背景与光影硬约束】
5. 必须是真正的纯透明背景（RGBA PNG，背景 Alpha=0），严禁白底、灰底、黑底、渐变底或假透明棋盘格。
6. 严禁在图像内烘焙任何投射阴影、接触阴影、外发光、倒影、手部、平板边框或装饰元素（程序会动态添加随深浅色主题切换的阴影和双层高光扫光）。
7. 边缘必须抗锯齿干净利落，不能有白边/黑边残留（halo），以便 Alpha 轮廓遮罩准确驱动扫光。
8. 光照采用柔和均衡的棚拍顶光：笔身顶部有自然连续的细长高光带，底部柔和压暗，呈现真实立体体积感；不要出现刺眼过曝斑块或彩色环境反射。

【分辨率与导出】
9. 导出格式：PNG（RGBA，8-bit/channel，sRGB）。
10. 推荐画布宽度：1800~2400 px；高度按真实长径比计算（例如 18.5:1 时紧裁切后约 2000×108 px，若模型只能输出常规比例画布，生成后请提醒我用脚本按 Alpha 边界自动裁切）。
```

> **提示**：大多数通用生图模型直接出图容易自带白底或过大留白。最稳妥的流程是让 AI **生成后用 Python（`Pillow` + 抠图/去底）** 或直接让 AI 写 **SVG → PNG 渲染脚本**按 Alpha 包围盒紧裁切到透明底。

---

## 提示词 B：3D 手写笔模型（3D 生成 AI / Blender 脚本）

> 适合交给 3D 生成工具，或让 AI 编写 **Blender Python 脚本**导出 `.usdz` / `.obj` / `.dae` 后导入 PencilBanner：

```text
请制作/用 Blender Python 脚本生成一个用于 macOS SceneKit 弹窗的 PBR 3D 手写笔模型，并导出为 .usdz（或 .obj / .dae），严格遵守以下技术规范：

【目标型号】
- 品牌与型号：{例如：Apple Pencil Pro / 华为 M-Pencil 3 / 小米灵感触控笔 2}
- 真实尺寸比例：{例如：长度 166 mm，直径 8.9 mm，长径比约 18.65:1}
- 机身结构：{例如：D 形带扁平磁吸面 / 六棱柱 / 圆柱形 + 笔尾金属环 + 锥形接缝环 + 圆润笔尖}
- 材质配色：{例如：哑光白塑料 / 阳极氧化银 / 细腻磨砂黑，写出 baseColor、roughness、metallic}
- 品牌标识：{如有，请放在扁平磁吸面靠近笔尾 13%~18% 处，保持正立可读且不要拉伸}

【坐标系与几何规范】
1. 笔身主轴严格沿 X 轴对齐：笔尾朝 -X，笔尖朝 +X，中心几何原点位于 (0, 0, 0)。
2. 扁平磁吸面/正面细节与标识朝向 +Z（即静止时面向镜头），绕 X 轴旋转时能自然扫过棚拍高光。
3. 推荐建模总长度 6.20 单位（-3.10 到 +3.10）；即使长度不同，PencilBanner 加载时也会自动居中并统一缩放到 6.20 × custom3DModelScale，但长径比必须准确。
4. 笔身与笔尖连接处法线平滑、无破面/反转法线/Z-fighting。
5. 三角面数控制在 3,000 ~ 15,000 之间，既保证圆角顺滑又保证弹窗瞬间渲染且内存低。

【材质与导出约束】
6. 使用标准 PBR 材质（Metallic / Roughness / Normal）。若使用贴图，请直接内嵌进 .usdz（避免外链贴图丢失）。
7. 不要在导出文件中包含相机、灯光、地板平面或烘焙阴影（PencilBanner 自带 4 灯 + 棚拍环境光贴图）。
8. 导出格式优先 .usdz，其次 .scn / .dae / .obj。
```

---

## 提示词 C：让 Coding AI 直接重写 `Sources/Stylus3DView.swift`（零资源程序化 3D）

> 如果你希望像原版 OPPO Pencil 2 Pro 一样，**不依赖外部模型文件**、直接把你的笔编进原生 App，可以把下面这段提示词连同 `Sources/Stylus3DView.swift` 一起发给你的 Coding AI：

```text
请修改当前仓库中的 `Sources/Stylus3DView.swift`，将默认的程序化 3D OPPO Pencil 2 Pro 替换为【你的手写笔型号】，并严格保持以下工程约束：

【目标型号规格】
- 品牌与型号：{填写}
- 真实长度 / 直径：{例如 166 mm / 8.9 mm}
- 截面形状：{D 形扁平磁吸面 / 六棱柱 / 圆形}
- 材质细节：{颜色、磨砂/拉丝、金属环位置、笔尖造型、标识文字}

【必须遵守的硬约束】
1. 零第三方依赖：仅使用 AppKit / SceneKit / QuartzCore / Metal / IOKit；保持 `swiftc -O -target arm64-apple-macosx14.0` 零警告、零错误编译。
2. 相机与比例锁死：保持 SCNCamera horizontal FOV = 15°、position = (0, 0.22, 25.8)、zNear = 1.0、zFar = 60.0。此视角下可见半宽约 3.40，笔身总长应保持约 6.20（x: -3.10 笔尾 → +3.10 笔尖），仅按真实长径比调整半径 R。
3. 轴向与动画兼容：笔身必须沿 X 轴放置、笔尖朝 +X、正面细节朝 +Z；不要修改 WaveSpring 弹簧通道（posX/posY/posZ/rotX/rotY/rotZ/uniScale）和入场/偏移/退场交互逻辑。
4. 保持空闲零开销：停稳后必须继续调用 `stopSpringLoop()`（`isPlaying = false`、`rendersContinuously = false`），确保后台隐藏时 CPU 为 0.0%。
5. 保留 `applyStylusCustomization(_:)` 与自定义 `.usdz` 加载回退逻辑，避免破坏「设置 → 手写笔」中的外部模型替换功能。
6. 若修改了 `flatFaceTexture` 的标识位置或 UV，请确保贴图宽高比与扁平条带 3D 尺寸宽高比一致，防止文字被横向/纵向拉伸。
7. 改完后运行 `make build && make install`，并用 `--render-preview` 检查 0° 和 48° 旋转截图确认比例、光影与文字方向正确。
```

---

## 注意事项与常见踩坑清单

| 问题现象 | 原因 | 解决方法 |
| --- | --- | --- |
| 2D 模式下扫光变成一条白方块 | 图片不是透明底（带白底/灰底/黑底） | 重新导出真正的 RGBA 透明底 PNG（背景 Alpha=0） |
| 2D 模式下笔身周围有一圈灰雾或黑框 | 图片内烘焙了投影或发光 | 去掉所有投影、倒影与外发光，交给弹窗动态阴影 |
| 2D 模式下笔身看起来特别小/特别短 | 图片四周留白过多，或长径比不对 | 按 Alpha 边界自动裁切，仅保留 2%~4% 透明边距 |
| 笔尖方向反了、飞入和扫光反向 | 笔尖朝左而非朝右 | 水平翻转图片/将 3D 模型绕 Y 轴旋转 180° 使笔尖朝 `+X` |
| 3D 模型导入后扁平磁吸面背对镜头 | 导出时正面朝 `-Z` 或 `+Y` | 导出前将正面朝 `+Z`，笔尖朝 `+X`；程序会自动将竖直模型躺平到 X 轴 |
| 3D 模型导入后发黑或完全全白 | 材质缺贴图、金属度过高或导出带了奇怪灯光 | 确保贴图内嵌进 `.usdz`；程序会自动剔除外部相机与灯光节点 |
| 3D 模型切换/启动卡顿 | 面数过高或贴图 8K | 建议三角面 `3k~15k`，贴图 `1024px~2048px` |
| 替换文件后弹窗没变化 | 选错模式（例如换了 2D 图却在 3D 模式）或路径填错 | 在「设置 → 手写笔」底部状态行确认显示「已加载自定义图片/模型」，并点击「预览弹窗」验证 |
| 覆盖了仓库 `Resources/oppo_pencil_2_pro.png` 却没生效 | 未重新打包安装到 `/Applications` | 重新执行 `make build && make install` |

---

## 快速替换与验证命令

```bash
BIN="/Applications/PencilBanner.app/Contents/MacOS/PencilBanner"

# 方式一：图形窗口（推荐）
"$BIN" --settings
# 打开「手写笔」分页选择图片或模型，实时生效并自动保存

# 方式二：命令行直接替换 2D 图片
"$BIN" --set renderMode 2d --set custom2DImagePath "/path/to/my_stylus.png"
"$BIN" --demo-charging --once

# 方式三：命令行直接替换 3D 模型并微调缩放
"$BIN" --set renderMode 3d --set custom3DModelPath "/path/to/my_stylus.usdz" --set custom3DModelScale 1.0
"$BIN" --demo-charging --once

# 离屏渲染检查（可分别查看 0° 与 48° 旋转）
"$BIN" --mode 3d --render-preview ./preview_0.png --spin-angle 0
"$BIN" --mode 3d --render-preview ./preview_48.png --spin-angle 48

# 恢复默认 OPPO Pencil 2 Pro
"$BIN" --set custom2DImagePath "" --set custom3DModelPath "" --set custom3DModelScale 1.0 --set stylusColorPreset graphite --set custom3DWordmark ""
```
