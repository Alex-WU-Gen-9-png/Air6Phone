# Air6 Phone · macOS

Air6 Phone 通过配对的 AirOS HTTPS 管理接口控制 SIM 通话。Mac 提供麦克风、播放设备和原生 SwiftUI 窗口，Air6 负责蜂窝网络。保持两端在同一可信局域网内。功能变化见 [更新记录](CHANGELOG.md)。

## 从源码构建

需要 Apple Silicon Mac、macOS 15 或更新版本及带 Swift 6 工具链的 Xcode。先运行离线测试，不需要 SIM、现有配对、密码或管理员权限。

```sh
swift test
cp Device.example.plist Device.local.plist
```

在本机编辑 `Device.local.plist`。填写局域网 IPv4 地址及 **AirOS HTTPS 叶证书的 DER 数据的 SHA-256**，使用 64 个小写十六进制字符。请先从可信途径核实证书。若已经安全地取得设备的 PEM 证书文件，可用 `openssl x509 -in server.pem -outform DER | shasum -a 256` 计算。不要把证书、口令、会话或实际配对文件加入 Git。

```sh
./build.command
```

在 `Artifacts/release` 中打开生成的 App。它采用本机临时签名，只在本地打包配对资料。应用包不得作为公共制品上传。可运行以下命令进行无声硬件自检。

```sh
"Artifacts/release/Air6 Phone.app/Contents/MacOS/Air6Phone" --hardware-check
```

## 通话

1. 在「声音与设备」选择麦克风和扬声器。可先用模拟模式检查来电、接听和多路通话，不会连接 SIM。
2. 用 AirOS 管理密码登录。按需允许本地网络和麦克风。选择记住登录时只把会话放入本机钥匙串。退出登录会移除相应的本地会话。
3. 真实拨号需单独确认，可能产生费用。请避免同时在管理网页和 App 中打开语音。保持、交换、合并及 DTMF 取决于基带和运营商。App 退出不会保证 SIM 通话结束。
4. 默认以 16 kHz、16 位、单声道小端 PCM 在局域网传输。该格式不能说明运营商实际使用的蜂窝语音编码。测试时应以两端听感和设备状态共同判断结果。

## 设备、短信和通知

- 左下角菜单可为不同局域网设备分别保存配对。每台设备按地址、端口和证书区分。切换时清空上一个设备的消息、拨号输入和草稿，通话期间限制切换。
- 「IMS 与网络」显示实际设备提供的运营商、信号、固件和 IMS 信息。修改 IMS 或 APN 前请确认线路空闲。
- 发送短信会使用设备内的 SIM，确认号码和预计段数后才发出。普通固件的短信列表请求可能从基带导入并清理副本，写库失败时也可能丢失基带副本。
- 可在「声音与设备」模拟来电通知。应用关闭或 Mac 休眠时不能依赖桌面提醒。

## 可选的 Opus 试验

常规构建不需要 Opus。可选试验包使用 Apple Silicon Homebrew 的 libopus 静态库和头文件，目标是 macOS 26。第三方许可随包保留。

    AIR6_OPUS_TRIAL=1 swift test
    ./build.command --opus

试验客户端需要单独部署的设备端桥接程序。它不会上传二进制或启用常驻服务。仅允许最初配对的设备、明确授权的一次外呼和短时标记。SSH 使用专用密钥及独立固定主机密钥清单，不接受交互登录。不满足条件时继续使用 PCM。常规测试不连接真实设备。仅在受控环境设置 A6_LOOP_SHA 和 A6_LOOP_DEVICE，单独运行生成音频的集成回环。不要分发真实配对、试验标记及信任材料。
