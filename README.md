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
| 📣 消息通知 | 可选 PushPlus 微信通知 |

k3s 的 CronJob 默认在北京时间 **07:00、12:00 和 23:30** 自动运行，容器跑完就退出。

## 🚀 部署概览

整套东西由三部分组成：

1. **镜像**：GitHub Actions 的 `Docker` 工作流把代码构建成镜像推到 GHCR
2. **凭据**：从 WorkBuddy 桌面端导出一次，存进 k3s Secret
3. **调度**：k3s 的两条 CronJob 按点拉起容器，续期状态存在 PVC 里

## 1. 获取 Token

先在要提取凭据的那台机器上装 WorkBuddy 桌面端并登录一次。脚本只读取认证文件，不修改客户端登录状态，也不发送网络请求。提取成功不代表已通过服务端有效性验证。

**Windows（含 Windows Sandbox）**：直接用仓库里的 [`extract-token.ps1`](extract-token.ps1)。支持 5.6 以上的加密凭据，自动处理 5.12 的启动器结构。

```powershell
# 交互式输入手机号
.\extract-token.ps1

# 手机号和结果文件一次传齐，适合 Sandbox 映射到宿主机的文件夹
.\extract-token.ps1 -Phone 13800138000 -OutFile C:\share\token.txt

# 自动找不到客户端时手动指定
.\extract-token.ps1 -WorkbuddyExe "D:\WorkBuddy\WorkBuddy.exe"
```

如果 PowerShell 提示执行策略禁止运行，先执行 `Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass`。输出是一行 `手机号:AT:RT`，复制完整一行留着。

排查解密问题时可以用 [`diagnose-token.ps1`](diagnose-token.ps1)，它只输出客户端版本、认证文件结构和运行时绑定信息，不打印 token 或密钥。

**macOS**：打开 Terminal，确认有 Python 3，完整复制下面代码块运行。

