## 一键参数化部署 (`deploy_proxy.sh`)

面向 **64MB / 128MB 小内存、仅开放部分高位端口的 NAT VPS**，将 `http_proxy.sh` 和 `https_proxy.sh` 整合为非交互、幂等更新脚本，并自动补全全部缺失依赖（含 Alpine 下 `acme.sh` 所需的 `openssl`、`curl`、`tar`、`gzip`、`cronie`/`dcron` 等，自动识别 Cloudflare `CF_ZONE_ID` 及空闲内部回环端口）。

### 一行命令直接部署（推荐，公开仓库免 GitHub Token）

**HTTPS 代理（域名加密 + Cloudflare DNS 自动签发证书，无需 80/443）：**

```sh
(command -v curl >/dev/null || apk add --no-cache curl || (apt-get update && apt-get install -y curl)) && curl -fsSL https://raw.githubusercontent.com/MrCKR/http_proxy/refs/heads/main/deploy_proxy.sh -o deploy_proxy.sh && sh ./deploy_proxy.sh --domain proxy.example.com --port 34567 --user proxyuser --pass '你的密码' --cf-token '你的CF_Token'
```

**HTTP 代理（无域名场景）：**

```sh
(command -v curl >/dev/null || apk add --no-cache curl || (apt-get update && apt-get install -y curl)) && curl -fsSL https://raw.githubusercontent.com/MrCKR/http_proxy/refs/heads/main/deploy_proxy.sh -o deploy_proxy.sh && sh ./deploy_proxy.sh --mode http --port 34567 --user proxyuser --pass '你的密码'
```

> 非 root 用户请把 `sh ./deploy_proxy.sh` 替换为 `sudo sh ./deploy_proxy.sh`。密码也可省略 `--pass`，首次将自动生成强随机密码，后续重跑自动保留原密码。

### 常用管理命令

```sh
sh ./deploy_proxy.sh check       # 仅校验参数并预览（不需 root，不改动系统）
sh ./deploy_proxy.sh status      # 查看运行状态、外部入口和凭据
sh ./deploy_proxy.sh uninstall   # 停止服务并移除规则与脚本生成的文件
sh ./deploy_proxy.sh purge       # 执行 uninstall 并卸载 squid / stunnel 包
sh ./deploy_proxy.sh --help      # 查看全部可选参数
```

# http_proxy

http sudo:

```sh
curl -fsSL https://raw.githubusercontent.com/MrCKR/http_proxy/refs/heads/main/http_proxy.sh -o http_proxy.sh && chmod +x http_proxy.sh && sudo sh ./http_proxy.sh
```

http root:

```sh
curl -fsSL https://raw.githubusercontent.com/MrCKR/http_proxy/refs/heads/main/http_proxy.sh -o http_proxy.sh && chmod +x http_proxy.sh && sh ./http_proxy.sh
```

https sudo:

```sh
curl -fsSL https://raw.githubusercontent.com/MrCKR/http_proxy/refs/heads/main/https_proxy.sh -o https_proxy.sh && chmod +x https_proxy.sh && sudo sh ./https_proxy.sh
```

https root:

```sh
curl -fsSL https://raw.githubusercontent.com/MrCKR/http_proxy/refs/heads/main/https_proxy.sh -o https_proxy.sh && chmod +x https_proxy.sh && sh ./https_proxy.sh
```

## HTTPS 说明

- 对外端口是 HTTPS 端口 不是 Squid 端口,所以在配置宿主机端口转发时要转发到 HTTPS 端口

## Cloudflare Token

HTTPS 脚本如果选择 Cloudflare DNS 验证，会要求填写：

- Cloudflare API Token
- Cloudflare Zone ID 或 Cloudflare Account ID

申请方法：

1. 打开 Cloudflare 控制台。
2. 进入 右上角头像 -> My Profile（我的个人资料） -> API Tokens（API 令牌）。
3. 点击 Create Token（创建令牌）。
4. 建议用自定义 Token，不要用 Global API Key（全局 API 密钥）。
5. 给 Token 至少分配这些权限：
	- Zone -> DNS -> Edit（区域 -> DNS -> 编辑）
	- Zone -> Zone -> Read（区域 -> 区域信息 -> 读取）
6. Zone Resources（区域资源）里只选你要签发证书的域名，尽量不要放全部域名。
7. 创建后复制 Token，脚本会提示你输入。

Zone ID 和 Account ID 获取方法：

1. 打开目标域名。
2. 进入 Overview（概述） 页面。
3. 右侧 API 区域可以看到 Zone ID（区域 ID） 和 Account ID（账户 ID）。
4. 单域名场景推荐直接填 Zone ID（区域 ID）。
5. 如果你有多个域名都在同一个 Cloudflare 账号下，也可以改填 Account ID（账户 ID）。

说明：

- 第一次签发成功后，acme.sh 会保存 Cloudflare 凭据。
- 后续再次运行脚本时，Token 可以直接留空，复用已保存凭据。

## 自定义 DNS

如果你要自定义代理域名，例如 proxy.example.com，推荐这样配：

1. 打开 Cloudflare -> DNS。
2. 新增一条 A 记录。
3. Name（名称） 填你要用的子域名，例如 proxy。
4. IPv4 address（IPv4 地址） 填宿主机公网 IP，不是 NAT 机内网 IP。
5. Proxy status（代理状态） 必须选择 DNS only（仅 DNS），不能开 Proxied（已代理/小黄云）。
6. TTL（生存时间） 保持 Auto（自动） 即可。

如果你有 IPv6 公网，也可以额外加一条 AAAA 记录。

注意：

- 这个代理不是普通网站，Cloudflare 小黄云代理会干扰代理连接，所以必须用 DNS only（仅 DNS）。
- 如果你最终使用的不是 443，而是 8443 之类的自定义端口，客户端连接时要填写 域名:端口。
- 宿主机只需要把你设置的代理端口转发到 NAT 机对应端口即可。