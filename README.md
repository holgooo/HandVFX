# HandVFX — iOS 可编程特效相机（v1.0 P0 实现基线）

这是一个**仅 iPhone、最低 iOS 26** 的原生 SwiftUI 相机 App 源码工程。它把需求文档中的必要闭环落成了一个可读、可继续在 macOS/Xcode 中调试的实现基线：

`权限 → 实时取景 → 视觉/深度快照 → effect.js → Metal 特效与粒子 → 1080p/4K 录制 → 相册仅添加 → .fxpkg 导入/导出/分享`

> **验证状态（请先读）**  
> 2026-12-24：源码已进入 GitHub 仓库 `holgooo/HandVFX`（私有）。GitHub Actions run #17（commit `6eca059`）在 GitHub 托管的 `macos-latest` 上完成两个任务：**iOS 模拟器 Debug 构建 + `xcodebuild test`：Executed 19 tests, with 0 failures**；以及 **iPhone SDK（generic iOS device）Release 无签名编译成功**（`** BUILD SUCCEEDED **`）。这不是签名安装或真机运行；真机仍待验收。运行页：https://github.com/holgooo/HandVFX/actions/runs/51582673179 。  
> 2026-12-25：已登记 Bundle ID `com.88boy.handvfx`（Team `PA6PH9HVG5`，App Store Connect App ID `6851978826`，App 名 `HandVFX`，SKU `handvfx-ios-001`）。run #20 在改 Bundle ID 后仍通过模拟器构建、19 项测试及 Release device SDK 编译。换用 Admin 角色的 App Store Connect API Key 后，`TestFlight upload` run #2 **archive、export、upload 全成功**（`** EXPORT SUCCEEDED **` / `Upload succeeded`），上传 build `1.0 (1)`；App Store Connect 处理状态 `VALID`，内部测试状态 `IN_BETA_TESTING`，已加入内部组 `HandVFX Internal` 并邀请内部测试者（账号已隐去，`autoNotifyEnabled = true`）。**真机尚未安装验收**：需要用户在 iPhone 上通过 TestFlight 接受邀请并安装。
> 2026-12-25 真机首测反馈“录制无特效”：TestFlight build 1 的截图显示 `onFrame 超过 4ms 安全预算`。根因是 4ms 计时把 `ctx` JSON 解析/命令收集、Swift JSON 编解码以及脚本排队等待也算进了用户 `onFrame`。已把 harness 拆为 prepare / execute / collect 三阶段，只对用户入口调用计时，并把看门狗改为在真正开始执行 JS 时才启动；同时新增真实 harness 预检测试。常规 CI run #23 通过 **20 项测试**。`TestFlight upload` run #3 已上传 **1.0 (3)**（`VALID`、`IN_BETA_TESTING`）并加入 `HandVFX Internal`；需在 TestFlight 安装 build 3 重新验证。**这仍是模拟器测试+真机上传，不等于真机验收通过。**
> 2026-12-25 追加（build 4）：实机反馈“星轨面具不美观、虚式·茈无可见效果”。已增加**本地诊断日志页**（设置 → 诊断日志，可一键复制全部）与运行时遥测（最近一秒识别手数/置信度/掌距和阈值、脚本命令计数、效果加载/故障/录制事件）。虚式·茈把 `extra0..3` 用作诊断通道：`[掌心距离, 掌心阈值, 有效手数, 状态(0空闲/1聚拢/2蓄力/3发射/4冷却)]`，不影响着色器；星轨面具改为更轻的七点星座冠 + 细连线双弧，去掉全屏重染色与下眼睑圆点。常规 CI run #26 成功；`TestFlight upload` run #4 已上传 **1.0 (4)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。  
> 2026-12-25 build 5：真机 build 4 日志确认脚本/GPU 正常（`extra` 有手数）但 Vision 只检出 1 只手（`手=1 [手1=right/1.00/指尖0.85]`），因此双手条件从未满足。已将聚拢判据从“食指指尖距离”改为更耐受遮挡的“双掌掌心距离”（阈值 = 夹在 0.16–0.55 的 `(两手掌尺度之和)×1.45`），保留 0.30s 蓄力、推出速度、冷却与单次发射逻辑；内置合成手势回归测试仍通过。常规 CI run #28/#29（含用户上传的 `vfx.html`）通过，`TestFlight upload` run #5 已上传 **1.0 (5)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。**仍需真机双手同时入镜确认 Vision 能返回 2 只手。**
> 2026-12-25 原生「虚式·茈」第一版（build 6）：按用户确认的方案实现原生状态机（食指指尖 <0.20W 保持0.12s → GATHER 0.5s → CHARGE 1.2s 可提前释放 → RELEASE → FLIGHT → IMPACT → COOLDOWN 1s；GATHER/CHARGE 手丢失>0.5s 取消，已发射后续播完）。输入含 21 点 One Euro 平滑、掌心均值、掌心速度、掌尺寸增长。渲染使用独立 native pipeline：相机 → rgba16Float HDR 程序化球体/光环/闪白 → 加色 instanced 粒子 → 半分辨率高斯 Bloom → 色调映射/色散/径向模糊/扭曲 → BGRA8；不再走 JS 4ms 路径。前摄改用 `AVCaptureDevice.RotationCoordinator`。设置→诊断日志可开调试叠层（21点骨架、phase、charge、指尖距离、速度、state+render 耗时）并强制释放。常规 CI run #37 通过 25 项测试并生成四张 simulator 渲染快照。`TestFlight upload` run #6 已上传 **1.0 (6)**（`VALID`、`IN_BETA_TESTING`）加入内部组。**尚未完成/验收**：手部分割遮挡实际 mask、CoreHaptics/音频升调、120Hz 独立 render tick、≤16.6ms/3分钟热稳定真机数据；星轨新外观与原生虚式·茈均待用户 build 6 实测。
> 2026-12-25 原生「虚式·茈」build 7 流程改成顺序汇聚：**第一只进入画面的手立刻在其食指指尖生成蓝色能量球**（单手指可保持蓝色聚拢，不要求两指靠近）；**第二只手进入后**在第二根食指生成红色能量球，两球用 0.5s 沿各自指尖→两指中点汇聚并融合，然后进入 1.2s 可提前释放的 CHARGE（蓝色/红色球在融合初期淡出，紫色球长大）；进入 CHARGE 时记录当前指尖距离为释放基线，避免双手本来就分得较开时一蓄力就误触发射，之后向外拉开超过 max(0.32W, 基线+0.12W)、掌心速度>1.2W/s 或掌尺寸 0.1s 内增长>10% 才会释放。常规 CI run #40 通过 **26 项测试**并重新生成渲染快照；`TestFlight upload` run #7 上传 **1.0 (7)**（`VALID`、`IN_BETA_TESTING`）已加入内部组。build 7 仍需真机确认：单手蓝球/第二只红球/融合紫球、弹出释放、前摄方向修复；性能/音频触觉/遮挡等仍待做。
> 2026-12-25 build 8 按反馈调整球体状态：红/蓝球不再按计时自动融合，**必须等两食指指尖进入 `<0.20W` 并保持 0.12s 才融合**；两指距离从 `0.55W` 缩到 `0.20W` 的过程中，红蓝球的中心按接近度从各自指尖移向两指中点、尺寸从 55px 基准逐渐长到 **110px（2×，以 1280 宽为基准）**；融合后瞬间进入 CHARGE，紫色球从 16px 的小球开始增大（满蓄 90px）。球体着色改为 sRGB→线性色彩转换、提高饱和度，不透明球体核心覆盖率会压住相机画面（不再只是透明加色），Bloom 提高到 1.15，粒子也转线性色并加强亮度。CI run #42 通过 26 项测试并生成新快照；`TestFlight upload` run #8 上传 **1.0 (8)**（`VALID`、`IN_BETA_TESTING`）已加入内部组。仍需真机确认大小/遮挡/融合手感。
> 2026-12-25 build 9 根据 build 8 真机日志（两指指尖距 0.507、0.293 时红球已开始离开指尖）和反馈：汇聚起点从 `0.55W` 收紧到 `0.30W`，且球心移动改用 `progress²` ease-in——双手距离还在约 0.3W 以上时红球严格贴住第二根食指指尖，只有最后靠近区间才移向中点；融合阈值仍为 `<0.20W` 持续 0.12s。初始球半径从 18px 提到 **40px（旧值的 2.22×，以 1280 宽为基准）**，基准 80px，汇聚峰值 **160px**（基准的 2×）；小紫球仍从 16px 开始。原生输出日志新增 `汇聚/蓝/红` 进度字段。CI run #44 通过 **27 项测试**（新增尺寸/对齐常量回归）；`TestFlight upload` run #9 上传 **1.0 (9)**（`VALID`、`IN_BETA_TESTING`）已加入内部组。
> 2026-12-25 build 10 参考用户提供的 B 站「虚式 茈」视频做风格化逼真提升（仅参考观感，不打包视频/角色素材）：球体材质改为领域扭曲的 3 层 FBM 流动等离子、丝状亮纹、球面高光与致密暗色体；碰撞改为**屏幕边界碰撞**（FLIGHT 中球心到达画面边界即提前碰撞，IMPACT 中心夹在 0.08–0.92 内，不会在画外爆炸）；IMPACT 增加快速压缩前缘、两段衰减空间涟漪 UV 位移场、放射状空间裂隙、附加冲击环及更强的径向模糊/色散。CI run #46 通过 27 项测试并生成含粒子的新快照；`TestFlight upload` run #10 上传 **1.0 (10)**（`VALID`、`IN_BETA_TESTING`）已加入内部组。仍需真机评估观感/帧率，目前保持相机帧驱 60fps、每帧同步等待。
> 2026-12-25 build 11 逐帧查看用户提供的 38s 1080p《虚式茈》参考视频后进一步增强（只做原创程序化近似）：CHARGE 时紫球周围加入红蓝双臂螺旋吸入流；触发出紫色调闪白；IMPACT 改为先膨胀一枚大体积紫色等离子爆球（0.10s 内从约 0.13W 长到 0.36W，0.44s 内淡出），叠加噪声紫色余烬云、带门控的锯齿电环、压缩前缘的暗紫 vortex 环（会压暗相机画面），并保留冲击波、裂隙、粒子和空间涟漪。参考视频里的环境破坏/树木碎片不在实时相机里伪造。CI run #50 通过 27 项测试（新快照确认 CHARGING 流局部环绕球体，不再铺满屏幕）；`TestFlight upload` run #11 上传 **1.0 (11)**（`VALID`、`IN_BETA_TESTING`）已加入内部组。新增 FBM/电环/体积爆球计算偏重，帧率与热表现待真机验证。
> 2026-12-25 build 13 按反馈：初始红/蓝球半径从 40px 再翻倍到 **80px**（1280 宽基准），汇聚峰值仍为 160px（相对初始 2×）；**移除了整帧默认色调映射/滤镜**，相机像素保持原样，仅对叠加能量做 tone map（新增 idle 相机直通回归测试验证）；新增屏幕空间 **bounce light / 光反射近似**（对周围真实相机像素按球色和环境亮度加光溢与高光反射，非光线追踪）；FLIGHT 改为**曲线抛掷路径并逐渐变小**（沿掌速方向、向画面边界限幅、重力下坠+轻微侧向弧线，半径 `r0×(1−0.78k)`，从约 100% 缩到 22%）；爆炸缩小光滑球壳、提高不规则等离子火焰瓣/烟雾占比以减弱“泡泡感”。因 Apple 自动签名反复创建开发证书达到上限，归档曾失败；已通过 App Store Connect API 撤销 8 张较早的自动生成开发证书（保留最近 3 张），重跑 TestFlight run #13 成功发布 **1.0 (13)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。CI run #54 通过 **29 项测试**。FBM/反射/爆炸计算仍重，60fps 与热稳定待真机。
> 2026-12-25 build 14 按后置单人不便双手操作的需求，原生虚式·茈切换为**单手模式**（`HollowPurpleStateMachine(singleHandMode: true)` 为 App 默认）：同一只物理手的**食指指尖=蓝球**、**拇指指尖=红球**（优先用点4，置信不足时用点3近似）；拇食指张开时两球各贴指尖，捏合接近时开始汇聚，进入按手掌尺寸自适应的捏合阈值并保持0.12s后融合蓄力；融合后张开拇指/食指或弹手即可释放，释放方向优先跟手掌速度，否则朝屏幕中心；速度改用真实手掌速度，避免拇指单独移动误触发；丢出轨迹仍曲线变小。双手机制保留在状态机可选参数与旧回归测试中。新增单手捏合充电/张开释放/食指必须有效测试，CI run #56 通过 **31 项测试**；`TestFlight upload` run #14 上传 **1.0 (14)**（`VALID`、`IN_BETA_TESTING`）已加入内部组。捏合阈值依据 `手掌尺寸(wrist→MCP9)` 自适应（约0.55×掌长融合、1.4×掌长开始汇聚），真机手感待用户日志校准。
> 2026-12-25 build 15 已验证并发布：单手释放条件改为**仅在保持捏合时向前推送手掌（掌尺寸 0.1s 增长>10%，持续0.06s）才触发**；张开拇指/食指不再释放；单手掌心速度也不再触发释放。蓄力阶段拇指关键点短暂丢失不会取消，只要真实手掌还在就继续蓄力；整只手短暂丢失的宽限从0.5s延长到**2.0s**（`singleLostCancel`），避免 Vision 抖动导致特效自动结束。同时下调亮度：能量 tone map 曝光 `1.12→0.92`、Bloom `1.15→0.82`、反射光溢强度略降、闪白混合 `0.94→0.86`，释放/碰撞初始 flash `0.6/1.0→0.52/0.92`。修复了掌尺寸增长参考挑选 bug（此前长时间蓄力后 growth 恒为0导致推手永远不释放）。仓库按用户授权改为 **public**（README 当前版本隐去测试邮箱；GitHub 历史提交仍含此前邮箱）；为规避 macOS arm64 Runner 排队并利用公开仓库免费标准 Runner，workflows 改到 `macos-15-intel`，自动选最新 Xcode 并安装 MetalToolchain，测试模拟器从 `xcodebuild -showdestinations` 选取。CI run #64（重跑 attempt 2）通过 **32 项测试**，`TestFlight upload` run #15 上传 **1.0 (15)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。一次偶发的 JSCore preflight 50ms 计时失败在 Intel Runner 重跑后通过。
> **仍未验证**：真机 Release/签名安装、相机与麦克风真实采集、Vision 识别效果、录制文件、相册保存、手势实测、性能和热/内存。本工程早先生成于无 macOS 的 Windows 工作区，模拟器编译不能替代真机验收。  
> 其他可重复检查：`project.pbxproj` 可被 OpenStep/pbxproj 解析器加载；3 个 `.fxpkg` 的 ZIP 结构与校验和有效；Hollow Purple 的 JavaScript 状态机用合成手部输入验证过蓄力/推出/单次发射/冷却防连发。  
> 下列“已实现”均指源码与资源已落入工程；**“待真机验证/未完成”不能视为通过验收**。

