# 参与开发

在 macOS 13 或更高版本上使用带 Swift 5.9 或更高版本的 Xcode 工具链。项目采用 Swift Package Manager，使用 AppKit、SwiftUI、Metal、Core Bluetooth、IOBluetooth、Core Audio 和 Service Management，无需第三方运行时依赖。

## 本地检查

在源码根目录运行以下命令。普通构建会直接打包已生成的静态图，无需重新渲染或连接耳机。

```sh
swift test
./Scripts/build.sh
./Scripts/benchmark-scan.sh
```

修改某一模块时可以先用 `swift test --filter ModelTests` 或 `swift test --filter MiWearClientTests` 缩小范围。[macOS 工作流](.github/workflows/ci.yml) 在推送和拉取请求时检查脚本并运行调试测试，再从解压后的源码包运行 `swift test -c release`，构建并验证应用。工作流不访问真实蓝牙设备，也不上传安装包。

构建脚本会在空目录组装应用，检查可执行文件中的本机路径、签名和资源，完成后替换上次的输出。可以单独运行以下命令检查应用包中的静态图和 Metal 源文件。这一步无需图形会话或 GPU，也不会启动监听。

```sh
"dist/Build.noindex/Redmi Buds.app/Contents/MacOS/RedmiBuds" --check-resources
```

[扫描性能测试](Scripts/benchmark-scan.sh) 使用合成广播，无需蓝牙权限。每轮模拟 128 个外设以合计每秒 500 包的速度发送 51,200 包，分别测量配对 1、4 和 8 副耳机时的地址匹配与广播过滤耗时。预热后取 5 轮单包平均耗时的中位数。另有 320 个外设的名称缓存测试。主线程事件数按过滤器输出计数，耗时不包括系统扫描、蓝牙硬件、主线程调度或界面绘制。

另有一组测试让同一个外设在 10 秒里交替发送 1,000 个普通包和内容相同的 Fast Pair 电量包。它用来发现重复提交主线程的问题，实际设备的广播频率和耗电情况需要单独测量。

## 界面与动画

以下调试命令使用模拟数据，无需蓝牙权限。焦点和帧率检查需要已解锁的图形会话和点亮的屏幕，会短暂显示面板或弹窗。锁屏时可使用离屏导出检查布局和动画。运行 `--help` 可查看当前构建支持的命令，缺少输出路径或在发布版调用调试命令时会退出并返回 64。

```sh
swift build
bin="$(swift build --show-bin-path)/RedmiBuds"
"$bin" --render work/cards
"$bin" --render-panels work/panels
"$bin" --check-panel-toggle
"$bin" --check-panel-focus
"$bin" --check-volume
"$bin" --check-motion
"$bin" --check-product
"$bin" --render-animation work/preview
```

