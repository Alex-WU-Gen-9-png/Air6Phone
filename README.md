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