> 2026-12-25 **3D 模型库 M1 已交付（build 16）**：新增 SwiftData `ModelAsset`、磁盘包 `Models/<uuid>/model.usdz + thumb.png + manifest.json`、模型仓库对账、USDZ 直接入库、OBJ/STL 用 iOS18 `MDLUtility.convert(toUSDZ:writeTo:)` 转 USDZ、200MB/300k 三角面校验、名称去重、Quick Look 缩略图、重命名/复制/删除/设为默认/真实高度标定，以及“设置→3D模型”网格页和 Files/AirDrop `onOpenURL` 路由。CI run #69 通过 **36 项测试**（包含 4 项 ModelRepositoryTests）；`TestFlight upload` run #16 发布 **1.0 (16)**（`VALID`、`IN_BETA_TESTING`）加入内部组。归档时 GitHub 临时 Runner 的开发证书私钥不在 keychain，需通过 App Store Connect API 清理旧的自动生成 Apple Development 证书（本轮清到 0 张）后重试成功。**尚未实现**：GLB/glTF 转换（需要第三方解析器/后续接入）、自动网格减面与 LOD 生成（当前超 300k 直接提示拒绝）、OBJ 外部 MTL/贴图多文件导入、Object Capture 扫描（M2）、AR 圣诞树玩法（M3）和 M4 音频/触觉/性能降级。M1 的 UI 与真实 USDZ/OBJ 测试走真机/模拟器验证；扫描/AR/真机性能尚未验收。

> **历史记录（已回退）2026-12-25 Object Capture M2（build 17）**：当时曾新增 `ScanSessionController`、`PhotogrammetryReconstructor`、`ScanFlowView` 和模型库「扫描」入口；**2026-12-26 按用户最新决定彻底删除 App 内扫描与端上重建代码（删除后的首个构建为 build 22），不再提供该功能。**下面仅保留历史记录，不代表当前 App 能力。

> 2026-12-26 **AR 圣诞树玩法 M3 MVP（build 18）**：新增纯 Swift `ChristmasARStateMachine`（IDLE/HOLD/PLACE/GROW/DONE、0.3s 稳定、1.8s 生长、3s 后可重置、1s 冷却、无平面不落、太近/太远提示、抓取丢失取消）；新增 `ChristmasARController` + `ChristmasARView`（ARWorldTrackingConfiguration 水平平面检测、sceneReconstruction 网格遮挡/碰撞、environmentTexturing automatic、personSegmentationWithDepth/sceneDepth 请求、ARView raycast `.existingPlaneGeometry` 放置、`ARAnchor` 世界锚定、Vision 手部 30Hz 检测、模型掌心跟随、`Entity.load` 默认 USDZ、iOS18+ `GroundingShadowComponent`、高度 0.13m→2.2m 的 ease-out-back 生长与重置）；相机主页顶部新增「AR 圣诞树」入口，默认需要模型库有默认模型。CI run #79 模拟器测试与 generic iOS device 编译通过；`TestFlight upload` run #18 发布 **1.0 (18)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。**M3 仅 MVP，未完成/未验证**：手部世界坐标目前用固定 0.45m 深度 unproject（未消费 LiDAR sceneDepth）、掌心朝上仅启发式/未严格判定、手缓慢移开触发放置未实现（目前稳定后张开手掌触发，手丢失取消）；DirectionalLight 色温/强度驱动、真实接触阴影、伪倒影/planar reflection、Bloom/暗角、落地扩张环/粒子/绿光带/星星点亮/裂纹、音效/CoreHaptics 均留到 M4；真机 AR 帧率/热/内存/遮挡/跟踪均未验收。

> 2026-12-26 **M3 polish / M4 部分（build 19）**：AR 手部世界位置优先从 `ARFrame.sceneDepth` 的 Float32 深度图读取（按 Vision `.right` 与 landscape raw 的旋转关系逆变换采样；无 LiDAR 深度或无效时回退固定 0.45m）；新增 FPS EMA 与 HUD 显示、低电量/serious/critical 热状态自动降级（只把 Vision 手部频率从30Hz降到12Hz并显示“节能降级”，**未控制 ARView 显示帧率降到30fps**）；树顶自动附加金色发光小球，GROW>82% 时点亮。CI run #81 模拟器测试与 device 编译通过；`TestFlight upload` run #19 发布 **1.0 (19)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。**M4 仍未完成**：场景粒子/落地扩散环/泥土/绿光带/树顶真正星形发光体与 Bloom/暗角、DirectionalLight 色温强度驱动、伪倒影/planar reflection、CoreHaptics、音阶上行渐强、帧耗时/内存遥测与低电量30fps、真机3分钟热/帧率验收、深度采样正确性的真机验证都尚未做。

> 2026-12-26 **M4 部分交付（build 20）**：GROW 时新增地面绿色扩散光斑（用压扁的 Unlit 球体实现，随生长扩散并在约72%后关闭，**不是环形 mesh/无透明度渐隐**）、28 个上涌的黄绿小球粒子（Swift 逐帧驱动的 ModelEntity，不是 RealityKit `ParticleEmitterComponent`）、树顶金色亮点继续在>82%点亮；新增 `ChristmasFeedbackController`（AVAudioEngine 程序化 9 音上行正弦+泛音音阶，振幅随音符渐强；CoreHaptics 9 个逐渐增强的 transient；无内置音频资源，环境音频类别尊重静音键）并在 GROW 开始时触发、重置/关闭时停止。CI run #84 模拟器测试与 device 编译通过；`TestFlight upload` run #20 发布 **1.0 (20)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。**M4 仍未完成**：这些音效/触觉/粒子/光斑**未在真机听过或看过**；Bloom/暗角、DirectionalLight 色温强度驱动、伪倒影/planar reflection、泥土飞溅/绿光带/地面裂纹/真正星形 mesh、帧耗时与内存遥测、低电量30fps渲染、真机3分钟热/帧率/遮挡验收仍未做。

> 2026-12-26 **范围调整（build 22）——放弃 App 内扫描**：按用户最新指示，**不再内置扫描/重建**，只用其他 App 扫描并导出本地模型，再由 HandVFX 导入。已从工程与仓库删除 `ObjectCapture/` 全部 Swift 文件（`ScanSessionController`、`PhotogrammetryReconstructor`、`ScanSupport`）和 `Views/ScanFlowView.swift`，模型库标题栏不再有「扫描」按钮，扫描入口与 Object Capture 依赖完全移除；`ModelAsset.source` 的 `.scanned` 枚举只保留用于兼容旧数据。当前导入格式仍为 USDZ / OBJ / STL（外部 App 若导出 GLB/glTF/PLY，需要先转成上述格式；GLB/PLY 的直接导入尚未实现），真实高度仍用模型库的厘米标定。AR 玩法不受影响，仍从相机主页「AR 圣诞树」进入，默认需要先导入并设置默认模型。删除后的 CI run #87 模拟器测试与 device SDK 编译双通过；`TestFlight upload` run #22 发布 **1.0 (22)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。**仍未完成**：Bloom/暗角、DirectionalLight 驱动、伪倒影/planar reflection、帧耗时/内存遥测、真正的低电量30fps降级、真机完整验收。

> 2026-12-26 **build 23（虚式·茈优化 + AR 开始动作修复）**：参考用户提供的 7.36s 抖音录屏（仅作观感参考，不打包视频/素材）后做：① **手出镜头自动停止**——物理手连续缺失超过 `150ms` 且处于 GATHER/CHARGE 时取消状态、清空残留粒子/闪白/震动；很短（80ms）的识别抖动仍可容忍；已发射后的 RELEASE/FLIGHT/IMPACT 继续播完，不会被手离场截断。② **加强单手续力释放**：单手掌尺寸增长阈值 `0.10→0.065`、保持时长 `0.06s→0.045s`；另在捏合且已蓄力>0.12s 时，掌心速度 `>1.65` 也可触发。③ **空间扭曲增强**：蓄力/飞行阶段新增径向透镜拉拽 + 切向旋涡；冲击波 UV 位移从 `0.020/0.010` 增强到 `0.046/0.021`，加入扭转内场与引力井收紧，扭曲持续时间延长到约1.22s；HollowPurpleRenderer 的扭曲强度因子 `0.22→0.36`。④ **前置镜头方向修复**：前摄释放不再使用镜像画面里“手掌向镜头推送→径向放大向外”的速度方向，而是始终朝竖屏画面上方消失点（屏幕场景内）飞出；后摄也修复了掌心在画面中心时 fallback 方向为零向量导致球体不飞出的问题。⑤ **AR 掌心不出模型修复**：`ARFrame.displayTransform` 返回的视口坐标是归一化值，此前被当作点直接用于 raycast/unproject（导致世界点几乎无效）；现已乘 view bounds，并移除 unproject 失败时回退到相机原点的错误 fallback、按关节置信度补足手部 confidence、将 LiDAR 深度 clamp 到 0.22–0.95m、改用 miniRoot 显隐而非禁用 AnchorEntity、延长识别样本寿命到 0.5s。CI run #90 模拟器测试与 device SDK 编译通过；`TestFlight upload` run #23 发布 **1.0 (23)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。**以上为代码级修复与编译/合成状态机测试通过，仍需真机确认**：AR 掌心跟随、前后摄释放方向、手出镜头停止的体感、镜头扭曲强度与前方输出效果都未完成真机验收。

> 2026-12-26 **build 24（根据用户真机截图继续修 AR 掌心不出模型）**：用户 build 23 截图显示「手」指示为绿色、FPS 60，但 HUD 仍是 `IDLE · 等待手`。说明 Vision 已经识别到手，但状态机没拿到可用世界点/置信度：① 将 AR HOLD 的置信度门槛从 `0.45` 降至 `0.15`，并用手腕/中指根关节置信度均值补足 `VNObservation.confidence`；② `displayTransform` 的归一化输出改为自适应识别（正常乘 view bounds；若系统已返回点坐标则直接用），并 clamp 到视口内；③ `unprojectPoint` 失败时不再返回相机原位/直接丢弃，改为沿相机前方 depth 的安全落点（clamp 到 0.22–0.95m），保证至少有一棵起点小树显示；④ AR HUD 新增诊断行「手部置信度 x.xx · 3D 点已就绪/未就绪」，方便继续定位。CI run #92 模拟器测试与 device SDK 编译通过；`TestFlight upload` run #24 发布 **1.0 (24)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。**是否已在真机出现小树/是否跟随掌心仍待用户 build 24 实测确认**，不能把源码修复当作真机验收。

> 2026-12-26 **build 25（修复 AR 掌心小树闪烁）**：build 24 真机已能看到小树，但用户反馈托举时一直闪。已做三层稳定化：① `ChristmasARStateMachine` HOLD 容忍 `220ms` 的手/置信度短丢失，期间返回 `.updateMini(缓存掌心点)`，不再每丢一帧就 `.cancelMini` 下一帧又 `.spawnMini` 造成开关闪烁；超过 220ms 才取消。② `ChristmasARController` 对手部世界坐标做 EMA 平滑（α=0.22）、LiDAR 深度 clamp 到 `0.28–0.72m` 并 EMA 平滑（α=0.18），手部丢失时清空平滑状态。③ 微缩小树沿相机朝前方向前移 `8cm`，避免被 ARKit 手掌重建网格遮挡导致闪烁。CI run #94 模拟器测试与 device SDK 编译通过；`TestFlight upload` run #25 发布 **1.0 (25)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。**仍需真机确认闪烁是否完全消失**；平滑会增加约0.1s跟随延迟，若仍有轻微抖动可继续调低平滑/关闭手掌遮挡。

> 2026-12-26 **build 26（远程调试便利化）**：AR HUD 新增「复制诊断」按钮，一键写入系统剪贴板；报告包含 App build、模型名、当前 phase/hold/canPlace/fps/降级状态，以及最近约140条采样（约30秒；phase或手部可见性变化时立即记录，否则每0.25s一条），每条含时间、phase、手是否可见、置信度、viewPoint、平滑后worldPoint、depth、plane、held、place。用户粘贴发来即可远程判断是手检测、坐标映射、世界点、遮挡还是状态抖动。CI run #96 与 device 编译通过；`TestFlight upload` run #26 发布 **1.0 (26)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。本机为 Windows 且无 Xcode/usbmuxd/Apple Mobile Device 服务，无法像 macOS Xcode 那样通过 USB 直接 attach iPhone 调试器；可通过屏幕录制 + 复制诊断进行远程印证。

> 2026-12-26 **build 27（按 build 26 真机诊断修掌心闪烁）**：诊断显示 HOLD 期间 `hand=Y conf=1.00` 持续，phase 没有频繁抖回 IDLE，但 `vp` 大幅摆动、`depth` 多数帧被 clamp 到 0.28m 下限，世界锚点随之在 0.4m 深度范围跳动，且 `plane` 时有时无；主因是**掌面 LiDAR 深度不稳定 + HOLD 时小树被 ARKit 手掌重建网格间歇遮挡/深度排序**，不是 Vision 丢失。修复：HOLD/跟随阶段固定使用 `0.42m` 深度（不再用噪声较大的逐帧 LiDAR 采样），世界点 EMA 平滑从 `α=0.22` 降为 `α=0.16`，小树前移 `10cm`，并且 **仅在 HOLD 期间关闭 sceneUnderstanding `.occlusion`**（放置到地面后恢复遮挡）。CI run #98 模拟器测试与 device SDK 编译通过；`TestFlight upload` run #27 发布 **1.0 (27)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。**真机效果待用户确认**；若仍有闪动，下一步关闭 `.collision` 或改用屏幕空间锚点/自己渲染小树。