- `--render-panels` 在屏幕外导出完整面板 `overview.png` 和精简面板 `compact.png`，以及两种外观下各 39 种面板状态，含 240 条跨日记录、近 30 分钟的单项曲线、近 1 小时只有一条读数的情况、单项曲线聚焦与高低点、一至三档常用音量、暂停提示、电量记录预览、空白及单次读数、混合来源与缺报、分耳及总电量、仅音频连接、同名耳机、扬声器输出、静音和权限状态。所有示例均使用模拟数据。
- `--check-panel-focus` 从临时菜单栏图标分别打开未连接和已连接面板，检查初始焦点、`⌘,` 打开设置和连接后的 `⌘R` 刷新快捷键，以及 `⌘Y` 打开电量记录、`⌘←` 和 `⌘→` 跳到时段两端、`⌘1` 聚焦、上下方向键定位高低点、`⌘0` 恢复全部曲线、`⌘D` 设置和恢复基准、刷新和返回。切到设置或记录页时还会检查首页控制是否停用，返回首页后是否恢复。开启系统键盘导航时，还会验证首个 Tab 和空格键可进入设置页、页面完整显示，以及 `⌘[` 能返回首页。另会检查同名耳机的选择入口和未连接时的电量设置更新通知。
- `--check-panel-toggle` 用模拟耳机连续开关面板 10 轮，分别报告首次打开、后 9 轮的开关中位数和间隔 3.3 秒后的重开耗时。计时从菜单栏操作开始，到 AppKit 发送显示或关闭完成通知为止。实际屏幕出帧和硬件响应需另行测量。还会检查间隔约 50 毫秒的 12 次切换、临时菜单栏图标收到的完整点击、快速关闭和切页时取消刷新，以及首页复用、超时释放和休眠清理。
- [快捷菜单测试](Tests/DiscoveryTests/StatusMenuTests.swift) 检查右键与 Control 点按、精简面板勾选状态、缓存电量、暂停时长及恢复入口。`--check-panel-focus` 用临时偏好检查布局保存，并验证 `⌘K` 改变首页高度、动画中途反向切换、切页后保留布局和展开后恢复尺寸。它还会执行原生菜单项，验证直达记录、设置和返回时的监听状态，以及切换到同型号的另一副耳机后旧记录入口失效。`--check-panel-toggle` 会检查关闭面板后从快捷菜单切换布局，重开时复用的首页是否正确调整尺寸。
- `--check-volume` 在离屏窗口依次触发 `⌥1` 至 `⌥3`，检查每档只写入一次并保留静音，再以约 1 毫秒的间隔向原生滑杆发送 200 个拖动事件。检查松手时到达 0%、结束后无延迟写入，并报告模拟设备的读写次数。事件合并和系统负载会影响次数，此检查不更改 Mac 音量。
- [音频输出测试](Tests/DiscoveryTests/HeadphoneAudioTests.swift) 用模拟输出设备检查同名耳机、设备切换、标识复用、旧版音量偏好迁移、三档管理、拖动中断、静音、超时和监听清理。实际耳机能否调音、静音或切换默认输出取决于系统和耳机提供的控制能力，需连接真机验证。
- `--render-controls` 额外导出 `layout000.png` 到 `layout049.png`，依次收起大图、从 42% 切换至 65%、展开大图，再在收起途中重新展开。检查耳机图与电量行没有重叠，高亮滑过时各档百分比仍可读。
- `swift run RedmiBuds --render-controls work/control-frames` 使用模拟数据导出噪声模式、设置页和电量记录预览的 290 帧转场动画。预览里连续按十次左方向键，再按 `⌘D`，第 175 帧应显示 11:00 的基准和 30 分钟的对比区间。之后聚焦充电盒，按下、上方向键分别定位到 10:00 的 18% 和 11:30 的 84%，再按 `⌘0` 恢复全部曲线。第 219 至 235 帧在离屏窗口内模拟拖动，第 243 帧应保留 10:15 到 11:15 的比较。
- `--render` 生成浅色、深色、读取中、重试、权限、其他型号及低电量样例。`--check-motion` 在真实窗口检查入场、退场中途重开时的位移与耳机姿势、小卡与完整卡切换、延迟读数和读取中关闭。另用模拟的「减弱动态效果」检查淡入淡出与窗口释放，不更改系统偏好。`--check-product` 检查 Metal 按需加载、帧提交、自动暂停，以及关闭后窗口和渲染器的释放。`--render-animation` 导出每秒 60 帧的预览序列。

## 代码与覆盖范围

- [BudsCore](Sources/BudsCore) 处理型号、广播、电量、提醒、连接时序和双次开盖识别。[RedmiBuds](Sources/RedmiBuds) 实现菜单栏控制卡片、蓝牙与音频事件。[图标脚本](Scripts/Icon.swift) 和菜单栏共用 [耳机轮廓](Sources/RedmiBuds/BudsMark.swift)，构建时生成 16 至 1024 像素的图标。
- [单元测试](Tests/BudsCoreTests) 覆盖型号别名、多设备冲突、协议帧、异常输入、低电量提醒与刷新频率、弹窗去重、环境信号排除及动画时序。[扫描测试](Tests/DiscoveryTests) 覆盖多设备去重、合盖和快速重开、弱信号、采样阶段及自动关联。[模式控制测试](Tests/DiscoveryTests/MiWearClientTests.swift) 模拟通道复用、切换与回读、迟到的回包、暂停恢复和读写超时。首次系统授权、实际广播、连接按钮、盒盖动作和各型号的电量回报需真机验证。

