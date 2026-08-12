# sing-box 1.14 / Surge WARP 配置生成器

一个独立的 Bash 脚本，用来注册免费的 Cloudflare WARP 设备，并生成适用于 **sing-box 1.14** 的完整配置文件。

仓库同时提供 `generate-surge-warp.sh`，可注册独立的 WARP 设备并生成适用于 **Surge Mac 6.9.0+ / Surge iOS 5.20.0+** 的 WireGuard 配置。

脚本使用新版 `endpoints.type = "wireguard"` 格式，不使用已被移除的旧版 WireGuard outbound。生成的配置定义了一个 mixed 代理端口，应用后同时支持 SOCKS5 和 HTTP。

脚本**只生成配置**，不会覆盖 `/etc/sing-box/config.json`，也不会启动或重启 sing-box。配置固定保存为：

```text
/root/sing-box-warp-1.14.txt
```

> [!IMPORTANT]
> sing-box 1.14 目前仍可能处于预发布阶段。建议使用与你的平台和配置格式匹配的 1.14 版本，并在替换现有配置前做好备份。

## 功能

- 自动生成 X25519 WireGuard 密钥
- 自动注册新的免费 Cloudflare WARP 设备
- 自动提取 WARP IPv4、IPv6 和 `reserved` 参数
- 生成 sing-box 1.14 WireGuard Endpoint 配置
- 默认提供 `127.0.0.1:2080` mixed 代理
- 本机存在 `sing-box` 时自动执行配置检查
- 只生成 TXT 配置，不修改现有 sing-box 配置
- 输出文件权限自动设置为 `600`
- 支持 Linux；同时兼容安装了 Python `cryptography` 的 macOS

## 依赖

必须安装：

- Bash
- curl
- jq
- OpenSSL 1.1.1 或更高版本
- base64、od 等基础命令

Ubuntu / Debian：

```bash
sudo apt update
sudo apt install -y curl jq openssl coreutils
```

Alpine Linux：

```bash
sudo apk add bash curl jq openssl coreutils
```

Fedora / Rocky Linux / AlmaLinux：

```bash
sudo dnf install -y bash curl jq openssl coreutils
```

## 快速开始

下载安装脚本：

```bash
curl -fLO https://raw.githubusercontent.com/akaagiao1/sing-box-warp/main/generate-singbox-1.14-warp.sh
chmod +x generate-singbox-1.14-warp.sh
```

生成配置：

```bash
sudo ./generate-singbox-1.14-warp.sh
```

生成 Surge 配置：

```bash
curl -fLO https://raw.githubusercontent.com/akaagiao1/sing-box-warp/main/generate-surge-warp.sh
chmod +x generate-surge-warp.sh
sudo ./generate-surge-warp.sh
```

Surge 配置默认保存到 `/root/surge-warp.conf`。将该文件导入 Surge 后，可在 `Proxy` 策略组中选择 `WARP`。也可以用 `-o FILE` 指定输出位置。

> [!IMPORTANT]
> Surge 配置包含设备专属 WireGuard 私钥。请勿提交到公开仓库或分享给他人。

生成结果：

```text
/root/sing-box-warp-1.14.txt
```

查看配置：

```bash
sudo cat /root/sing-box-warp-1.14.txt
```

该文件内容是 JSON 格式，只是按需求使用 `.txt` 扩展名。脚本生成完成后即退出，不会应用配置。

## 命令参数

```text
    --listen ADDRESS    mixed 代理监听地址，默认 127.0.0.1
-p, --port PORT         mixed 代理端口，默认 2080
    --endpoint HOST     WARP 接入点
    --endpoint-port N   WARP 接入端口，默认 2408
    --mtu N             WireGuard MTU，默认 1280
    --no-check          跳过 sing-box 配置检查
-h, --help              显示帮助
```

自定义监听端口：

```bash
sudo ./generate-singbox-1.14-warp.sh --port 1080
```

## 监听局域网

如确实需要让局域网设备连接，可以监听所有网卡：

```bash
sudo ./generate-singbox-1.14-warp.sh --listen 0.0.0.0 --port 2080
```

> [!WARNING]
> 监听 `0.0.0.0` 会让其他设备访问代理。请务必通过防火墙限制来源地址，切勿直接将代理端口暴露到公网。

## 常见问题

### 提示缺少依赖

按照上方“依赖”章节安装相应软件，然后重新运行脚本。

### OpenSSL 不支持 X25519

请升级到 OpenSSL 1.1.1 或更高版本。macOS 自带的 LibreSSL 可能不支持所需命令；脚本会在系统已安装 Python `cryptography` 时自动使用它作为兼容方案。

### Cloudflare 注册失败

检查系统时间和网络连接，并确认可以访问：

```text
https://api.cloudflareclient.com
```

短时间内反复运行会创建多个 WARP 注册设备，也可能触发接口限制，请稍后再试。

### 配置生成成功但无法联网

确认服务器允许 UDP 出站，并检查 WARP 接入端口是否被网络或防火墙拦截。也可以先执行：

```bash
sing-box check -c /root/sing-box-warp-1.14.txt
```

## 安全说明

- 生成的 JSON 含有 WARP WireGuard 私钥，请勿公开上传或分享。
- 配置固定保存在 `/root/sing-box-warp-1.14.txt`，文件权限为 `600`。
- 脚本不会写入 `/etc/sing-box`，不会管理 sing-box 服务。
- 每次运行都会注册一个新的 WARP 设备并生成一套新密钥。
- 本项目不是 Cloudflare 或 SagerNet 官方项目。
- 使用前请遵守 Cloudflare WARP 服务条款以及当地法律法规。

## 参考

- [sing-box WireGuard Endpoint 文档](https://sing-box.sagernet.org/configuration/endpoint/wireguard/)
- [sing-box GitHub](https://github.com/SagerNet/sing-box)
- [Cloudflare WARP Linux 客户端文档](https://developers.cloudflare.com/warp-client/get-started/linux/)

## License

MIT