> 2026-12-26 **build 28（HOLD 小树改相机空间锚定，停止上方↔手掌跳动）**：build 27 诊断显示 `hand=Y conf=1.00` 持续、`vp` 已基本稳定在约(200,480)，但 `world.z` 仍在 -0.19…+0.20 之间跳（相机姿态/世界锚点重投影导致），说明手持微缩树不应跟随世界锚点。改为：HOLD 跟随阶段使用 `AnchorEntity(.camera)`，微缩小树根节点放在相机局部坐标 `smoothedCameraSpacePoint + (0, 0.035, 0.10)`（相机空间 x右/y上/−z向场景；固定深度0.42m，向镜头前移0.10m），位置在相机空间 EMA 平滑（α=0.18），不再使用 world anchor 驱动小树；放手后仍用世界空间 raycast + `ARAnchor` 放置最终圣诞树并恢复背景遮挡。CI run #101 模拟器测试与 device SDK 编译通过；`TestFlight upload` run #28 发布 **1.0 (28)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。**真机稳定性仍待用户 build 28 确认**；固定深度会牺牲一点真实深度感，但应消除上下跳动。

> 2026-12-26 **build 29（3DGS Metal 实时渲染验证探针）**：按 Mobile-GS 的「无排序、深度加权顺序无关合成」思路做了最小可运行验证（**仅探针，不是完整 Mobile-GS**）：新增 `Splat/`（`SplatGPU`、程序化等向高斯球 `SplatSample`、运行时编译 Metal `SplatShaders`、`SplatRenderCore` + `SplatLabController`）与 `Views/SplatLabView`；从 **设置 → 3DGS 实时渲染验证 → 打开 3DGS 性能探针** 进入，进入前暂停二维相机。GPU 每帧用 instanced quad 光栅化高斯（等向、3σ 半径），公式按 Eq.2–3 简化为 φ=1 的深度/尺度权重，两个 rgba16Float 附件分别累加 `Σc·α·w / Σα·w` 与透射率乘积 `∏(1−α)`，全屏 composite 与深色背景合成；**无 MLP 视角增强、无 SH 蒸馏/量化、无 tile、不排序**。HUD 显示 FPS、GPU 完成时间（command buffer gpuStart/End EMA）、CPU 提交耗时、原生 drawable 分辨率；可切 5k / 20k / 50k / 100k 高斯，自动相机环绕。新增 `SplatRenderTests`：样本数量/数值、运行时 Metal shader 编译、512² 离屏渲染可见像素（真实 Metal 管线 + MRT 混合）。CI run #103 模拟器测试（含新 Metal 测试）与 device SDK 编译通过；`TestFlight upload` run #29 发布 **1.0 (29)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。**这是性能探针，不代表真实 3DGS 资产/Mobile-GS 画质；iPhone 真机帧率与热稳定待用户实测反馈。**

> 2026-12-27 **build 30（真机探针结果与遥测修正）**：用户 build 29 真机截图/录屏（1206×2622）：20k 高斯 61.2 FPS / GPU 6.0ms / CPU提交0.1ms；50k 60.9 FPS / GPU 9.8ms / CPU0.1ms；100k GPU 33.4–45.4ms，显示的 FPS 28.6→44–45（其中 75.7/37.4 明显不自洽）。代码审查发现旧 FPS 是 draw 回调间隔的 EMA，当 GPU 慢于刷新时仍可能统计到排队提交，不代表实际呈现帧率。build 30 改为 **completion handler 统计每0.5s真实完成帧数**（实际完成帧率），并新增 **100% / 75% / 50% 渲染分辨率**分段控制（内部 drawable 缩放，再由 MTKView 呈现到屏幕），HUD 分别显示渲染分辨率与屏幕原生分辨率；切换高斯数或分辨率会重置统计，GPU 时间继续用 command buffer gpuStart/gpuEnd EMA。CI run #105 模拟器测试（含 Metal shader/MRT 测试）与 device SDK 编译通过；`TestFlight upload` run #30 发布 **1.0 (30)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。**初步结论**：该机（型号未知）在简化探针下 20k/50k 可到屏幕60fps（GPU 6.0/9.8ms），100k 全分辨率 GPU 33–45ms 超过16.7ms帧预算，不能称60fps；还需要用户用 build 30 测100k在75%/50%分辨率下的真实完成帧率与热稳定，并最终测与 ARKit/Vision 叠加后的预算。

> 2026-12-27 **build 30 真机复测（用户反馈）**：连续 3 分钟三档均未热降频——`100k @75%` 稳定 60fps / GPU 15ms / CPU 0.1–0.2ms；`100k @50%` 57–60fps / GPU 14.6–15.1ms / CPU 0.1–0.2ms；`50k @100%` 60fps / GPU 15ms / CPU 0.1–0.3ms。build 29 同机全原生 50k 曾为 60.9fps / GPU 9.8ms，说明 build 30 的完成帧率/GPU 计时统计更保守或队列语义不同，跨 build 的 GPU 绝对值不应直接比较；同一 build 内相对档位与用户观感（3分钟不降频、稳定60fps）才是结论依据。结论：**排序无关 OIT 的简化等向高斯探针在这台 iPhone 上，50k 全原生分辨率、100k 75%内部分辨率可稳定60fps且3分钟不热降；100k 50%反而只有57–60fps，不是更优档位**。15ms GPU 已用掉 16.7ms 帧预算约90%，尚未叠加 ARKit 相机、场景/平面、Vision 手部、ARView 及现有特效；因此这只是 splat 层的性能上限，不是 HandVFX AR 可流畅60fps的验收。下一步必须先做 ARKit+Vision+splat 叠加的预算测试，再考虑真实各向异性/MLP 资产。

> 2026-12-27 **build 31（ARKit + Vision + 3DGS 联合预算探针）**：新增 `SplatARLabController`、`SplatPostProcessBridge`、`SplatARLabView`，从 **设置 → 3DGS 实时渲染验证 → 打开 ARKit + Vision 联合探针** 进入。实际同时运行：`ARWorldTrackingConfiguration` + 水平平面检测 + environmentTexturing automatic + ARView 相机/场景 + Vision 手部检测（ARFrame.capturedImage，~30Hz 后台队列，仅检测存在/置信度）+ 3DGS 叠加；高斯在 **ARView.renderCallbacks.postProcess 的同一个 command buffer** 中渲染（两个 rgba16Float 附件累加颜色/权重与透射率，内部按100/75/50%分辨率渲染，再与 AR camera sourceColor 合成；相机相对物体位于前方3m）；HUD 的 **整帧 GPU ms、完成帧率、overlay CPU提交** 均包含/对应 ARView 整帧 command buffer，手部指示灯显示 Vision 状态；可切 5k/20k/50k/100k 与渲染分辨率。新增测试：overlay shader 编译函数存在、离屏 AR 背景保留+高斯覆盖有变化像素且角落背景不变。CI run #108 模拟器测试与 device SDK 编译通过；`TestFlight upload` run #31 发布 **1.0 (31)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。**该探针未启用 sceneReconstruction/遮挡、MLP、各向异性真实资产、现有二维特效或 AR 圣诞树手势，只测联合预算；真机结果待用户测试。**

> 2026-12-27 **build 32（联合探针真机结果 + AR后处理格式修复）**：用户 build 31 截图（1206×2622）：`100k @75%` AR帧率60.1 / 整帧GPU13.4ms / overlay CPU0.06ms；`100k @50%` 60.0fps / GPU5.6ms / CPU0.10ms；`50k @100%` 59.9fps / GPU13.2ms / CPU0.06ms；可见手时手部置信度1.00，用户反馈手部识别稳定。说明 **ARKit+水平平面+ARView相机+Vision手部+sort-free高斯叠加** 在纯预算探针上可到60fps，100k@50%还有明显余量；但截图中相机背景/颜色呈红黑通道错乱，原因是 overlay pipeline 固定写 `.bgra8Unorm`，而 ARView postProcess 的 targetColorTexture 可能是 HDR/扩展范围格式（或设备需要 bgra8 兼容视图），release 下不报错但输出错色。build 32 改为 **按 targetColorTexture 实际 pixelFormat 动态缓存 overlay pipeline**；非 apple2 设备用 `makeTextureView(pixelFormat:.bgra8Unorm)` 兼容输出；同时保留内部渲染分辨率缩放。CI run #110 模拟器测试与 device SDK 编译通过；`TestFlight upload` run #32 发布 **1.0 (32)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。**待用户用 build 32 确认红黑错色消失且性能不退化**；场景网格/遮挡、MLP、真实各向异性资产与现有特效仍未加入该探针。

> 2026-12-27 **build 32 真机复核（用户反馈）**：相机颜色已恢复正常（像素格式修复生效）；`100k @75%` AR 帧率60fps、整帧GPU15–16ms；`100k @50%` 60fps、整帧GPU12–13ms。build 31 同机曾显示100k@50% GPU5.6ms，build32 为12–13ms，说明跨版本 GPU 计时/格式管线开销有差异，但同一 build 下两档均稳定60fps。**联合基线结论**：ARKit+水平平面+ARView相机+Vision手部+等向3DGS后处理可保60fps；100k@75%只剩约0.7–1.7ms预算，100k@50%余量约3.7–4.7ms，后者更适合作后续玩法基线。尚未包含 sceneReconstruction/遮挡、MLP/各向异性真实资产、原有效果。下一步应先把 `sceneReconstruction=.meshWithClassification` + `.occlusion`（与现有圣诞树AR一致的配置）加入联合探针复测，再接入虚式·茈体积层/圣诞树真实高斯特效，不能把当前结果当作完整AR玩法验收。

> 2026-12-27 **build 33（联合探针重配置：网格重建 + 遮挡 + 深度 + 人物分割）**：`SplatARLabController` 新增 `heavyAREnabled`（默认开）与场景模式显示；重配置时在 `ARWorldTrackingConfiguration` 上启用 `sceneReconstruction = .meshWithClassification`（支持时）、`frameSemantics` 加入 `.sceneDepth` 与 `.personSegmentationWithDepth`（支持时），ARView `.occlusion` + `.collision`，仍保留 horizontal plane + environmentTexturing automatic + ARView 相机 + Vision 手部 + 3DGS 后处理；关闭开关则恢复 build 32 的轻配置并重置 AR 会话/统计。HUD 显示 `场景模式：水平平面+网格+深度+人物分割+遮挡`。CI run #113 模拟器测试与 device SDK 编译通过；`TestFlight upload` run #33 发布 **1.0 (33)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。**下一步需用户在重配置开/关下各测 100k@75%、100k@50% 的 AR 帧率与整帧 GPU，确认网格+遮挡后的真实余量；尚未接入虚式·茈/圣诞树真实高斯特效层。**

> 2026-12-27 **build 33 真机复核（用户截图）**：四个组合均为约60fps、手部1.00——**重配置 ON 100k@75%**：60.0fps / GPU12.4ms / 渲染905×1967，场景模式确认“水平平面+网格+深度+人物分割+遮挡”；**重配置 OFF 100k@75%**：60.0fps / GPU13.5ms / 水平平面+无遮挡；**重配置 OFF 100k@50%**：60.1fps / GPU13.0ms / 603×1311；**重配置 ON 100k@50%**：60.2fps / GPU11.0ms / 603×1311 / 全重配置。结论：该机在 `meshWithClassification + occlusion + sceneDepth + personSegmentationWithDepth + Vision手部 + 100k@75%或50%高斯` 下仍保持60fps，开重配置没有可见退化（GPU甚至略低，属测量/运行波动）；重配置已在真机上确认生效。**下一阶段**：可开始接第一个真实高斯效果层（优先虚式·茈释放烟雾/余烬，建议先20k–50k并限制总GPU <14ms），随后再上真实各向异性/MLP资产；当前仍未完成效果层集成，不能把探针性能当作完整玩法验收。

> 2026-12-27 **build 34（第一个动态高斯效果原型：虚式·茈余烬/烟雾层）**：在 ARKit+Vision 联合探针中加入效果模式——`SplatAREffectMode.orb`（静态球）与 `.burst`（余烬/烟雾，按钮「重新释放」触发，生命周期0.78–1.83s）；新增 `SplatBurstSample.generate(count:)`（紫蓝等离子烟 + 约12%橙/金色火星，随机初速度/上浮/切向旋涡/半径与透明度），`SplatGPU.rotation.xyz` 存速度、`w` 存寿命；Metal vertex 新增动态分支（阻力 `2.4`、上浮/重力、旋涡、sigma 随寿命扩张、透明度二次淡出），fragment 沿用等向 alpha 与深度权重 OIT；bridge/uniform 新增 `effectAge/effectActive`，静态模式 params.z=0 完全不变。新增测试 `testBurstSampleProducesDynamicGaussians`（20k/40k）。**注意：这是按钮触发的实验室效果原型，尚未接入虚式·茈真实手势状态机/相机渲染管线，也不是真实各向异性训练资产或 MLP。** CI run #116 模拟器测试与 device 编译通过；`TestFlight upload` run #34 发布 **1.0 (34)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。待用户用20k–40k + 100k@50%全重配置验收效果表现与 GPU/FPS。

> 2026-12-27 **build 34 真机结果（用户截图）**：动态高斯余烬/烟雾已可见且无颜色异常；均为重配置 ON（水平平面+网格+深度+人物分割+遮挡）——`100k @100%` burst：58.7fps / GPU15.6ms / render1206×2622（贴近16.7ms预算）；`100k @75%`：59.2–60.6fps / GPU12.3–12.9ms / render905×1967（约4ms余量）；`20k @100%`：61.2fps / GPU9.0ms / render1206×2622（约7.7ms余量）。视觉上能读到紫蓝色软雾与稀疏亮点，但还缺明亮能量核心、强对比的电弧/火焰边界与明确向外喷发的方向张力，更像半透明烟团而非参考视频的“虚式·茈”释放；当前仍是按钮触发、相机前3m、非真实手势/碰撞点驱动。结论：**预算允许把高斯余烬用作20k–40k局部特效层；100k@100% burst只剩约1.1ms预算不建议作为默认；100k@75%或20k@100%是稳妥档**。下一步是把余烬 origin 接到虚式·茈的 orb/release/impact 状态，先接入真实点击/手势触发，再提升核心亮度、阶段性喷射和红蓝电弧层；当前不宣称完整玩法完成。

