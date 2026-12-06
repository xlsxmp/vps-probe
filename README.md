# VPS 探针（Cloudflare Workers）

Worker + Durable Object 做服务端，VPS 上跑一个纯 bash 脚本定时上报，网页实时查看。

## 文件结构（放在同一个目录）

```
wrangler.toml   配置
index.js        Worker 入口：路由、鉴权
hub.js          Durable Object：状态存储、离线检测、Telegram 告警
page.html       仪表盘页面
agent.sh        VPS 端探针脚本
install.sh      VPS 端一键安装脚本
```

## 部署服务端

```bash
npm i -g wrangler
wrangler login
wrangler deploy                       # 记下输出的 https://vps-probe.xxx.workers.dev

wrangler secret put AGENT_TOKEN       # 探针上报密钥（自己生成一串随机字符）
wrangler secret put ADMIN_PASSWORD    # 网页访问密码

# 可选：离线 / 恢复时推送 Telegram
wrangler secret put TG_BOT_TOKEN
wrangler secret put TG_CHAT_ID
```

生成随机密钥：`openssl rand -hex 16`

## 安装探针（每台 VPS，root 执行）

```bash
curl -fsSL https://vps-probe.xxx.workers.dev/install.sh | sh -s -- <AGENT_TOKEN> 东京-01 30
```

支持 systemd（Debian / Ubuntu / CentOS 等）和 OpenRC（Alpine）。Alpine 需要先执行 `apk add curl`，bash 会由安装脚本自动装好。重复执行安装命令会用新的 token / 名称 / 间隔覆盖旧配置，机器 ID 保持不变。

参数依次为：AGENT_TOKEN、显示名称（可省略，默认主机名）、上报间隔秒数（可省略，默认 30）。

卸载：

```bash
curl -fsSL https://vps-probe.xxx.workers.dev/install.sh | sh -s -- uninstall
```

## 功能

- 在线 / 离线状态（90 秒无上报判定离线），离线与恢复可推送 Telegram
- CPU、内存、交换、磁盘使用率
- 实时上下行速率、累计流量、负载、TCP 连接数、进程数、运行时长
- 近 1 小时 CPU / 内存曲线
- 页面每 10 秒刷新（标签页在后台时暂停），手机可用

## 注意

- 免费计划每天 10 万次 Worker 请求，Durable Object 也是每天 10 万次。探针上报、网页刷新、定时检查都算请求。
- 按默认参数（上报 30 秒一次）：每台 VPS 约 2880 次/天，一个一直开着的页面约 8640 次/天，定时检查约 2880 次/天。20 台以内都够用。
- 如果把上报间隔改小，记得同步调大 hub.js 里的 `OFFLINE_MS`（至少是上报间隔的 3 倍）。
- 把 `wrangler.toml` 的 `PUBLIC_VIEW` 改成 `"true"` 可做免密码只读状态页（删除需密码）。
- 面板会显示每台服务器的国旗（Cloudflare 按来源 IP 判断，图片来自 flagcdn.com，加载失败时显示国家代码）和 IP（仅登录后可见）。不想显示 IP，把 `wrangler.toml` 的 `SHOW_IP` 改成 `"false"`。
- 探针仅支持 Linux（读取 /proc），磁盘统计的是根分区 `/`。