```bash
python3 - <<'PY'
import json
import os
import plistlib
import re
import subprocess
import sys
from pathlib import Path

def fail(msg):
    sys.exit("提取失败：" + msg)

try:
    with open("/dev/tty", "w") as tty:
        tty.write("请输入当前 WorkBuddy 账号的手机号：")
        tty.flush()
    with open("/dev/tty", "r") as tty:
        phone = tty.readline().strip()
except OSError:
    fail("无法读取手机号，请在 Mac 终端运行。")
if not re.fullmatch(r"\+?[0-9]{5,20}", phone):
    fail("手机号为空或格式不正确。")

path = Path.home() / "Library/Application Support/CodeBuddyExtension/Data/Public/auth/workbuddy-desktop.info"
try:
    data = json.loads(path.read_text(encoding="utf-8"))
except Exception:
    fail("无法读取认证文件，请先登录 WorkBuddy。")
auth = data.get("auth") or {}
values = {}
for field in ("accessToken", "refreshToken"):
    top = data.get(field)
    values[field] = top if isinstance(top, str) and top else auth.get(field)
    if values[field] is None:
        fail("认证文件缺少 " + field)

js = r"""
const crypto = require('crypto');
let input = '';
process.stdin.setEncoding('utf8');
process.stdin.on('data', s => input += s);
process.stdin.on('end', () => {
  let key;
  try {
    function decrypt(v) {
      if (typeof v === 'string') return v;
      if (!v || v.$wbEncrypted !== 1) throw Error('UNSUPPORTED_FORMAT');
      const e = JSON.parse(Buffer.from(v.envelope,'base64').toString('utf8'));
      if (e.suite !== 1) throw Error('UNSUPPORTED_SUITE');
      if (!key) {
        const p = JSON.parse(process._linkedBinding('electron_browser_workbuddy_storage').loggerGet());
        if (p.version !== 1 || typeof p.atRestSecretKey !== 'string')
          throw Error('RUNTIME_UNAVAILABLE');
        key = crypto.createHash('sha256').update(p.atRestSecretKey,'utf8').digest();
      }
      if (crypto.createHash('sha256').update(key).digest('hex').slice(0,16) !== e.keyId)
        throw Error('KEY_MISMATCH');
      function lp(s) {
        const b = Buffer.from(s,'utf8'), n = Buffer.alloc(4);
        n.writeUInt32BE(b.length);
        return Buffer.concat([n,b]);
      }
      const aad = Buffer.concat([
        Buffer.from('WB-AAD\0','ascii'), Buffer.from([1]),
        lp('WBEV1'), lp('sym-v1'), Buffer.from([0,0,0,1]),
        lp(e.keyId), Buffer.from([2,0,0])
      ]);
      const c = crypto.createDecipheriv('aes-256-gcm',key,Buffer.from(e.nonce,'base64'),{authTagLength:16});
      c.setAAD(aad);
      c.setAuthTag(Buffer.from(e.authTag,'base64'));
      const plain = Buffer.concat([c.update(Buffer.from(e.ciphertext,'base64')),c.final()]);
      try { return plain.toString('utf8'); }
      finally { plain.fill(0); }
    }
    const result = {};
    for (const [k,v] of Object.entries(JSON.parse(input))) result[k] = decrypt(v);
    process.stdout.write(JSON.stringify({ok:true,result}));
  } catch (e) {
    const allowed = ['UNSUPPORTED_FORMAT','UNSUPPORTED_SUITE','RUNTIME_UNAVAILABLE','KEY_MISMATCH'];
    process.stdout.write(JSON.stringify({
      ok:false,error:allowed.includes(e.message) ? e.message : 'DECRYPT_FAILED'
    }));
  } finally {
    if (key) key.fill(0);
  }
});
"""

if any(not isinstance(v, str) for v in values.values()):
    executables = []
    override = os.environ.get("WORKBUDDY_EXE")
    if override:
        executables.append(Path(override).expanduser())
    else:
        for root in (Path("/Applications"), Path.home() / "Applications"):
            for bundle in root.glob("*.app"):
                if "workbuddy" not in bundle.name.lower():
                    continue
                try:
                    with (bundle / "Contents/Info.plist").open("rb") as f:
                        name = plistlib.load(f)["CFBundleExecutable"]
                    if Path(name).name == name:
                        executables.append(bundle / "Contents/MacOS" / name)
                except Exception:
                    pass
    executables = [p for p in executables if p.is_file()]
    if not executables:
        fail("未找到 WorkBuddy 客户端。")
    env = os.environ.copy()
    env["ELECTRON_RUN_AS_NODE"] = "1"
    errors = []
    for exe in executables:
        try:
            proc = subprocess.run(
                [str(exe), "-e", js], input=json.dumps(values),
                text=True, capture_output=True, env=env, timeout=20
            )
            result = json.loads(proc.stdout)
            if result.get("ok"):
                values = result["result"]
                break
            errors.append(result.get("error", "UNKNOWN"))
        except subprocess.TimeoutExpired:
            errors.append("TIMEOUT")
        except Exception:
            errors.append("RUNTIME_UNAVAILABLE")
    else:
        fail("解密未成功：" + ", ".join(errors))

def normalize(v):
    if not isinstance(v, str):
        return ""
    v = v.strip()
    for _ in range(2):
        try:
            decoded = json.loads(v)
        except (ValueError, TypeError):
            break
        if not isinstance(decoded, str):
            break
        v = decoded.strip()
    return v

at = normalize(values["accessToken"])
rt = normalize(values["refreshToken"])
for name, value in (("AT", at), ("RT", rt)):
    if not re.fullmatch(r"[A-Za-z0-9._~+/-]+=*", value):
        fail(name + " 为空或格式异常，未输出凭据。")

print(f"{phone}:{at}:{rt}")
PY
```

输出同样是 `手机号:AT:RT`。多个账号就分别提取，每行一条。

> [!IMPORTANT]
> 这行凭据等同于账号密码。不要发到聊天群、不要写进公开仓库、不要截图发人。Windows Sandbox 关闭后会清空，记得先把结果存到宿主机。

## 2. 发布镜像到 GHCR

仓库里的 `.github/workflows/docker.yml` 会在推送到 `main`、`master` 或 `clean-template` 分支时，自动构建镜像推到 `ghcr.io/heyshuo/my-workbuddy-auto`。也可以在 `Actions` 页面手动点 `Docker → Run workflow` 触发。

标签规则：

| 触发条件 | 标签 |
| --- | --- |
| 推默认分支 | `latest`、分支名、`sha-xxxxxxx` |
| 推其他分支 | 分支名、`sha-xxxxxxx` |
| 推 `v1.2.3` 标签 | `v1.2.3`、`sha-xxxxxxx` |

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
| `PUSHPLUS_TOKEN` | `PUSHPLUS_TOKEN` | PushPlus 微信通知，可选 |

两项都设了 `optional: true`，所以 Secret 里少一项也不会让 Pod 起不来。运行结果会在每次任务结束后推送到微信。想换 key 或加通知，直接改 Secret：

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

这里有个前提：必须把 `main` 设为 GitHub 仓库的默认分支，`Docker` 工作流才会打出 `latest` 标签。如果默认分支还指向 `clean-template`，就到 `Settings → General → Default branch` 改成 `main`，然后重新触发一次 `Docker` 工作流。改完默认分支后，已有的 `latest` 不会自动补上，要重跑工作流。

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