> 2026-12-27 **build 35（真实虚式·茈管线接入高斯余烬/烟雾层）**：`HollowPurpleRenderer` 在原生虚式·茈最终 composite 后增加 Gaussian burst overlay：`SplatRenderCore`（24,000 个 `SplatBurstSample`，紫蓝烟+橙金火星）与 `splatBurstBuffer` 在 renderer 初始化时创建；当状态机处于 `.impact` 或 `.cooldown` 且 `impactAge < 1.86s` 时，先把原 HP composite 渲染到 `overlayInputTexture`，再以 `state.flightCenter`（impactCenter）为屏幕原点、以 `state.impactAge` 为生命周期、深度2.0m、55°视场投影执行 `encodeOverlay` 合成到最终输出；自动跟随真实释放→IMPACT 的状态，而不是按钮/计时器驱动。原 HP 状态机、手势释放、程序化冲击波/裂隙/粒子/光晕等未改；24k 高斯固定紫/蓝+少量橙金火星（未按本次 HP 的彩色参数或阶段改变颜色）。若 runtime shader 不可用则静默跳过 overlay，保留原有效果。CI run #119 模拟器测试与 device SDK 编译通过；`TestFlight upload` run #35 发布 **1.0 (35)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。**待真机验证**：真实手势释放后冲击点高斯烟雾可见性、观感（是否更像虚式·茈）、1080p/4K录制帧耗时与热稳定；本轮没有新增真机性能测量，不能把成功编译当作真机验收。

> 2026-12-27 **build 36（手离开自动停止覆盖全部特效阶段 + 高斯烟雾分层）**：用户 build 35 真机反馈：接入手势后高斯烟雾出现，但手离开屏幕后巨大紫色残效不消失、烟雾不像真实。状态机 `outOfViewGrace` 现在对**所有非 idle 阶段**生效（GATHER/CHARGE/RELEASE/FLIGHT/IMPACT/COOLDOWN 只要物理手缺失超过150ms就 `cancelGather → idle` 并清空粒子/闪白/震动/冲击状态）；已发射球也不再继续留效；同步修正回归测试（正常连续效果测试提供可见手；手丢失测试断言回 idle 且粒子清零）。外观上把高斯分成两层：约84%慢速低透明深紫/蓝烟（sigma 0.012–0.034、拖动0.75–1.3、寿命0.86–1.72s、透明度0.095–0.265、少量magenta混合），约16%快速细小高亮橙金/亮白火星（sigma0.0028–0.0076、拖动2.2–3.2、寿命0.48–1.23s、透明度0.64–0.94）；shader 的阻力改为读取每高斯 `scale.w`，不再固定2.4。CI run #122 模拟器测试与 device SDK 编译通过；`TestFlight upload` run #36 发布 **1.0 (36)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。**观感仍待真机用户确认**；本轮未做新的真机测量/视觉验收。

> 2026-12-27 **build 37（阻止虚式·茈自动循环播放 / 需手离场重置）**：用户 build 36 截图仍见持续扭曲与紫色特效。除“无手>150ms取消所有非idle阶段”外，发现另一个根因：完整循环 COOLDOWN→IDLE 后，若同一只手/误检手仍在 `hands` 中，下一帧会立即重新 GATHER→CHARGE→RELEASE→IMPACT，表现为特效不停重播。新增 `awaitingHandReset` latch：COOLDOWN 结束进入 idle 时置 true，只有收到 `hands.isEmpty` 才清除；之后必须有新的一次手出现才允许重新 GATHER。自动取消（无手）路径天然清空 latch；`reset` 清空。新增回归测试 `testHandMustLeaveAfterCooldownBeforeANewEffectCanStart`：完整释放后手仍在时持续 idle，手离场后再出现才可重新开始。CI run #124 模拟器测试与 device SDK 编译通过；`TestFlight upload` run #37 发布 **1.0 (37)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。**仍需真机确认彻底停止**；现在的UX是每次释放结束后需要把手移出镜头再重新举起才能启动下一次虚式·茈。

> 2026-12-28 **build 38（自动取消也进入手离场锁，彻底阻断取消后的立即重触发）**：用户 build 37 反馈“释放后马上抽手，动画播到一半消失，随后屏幕中间又出现紫色扭曲”。原因是 build37 的 `awaitingHandReset` 只在正常 COOLDOWN 结束设置；手离场触发的 FLIGHT/IMPACT 自动取消直接 `cancelGather→idle` 未上锁，随后任何迟到/误检的手样本都可立刻从 idle 开始新 GATHER→CHARGE（表现为中心再次出现紫色扭曲）。修复：自动取消路径也设 `awaitingHandReset=true`；新增 `handAbsentSince`，只有 `hands.isEmpty` **连续保持 450ms** 才解除锁；任何非空手样本会重置该 450ms 计时。也就是每次效果结束（正常或强停）后必须把手完整移出镜头约半秒，再次出现一只新手才可启动新效果；期间即使 Vision 短暂误检手也不会重启。回归测试 `testHandMustLeaveAfterCooldownBeforeANewEffectCanStart` 把空手重置窗口改为30帧（0.6s）验证。CI run #126 模拟器测试与 device SDK 编译通过；`TestFlight upload` run #38 发布 **1.0 (38)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。**需用户真机确认“抽手后不再二次出现紫色扭曲”**。

> 2026-12-28 **build 39（抽帧分析用户视频：加快离场判定 + 单手势方向固定向前上）**：对用户10.66s视频抽帧可见释放→IMPACT 时手仍部分留在画面中，之后手势下移成运动模糊的拳/指仍被 Vision 看到，直到约10.2s后手才基本离开，此时旧逻辑还需 `tracking age≤0.15` + `outOfViewGrace=0.15` 总共约0.3s才自动停，所以在用户看来紫色冲击仍持续很久；同时手部中心速度在单手掌心向镜头推动时呈径向/反向，`fire` 用它可把球甩向错误方向。build39：① `HollowPurpleConfig.outOfViewGrace` 0.15→0.08s；② `AppModel` 仅对原生HP把手部快照新鲜度从0.15→0.08s（脚本特效保持0.15）；③ `HollowPurpleStateMachine.fire` 对 **单手机制（前后摄都一样）** 固定朝屏幕上方消失点 `(0.5,0.16)` 飞行，不再用掌心中心径向表观速度（双手机制保留速度方向）；配合 build38 的取消即上锁 + 450ms连续空手才可重启。CI run #128 模拟器测试与 device 编译通过；`TestFlight upload` run #39 发布 **1.0 (39)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。**仍需用户实测**：若手完整离开镜头后仍超过约0.3s不消失，下一步应加手掌越界/靠边即停并开放HP调试日志；当前仅依据视频与代码路径推断，不是真机确认。

> 2026-12-29 **build 40（手掌离开安全取景区域即取消，不再等 Vision 丢手）**：用户 build39 截图仍有残留；结合视频可见手移向画面下方后，Vision 仍会把部分手指/拳当手返回，因此只依赖 `hands.isEmpty` 会延迟或永不取消。新增 `lastCenteredHandSeenAt`：主手只有掌心位于视口内缩 `5.5%` 的安全区域才刷新计时，否则视为离场；所有非 idle 阶段在该时间超过 `outOfViewGrace=0.08s` 时自动取消，**即使 hands 数组仍非空（边缘残手/模糊手指）也会停**。自动取消设置 `awaitingHandReset=true` + 清粒子/闪白/震动/impact/cooldown 覆盖；由于边缘残手仍是 hands 非空，450ms连续空手锁也不会解除 → 特效无法在边缘残手存在时重新开始。build39 的单手固定向前上飞行方向与80ms手部新鲜度保持不变。CI run #130 模拟器测试与 device 编译通过；`TestFlight upload` run #40 发布 **1.0 (40)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。**仍需真机确认**：手移向边缘后应在约80–160ms内停止；若掌心留在中央安全区（>5.5%边距）且仍能驱动手势，效果不会因“仅靠近边缘”被误停。**

> 2026-12-29 **build 41（阻止效果结束后自动重触发 + GPU叠加失败兜底）**：user build40 反馈爆炸后约1秒又出现扭曲闪电且不跟随手。两条可能路径同时封堵：① **单手重启必须重新张开手**：`reopenNeedsOpenHand` 在每次 COOLDOWN结束或自动取消时置真；即使450ms空手锁解除，重新出现的手若仍为捏合/半握/不完整（index-thumb tip间距 ≤ max(0.12, 手尺度×1.25) 或拇指不可用），`IDLE` 不启动新 GATHER；必须先呈明显张开手掌，再捏合；双腿/legacy dual mode不受此gating影响。首次启动前不要求（reopenNeedsOpenHand默认false）。② **Metal overlay失败兜底**：`HollowPurpleRenderer.render` 若 commandBuffer 状态不是 `.completed`（例如高斯 overlay pass 在设备上验证失败），立即置空 splatCore/splatBurstBuffer/overlayInputTexture 并递归重绘一次不含高斯层的原版虚式·茈，避免预览冻结在最后一帧闪电/冲击画面。build40 的掌心中央安全区（5.5%边距、80ms）和 build39 的向前上方向仍保留。CI run #132 模拟器测试与 device SDK 编译通过；`TestFlight upload` run #41 发布 **1.0 (41)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。**仍待真机验证**；若再出现，请进 设置→诊断日志 复制，以确认是状态重触发还是原生GPU帧冻结；已加两道保险。

> 2026-12-29 **build 42（诊断日志确认：根因是 idle 时残留 IMPACT uniform 仍触发 shader）**：用户日志显示 12:11:51.409 impact →52.242 cooldown →53.272 idle，之后无任何新 GATHER/CHARGE；但屏幕仍有扭曲闪电。代码审查发现 `HollowPurpleRenderState` 在 idle 时 `impactAge` 被设为 `0`，`impactStrength` 未在 `enterIdle` 清零，`makeUniforms` 仍把它写入 `u.gather.w` 和 `u.feedback.z`；shader 的 IMPACT 分支条件是 `impactAge>=0 && impactAge<1.35`，所以在 idle 以 age=0 **永远重绘整段 impact**（轨迹/闪电/裂纹），与手/手势无关。同样 `releaseAge` 在 idle 可能返回0触发 release shockwave。修复：snapshot 在非 release/flight/impact/cooldown 时把 `releaseAge=-1`，非 impact/cooldown 时把 `impactAge=-1`；`enterIdle` 清零 `impactStrength/releaseCharge/flash/shake`；`makeUniforms` 仅在 impact/cooldown 时向 `u.gather.w` 写 impactStrength、写 `u.feedback.z=impactAge`（否则 -1 或0）。同时单手释放后若保持捏合丢失（含拇指缺失/松开）超过100ms，flight/impact/cooldown 也取消并进入上锁。CI run #134 模拟器测试与 device编译通过。**TestFlight run #42 在 GitHub 排队后已运行成功（run #42 completed success，upload 完成）；App Store Connect build 42 状态 VALID，已加入内部组（IN_BETA_TESTING、autoNotify=true）。** 用户安装后应看到 idle 后不再有闪电/扭曲残影。

