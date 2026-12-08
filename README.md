# 🌱 WorkBuddy Auto

> 把每天重复点击的工作交给容器。  
> 配置一次，k3s 定时自动签到、做任务、领奖励，不需要一直开着电脑。

![Python](https://img.shields.io/badge/Python-3.11-blue)
![Docker](https://img.shields.io/badge/Docker-Container-2496ED)
![License](https://img.shields.io/badge/License-MIT-green)

## ✨ 它能做什么

| 功能 | 说明 |
| --- | --- |
| 🌞 每日签到 | 自动完成签到并领取奖励 |
| 🌱 成长任务 | 自动执行成长中心的云端任务 |
| 🎮 互动玩法 | 支持抽奖、盲盒、Buddy、旅行、连签兑换、补签等玩法 |
| 🔄 Token 续期 | 自动刷新 Token，并保存最新状态 |
| 👥 多账号 | 一个 Secret 可保存多个账号 |
| 📣 出错通知 | 仅在执行失败时推送 PushPlus 微信通知 |

k3s 的 CronJob 默认在北京时间 **07:00、12:00 和 23:30** 自动运行，容器跑完就退出。

## 🚀 部署概览

整套东西由三部分组成：

1. **镜像**：GitHub Actions 的 `Docker` 工作流把代码构建成镜像推到 GHCR
2. **凭据**：从 WorkBuddy 桌面端导出一次，存进 k3s Secret
3. **调度**：k3s 的两条 CronJob 按点拉起容器，续期状态存在 PVC 里

<details>
<summary><strong>⚙️ 技术原理（点击展开）</strong></summary>

### 核心执行流程

整套东西跑在容器里，不需要在服务器上装 WorkBuddy 桌面端。签到和成长任务都通过 HTTP 请求完成。

```mermaid
flowchart TD
    A[k3s CronJob 到点触发] --> B[容器从 PVC 恢复续期状态]
    B --> C{Token 是否需要续期}
    C -->|是| D[刷新 Token]
    C -->|否| E[查询状态并签到]
    D --> E
    E --> F[执行成长任务与领取奖励]
    F --> G[把最新状态写回 PVC]
    G --> H{运行是否出错}
    H -->|是| I[PushPlus 推送失败通知]
    H -->|否| J[安静退出]
```

### 模块与职责

| 模块 | 怎么实现 |
| --- | --- |
| 定时调度 | k3s 两条 CronJob，按北京时间 07:00、12:00、23:30 拉起容器 |
| 镜像发布 | GitHub Actions 的 `Docker` 工作流构建镜像推到 GHCR |
| 凭据管理 | Windows 桌面端导出 Token，存进 k3s Secret，首次运行时注入容器 |
| Token 续期 | 检查 Token 有效期和上次刷新时间，按需刷新并写回 PVC |
| 每日签到 | 调用 WorkBuddy 服务端签到接口，处理签到结果 |
| 成长任务 | 查询任务进度，执行云端任务并领取已完成任务的奖励 |
| 互动玩法 | 根据活动状态执行抽奖、盲盒、Buddy 旅行等操作 |
| 结果通知 | 只在出错时通过 PushPlus 发通知，成功不打扰 |

### 设计特点与运行边界

- **容器执行**：签到和成长任务靠 HTTP 请求完成，Windows 桌面端只负责导出一次凭据。
- **状态持久化**：续期后的 Token 写进 PVC，下次运行接着用，不用每次重新导入。
- **多账号隔离**：逐账号串行执行，单个账号失败不影响其他账号。
- **按状态执行**：根据任务完成情况补齐待办，重复运行不会重复领取。
- **平台限制**：依赖 Windows 桌面端的任务（RichMeow、技能尝鲜）在 Linux 容器里跳过；服务端活动规则、账号资格及接口变更可能影响执行。

### 安全与维护

- Secret 里的 Token 等同于账号密码，不要写进公开仓库或日志。
- Token 自动续期不等于永久有效，认证彻底失效时还是要重新导出。
- PVC 保存了续期状态，删掉就得从头导入凭据。
- 任务跑完要看日志核对，成功退出不代表每一项奖励都到账。
- 当前代码用 `verify=False` 跳过证书校验，后续维护建议打开 HTTPS 证书校验。

</details>

## 1. 获取 Token

凭据的提取和注入分两条路径：

| 平台 | 做什么 | 用什么 |
| --- | --- | --- |
| Windows | 从已登录的 WorkBuddy 桌面端导出 `手机号:AT:RT` | `extract-token.ps1` |
| Linux | 消费已导出的 `手机号:AT:RT`，注入容器 | 环境变量或 k3s Secret |

Linux 容器本身不解密桌面端凭据。凭据要在 Windows 上导出一次，再传到运行环境。

### Windows：导出凭据

先在要提取凭据的机器上装 WorkBuddy 桌面端并登录一次。脚本只读取认证文件，不修改客户端登录状态，也不发送网络请求。提取成功不代表已通过服务端有效性验证。

用仓库里的 [`extract-token.ps1`](extract-token.ps1)。支持 5.6 以上的加密凭据，自动处理 5.12 的启动器结构。

```powershell
# 交互式输入手机号
.\extract-token.ps1

# 手机号和结果文件一次传齐，适合 Sandbox 映射到宿主机的文件夹
.\extract-token.ps1 -Phone 你的手机号 -OutFile C:\share\token.txt

# 自动找不到客户端时手动指定
.\extract-token.ps1 -WorkbuddyExe "D:\WorkBuddy\WorkBuddy.exe"
```

如果 PowerShell 提示执行策略禁止运行，先执行 `Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass`。输出是一行 `手机号:AT:RT`，复制完整一行留着。

排查解密问题时可以用 [`diagnose-token.ps1`](diagnose-token.ps1)，它只输出客户端版本、认证文件结构和运行时绑定信息，不打印 token 或密钥。

### Linux：注入凭据

Linux 没有 WorkBuddy 桌面端，不需要也不做本地解密。把 Windows 导出的 `手机号:AT:RT` 交给容器即可，两种方式：

k3s 里存成 Secret，详见第 3 节：

```bash
kubectl create secret generic workbuddy-secrets \
  --from-literal=WORKBUDDY_REFRESH_TOKEN='手机号:AT:RT'
```

本地 docker 直接传环境变量，详见第 7 节：

```bash
docker run --rm \
  -v "$PWD/.wb-state:/data" \
  -e WORKBUDDY_REFRESH_TOKEN='手机号:AT:RT' \
  my-workbuddy-auto:test
```

多账号就写多行，每行一条 `手机号:AT:RT`。

> [!IMPORTANT]
> 这行凭据等同于账号密码。不要发到聊天群、不要写进公开仓库、不要截图发人。Windows Sandbox 关闭后会清空，记得先把结果存到宿主机。

## 2. 发布镜像到 GHCR

仓库里的 `.github/workflows/docker.yml` 会在推送到 `main` 分支时，自动构建镜像推到 `ghcr.io/heyshuo/my-workbuddy-auto`。也可以在 `Actions` 页面手动点 `Docker → Run workflow` 触发。

标签规则：

| 触发条件 | 标签 |
| --- | --- |
| 推 `main` 分支 | `latest`、`main`、`sha-xxxxxxx` |
| 推 `v1.2.3` 标签 | `v1.2.3`、`sha-xxxxxxx` |

工作流只在推送 `main` 或 `v*` 标签时触发。`latest` 无条件打在上，k3s 清单里用的就是这个标签。

工作流用内置的 `GITHUB_TOKEN` 推 GHCR，不需要额外配置 Secret。但要确认 `Settings → Actions → General → Workflow permissions` 是 `Read and write permissions`，否则没有 `packages: write` 权限。

等 `Docker` 工作流跑完、GHCR 上确认有镜像之后，再往下走。

## 3. 准备 k3s 凭据

k8s 资源都建在 `default` 命名空间，不用先建命名空间。

创建一个 Secret，把账号凭据和可选的 PushPlus key 一起放进去。`PUSHPLUS_TOKEN` 填 PushPlus 官网拿到的 token，不需要通知就留空字符串：

```bash
kubectl create secret generic workbuddy-secrets \
  --from-literal=WORKBUDDY_REFRESH_TOKEN='手机号:AT:RT' \
  --from-literal=PUSHPLUS_TOKEN='你的 PushPlus Token'
```

对应关系：

| Secret 里的 key | 注入的环境变量 | 作用 |
| --- | --- | --- |
| `WORKBUDDY_REFRESH_TOKEN` | `WORKBUDDY_REFRESH_TOKEN` | 登录凭据，必填 |
| `PUSHPLUS_TOKEN` | `PUSHPLUS_TOKEN` | PushPlus 微信通知（仅出错时发送），可选 |

两项都设了 `optional: true`，所以 Secret 里少一项也不会让 Pod 起不来。

通知只在出错时发送，运行成功不会收到消息。判断标准有两类：

- **账号级失败**：账号整体执行不下去，比如认证失效、查询接口 5xx。这种情况 Job 会被标记为 Failed，退出码 1。
- **任务步骤失败**：某个任务报错但流程继续，比如某个接口临时 400。这种情况只发通知，Job 仍然显示 Completed，退出码 0。

区分两者的原因：临时抖动不该让 `kubectl get job` 里堆满失败记录，但你有权知道它发生过。想换 key 或关掉通知，直接改 Secret：

```bash
kubectl create secret generic workbuddy-secrets \
  --from-literal=WORKBUDDY_REFRESH_TOKEN='手机号:AT:RT' \
  --from-literal=PUSHPLUS_TOKEN='新的 PushPlus Token' \
  --dry-run=client -o yaml | kubectl apply -f -
```

改完 Secret 后下一次 Job 会用新值，运行中的 Job 不会自动重读。

如果 GHCR 仓库是私有的，k3s 节点需要 pull secret。到 GitHub `Settings → Developer settings → Personal access tokens` 生成一个带 `read:packages` 权限的 PAT，然后执行：

```bash
kubectl create secret docker-registry workbuddy-ghcr \
  --docker-server=ghcr.io \
  --docker-username=你的 GitHub 用户名 \
  --docker-password='你的 PAT' \
  --docker-email=你的邮箱
```

## 4. 部署 CronJob

```bash
kubectl apply -f k8s/cronjob.yaml
```

清单里两条 CronJob 都带 `timeZone: Asia/Shanghai`：

| CronJob | 北京时间 |
| --- | --- |
| `workbuddy-daily` | 每天 07:00、12:00 |
| `workbuddy-night` | 每天 23:30 |

清单还建了一个 10Mi 的 PVC 挂到容器的 `/data`。续期后的 token 保存在这里，这个 PVC 不能删，删了就得重新从桌面端导一次凭据。

镜像标签用的是 `latest`，拉取策略是 `Always`，每次 Job 都会去 GHCR 拉最新的 `latest` 镜像。

## 5. 手动跑一次验证

```bash
kubectl create job --from=cronjob/workbuddy-daily workbuddy-manual
kubectl logs -l job-name=workbuddy-manual -f
```

日志里出现账号数、积分、任务完成情况，就说明部署成功。之后两个 CronJob 会按点自动跑。

## 6. 日常运维

查看最近的 Job：

```bash
kubectl get cronjob,job,pvc
```

更新镜像后改 tag，再应用清单，新 Job 会自动用新镜像：

```bash
kubectl apply -f k8s/cronjob.yaml
```

查看续期状态，需要进任一 Job 的 Pod：

```bash
kubectl exec <pod-name> -- cat /data/wb_refresh_tokens.json
```

桌面任务（`RichMeow`、`skill_1`）在 Linux 容器里会自动跳过，这是预期行为。这两项要一次性在 Windows 桌面端完成。

## 7. 本地构建验证

不需要 k3s 也能先确认镜像能打出来：

```bash
docker build -t my-workbuddy-auto:test .
docker run --rm my-workbuddy-auto:test --query
```

`--query` 只查积分和用量，不执行任务。真要跑全流程，需要把 token 通过环境变量传进去，并挂一个本地目录保存状态：

```bash
docker run --rm \
  -v "$PWD/.wb-state:/data" \
  -e WORKBUDDY_REFRESH_TOKEN='手机号:AT:RT' \
  -e PUSHPLUS_TOKEN='你的 PushPlus Token' \
  my-workbuddy-auto:test
```

## 🔄 Token 为什么不用天天换

第一次运行时 PVC 是空的，容器从 Secret 读取初始 token，刷新后写进 `/data` 的续期池。

后续运行会恢复这份续期池，并忽略 Secret 里的初始 token，改用轮换后的凭据。距上次刷新超过 10 天，或 AT 在 7 天内过期时，会自动续期并形成滚动循环。

所以正常情况下 Secret 只需要配置一次。只有认证彻底失效时才需要重新从桌面端导出凭据并更新 Secret。

多账号写在同一个 `WORKBUDDY_REFRESH_TOKEN` 里，每行一条 `手机号:AT:RT`。

## 📁 仓库里有什么

```text
.github/workflows/docker.yml  GHCR 镜像构建发布工作流
Dockerfile                   容器镜像定义
.dockerignore                镜像构建忽略规则
.gitattributes               换行符规则，保证 shell 脚本在 Linux 是 LF
docker-entrypoint.sh         容器入口脚本，负责状态恢复和保存
extract-token.ps1            Windows 凭据提取脚本
diagnose-token.ps1           凭据解密诊断脚本
k8s/cronjob.yaml             k3s 的 PVC 和两条 CronJob（default 命名空间）
daily.py                     主程序
requirements.txt             Python 依赖
LICENSE                      开源许可证
```

## 🔐 请认真看这几条

- 不要公开手机号、AT、RT 或 `wb_refresh_tokens.json`
- 真实凭据只放在私有环境的 Secret 和 PVC 里，不要写进 README、脚本或工作流文件
- 不要让多个集群或仓库同时运行同一个账号，否则 Token 可能互相覆盖
- 更换运行环境前，先停掉旧处的定时

## ❓ 常见问题

<details>
<summary><strong>为什么有些桌面任务没有执行？</strong></summary>

容器是 Linux，只能在 Windows 桌面端完成的任务会自动跳过，其他云端任务仍会正常运行。

</details>

<details>
<summary><strong>为什么提示找不到认证文件？</strong></summary>

请先登录 WorkBuddy 桌面端并进入主界面，然后重新运行提取脚本。

</details>

<details>
<summary><strong>以后还需要重新添加 Token 吗？</strong></summary>

通常不需要。容器会自动刷新并保存最新 Token；只有认证彻底失效时才需要重新获取。

</details>

## 📄 许可证

本项目采用 [MIT License](LICENSE)。

如果这个项目帮你省下了一点时间，欢迎点个 ⭐。
