# Claudex

[English](README.md)

### Claude Code 的壳，GPT-5.6 Sol 的脑，一条命令。

通过仅监听本机的私有 [CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI)，在 Claude Code 中使用自己 ChatGPT/Codex 订阅可访问的模型，同时不修改现有 Claude Code 或 Codex 配置。

> “If this gets blocked, I owe you a reset.”
>
> — [Tibo 分享最初三步 `claudex` 教程后的原话](https://x.com/thsottiaux/status/2076119366647894371)

[![Release](https://img.shields.io/github/v/release/liuzhao1225/claudex)](https://github.com/liuzhao1225/claudex/releases/latest)
[![CI](https://github.com/liuzhao1225/claudex/actions/workflows/ci.yml/badge.svg)](https://github.com/liuzhao1225/claudex/actions/workflows/ci.yml)
![Platform](https://img.shields.io/badge/platform-macOS%20%7C%20Linux-blue)
[![License](https://img.shields.io/badge/license-MIT-green)](LICENSE)

## 一键安装

```bash
curl -fsSL https://github.com/liuzhao1225/claudex/releases/latest/download/install.sh | bash
```

**Claude Code 编排 · Codex 模型 · 仅本机监听 · 可回退卸载**

> [!CAUTION]
> Claudex 是非官方社区项目。Tibo 的发帖属于个人公开讨论，不代表 OpenAI 政策、条款豁免、官方背书或账号安全承诺。Anthropic 不支持通过 gateway 将 Claude Code 路由到非 Claude 模型。使用本项目可能带来账号风险，安装前请阅读[账号与条款风险](#账号与条款风险)。

### 前置条件

- arm64 或 x86_64 的 macOS/Linux
- [Claude Code](https://code.claude.com/docs/en/installation)
- 可使用 Codex 的 ChatGPT 账号
- `curl`、`tar`、`shasum` 或 `sha256sum`

安装器会下载并校验锁定版本的 CLIProxyAPI，创建仅监听 `127.0.0.1` 的私有配置，打开 Codex OAuth，启动代理并确认 `gpt-5.6-sol` 可用。浏览器里的 OAuth 授权仍需本人完成。

安装完成后运行：

```bash
claudex
```

如果 Claudex 帮你省下了配置时间，欢迎给[仓库点一个 Star](https://github.com/liuzhao1225/claudex)。

如果没有 Claude Code，安装器会在写入任何文件之前停止并显示官方安装链接。Codex CLI 不是 CPA OAuth 的硬依赖；缺失时安装器会给出[官方 Codex 安装链接](https://github.com/openai/codex)并继续。

## 隔离边界

Claudex 的主要安装文件位于以下用户目录：

```text
~/.local/bin/claudex
~/.config/claudex/
~/.local/share/claudex/
~/.local/state/claudex/
```

同时支持相应的 XDG 环境变量。唯一的额外触点是 shell 配置：若 `~/.local/bin` 不在 `PATH`，安装器会在原文件旁创建带时间戳的备份，再写入带明确标记、可卸载的 PATH 区块。

Claudex 不会：

- 修改 Claude Code 或 Codex 的全局配置；Claudex 插件只加载到当前子进程；
- 读取或复制 `~/.codex/auth.json`；
- 复用、覆盖或停止用户已有的 CLIProxyAPI；
- 安装 LaunchAgent、systemd 或开机服务；
- 将代理暴露到本机之外；
- 静默自动更新。

## 命令

```text
claudex [Claude Code 参数...]          通过私有代理启动 Claude Code
claudex -- [Claude Code 参数...]        绕过管理子命令名称匹配并完整透传
claudex setup [--model MODEL]           修复安装、重做 OAuth 并验证模型
claudex login [--no-browser]            重做 Codex OAuth
claudex doctor                          运行脱敏诊断
claudex start|stop|restart|status       管理私有代理进程
claudex update                          安装最新经 checksum 检查的 Claudex Release
claudex rollback                        回退到上一已安装版本
claudex uninstall [--keep-auth]         卸载；可选择保留 OAuth 文件
claudex version                         显示 Claudex 与 CPA 版本
```

默认模型为 `gpt-5.6-sol`。如果用户显式传入 Claude Code 的 `--model`，Claudex 会原样保留，不会重复追加。

## Codex 服务端压缩

Claude Code 执行 `/compact` 或自动压缩时，Claudex 会请求 Codex 生成不透明的服务端压缩项。后续请求保留当前系统提示，只发送该压缩项和压缩后的新消息。若服务端请求、hook、插件或本地状态失败，Claude Code 会继续使用自身的文本摘要，不会阻塞会话。恢复和分叉会按摘要内容找到压缩项，不依赖原会话 ID。

压缩状态保存在 `~/.local/state/claudex/compaction`。目录权限为 `0700`，文件权限为 `0600`。Claudex 不会输出 prompt、摘要、token 或不透明压缩内容。

Claudex 只给当前 `claude` 子进程临时设置已实际验证的 gateway、默认模型、子代理模型和压缩变量；不会复刻原帖中额外的行为和性能覆盖项：始终开启 effort、固定工具并发、关闭 Tool Search。其中部分控制项现在已有 Anthropic 文档，但不属于 Claudex 的最小本机验证配置。

## 安全设计

- 每个 Claudex Release 锁定一版已测试的 CLIProxyAPI。
- 上游压缩包必须匹配仓库评审过的 SHA-256 才会解压。
- 代理仅绑定 `127.0.0.1`，管理 API 和控制面板均关闭。
- 随机生成 256 位本地 API token，保存为 `0600` 文件，`doctor` 不会输出它。
- 配置、OAuth、运行文件和状态目录仅当前用户可读。
- 停止代理前会解析并精确匹配 PID 和 Claudex 私有二进制路径，避免误杀其他进程。
- 更新必须显式执行，采用暂存和 checksum 检查；安装失败或更新后的健康检查失败时恢复上一已安装版本。更新前未运行的代理会在验证后重新停止。

代理仍会把请求和凭据发往所选上游服务。使用账号或私有代码前，请自行审查 [CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI)。

## 可审计安装

一行命令属于便捷 bootstrap。希望先验证不可变 Release 和构建证明时，可以执行：

```bash
version=v0.2.0

gh release download "$version" \
  --repo liuzhao1225/claudex \
  --pattern install.sh \
  --pattern SHA256SUMS

expected=$(awk '$2 == "install.sh" { print $1 }' SHA256SUMS)
if command -v shasum >/dev/null 2>&1; then
  actual=$(shasum -a 256 install.sh | awk '{ print $1 }')
else
  actual=$(sha256sum install.sh | awk '{ print $1 }')
fi
test -n "$expected" && test "$actual" = "$expected"

gh release verify "$version" --repo liuzhao1225/claudex
gh release verify-asset "$version" install.sh --repo liuzhao1225/claudex
gh attestation verify install.sh \
  --repo liuzhao1225/claudex \
  --signer-workflow liuzhao1225/claudex/.github/workflows/release.yml

bash install.sh
```

## 常见问题

```bash
claudex doctor
claudex status
```

- **1455 被占用：** 这是 Codex OAuth 回调端口，关闭占用进程后重新运行 `claudex login`。
- **8317 被占用：** 首次安装会自动选择到 8399 之间的下一个空闲端口；持久化端口后来被占用时运行 `claudex setup` 修复。
- **没有 `gpt-5.6-sol`：** 安装器列出账号当前可见的 `gpt-*` 模型并返回失败，不会静默替换。
- **无桌面 Linux：** 使用 `claudex setup --no-browser` 或 `claudex login --no-browser`。

## 账号与条款风险

相关思路由 Theo 和 Tibo 个人公开分享，技术实现来自第三方 CLIProxyAPI。这些帖子不等同于产品文档、条款豁免、账号安全承诺或官方批准订阅反代。

- [Theo 的最初体验帖](https://x.com/theo/status/2075776733626892542)
- [Tibo 请求分享配置](https://x.com/thsottiaux/status/2075830097488249060)
- [Theo 的简版步骤](https://x.com/theo/status/2076114415368482854)
- [Tibo 的三步帖](https://x.com/thsottiaux/status/2076119366647894371)
- [CLIProxyAPI Codex OAuth 文档](https://help.router-for.me/configuration/provider/codex)
- [CLIProxyAPI Claude Code 文档](https://help.router-for.me/agent-client/claude-code)

使用前请自行阅读当前有效的服务方文件：

- [Anthropic：LLM gateway 及不支持非 Claude 模型路由的说明](https://code.claude.com/docs/en/llm-gateway)
- [Anthropic：Claude Code gateway 连接配置](https://code.claude.com/docs/en/llm-gateway-connect)
- [OpenAI：通过 ChatGPT 方案使用 Codex](https://help.openai.com/en/articles/11369540-using-codex-with-your-chatgpt-plan)
- [OpenAI：ChatGPT Pro 方案限制](https://help.openai.com/en/articles/9793128-about-chatgpt-pro-plans)
- [OpenAI 使用条款](https://openai.com/policies/terms-of-use/)

Plus、Pro、Business、Enterprise 等不同账号类型适用的方案说明并不完全相同。政策和产品行为随时可能变化，是否符合账号适用协议和方案说明由使用者自行判断。

## 开发

```bash
shellcheck install.sh bin/claudex scripts/*.sh
shfmt -d -i 2 -ci install.sh bin/claudex scripts/*.sh
./scripts/build-compaction.sh
(cd compaction && go test ./...)
bats tests
./scripts/verify-dependency-lock.sh
./scripts/package.sh v0.2.0 dist
```

安全问题请阅读 [SECURITY.md](SECURITY.md)。项目采用 [MIT License](LICENSE)。

## Star History

<a href="https://www.star-history.com/?repos=liuzhao1225%2Fclaudex&type=date&legend=top-left">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/chart?repos=liuzhao1225/claudex&type=date&theme=dark&legend=top-left&sealed_token=mr3AelFbeiQFUtpfh1FIIksnxRswny33p_-RbadMn2xGk6PwVM1yY2IKT87mj6RHSJz53fT7zrnE1REuZOaBWMXKDNxRoDbb81y3BL6dCtFkrUAfQwtIMQ" />
   <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/chart?repos=liuzhao1225/claudex&type=date&legend=top-left&sealed_token=mr3AelFbeiQFUtpfh1FIIksnxRswny33p_-RbadMn2xGk6PwVM1yY2IKT87mj6RHSJz53fT7zrnE1REuZOaBWMXKDNxRoDbb81y3BL6dCtFkrUAfQwtIMQ" />
   <img alt="Star History Chart" src="https://api.star-history.com/chart?repos=liuzhao1225/claudex&type=date&legend=top-left&sealed_token=mr3AelFbeiQFUtpfh1FIIksnxRswny33p_-RbadMn2xGk6PwVM1yY2IKT87mj6RHSJz53fT7zrnE1REuZOaBWMXKDNxRoDbb81y3BL6dCtFkrUAfQwtIMQ" />
 </picture>
</a>