> 2026-12-29 **build 43（环境光第1步：离线扫描房间代理 + 世界空间点光源漫反射/遮挡原型）**：新增 `EnvironmentLighting/` 与 `Views/EnvironmentLightingLabView.swift`，入口 **设置 → 3DGS 实时渲染验证 → 打开环境扫描光照探针**。扫描阶段：ARWorldTracking + 水平平面 + `sceneReconstruction=.meshWithClassification` + `environmentTexturing=.automatic` + `sceneDepth`，HUD 实时显示网格锚点数/环境三角面数；点「完成扫描并点亮光球」时把当前 `ARMeshAnchor` 的顶点/法线/索引快照成一个冻结的 `EnvironmentMesh`（上限约80k三角面），转为 GPU buffer 并安装 `ARView.renderCallbacks.postProcess`。光照阶段：光球为世界空间点（初始在相机前方约1.7m，按轨道移动，紫色发光）；`EnvironmentLightingCore` 以半分辨率 G-buffer 渲染扫描网格的世界法线与世界位置（depth32 测试），全屏 shade pass 用实时相机颜色近似 albedo 计算 `albedo·orbColor·NdotL·1/(0.45+d²)·intensity` 漫反射叠加、接触衰减项，并在球投影像素采样 G-buffer 位置判断球是否在扫描网格后被遮挡（visible/occluded）。HUD 显示整帧完成 FPS、GPU ms（ARView 整帧 command buffer）和三角面数。**仅第1步原型**：无真实材质/albedo 扫描、无真实阴影贴图/可见性（除球自身遮挡）、无反射/SSR/环境探针、无光照探针网格、尚未接入虚式·茈/圣诞树，也没有把离线网格持久化到磁盘（只在本会话冻结）；未在真机验证观感/性能。新增 `EnvironmentLightingTests` 验证环境光 Metal shader 编译（所有函数）。CI run #138 模拟器测试与 device SDK 编译通过；`TestFlight upload` run #44（CFBundleVersion 43）发布 **1.0 (43)**（`VALID`、`IN_BETA_TESTING`）并加入内部组。**仍需用户真机测试**：扫描网格覆盖是否足够、白墙/桌面在光球经过时是否有紫光、光球被遮挡是否隐藏、半分辨率G-buffer与整帧GPU耗时。
> 2026-12-29 **build 44（环境光探针：光球固定从屏幕中央起始 + 拖动 + 距离滑杆）**：按真机反馈“紫球不明显、位置捉摸不透”，把环境光探针从自动世界轨道改为可控测试。`EnvironmentLightingLabController` 移除 `pathCenter/pathStart` 自动轨道，新增 `orbCameraPosition`（初始 `(0,0,-0.85)`，即当前相机前方 0.85m 的屏幕正中）；每帧用 `camera * orbCameraPosition` 求世界坐标，光球半径 `0.105→0.12`、颜色/强度 `(0.62,0.36,1.0,1.45)→(0.68,0.42,1.0,1.9)`，更亮更大。ARView 上覆盖透明手势层：`beginOrbDrag/dragOrb/endOrbDrag` 用拖拽位移沿相机右/上平面移动光球（z 深度由距离滑杆决定，位移按 `projection.columns.0.x/1.y` 换算）；`resetOrbToCenter()` 回到屏幕中央。面板新增 **光球距离 0.35–2.5m 滑杆**（改变时更新 `orbCameraPosition.z`）、**「光球回到屏幕中央」**、**「重新扫描环境」**，提示文案改为固定从屏幕中央出发、手指拖动、被网格挡住会隐藏。build 43 的扫描冻结网格、半分辨率 G-buffer、世界空间点光源漫反射与光球自身遮挡全部保留；仍为第 1 步原型，无真实 albedo/阴影贴图/反射/SSR，未接入虚式·茈/圣诞树，未真机验收。CI run #140（`704063e`）模拟器测试与 device SDK 编译通过；`TestFlight upload` run #45（`build_number=44`）归档上传成功，App Store Connect build 44 状态 **VALID**，已加入内部组（**IN_BETA_TESTING**、autoNotify=true）。**仍需用户真机测试**。
> 2026-12-29 **build 45（修复环境光 G-buffer 方向：改用 ARCamera 定向 viewMatrix）**：用户反馈深度/G-buffer 角度是横着的。根因：`ARCamera.transform` 是相机传感器原生坐标系，竖屏时与屏幕相差 90°，之前用 `simd_inverse(camera)` 构造 viewProjection，导致扫描网格的 G-buffer 相对相机画面旋转 90°、光照落在错误位置（横屏同样错位），且光球从“相机空间”到世界坐标的换算也用了未定向的 transform。修复：`EnvironmentLightingLabController.handleFrame` 改用 `frame.camera.viewMatrix(for: 当前界面方向)` 与 `projectionMatrix(for: 同一方向, viewportSize: arView.bounds.size)`；光球从定向视图空间到世界坐标改用 `simd_inverse(viewMatrix)`，拖动方向、光球屏幕位置、G-buffer、遮挡判断全部统一到屏幕方向坐标系。遮挡判断改为在 view space 比较深度（`-z`）与球 clip.w。`EnvironmentLightUniforms` 与 Metal `EnvUniforms` 新增 `viewMatrix` 字段；shader 新增调试输出（params.w：0 正常、1 深度（0.2–5m 由白到黑）、2 世界法线），面板新增 **G-buffer 检查：正常 / 深度 / 法线** 分段控件，便于真机核对网格方向与覆盖。CI run #142 重跑（attempt 2）模拟器测试与 device SDK 编译通过；`TestFlight upload` run #46（`build_number=45`）归档上传成功，App Store Connect build 45 状态 **VALID**，已加入内部组（**IN_BETA_TESTING**、autoNotify=true）。**仍需用户真机确认竖屏/横屏下 G-buffer 是否正立、拖动与光照位置是否一致。**
> 2026-12-30 **build 46（环境光第2步：材质分类 + GGX 高光 + 屏幕空间反射 + 光球镜像 + 屏幕空间阴影）**：按用户确认第1步效果后进入第2步。① 材质：`EnvironmentMesh` 读取 `ARMeshGeometry.classification`（可选 `ARGeometrySource`，每个 face 一个 `ARMeshClassification` UInt8，按 offset+stride 读取），为每个顶点写入 `(roughness, F0)`：table 0.27、floor 0.44、seat 0.62、window 0.09、wall/ceiling 0.88、door 0.55、其余 0.65；G-buffer 新增第三张半分辨率材质贴图（rgba16Float），`EnvironmentLightingMeshBuffers` 新增 materials GPU buffer。② 着色：原有漫反射/接触衰减之外，新增 **GGX 点光源高光**（D/G/F，roughness 可由 UI 整体缩放）、**屏幕空间阴影**（从表面向光球投影步进 8 步，与冻结网格 G-buffer 深度比较，被室内几何遮挡时 diffuse/specular 归零）、**屏幕空间反射 SSR**（12 步沿 G-buffer 深度步进，命中处采样实时相机颜色；因非金属 F0 约 4%，反射 ×3.5 增益以便在桌面可见）、**解析光球镜像**（反射射线与光球球体求交，光滑桌面/玻璃出现紫色光斑倒影）。③ UI：新增「镜面反射（GGX 高光 + 屏幕空间反射）」开关、「反射强度 0–2」、「粗糙度 ×0.3–2.0」滑杆；「G-buffer 检查」新增「材质」模式（灰度显示 1−roughness，越亮越光滑）；面板包入 ScrollView 以便横屏滚动。④ `EnvironmentLightUniforms`/Metal `EnvUniforms` 新增 `lightingParams`（x 反射开关、y 粗糙度缩放、z 反射强度），总 stride 208；新增 `testEnvironmentLightUniformLayoutMatchesShader` 测试并在 `EnvironmentLightingTests` 中编译全部 env shader 函数。CI run #145（`98130e8`）模拟器测试与 device SDK 编译通过；`TestFlight upload` run #47（`build_number=46`）归档上传成功，App Store Connect build 46 状态 **VALID**，已加入内部组（**IN_BETA_TESTING**、autoNotify=true）。**仍为近似原型**：粗糙度/F0 来自 ARKit 分类而非实测 PBR；无 cubemap/真实阴影贴图；SSR 与屏幕空间阴影只在当前屏幕内有效，受半分辨率 G-buffer 限制可能有锯齿/漏光；光球自身遮挡沿用原逻辑；未接入虚式·茈/圣诞树。**需要真机验证**：桌面/窗高光与倒影观感、桌面被球照亮时是否出现遮挡阴影、SSR 是否稳定、新增分支后的 FPS/GPU ms。
> 2026-12-30 **build 47（截图复核：修复 SSR 窗户块状“裂纹”伪影 + 光球起始距离自适应）**：用户 build 46 真机截图（正常/深度/法线/材质）显示：FPS 58–60、整帧 GPU 3.2ms（正常）/0.9ms（调试）、环境 19,859 三角面；深度/法线/材质调试视图可区分物体（窗户高光最亮、显示器/桌面为灰色、未扫到网格处为黑），材质分类工作。问题：正常模式窗户玻璃出现锯齿“裂纹/重复楼影”，且光球固定 0.85m 在小房间/靠窗时易被扫描网格挡住而不可见。修复：① ARKit `.window` 分类在 `EnvironmentMesh.materials` 第 3 通道标记 z=0（禁止 SSR），窗户保留 GGX 高光与解析光球镜像，但不再把实时相机画面二次投到玻璃上；墙/天花板也禁用 SSR。② `env_ssr` 从 12 步增至 20 步、步进更小（0.05m 起），加入命中法线朝向检查 `dot(hitN,R) < -0.02`、屏幕边缘渐隐，G-buffer 分辨率 0.5→0.75，SSR 增益 3.5→2.4。③ `EnvironmentMesh` 材质从 float2 改为 float4（x roughness、y F0、z SSR allowed），Metal/GPU buffer 同步。④ 光球起始距离用 `frame.sceneDepth` 中心像素估算：`orbDistance = clamp(centerDepth − 0.25, 0.35, 2.5)`，保证开始时位于中央表面前方不被遮挡；无 LiDAR 深度时回退 0.85m；提示文案更新。CI run #147（`2a0ac39`）模拟器测试与 device SDK 编译通过；`TestFlight upload` run #48（`build_number=47`）归档上传成功，App Store Connect build 47 状态 **VALID**，已加入内部组（**IN_BETA_TESTING**、autoNotify=true）。**仍需真机验证**：窗户“裂纹”是否消失、桌面倒影是否自然、初始光球是否可见、步进增加后的 FPS/GPU；尚未接入虚式·茈。
> 2026-12-30 **build 48（LiDAR 稠密深度光照 + 窗玻璃漫反射抑制 + 面板自动收起）**：用户 build 47 截图显示：像素级光照只落在稀疏扫描网格上，窗户/墙面出现锯齿硬边紫色色块（光照覆盖=网格覆盖），光球位于屏幕中央但被展开的控制面板遮住；FPS 59.5、GPU 2.9ms、环境 3,673 三角面。修复：① **稠密深度光照**：`EnvironmentLightingLabController` 每帧把 `frame.sceneDepth.depthMap`（LiDAR、R32Float、sensor 方向）复制到 Metal texture，并用 `frame.displayTransform(for:viewportSize:).inverted()` 把定向视口 UV 映射回深度图像 UV；`EnvironmentLightingCore`/shader 在 uniform control flow 中按投影缩放 `p00/p11` 重建 view→world 位置（新增 `worldFromView`），用屏幕空间导数求法线（按相机方向翻转），有效深度 0.08–6.5m。着色优先使用稠密深度位置/法线（扫描网格分类仍提供 roughness/F0/漫反射响应），网格 G-buffer 继续用于阴影/SSR 遮挡与调试视图；光球遮挡也优先用稠密深度（回退网格）。② 材质第 4 通道 `w` 作为漫反射响应：window 0.15、wall/ceiling 0.6、table 0.9、floor 0.85、seat 0.8、door 0.85，减少窗玻璃上的紫色漫反射色块。③ `env_light_visibility` 步进从 t=2/8 开始、bias 提到 max(0.04, 深度×0.03)，减少低模网格自遮挡细纹。④ **控制面板**：点亮光球后自动收起（onChange `isLightDemoActive`），顶栏右上新增眼睛/滑杆按钮可随时展开/收起；隐藏时底部小提示“控制面板已隐藏 · 点右上角按钮显示”，避免面板挡住屏幕中央的光球。⑤ uniforms 新增 `worldFromView`、`depthTransformX/Y`、`depthParams`，总 stride 320（测试更新）；`EnvironmentLightingCore.encode` 新增 depthTexture 参数（无深度时以 G-buffer 占位并由 `depthParams.x` 关闭）。CI run #150（`ddc13fe`）模拟器测试与 device SDK 编译通过；`TestFlight upload` run #49（`build_number=48`）归档上传成功，App Store Connect build 48 状态 **VALID**，已加入内部组（**IN_BETA_TESTING**、autoNotify=true）。**仍需真机验证**：光照是否平滑无硬边色块、窗户紫光是否合理、光球在收起面板后是否清晰可见、FPS/GPU，以及 LiDAR 深度映射在竖屏/横屏下是否与画面一致（若错位请反馈）；尚未接入虚式·茈。
> 2026-12-31 **build 49（稠密深度阴影、紫色不透明光球本体、调试视图显示 LiDAR 深度）**：用户 build 48 截图确认稠密深度光照生效（60.1fps、调试模式 GPU 1.3ms、20,471 三角面；紫色硬边块消失，桌面/窗得到连续光照），但仍有三个问题：① 光球在亮窗前纯加色过曝成白/粉光晕；② 桌面和窗户上残留细黑“裂纹”线条（来自 `env_light_visibility` 用稀疏网格 G-buffer 做阴影，在网格边缘产生自遮挡）；③ 深度/法线/材质调试视图仍显示稀疏网格，与实际光照使用的稠密 LiDAR 不一致。修复：① 阴影可见性改用稠密深度纹理（新增 `env_light_visibility_dense`，8 步沿 P→光球投影并映射到深度图 UV 比较深度）；无稠密深度时不再用网格阴影测试，消除网格边缘自遮挡黑线。② 光球改为不透明发光球体：`body = 1 - smoothstep(0.74, 1.0, rr)`，`ball = orbColor*(0.45+0.80*core)`，与 `saturate(result)` 按 body*0.95 混合，外部保留较小加色 halo（0.18）；光照强度从 1.9 降到 1.4，避免桌面/窗完全过曝。③ 调试：深度/法线模式优先显示 LiDAR 稠密深度重建结果（与光照同一数据），材质模式在无网格分类处显示默认 gloss 0.35，不再是黑色；底部说明更新。CI run #152（`42b6779`）模拟器测试与 device SDK 编译通过；`TestFlight upload` run #50（`build_number=49`）归档上传成功，App Store Connect build 49 状态 **VALID**，已加入内部组（**IN_BETA_TESTING**、autoNotify=true）。**仍需真机验证**：光球是否呈清晰紫色球体、桌面/窗黑线是否消失、调试视图是否覆盖全画面且与物体对齐；尚未接入虚式·茈。
> 2026-12-31 **build 50（缩小光球到 6cm、提亮球体；调试视图改为可读热力图/视图空间法线/伽马校正）**：用户 build 49 截图显示稠密阴影已消除桌面/窗黑裂纹，正常模式 60.2fps / GPU 4.1ms、调试 1.5–1.7ms、环境 21,325 三角面；但光球（半径 0.12m、距相机仅 0.53m）在画面中占据过大且颜色偏暗/遮挡，深度/法线/材质调试因直接向 sRGB 目标写入线性值而整体发白、对比度低。修复：① 光球半径 0.12→0.06m（`orbPositionRadius.w`），球体颜色 `orbColor*(0.55+0.85*core)` 提亮；光照强度保持 1.4，解析反射使用同一半径。② 调试可视化：深度改为 0.2–4.0m 热力图（近=黄橙、中=洋红、远=蓝，输出前做 sRGB 线性化）；法线改为视图空间 N*0.5+0.5 并线性化，朝向相机的面显示标准蓝色、平面方向更易辨认；材质 gloss 也做 sRGB 线性化（窗玻璃接近白、默认粗糙度中灰）。③ 底部说明更新。CI run #154（`ee5d74d`）模拟器测试与 device SDK 编译通过；`TestFlight upload` run #51（`build_number=50`）归档上传成功，App Store Connect build 50 状态 **VALID**，已加入内部组（**IN_BETA_TESTING**、autoNotify=true）。**仍需真机验证**：0.53m 时光球大小/紫色可读性、调试热力图与法线是否清晰、性能（正常 GPU 4.1ms、60fps）。尚未接入虚式·茈。
> 2026-12-31 **build 52（AR 烟花：扫描环境 + 可拖动地面落点 + 喷泉烟花 + 动态光照/阴影/反射）**：按用户新需求优先实现，参考 4 秒视频（地面喷泉烟花：银白/金色火星柱、顶部烟云、底部暖橙地面光）。入口 **设置 → 3DGS 实时渲染验证 → AR 烟花（先扫描环境）**，新增 `Fireworks/FireworkSimulation.swift`、`Fireworks/FireworksLabController.swift`、`Views/FireworksLabView.swift`。流程：AR 扫描（水平平面 + `meshWithClassification` + `sceneDepth`）→「完成扫描，选择烟花落点」→ 画面出现黄色环形地面落点（初始在镜头下半部沿水平平面/稠密深度寻找）→ 手指在画面上拖动即可沿地面移动（优先 `existingPlaneGeometry`/`estimatedPlane` 水平面射线，回退 LiDAR 深度反投影、再回退相机下方 1.35m 水平面）→ 点「烟花播放」。烟花模拟：喷泉火星 880/s（0.85–2.15s 寿命、重力/阻力、速度拉伸拖尾、闪烁）、银白/金/橙金三色、5.5% 长寿命橙色余烬、3/s 烟云 puff（上升/扩散/衰减）、底部暖橙光斑与点火闪白；顶部无球形爆发（与参考视频一致的喷泉型）。渲染：新增 `FireworkOverlayBuffers` 与全分辨率 rgba16Float overlay pass（预乘 alpha 混合，先烟后火星；每实例 64 字节 `FWParticle`/`FireworkParticle`，`fw_particle_vertex/fragment`），火星/余烬/烟在片元中按 LiDAR 稠密深度做遮挡；overlay 合成到最终画面，SSR 采样 `sourceColor+overlay` 使光滑表面能倒映烟花；新增三盏动态点光（暖橙底部、金色中段、浅金顶部，带淡入淡出与闪烁）走同一套漫反射+GGX 高光+稠密深度阴影+材质分类管线；`EnvironmentLightUniforms` 增加 3 组火灯光 + `frameParams`（stride 320→432），新增 `FireworkSimulationTests`、`testFireworkParticleLayoutMatchesShader`，更新 `EnvironmentLightingTests` 检查新 shader 函数。CI run #158（`55c4d0f`）模拟器测试与 device SDK 编译通过；`TestFlight upload` run #53（`build_number=52`）归档上传成功，ASC build 52 状态 **VALID**，已加入内部组（**IN_BETA_TESTING**、autoNotify=true）。**未真机验收**：需重点确认——落点拖动是否始终贴合地面、光点大小/颜色、烟花火星柱/烟云观感与持续时长、三盏动态光是否真实照亮桌面/墙面、桌面高光与镜下反射、LiDAR 遮挡是否正确、FPS/GPU（预计粒子+3 灯步进比环境光探针更重）。已知限制：仅喷泉型烟花（无升空/球形爆炸）、无音效/触觉、烟为屏幕朝向 billboard（非体积光）、反射为屏幕空间近似（非光线追踪镜子）、未接入录制/虚式·茈、扫描后网格冻结不随场景更新。
> 2027-01-01 **build 53（烟花真实感：细火星、拖尾光晕、冷却色、烟云重做）**：用户真机录屏（build 52，约 60fps / GPU 3.8–5.1ms）显示性能没问题，但火星被绘制成数十像素的粗大白色圆角块（像撒米粒），缺少细丝、拖尾与柔和光晕，烟云不明显。改进：① 火星发射 880→**1500/s**，尺寸三档：78% 0.8–2.2mm、17% 2.2–3.8mm、5% 4–6mm；喷流 70% 窄锥（横向 0.01–0.16）、20% 中、10% 宽，速度按锥分档 2.8–5.4 / 2.2–4.2 / 1.5–3.0 m/s，寿命 0.7–1.9s；余烬 4.5%、1.4–3mm、2.0–3.6s；粒子上限 5000。② 着色：火星 quad 宽度×2.2 以容纳光晕，核心 `exp(-(x²*4 + y²*26))` + 光晕 `0.10*exp(-(x²*1.1 + y²*2.6))`；拖尾时间 0.03→0.018s；随寿命从白/金冷却到橙色；保留闪烁。③ 烟雾 4/s，初始半径 0.06–0.12m、增长 0.40/s、寿命 2.5–4.0s、暖白 (0.82,0.80,0.78)、透明度 0.09–0.16，靠近火源偏暖、旧烟变灰；按相机距离从远到近排序绘制。④ 光斑 0.62→0.18m、alpha 0.9→0.45；点火闪白 0.7→0.18m、0.45→0.30s；落点标记 0.075→0.025m。三盏动态光/阴影/SSR 不变。CI run #160（`9460f62`）模拟器测试与 device SDK 编译通过；`TestFlight upload` run #54（`build_number=53`）归档上传成功，ASC build 53 状态 **VALID**、已加入内部组（**IN_BETA_TESTING**、autoNotify=true）。**仍需真机验证**：细火星与拖尾的观感、烟云是否自然、颜色/密度是否接近参考视频；若仍显得不真实，可继续调光晕强度、火星密度与喷流形状。
> 2027-01-01 **build 54（启动容错修复：SwiftData 损坏自动重建 + 相机重试加固）**：用户反馈打开 App 即提示“这项操作无法完成”、无法操作。build 52→53 实际只改了烟花粒子/着色器，没有改启动路径，因此按运行环境问题做容错：① `EffectRepository`/`ModelRepository` 在 SwiftData 存储打开失败时，把旧存储文件（含 -shm/-wal）移到 `StoreRecovery`/`Recovery` 备份目录并自动重建；仍失败则改用内存存储继续运行，不再阻断 App；磁盘上的特效包/模型/录制不受影响。② `AppModel.bootstrap` 在存储/内置效果初始化失败时不再提前返回：相机、设置仍可使用并显示具体错误；若 bootstrap 过程中 fetch/save 失败，会隔离默认 SwiftData 存储并重建一次，成功后提示“本地特效库已自动重建”。③ 相机启动失败重试从 2 次 0.9s 提升为 4 次（1.0/1.4/1.8/2.2s），从 AR 功能返回后的相机重启等待 0.5→0.9s，提示中增加关闭占用相机 App / 重启设备 / 检查权限的建议。④ 新增 `EffectRepositoryRecoveryTests` 与 `ModelRepositoryTests.testCorruptSwiftDataStoreIsBackedUpAndRebuilt` 两个损坏存储恢复测试。CI run #162（`93c25d9`）通过；TestFlight run #55（`build_number=54`）上传成功，ASC build 54 **VALID**、`IN_BETA_TESTING`、autoNotify=true。**待用户确认真实提示文字/截图，以判断是相机还是存储/效果初始化问题**；烟花视觉仍为 build 53 版本。
> 2027-01-01 **build 55（截图定位：错误来自相机被其他 App 占用；相机错误提示中文化）**：build 54 真机截图显示 App 已进入“原始相机”界面，红色横幅来自 `cameraMessage`（相机启动失败），灵动岛显示微信通话并占用摄像头；并非 SwiftData/特效库报错。原因：iOS 同一时间只允许一个 App 使用摄像头，微信等 App 正在视频通话（即使最小化/悬浮窗）时，AVFoundation 返回 NSError，localizedDescription 为“这项操作无法完成”，`CameraController` 原样显示。修复：① `sessionRuntimeError` 与 `configureSession`（`lockForConfiguration`/`AVCaptureDeviceInput` 失败）统一加入可操作提示：“摄像头可能正被其他 App 占用（如微信视频通话），请结束通话或关闭视频后点重试”；`AVError.mediaServicesWereReset` 单独提示；② `sessionWasInterrupted` 按 `AVCaptureSessionInterruptionReasonKey` 区分 video/audio in use by another client、多前台、后台、系统压力，分别给出中文指引；③ 保留 build 54 的 SwiftData 自动恢复、bootstrap 容错（相机/设置始终可用）和 4 次相机退避重试。CI run #164（attempt 2，`ab47b6f`）通过（模拟器测试 + device SDK）；`TestFlight upload` run #56（`build_number=55`）上传成功，ASC build 55 **VALID**、`IN_BETA_TESTING`。用户侧立即恢复：结束微信视频通话（或在通话中关闭摄像头/切语音），再点“重试”或重开 App。
> 2027-01-02 **build 56（烟花：烟云加强、柱状柔光、播放时自动收起面板）**：用户 build 53/55 录屏显示细火星/拖尾已接近参考，但烟云几乎不可见、亮柱缺少泛光、底部控制面板遮住底座与地面光。改进：① 烟云 4→5 puff/s，初始半径 0.08–0.16m（原 0.06–0.12）、膨胀 0.40→0.34/s、寿命 2.6–4.0s、冷灰白 (0.74,0.75,0.78)、不透明度 0.14–0.24（原 0.09–0.16）、起始高度 0.4–1.3m、更宽扩散，近火源偏暖→旧烟冷灰，并按相机距离从远到近排序。② 新增 4 层随风摆动的白金色柱状柔光（height 0.32/0.78/1.24/1.70m，半径 0.16–0.22m，alpha 0.045–0.10×包络×闪烁）叠加在喷泉柱上模拟 bloom/体积辉光；底部橙色光斑/点火闪白保留。③ `FireworksLabView` 控制面板在播放时自动隐藏，只保留底部“烟花播放中 · 点右上角按钮显示控制”胶囊；顶部新增眼睛/滑杆按钮随时展开收起；播放结束自动恢复面板。火星/拖尾/冷却色保持 build 53。CI run #166（`55e4cb2`）模拟器测试与 device SDK 编译通过；`TestFlight upload` run #57（`build_number=56`）上传成功，ASC build 56 **VALID**、`IN_BETA_TESTING`。仍需真机看烟云/辉光是否自然；烟为屏幕朝向 billboard（非体积光）。
> 2027-01-02 **build 57（AR 烟花：精简界面 + ReplayKit 录制保存相册）**：按用户要求“加录制功能、省略 UI、保留移动和播放烟花”。① 界面精简：`FireworksLabView` 移除 FPS/GPU/网格面数、长说明和文字版重新扫描按钮；未扫描完成时只有“缓慢移动手机扫描房间 3–10 秒”与「完成扫描」；扫描后顶部仅保留关闭、刷新（重新扫描）与红色录制图标，底部仅保留一行“拖动画面中的黄点选择地面位置”和「烟花播放」；播放时底部控件自动隐藏；录制时顶部栏/标题全部隐藏，仅显示底部「停止录制」（未播放时同时显示「烟花播放」）；黄点拖动手势始终保留。② 录制：`FireworksLabController` 新增 `toggleScreenRecording()`，用 `RPScreenRecorder.shared().startRecording` 录制屏幕（不启用麦克风/前置摄像头），停止时 `stopRecording(withOutput:)` 写入临时 `.mov`，再用 `PhotoSaver.saveVideo` 保存到相册；成功提示「已保存到相册」，失败显示错误。录制内容是最终 ARView 后处理画面（含烟花、动态光、阴影、反射），不是原始相机；录制期间仍可拖动黄点（未播放时）并触发「烟花播放」；退出页面若仍在录制会安全丢弃。③ 新增状态 `isScreenRecording`、`isSavingRecording`、`recordingNotice`。CI run #168（attempt 2，`7b46b03`）通过；`TestFlight upload` run #58（`build_number=57`）上传成功；ASC build 57 **VALID**、`IN_BETA_TESTING`。**未真机验证**：ReplayKit 真机录制清晰度/帧率、相册保存权限流程、录制画面中会保留底部小型「停止录制」按钮（其余 UI 隐藏）；如需要“零 UI”录制可再加自动停止或倒计时方案。
> 2027-01-02 **build 58（烟花规模/时长扩大 + 地面平面反射）**：用户反馈帧率没问题，但烟花量偏小、持续时间和范围不够，且火花落地没有反射（录屏场景为反光瓷砖走廊）。改进：① 规模/时长：喷泉持续时间 4.2→**6.5s**；火星发射 1500→**2400/s**，上限 5000→9000；锥角更宽（60% 横向 0.01–0.20、25% 0.20–0.50、15% 0.50–1.10），速度分档 3.2–6.8 / 2.5–5.0 / 1.7–3.6 m/s；寿命 0.80–2.10s；火星略增大；余烬概率 4.5→5.5%、1.6–3.4mm、2.2–4.0s；烟云 5→6/s、寿命 2.8–4.5s、起始高度/扩散加大；柱状柔光加到 5 层（至 2.45m）；三盏动态光强度/高度调整（底 2.0、柱 0.8m/1.7、顶 1.9m/1.4）；初始落点优先画面下部，避免走廊里默认落点太远。② 反射：新增 `fw_mirror_vertex/fragment` 与 `fireworkMirrorPipeline`，把火花/余烬/柔光按放置水平面 y 做镜像；在地面像素用稠密 LiDAR 深度（回退冻结网格位置）判断是否落在该平面，用网格材质 gloss×1.25 控制强度，镜像略放大/柔化模拟粗糙反射；在 overlay pass 中于烟之后、真实火星之前绘制，因此遮挡关系正确；只反射火花/余烬/柔光，不反射烟/落点/闪白。③ 火花落地反弹 1–2 次（速度阻尼 0.30、水平 ×0.55），在地面短暂滑落后消失，使地面反射更连续。④ uniforms 新增 `mirrorParams`（stride 432→448）；测试检查 mirror shader。CI run #170（`57c1cc6`）通过；`TestFlight upload` run #59（`build_number=58`）上传成功，ASC build 58 **VALID**、`IN_BETA_TESTING`。**未真机验收**：量/范围/时长观感、地面/桌面反射是否贴合真实表面（仅放置平面；其它镜面不适用）、性能（粒子增加 + 镜像绘制；用户此前 GPU 约 9–10ms）。
> 2027-01-02 **build 59（烟花反射改为材质+菲涅尔驱动，不再像镜子）**：用户反馈 build 58 反射存在但太假、像整面镜子，应根据地面材质决定强度。本次只改镜像反射：① 不再使用固定 `gloss×1.25`，改为 `fresnel = F0 + (1−F0)(1−NdotV)^5`（水平面法线向上，`NdotV=V.y`，斜看/远处增强、俯视减弱；F0 取材质分类值） × `pow(1−roughness, 1.4)` × 1.6；② ARKit 网格分类 roughness/F0 控制强度（无材质回退 rough 0.60、F0 0.04）；地板默认 roughness 0.44→**0.52**（更哑光）；③ 粗糙度控制模糊：镜像 quad 放大到 **2.4×**，片段 `uv = in.uv / mix(0.62, 1.9, rough)`，越粗糙越宽越柔；④ 仍只作用于放置点所在的水平面，只镜像火花/余烬/柔光；反射亮度和 alpha 同时按材质强度缩放，真实火花/烟/地面遮挡关系不变；⑤ 粒子数量/时长/录制/精简 UI 不变。CI run #172（attempt 2，`a8b1f67`）通过；`TestFlight upload` run #60（`build_number=59`）上传成功，ASC build 59 **VALID**、`IN_BETA_TESTING`。**仍需真机验证**：反射强度/模糊是否更像真实瓷砖；ARKit 分类无法精确区分抛光砖与哑光砖，如需要可加“地面反射强度”手动滑杆或基于相机画面的光泽估计。
> 2026-12-31 **build 51（调试视图小修：深度热力图对数映射 + 标题阴影）**：深度热力图从 0.2–4m 线性映射改为 `log(max(depth,0.2)/0.2)/log(20)`，近景房间（0.3–1m）也能看出颜色差异；顶栏标题/副标题加黑色投影，在亮窗前仍可读。CI run #156 通过；TestFlight run #52（`build_number=51`）上传成功，ASC build 51 VALID、IN_BETA_TESTING。

