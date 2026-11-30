# 鲨鱼版：黄豆真机测试

此入口只在 `Debug` 且显式定义 `HUANGDOU_TEST` 时打开。只使用独立 Bundle ID `me.rrmm.hongguo.shayu`，不覆盖 GuoDuo 正式版；不发布此包。原苹果 CMS 探针已移除。

## 构建输入

1. 在独立目录检出 [Xanerix/guoapp](https://github.com/Xanerix/guoapp) 的 `f0d3c2a44616e8bb0812f9c13819f9cbc38e6d40`。第三方 Go 核心和模块不提交到本分支。
2. 获取 [黄豆 1.0.0](https://github.com/guoapp-modules/huangdou/tree/v1.0.0) 的 `manifest.json` 和 `main.js`，分别核对 SHA-256 `d58c2a7f69b764ebfef265cdd3693a5fd96b261c3938ad6c040d233bd27605d1`、`c1c0aa9d54e1825acfd4411b58e634d58e131a1f0a7266df6d52fce7324aac26`。文件同放一个名为 `huangdou` 的目录。
3. 在小果影视源码目录运行 `GOPROXY=https://proxy.golang.org,direct GOSUMDB=sum.golang.org python3 scripts/build_ios.py --core-only --bundle /path/to/huangdou`。
4. 在 GuoDuo 工作树运行 `xcodegen generate`。按正常真机流程编译 Debug，附加 `SWIFT_ACTIVE_COMPILATION_CONDITIONS='DEBUG HUANGDOU_TEST'`、`PRODUCT_BUNDLE_IDENTIFIER=me.rrmm.hongguo.shayu`、`INFOPLIST_KEY_CFBundleDisplayName='GuoDuo 鲨鱼版'`、`OTHER_LDFLAGS='/absolute/path/to/libDuanjuCore.a -lresolv -framework Security -framework CoreFoundation -framework Foundation'`。静态库位于小果影视源码的 `ios/DuanjuCore/DuanjuCore.xcframework/ios-arm64/`。仅用含指定真机 UDID 的描述文件签名。

## 验收

真机启动自动打开黄豆榜；打开一部剧后，只点站源允许的分集。`Documents/hg-trace.log` 记录 `HUANGDOU ranking rows=`、`HUANGDOU detail episodes=`，以及 `PLAYING`/`PLAYBACK_FAILED`。只有播放时钟前进且视频尺寸非零才记 `PLAYING`；不记录视频地址、播放凭据或密钥。

播放沿用上游模块运行时的回环会话，仅绑定 `127.0.0.1`，不作局域网服务。验收测试版不等于允许公开分发；公开发版前须单独审查第三方源码、模块及许可证。