## 增加设备或修复协议

1. 在 [型号目录](Sources/BudsCore/Models.swift) 补充完整名称、可核实的型号编号和资料来源。使用合成数据覆盖同名耳机、共享编号和不应匹配的相近名称。
2. 分别说明名称识别、开盖、电量和控制指令的验证情况。新增名称不会自动启用 8 Pro 的 MIWEAR 写入。涉及写入时，测试连接中断、超时及独立读回，避免对切换后的设备重放设置。
3. 在变更说明中列出测试命令、设备型号和未实测的场景。界面改动可附浅色、深色模拟截图。请不要提交真实设备地址、外设 UUID、原始广播、完整系统报告或带有个人信息的截图。

## 更新图像

[静态图](Resources/Glacier.png) 由 [Metal 模型](Resources/Buds.metal) 和 [开盖动画](Sources/BudsCore/Choreography.swift) 的等待姿势生成，保留中性指示灯和透明背景。有 Metal 设备时可运行以下命令。

```sh
./Scripts/render.sh --artwork
./Scripts/render.sh work/frames 4 0.8 1.2 2.8
```

第一条命令更新 600 × 600 的静态图。第二条命令按指定秒数导出采样帧，采样数可选 1、2 或 4，省略秒数时只统计 GPU 耗时。首页的[预览图](Docs/Preview.webp) 来自 `--render-panels` 的 `overview.png`。只在更新文档时需要额外的 `cwebp` 工具。

```sh
cwebp -q 91 -m 6 -sharp_yuv -metadata none work/panels/overview.png -o Docs/Preview.webp
cwebp -q 91 -m 6 -sharp_yuv -metadata none work/panels/compact.png -o Docs/Compact.webp
cwebp -q 91 -m 6 -sharp_yuv -metadata none work/panels/volume.png -o Docs/Volume.webp
```

`--render-panels` 还会导出 `themes.png` 和 `themes-dark.png`，可对照四款额外配色。`volume.png` 并排展示五款音量条的两种系统外观。用 `single.png` 和 `charging.png` 检查音量条的 0% 和 100% 端点，`off.png` 展示静音状态。

## 打包与公开前检查

- 用 `./Scripts/export-source.sh` 将源码、测试、资源、脚本和文档导出到 `dist/`。脚本按指定路径收录文件，增加目录时同步更新清单。在空目录解压后再运行 `swift test` 和 `./Scripts/build.sh`，可以发现遗漏的文件。发布前检查压缩包内容和待提交文件。
- 本项目采用 [MIT 许可证](LICENSE)。发布前请确认源码包包含完整的 `LICENSE` 文件，保留第三方资料来源并核对素材使用范围。
- 用 `./Scripts/package.sh` 重新组装当前架构的应用，校验签名和 DMG，在 `dist/` 生成对应的 `.sha256` 文件。进入该目录运行 `shasum -a 256 -c 文件名.dmg.sha256` 核对下载内容。版本号来自 [Info.plist](Resources/Info.plist)。
- `./Scripts/build.sh --universal` 和 `./Scripts/package.sh --universal` 会交叉编译并核对 `arm64`、`x86_64` 两种架构。两种构建共用 `dist/Build.noindex/Redmi Buds.app` 输出位置，通用安装包的文件名以 `-universal.dmg` 结尾。交叉编译后还需在对应硬件上验证运行效果。
- 脚本使用本地临时签名。正式分发前另行安排 Developer ID 签名、公证和真机验证。请勿把签名证书、私钥或个人开发者配置写入仓库。