## 1. 当前实现范围

### 已实现（源码层）

- **相机**：后置默认、前后切换、1080p/4K × 30/60 支持探测；`AVCaptureSession` + `AVCaptureVideoDataOutput`，`alwaysDiscardsLateVideoFrames = true`；连接旋转角、前摄镜像；按所选媒体格式设置摄像头；麦克风输入通过 `AVCaptureAudioDataOutput`。
- **识别**：Vision 手部 21 点（最多 2 只手）、人脸边界与分组合成关键点、人体骨架、人像分割；Core Image 缩放至长边 ≤1280 / 短边 ≤720 后交给复用的 `VNSequenceRequestHandler`；输入带时间、置信度与 150ms 过期判定。
- **深度**：当清单声明 `depth` 权限、使用后摄且当前视频格式可用时，优先选择 `.builtInLiDARDepthCamera`，通过 `AVCaptureDepthDataOutput` 获取深度，转换为 Float32 米制深度缓冲并降采样为 32×24 网格（`source = "lidar"`，`metric` 按系统 accuracy 标记）。前摄、非 LiDAR 设备或格式不支持时自动保留 `estimated2D` 相对深度回退；`estimated2D` 为 16×16、`metric = false`，无可用主体时为 `none`。
- **Metal 管线**：相机/特效 pass → 宿主粒子 pass → 后处理 pass；Bloom、色散、屏幕扭曲、抖动由 `post.*` uniform 驱动；预览与录制使用**同一帧渲染输出**，只是目标尺寸不同（预览 1080p，录制 1080p/4K）。
- **脚本运行时**：每个效果独立 `JSContext`；`export function` 被受控去掉；只注入 `ctx` 纯 JSON 数据与 JS 侧命令队列；锁定 `eval/Function/WebAssembly/fetch/…`；**源级拒绝显式 `while/for/do` 与模板字符串**（常见恶意无限循环在加载前失败）；`onFrame` 4ms、`setup` 50ms 的看门狗 + 返回后测时（加载预检同时检查首帧 4ms）；每帧命令计数与数值/颜色/资源白名单校验；超时/错误会丢弃命令并停止应用。
- **内置效果**：`Resources/SampleEffects/` 下三个完整 `.fxpkg`：
  - `hollow-purple.fxpkg`：双手食指聚拢保持 0.30s → 蓄力 → 双掌快速推出（相对位移/速度 + 分离滞回）→ 一次发射；0.80s 冷却 + 脱离姿态 0.25s 才允许重新蓄力；粒子、Bloom、色散、扭曲、抖动与打包音频。
  - `neon-outline.fxpkg`：人像分割纹理 + Metal 边缘采样生成霓虹轮廓。
  - `star-mask.fxpkg`：人脸边界/roll 驱动星轨面饰，脚本生成星屑粒子；粒子引用包内 `textures/spark.png` 图片纹理。
