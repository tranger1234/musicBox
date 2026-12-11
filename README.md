# musicBox

本地离线音频转歌词工具：把音乐文件（MP3 为主）识别成带时间戳的歌词，可编辑、导出 LRC / TXT / SRT。

识别引擎是 [whisper.cpp](https://github.com/ggml-org/whisper.cpp)，完全在本机运行，**免费、无需 API key、音频不上传**。界面用 Flutter 开发，发布 Windows 与安卓版（功能对齐），后续可扩展 iOS。

## 功能

- 拖拽（Windows）或选择音频文件，可多选排队依次识别；安卓还支持从其他 App 分享音频进来
- Windows 与安卓均内置 FFmpeg，支持 MP3 / FLAC / M4A / M4B / WAV / OGG / OGA / AAC / WMA / OPUS / AIFF / APE / AMR / AWB / TTA / WV / SPX 等常见音频格式
- 优先读取文件内嵌歌词：ID3 SYLT/USLT、FLAC/Ogg/Opus Vorbis LYRICS、MP4 ©lyr、APE Lyrics，并以 ffprobe 元数据兜底；结果会标注「内嵌歌词」来源，也可点「重新识别」用 whisper 覆盖。没有内嵌歌词时走 whisper 识别。中文识别结果自动繁体转简体（设置里可关，内嵌歌词保持原文）
- 语言可选：中文（默认）/ 自动检测 / 英文 / 日文 / 韩文
- 模型三档：tiny（约 75 MB）/ base（约 142 MB）/ small（约 466 MB，中文歌词推荐）
- 识别进度实时显示，结果按时间戳分行展示
- 安卓识别引擎默认用兼容版（所有 arm64 可跑，真机验证）；FP16 加速版为设置页实验选项（默认关，部分机型可能闪退）；设置页可导出诊断日志排查闪退
- 每行歌词可直接点击修改
- 导出 LRC / TXT / SRT（导出到「下载/musicBox」文件夹），一键复制全文；安卓另支持分享面板导出

## 下载安装（Windows）

1. 到本仓库的 Releases 页面下载 `musicBox-windows-x64.zip`
2. 解压到任意文件夹，双击 `musicBox.exe` 即可，免安装
3. 首次使用先点「下载模型」：默认 small 约 466 MB，国内建议勾选 hf-mirror 镜像。模型存在应用数据目录，只需下载一次

发布包里已内置 ffmpeg、ffprobe 和 whisper.cpp 的 Windows 二进制（在 `tools/` 目录），不要删。

运行环境：Windows 10 / 11（64 位）。自 v1.0.1 起发布包已内置 VC++ 运行库（`vcruntime140.dll` 等，与 `musicBox.exe` 同级），**无需另行安装 Visual C++ Redistributable**。

## 下载安装（安卓）

1. 到本仓库的 Releases 页面下载 `musicBox-android-arm64.apk`（arm64 机型，绝大多数现代安卓手机）
2. 安装时允许「安装未知来源应用」，系统若提示风险请确认来源为本仓库后继续。自 v1.1.2 起 APK 使用固定签名证书：**从 v1.1.0 / v1.1.1 升级需先卸载旧版再安装**（旧版每版证书不同，无法覆盖；卸载会连应用内模型一起删除，需重新下载一次）；**v1.1.2 之后每版可直接覆盖安装**，模型与数据保留
3. 首次使用到「设置」页下载模型：默认 small 约 466 MB，国内建议勾选 hf-mirror 镜像，建议 Wi-Fi 下载。模型与 Windows 版通用，只需下载一次
4. 界面为 iOS 26 液态玻璃风格：首页添加文件并开始识别，歌词页逐行编辑与导出，设置页切换语言 / 模型 / 镜像
5. 导出文件在系统「下载/musicBox」文件夹，也可通过分享面板发给其他 App；识别全程离线，音频不上传

## 常见问题

- **双击报错「找不到 VCRUNTIME140_1.dll」**：这是 v1.0.0 的问题（未内置 VC++ 运行库），升级到 v1.0.1 或更新版本即可解决，不用装任何运行库。

## 已知限制

- **平台版权加密格式不支持**：ncm / mflac / mgg / kgm / kgg（含 .kgg.flac 双后缀伪装）/ qmc 等文件无法识别，软件会明确提示；请使用同首歌的普通音频文件

- **伴奏干扰**：whisper 本是语音识别模型，伴奏越强、人声越弱，准确率越低；现场版、说唱、合唱更难
- 模型越大越准但越慢：small 在手机上识别一首 4 分钟的歌约 1~3 分钟（看芯片），base/tiny 更快；识别中请勿强杀 App，锁屏可以
- 纯音乐或无人声段落可能输出为空，或出现幻觉文本（不存在的词句），导出前请人工检查一遍
- 识别结果的时间戳是分段级，不是逐字级，LRC 对轴可能需要微调

## 后续计划

- iOS 版（Flutter 一套代码，识别引擎需适配）
- 人声分离预处理（如 Demucs）后再识别，提高歌词准确率
- 历史记录、批量导出

## 开发

```bash
flutter pub get
flutter run -d windows   # 或 flutter run -d <安卓设备>
```

发布由 GitHub Actions 自动完成：推送 `v*` 标签后，windows-latest 编译 Windows 版并打包 ffmpeg 与 whisper.cpp 二进制，ubuntu-latest 编译安卓 APK（whisper.cpp 源码经 CMake/NDK 静态编入，固定 v1.9.5；FFmpeg 由 Maven 依赖 `dev.ffmpegkit-maintained:ffmpeg-kit-audio:8.1.7` 提供），两者一起创建 Release。安卓 release 签名密钥不进仓库：CI 从 GitHub Secrets（`ANDROID_KEYSTORE_BASE64` 等）注入，本地构建可在 `android/key.properties` 配置（格式见 `android/app/build.gradle.kts`），未配置时回退 debug 签名。


## 致谢

- [whisper.cpp](https://github.com/ggml-org/whisper.cpp)（MIT）与 OpenAI Whisper 模型
- [FFmpeg](https://ffmpeg.org)（Windows 发布包内为 BtbN win64 LGPL 静态构建；安卓使用维护版 [FFmpegKit](https://github.com/ffmpegkit-maintained/ffmpeg) 的 `ffmpeg-kit-audio` 8.1.7，LGPL-3.0）
- 界面视觉参考 [LeiBox](https://leibox.pantoria.cn) 组件库的液态玻璃导航、玻璃卡片、胶囊状态与点阵加载
