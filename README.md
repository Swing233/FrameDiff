# FrameDiff

FrameDiff 0.1.6 是 Apple Silicon Mac 上的本地视频版本差异审查工具，界面为简体中文。应用用 SwiftUI、AppKit、AVFoundation 和 Core Image 实现，运行时无需安装 FFmpeg 或第三方库。

## 使用

1. 解压应用，打开 `FrameDiff.app`。将旧版放到 A，将修订版放到 B。可一次拖两段到空白预览区，也可以分别拖到顶部的 A、B 卡片。用「导入视频」可多选。
2. 两段齐备后自动开始分析。分析可以取消，取消后可重新开始。重新打开相同的视频组合时会尝试读取本地缓存。
3. 点击差异列表或时间线定位。空格播放或暂停，左右方向键逐帧，`[` / `]` 定位上一处或下一处，`V` 在对应时间切换 A/B。
4. 「红框」并列显示两版及局部差异。「热图」叠加在 B 版上。「滑动分屏」可以拖动分割线。「A/B」单独显示对应版本。
5. 用时间线右上的滑块缩放，拖动底部缩略条平移。「画面差异」轨记录主画面的变化和帧增删。紫色「字幕修改」轨按画面位置汇总底部变化。右侧「字幕范围」默认取有效画面的底部 13%，也可选择 10%、15% 或 20%。范围外的变化归入画面轨。点击任一轨道，可定位时间并切换右侧列表。「仅播放差异片段」跟随当前所选轨道。
6. 「灵敏度」会即时更新差异结果和高亮。播放默认静音，可以选听 A 或 B 的音轨。
7. 点击预览区上方的「忽略选区」，在画面上拖出矩形。可添加多个选区，范围会同时应用于画面和字幕轨的全片比较。通过旁边的「选区」菜单移除选区或清除全部。勾选「忽略片尾纯黑余量」可隐藏结尾多出来的连续纯黑画面。过滤会即时更新列表、轨道和高亮。
8. 把指针移到时间线，滚轮以指针所在时间缩放，Shift＋滚轮或触控板横滑平移，Option＋滚轮前后逐帧。
9. 顶部外观菜单默认为「跟随 macOS」，会随本机外观切换。也可以固定使用日间或夜间模式。
10. 在「FrameDiff → 检查更新」查看 GitHub 最新发布。私有仓库可使用本机已有的 GitHub CLI 登录。下载会打开浏览器，平时可离线使用。

审查时间线合并两版内容，删除段也占据审查时间。 分析完成后，播放器自动定位到首组匹配画面。遇到增删剪辑点会按新的映射重新同步。播放器只在该位置有帧号偏移时显示「已对齐」，并标出哪一版的源帧编号领先。点击单独的增删记录仍可查看缺少对应画面的帧。播放器右侧同时显示两段视频各自的源时间；破折号表示该版本当前没有对应画面。应用将分析结果保存在 `~/Library/Caches/FrameDiff/Analysis`，缓存总量约 512 MiB，可直接移除该缓存文件夹。

## 构建

在 Apple Silicon Mac 安装 Swift 6 工具链和 macOS SDK，可使用 Xcode 或 Command Line Tools。执行：

```sh
./scripts/build.sh
```

打包产物为 `build/FrameDiff.app`，构建脚本也会生成并打印验证程序 `FrameDiffCheck` 的路径。可将输出目录作为第一个参数传入。应用使用本地临时签名，分发给其他 Mac 前仍需 Developer ID 签名和 Apple 公证。

## 合成样片与回归测试

样片包可直接导入应用。先导入 `A-reference.mp4`，随后逐个选择 B 文件。用 `B-combined.mp4` 可集中体验多个差异和剪辑点。

| B 文件 | 标准灵敏度下的预期结果 |
| --- | --- |
| `B-reencode.mp4` | H.264 重编码，0 段差异 |
| `B-head-added.mp4` | 片头新增 31 帧，其余对齐 |
| `B-head-removed.mp4` | 片头删除 23 帧，其余对齐 |
| `B-text.mp4` | 22 帧局部标题变化，热图在画面左下 |
| `B-flash.mp4` | 第 118 帧出现一次局部闪烁，热图在画面右上 |
| `B-combined.mp4` | 新增 31 帧、删除 12 帧、改字 13 帧、闪烁 1 帧 |

复验脚本检查区间两端、源帧对应、局部差异坐标、分析中取消、缓存命中和替换源文件后失效。另用 `A-scope.mp4` 和 `B-scope.mp4` 复验片头单帧、底部字幕、主画面闪烁和 24 帧片尾黑场，并验证双轨归类及多个忽略选区。`B-lower-graphic.mp4` 验证靠近字幕的图形变化在默认范围下仍归入画面轨。可用随附样片直接验证，也可通过 Python 3、Pillow 和带 libx264 的 FFmpeg 重新生成样片。

```sh
python3 scripts/fixtures.py /tmp/framediff-fixtures
python3 scripts/verify.py /实际路径/FrameDiffCheck /tmp/framediff-fixtures
```

## 实现和边界

- 读取开始时，用每版前 64 帧估计常见的固定偏移。随后边解码边逐帧生成局部差异网格，同时记录每帧的画面特征。全片对齐仍通过粗匹配再精对齐完成，复用帧对精确一致的画面比较结果。中途有增删等情况时，重新读取并计算需要复核的帧对。
- 画面比较归一化至 384×216 的 RGB 分析图。全尺寸源文件由 AVPlayer 播放。极小像素变化、HDR 高光和细微色彩差异可能低于检测阈值。
- 当前只有两个版本和第一条视频轨道。音轨可监听，音频差异分析、审查批注、项目存档、报告和 NLE 标记导出尚未实现。
- 纯黑、重复镜头、变速、重排、画幅与帧率差异较大时可能出现错配。增删剪辑点会短暂重新定位。支持格式由系统解码能力决定。
- 最低构建目标设为 macOS 15.6，回归运行环境为 Apple Silicon / macOS 27.2.1。尚未实机覆盖 macOS 15.6、长片、HDR、广泛的可变帧率素材或各类专业编码组合。

## 参考项目和授权

- REVISCOPE 公开提供本地音视频同步、差异列表和审查报告。其发布方式为商业永久使用授权。[REVISCOPE 产品与授权](https://utilary-soft.com/products/reviscope/)
- Dusken 公开介绍了同步播放、分屏、擦拭、A/B、差异显示及云端审查。服务条款提供有限的服务访问许可。[版本对比功能](https://dusken.io/version-compare) · [服务条款](https://dusken.io/terms)
- TrustFrame 提供基于哈希的帧比较和序列对齐，仓库许可证为 MIT。[TrustFrame](https://github.com/AlejandroRM-DEV/TrustFrame) · [MIT 许可证](https://github.com/AlejandroRM-DEV/TrustFrame/blob/main/LICENSE)
- Pixop video-compare 提供基于 FFmpeg/SDL2 的分屏比较，仓库许可证为 GPL-2.0。[video-compare](https://github.com/pixop/video-compare)

FrameDiff 的界面、分析逻辑和样片均独立实现。第三方参考项目的源代码、图标和媒体未纳入交付。FFmpeg、Pillow 仅用于开发时生成测试视频，不随应用分发。