- **效果库**：SwiftData 保存元数据、启用状态、参数记忆与草稿；首次启动安装内置包；复制（新 ID）、重命名、删除、恢复内置、启用/禁用；导出只包含有效包内容。
- **导入校验**：归档 ≤20MB、解压总量 ≤80MB、单文件 ≤32MB、≤512 条目、压缩比门限、链接/分卷/加密/重复路径/大小写碰撞拒绝；固定文件白名单；资源扩展名与魔数；manifest 未知字段拒绝；JS 语法与 Metal 编译预检；暂存 → 确认 → 原子移入。
- **系统集成**：导出 UTI `com.handvfx.fxpkg`（`public.zip-archive`）与文档类型；`.onOpenURL` 接收“用 App 打开”；系统分享面板；从“文件”选择。
- **参数面板**：按 manifest 自动生成 float 滑杆、bool 开关、color 选择器；下一帧生效；按效果防抖写入参数记忆；重置默认；导出不带走本机当前参数。
- **编辑器**：等宽 `TextEditor`、常用符号快捷栏、草稿自动保存、`保存并重载`；候选脚本先在隔离上下文执行 setup + 空帧预检；语法/运行时失败保留上一有效版本并显示错误；超时按保护逻辑处理；支持放弃草稿并恢复有效版本。
- **录制与相册**：HEVC 视频 + AAC 麦克风音频，`AVAssetWriter`；录制停止后把本次 `playSound` 的音频按触发偏移通过 `AVMutableComposition`/`AVAssetExportSession` 混入成片（失败保留原声）；计时、停止、封装、可播放性前检查、`PHPhotoLibrary` **仅添加**写入；保存失败保留本地成片并可重试；切后台/中断/权限变化停止并收尾。
- **权限与审查模式**：相机按需请求；麦克风首次带声录制前请求，拒绝提供“去设置/静音录制/取消”；相册仅添加；设置页权限状态；“仅内置特效”本地审查模式（停用用户脚本、隐藏/禁用导入编辑入口、保留数据）。
- **隐私**：`Resources/PrivacyInfo.xcprivacy`（不追踪、不收集、仅 UserDefaults CA92.1）；`Info.plist` 三条中文用途文案；无账号、无后端、无广告/分析 SDK、无自建上传通道。
- **测试**：`Tests/` 下 8 个 XCTest 文件（共 19 项）：manifest 拒绝规则、ZIP 往返与非法包、内置包导出/检查/复制/SwiftData 往返、循环禁用静态校验、用真实 `hollow-purple.fxpkg` 的 JS 驱动状态机测试、音效混流集成冒烟测试、实际图片纹理粒子在 Metal 宿主着色器上的渲染回读测试，以及米制 Float32 深度缓冲降采样测试。

**R-01 状态（V1.1 决策）**：已按产品选择的“小改方案”关闭为**风险接受项**——验收口径是静态禁用显式循环/模板字符串的受限脚本子集、命令配额、4ms 墙钟预算检查与看门狗停用；**不承诺对任意 JavaScript 强制抢占**。PRD 已同步发布 V1.1 决策修订稿。下列表只列仍待关闭或待真机验收的项目，不得宣称为已完成真机验收。

### 仍需真机验收或尚未关闭的部分

| 项目 | 当前状态 | 影响 / 下一步 |
|---|---|---|
| **LiDAR 米制深度** | 已实现采集/转发源码：`depth` 权限触发后摄优先使用 `.builtInLiDARDepthCamera` + `AVCaptureDepthDataOutput`，转换并降采样 32×24 米制网格；无硬件或格式不匹配回退 `estimated2D`。合成 Float32 深度缓冲的降采样测试已在模拟器通过。 | **真机未验收**：iPhone 18 Pro 上的实际相机格式选择、深度/视频时间同步、旋转后的 32×24 坐标、数值精度与帧率仍需实测；因此 `TRK-03` 不能仅凭模拟器测试宣称验收通过。 |
| **特效音效混入录制成片** | 已实现录制后混流：录制中把触发的内置音频按相对首帧偏移排队；停止后由 `AudioPostMixer` 用 `AVMutableComposition` + `AVAssetExportSession` 复制视频/麦克风轨并插入音效轨，混合失败回退原声文件。模拟器集成测试已通过。 | **真机未验证**：真实麦克风轨、实际手势触发时序、HEVC 4K 导出耗时、长录音大量音效与存储/热影响仍需测试；该实现会重编码成片，尚未做性能验收。 |
| **粒子贴图** | 已实现：`spawnParticle.texture` 的已声明图片由 `MTKTextureLoader` 载入宿主粒子着色器（最多 4 个图片槽）；内置星轨面具已使用 `textures/spark.png`。模拟器回读测试确认纹理路径能产生非黑输出；同时修复了粒子 alpha 双重乘算与加法混合未预乘的问题。 | **真机未验收**：GPU 画面是否正确/美观、透明边缘、4K 下纹理采样性能和不同图片格式仍需实机确认。 |
| **性能/热/内存目标** | 未测。当前帧桥接/录制在 main actor 上做较多工作，不应假定达到 1080p60、4K60 零丢帧、CPU<60% 或 10 分钟热稳定。 | 真机 Release + Instruments 基线，随后把帧处理、脚本快照、编码移出主线程并池化资源。 |
| **真机生命周期细节** | 有权限拒绝、中断通知、后台收尾、两轮相机自动恢复；未做真实来电/控制中心/旋转矩阵的完整测试。 | 按 AC-12 真机回归；尤其核对 `videoRotationAngle` 与接口方向/前后摄的组合。 |
| **动态 `effect.metal` 审核边界** | 已有本地源码编译、仅用于固定渲染模板和审查模式；是否被 App Review 视为可执行动态代码仍有风险。 | 提交前按最新 2.5.2 与法务意见确认；必要时把自定义 shader 限制为更保守模板。 |
| **P1 可选项** | 无障碍细化、动态字体全覆盖、草稿文件系统镜像（当前草稿在 SwiftData 字段）、App Store 文案最终稿等未展开。 | 按用户要求后补；不影响本轮必要链路优先。 |

## 2. 构建

### R-01 已决记录（V1.1 小改方案，风险接受）

当前 JSC 运行时的保护是：独立上下文/队列、循环与模板字符串静态拒绝、命令配额、每帧 4ms/初始化 50ms 预算检查、超时后停止应用并禁用效果。它**不能强制抢占一个正在 JavaScriptCore 中执行的任意 JS 调用**。`JSContext` 公共 API 没有安全中断执行的方法；社区所知的 `JSContextGroupSetExecutionTimeLimit` 属于私有头文件 API，已有 App Store 审核拒绝案例，因此没有用于本工程。弃置 `ScriptRuntime` 只阻止后续帧，旧线程可能在递归/巨大数组回调/慢内建中继续运行。

**2026-12-24 决定：采用小改方案。** PRD 从 V1.0 升到 V1.1 决策修订稿，R-01 / RT-03 / D-02 / Q-05 的口径同步修改：

1. 验收项改为：加载/预检时拒绝显式 `while/for/do` 与模板字符串；命令配额继续生效；`setup` 50ms、`onFrame` 4ms 墙钟预算与看门狗超时后丢弃本帧命令、停止后续帧、禁用效果并回退/提示。
2. 明确不把“强制抢占任意 JavaScript”作为验收项；残余风险是递归、超大数组回调或慢内建可能超过 4ms，旧后台线程可能继续占用 CPU 直至自行返回。
3. 因此 R-01 已按**产品决定与风险接受**关闭；这不是对“4ms 任意 JS 硬抢占”的技术证明。真机仍需超时样本回归并记录表现，发布说明不得宣称硬中止。

### TestFlight 发布（已验证上传，真机安装待用户）

- 仓库 `.github/workflows/testflight.yml` 可手动触发 `workflow_dispatch`：生成 `AuthKey` 到 CI 临时目录、用 `xcodebuild archive -allowProvisioningUpdates` 归档，再以 `destination=upload` 导出并上传。
- 所需 GitHub Actions secrets：`ASC_KEY_ID`、`ASC_ISSUER_ID`、`APPLE_TEAM_ID`、`ASC_KEY_P8_BASE64`（`.p8` 的 Base64）。私钥只保存在 GitHub Actions secrets，不在源码或交付 zip 中。
- **权限要求**：Xcode 云端管理的分发证书需要 **Admin** 角色 API Key；App Manager Key 的归档成功但导出会报 `Cloud signing permission error`。Admin Key 已替换并使用。
- 2026-12-25 已通过 App Store Connect 网页登记 App 记录：App 名 `HandVFX`，Bundle ID `com.88boy.handvfx`，SKU `handvfx-ios-001`；登记时的主要语言显示为 `zh-Hans`。Build 号默认取 workflow run number，上传后在 App Store Connect 等待构建处理，并加入内部 TestFlight 测试组。
- 已上传 build `1.0 (1)`，状态 `VALID`、`IN_BETA_TESTING`；内部组 `HandVFX Internal` 已包含该 build，内部测试者已邀请（账号已隐去）。`Info.plist` 的版本字段已改为 `$(MARKETING_VERSION)` / `$(CURRENT_PROJECT_VERSION)`，下次上传会使用新的 build number，避免重复版本号。
- 真机首测的 4ms 误报修复后，已上传 build `1.0 (3)` 并同样加入内部组；后续请以 build 3 为回归对象。`ScriptRuntime` 现在只对 prepare/collect 之外的用户 `onFrame` 执行窗口计时，看门狗同样从真正执行时启动。
- build `1.0 (4)` 增加本地诊断页、识别/命令遥测与优化的星轨面具着色器，已加入 `HandVFX Internal`；真机安装后从“设置 → 诊断日志”复制最近日志即可继续定位虚式·茈为何未触发。
- build 4 日志表明手部识别只返回 1 只手，所以把聚拢条件改为双掌心距离，避免食指相触造成的遮挡误判；build `1.0 (5)` 已上传，待复测。

### 前提

- macOS + 支持 iOS 26 SDK 的最新稳定版 Xcode；
- 一台 iOS 26+ 的 iPhone（相机、Vision、录制与性能必须真机验证）；
- 可选：用于单元测试的 iPhone 模拟器。

工程**不使用第三方包管理器或生成器**，无需 CocoaPods、SPM 远程依赖或 XcodeGen。

### 在 Xcode 中

1. 打开 `HandVFX.xcodeproj`，Scheme 选择 `HandVFX`。
2. 选中 `HandVFX` Target → Signing & Capabilities：工程已使用 App Store Connect 登记的 Bundle ID `com.88boy.handvfx` 与 Team `PA6PH9HVG5`；如换用其他开发者账号，需同时改 Team 与 Bundle ID。
3. 选择真机运行。首次启动进入权限引导；只会在需要时申请相机、麦克风、相册仅添加。
4. 运行测试：`Product → Test`（⌘U），或命令行：

```bash
xcodebuild test \
  -project HandVFX.xcodeproj -scheme HandVFX \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

（模拟器名称按本机 Xcode 可用列表替换；性能、相机与 LiDAR 不能用模拟器验收。）

命令行构建真机需先配置签名：

```bash
xcodebuild -project HandVFX.xcodeproj -scheme HandVFX \
  -configuration Debug -destination 'generic/platform=iOS' \
  DEVELOPMENT_TEAM=YOURTEAMID build
```

`project.pbxproj` 是标准 OpenStep 工程文件，模拟器 Debug 构建已在 GitHub Actions 的 macOS runner 通过。真机签名、Release 配置与设备专属代码路径仍需在 Xcode/真机上确认；若 Xcode 指出具体 Swift 6 并发/API 诊断，请以实际日志为准修复。不要把模拟器结果当成真机验收证明。

也可以在 Mac 上直接运行交接验证脚本（先确保已安装可用的 iOS Simulator runtime；未指定名称时默认 `iPhone 17 Pro`）：

```bash
SIMULATOR_NAME="iPhone 17 Pro" ./Tools/verify_on_macos.sh
```

该脚本只覆盖模拟器构建和单元测试；相机、Vision、4K60 录制、热与内存仍需按 PRD 真机验收步骤执行。

## 3. 目录

```text
HandVFX/
├─ HandVFX.xcodeproj/             # 经典 pbxproj + 共享 Scheme
├─ App/                           # 入口、RootView、AppModel、录制/库动作扩展
├─ Camera/                        # CameraController：采集、格式、旋转、音频输入
├─ Tracking/                      # VisionTracker：手/脸/人体/分割；DepthFrameSampler：LiDAR 深度降采样；2D 深度回退
├─ Engine/                        # Renderer、HostShaders.metal、ScriptRuntime、MetalPreviewView
├─ Effects/                       # ZIP、.fxpkg 校验/暂存、EffectRepository
├─ Editor/                        # 参数面板、脚本编辑器
├─ Recording/                     # VideoRecorder、PhotoSaver
├─ Models/                        # Manifest/参数、运行模型、SwiftData 模型
├─ Views/                         # 相机主页、特效库、设置、导入确认、主题与组件
├─ Resources/
│  ├─ Assets.xcassets/            # AppIcon、AccentColor
│  ├─ Info.plist                  # 权限文案、UTI、文档类型、仅 iPhone 方向
│  ├─ PrivacyInfo.xcprivacy
│  ├─ SampleEffects/*.fxpkg       # 三个内置完整效果包
│  └─ effect_sources/             # 内置包可读制作源（不打进 App 的副本）
└─ Tests/                         # XCTest
```

已明确不包含：Android、iPad 专门适配、账号/后端、广告/分析、在线商店/UGC 社区、云端渲染/存储、直播、多轨剪辑、图片/视频上传。

## 4. 新增一个特效包

### 4.1 目录与打包

制作目录至少包含：`manifest.json`、`effect.js`、`effect.metal`、`preview.mp4`；需要素材时增加 `assets/`，且 `manifest.assets` 必须与实际文件一一对应（相对 `assets/` 的路径）。

```json
{
  "schema": 1,
  "id": "com.example.my-effect",
  "name": "我的效果",
  "author": "me",
  "version": "1.0.0",
  "minAppVersion": "1.0",
  "entry": "effect.js",
  "shader": "effect.metal",
  "assets": [],
  "permissions": ["camera", "handPose"],
  "params": [
    {"key": "strength", "type": "float", "default": 1.0, "min": 0, "max": 2, "label": "强度"},
    {"key": "color", "type": "color", "default": "#9B30FF", "label": "颜色"},
    {"key": "glow", "type": "bool", "default": true, "label": "辉光"}
  ],
  "preview": "preview.mp4"
}
```

规则：反向域名小写 `id`（全局唯一、不可修改）；SemVer `version`；`minAppVersion` 为 `MAJOR.MINOR`；v1 参数只支持 `float`（含 `min/max`）、`bool`、`color`；`permissions` 允许 `camera/handPose/bodyPose/face/segmentation/depth` 且必须包含 `camera`；schema=1 不接受未知字段。

归档名用 `.fxpkg`，它本质是标准 ZIP。macOS 命令行打包建议：

```bash
zip -r -X my-effect.fxpkg manifest.json effect.js effect.metal preview.mp4 assets \
  -x "*.DS_Store" -x "__MACOSX/*"
```

> Finder 的“压缩”可能带 `.DS_Store` / `__MACOSX`，会被校验器按“根目录多余文件/路径非法”拒绝，因此请用上面的精确清单。素材扩展名只允许 `png jpg jpeg heic m4a caf wav aiff`，并由魔数校验。归档 ≤20MB；解压总量 ≤80MB；单文件 ≤32MB；≤512 条目；压缩比异常会拒绝。

### 4.2 effect.js 契约

宿主把脚本放在独立 JavaScriptCore 上下文中运行；`export function setup(ctx)` 与 `export function onFrame(ctx)` 必须存在且同步返回。`import`、`export default`、`export {}`、`eval`、`Function`、`WebAssembly`、`fetch`、文件/系统接口不可用。可用数据全部是普通 JSON 对象：

> **v1 脚本子集限制**：为降低单帧失控风险，显式 `while`、`for`、`do` 循环和模板字符串（反引号）会在加载/预检时被拒绝；请用固定小数组的 `Array.from({length: n}, (_, i) => i).forEach(...)` 或直接展开有限步骤（内置 Hollow Purple 也遵守该限制）。递归、数组回调与慢内建仍受 4ms 看门狗约束，见 R-01。

- `ctx.time` / `ctx.dt`：秒；`dt` 最多 0.1；
- `ctx.frame`：`{width,height,orientation,mirrored}`（只读元信息，没有纹理/像素）；
- `ctx.params`：当前参数值（已钳制）；
- `ctx.hands[]`：最多 2 只，每只 `{id,handedness,confidence,palm,scale,points[21],ageMs}`；
  - 点顺序：`wrist`，然后 `thumb/index/middle/ring/little` 各 `MCP,PIP,DIP,TIP`；`indexTip` 是索引 **8**；
  - 坐标是展示画面归一化 `x∈[0,1] 向右, y∈[0,1] 向下`；缺失点的 `confidence=0`；
  - `ctx.face` / `ctx.body` / `ctx.segmentation` / `ctx.depth`：按效果 `permissions` 提供；`segmentation.sample(x,y)` 返回 `[0,1]`，`depth.source` 为 `lidar`/`estimated2D`/`none`；LiDAR 可用时为 32×24 米制值，回退时为 16×16 相对值，`depth.metric` 指示是否米制；
- 命令（只是入队，宿主校验并在帧边界提交）：
  - `ctx.setUniform(key, value)`：`value` 为有限 number / boolean / `#RRGGBB[AA]` 颜色；颜色数组仅用于 `color`、`color2`。键白名单见下；
  - `ctx.spawnParticle({x,y,vx,vy,life,size,color,endColor?,texture?})`：每帧最多 256 个、同时存活上限 4096；速度为归一化屏幕/秒；`texture` 只能引用清单中的图片。宿主最多绑定 4 个图片槽，超出或未加载的图片不会生成粒子；纹理粒子使用白色乘色与 alpha 预乘加法混合；
  - `ctx.playSound("audio/your.m4a")`：必须为清单已声明的音频；每帧最多 4 次。预览会播放，录制文件当前不含合成后的特效音。
- 一帧超过 **4ms**、`setup` 超过 **50ms**、每帧 uniform 超过 32 次、超量粒子/声音、NaN/Infinity 或未声明键/资源：丢弃该帧/候选，按安全错误禁用问题运行时并提示。看门狗无法强制抢占正在运行的 JSC 死循环，见 R-01。

`EffectUniforms` 的 JS 键映射（由 `Renderer.applyUniform` 固定）：

| JS 键 | Metal 字段 | 说明 |
|---|---|---|
| `strength` | `time.w` | 通用强度，默认 1 |
| `color` / `color2` | `color` / `color2` | RGBA |
| `focusX/Y/Radius/Intensity` | `focus` | 主焦点（如蓄力球） |
| `focus2X/Y/Radius/Intensity` | `focus2` | 次焦点（如弹体） |
| `dirX`, `dirY`, `progress`, `active` | `vector` | 方向/进度/激活 |
| `faceX/Y/Size/Angle` | `face` | 人脸中心、尺度、roll（弧度） |
| `post.bloom`, `post.chromatic`, `post.distortion`, `post.jitter` | `post` | 后处理幅度 |
| `extra0..extra3` | `extras` | 自定义四个浮点 |

`time.xyz` 由宿主每帧写入（相对时间、dt、宽高比），脚本不要覆盖。

### 4.3 effect.metal 契约

`effect.metal` 是独立 Metal 源码（不含 `#include` 自定义头），由系统 `device.makeLibrary(source:)` 在加载/导入预检时编译。必须包含以下结构/入口的等价定义（可直接复制 `Resources/effect_sources/hollow_purple/effect.metal` 的开头）：

```metal
struct FXVertex { float4 position [[position]]; float2 uv; };
struct EffectUniforms {
    float4 time; float4 color; float4 color2; float4 focus; float4 focus2;
    float4 vector; float4 face; float4 post; float4 extras;
};
vertex FXVertex fx_vertex(uint vertexID [[vertex_id]]) { /* 全屏三角形，uv 左上原点 */ }
fragment float4 fx_fragment(
    FXVertex in [[stage_in]],
    constant EffectUniforms& u [[buffer(0)]],
    texture2d<float> camera [[texture(0)]],
    texture2d<float> mask [[texture(1)]],
    sampler texSampler [[sampler(0)]]
) { /* 返回 final color；宿主随后做粒子与 post pass */ }
```

宿主绑定：`camera` 是相机纹理；`mask` 是人像分割单通道纹理（未请求或不可用时绑定 1×1 全零纹理，不能据此假定有轮廓）；采样器线性、clampToEdge。宿主负责渲染目标、编码器、后处理与呈现；Metal 源码不能访问网络、文件或系统资源。当前 v1 不向 shader 绑定任意 `assets` 图片，也不允许脚本提供 GPU 源码字符串。

推荐布局：`fx_fragment` 只采样 `camera` 并叠加当前 uniform 驱动的视觉；需要文字/图片资源时先等后续纹理槽实现。制作源可参考 `Resources/effect_sources/` 下三套 JS + Metal。

### 4.4 导入与调试

- 将 `.fxpkg` 放入“文件”后点击 → HandVFX，或从特效库“导入”选取，或通过系统分享“用 App 打开”；
- 先看到导入确认（名称、作者、版本、大小、数据能力、来源提示）；校验/确认前不会安装或运行 `setup`；
- “保存并重载”的候选先在一个独立临时运行时执行 `setup` + 空帧；成功才原子覆盖磁盘上的有效 `effect.js` 并替换活动上下文，失败则不覆盖，错误显示在编辑器提示栏，草稿保留；
- 内置效果原件在 App Bundle；点“编辑脚本”会先复制成用户效果；删除内置后可从“恢复内置效果”找回。

## 5. 隐私、权限与 App Review 备注（草案）

### 权限与数据

- `NSCameraUsageDescription`：实时取景与特效渲染，本机处理。
- `NSMicrophoneUsageDescription`：带声音录制时采集现场声音，本机处理，不上传。
- `NSPhotoLibraryAddUsageDescription`：只添加完成的成片，不读取相册；`PHPhotoLibrary` 使用 `.addOnly`。
- 无账号、无后端、无广告/分析 SDK、无第三方追踪。UserDefaults 仅保存 `reviewMode`（原因 CA92.1），已在隐私清单声明。
- 特效包、脚本、参数、草稿、待保存成片都在 Application Support/HandVFX（及 SwiftData 默认本地库）；删除 App 即清除。
- 日志未接入远端；代码未使用网络 API。AirDrop/信息/文件由系统分享面板完成，不经过 App 自有服务器。

### App Review 2.5.2 备注草案

本 App 的相机特效来自随 App 分发的内置 `.fxpkg` 或用户从“文件”/系统分享主动导入的 `.fxpkg`。`effect.js` 在系统 JavaScriptCore 中解释执行，只能读取宿主提供的归一化关键点/时间/参数等纯数据，并提交有限渲染/音频命令；没有网络、文件、`eval`、任意模块加载或原生对象桥接。`effect.metal` 是用于固定后处理视觉管线的 Metal 着色源代码，仅由系统 Metal 编译器编译。所有导入包先校验归档大小、路径、资源类型、清单与脚本/着色器后才安装；App 不提供在线商店、账号或上传通道。可在“设置 → 审查模式 → 仅内置特效”关闭全部用户/导入脚本及导入、编辑入口，仅使用随包的三个内置效果；该开关本地生效、可恢复且不删除数据。提交前请按最新版 App Review Guidelines 与法务意见复核。

## 6. 测试与验收下一步

1. 模拟器 Debug 构建与 19 项 `HandVFXTests` 已在 GitHub Actions 的 macOS runner 通过；真机上仍需检查 Release、签名和实际 API/并发行为。
2. 真机逐项执行 PRD 第 8.1 节 AC-01–AC-15；本工程尚未收集任何性能/热/泄漏证据。
3. R-01 已按 V1.1 小改方案风险接受关闭，但仍需真机超时样本回归；并实测 LiDAR 深度、音效混录、纹理粒子和 4K60/10 分钟热稳定。
4. Instruments：Time Profiler / Metal System Trace / Allocations / Leaks；重点看主线程上的帧桥接、`Renderer.renderFrame` 同步等待、逐帧 `Task` 与脚本 JSON 编解码开销。
5. 记录真实设备（主力机 iPhone 18 Pro / iOS 27；无 LiDAR 兼容机）与系统版本；未测项目不要写入通过报告。
