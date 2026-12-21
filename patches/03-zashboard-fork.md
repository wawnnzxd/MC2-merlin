# 03 — zashboard 上游原版 dev（2026-12-18 生效）

用户改用 Zephyruso 原版。下载 [完整开发包](https://github.com/Zephyruso/zashboard/archive/refs/heads/gh-pages.zip)，去掉 zashboard-gh-pages/ 外层目录，将内容完整替换到 merlinclash/dashboard/zashboard/。同步两份插件的 yaml_basic/head.yaml、面板和 AP_Online 母版。不要把面板文件平铺到 dashboard/。运行 sh check.sh 后再打包。

本次 gh-pages 提交 ced644b8e3，对应 main a35833e。原仓库 2026-12-02 已归档，设置中显示的版本号仍为 3.30.0。以下自用版规则仅用于历史回退。

## 历史记录 — 自家 fork

不以 diff 形式存(几百个文件 12MB,diff 无意义)。记来源与重放方法:

- 来源:https://github.com/wawnnzxd/zashboard/releases —— 取 latest 的 `dist.zip`
- 当前固化版本：**Desire v3.30.0**（2026-12-02，版本号按上游正式版，包含整套 UI 和 Duo 适配）。主源、GT-BE19000AI 插件副本和本地完整 MC2 包已同步。 [自用发布](https://github.com/wawnnzxd/zashboard/releases/tag/v3.30.0) · [部署和回退](../../GT-BE19000AI/zashboard界面与Duo适配-2026-12-02/v3.30.0/README.md)
  历史：v3.29.1-c.3 于 12-02 固化三项修复；v3.29.1-c.2 于 10-26 固化；v3.29.1-c.1 于 09-29 固化。
- **历史 GitHub MC2 安装包不随面板 Release 自动重打**。本次没有重新发布 MC2 v1.2.2.15 远端资产;使用远端旧包重装后须检查面板版本,再通过自家 fork 的面板更新入口恢复最新版。
- ⚠️ **fork 每发一版,都要同步换掉包里这份**:`install_merlin.sh` 升级时会 `rm -rf` 整个 `dashboard` 再拷包里的,
  包里是旧版 ⇒ 重装 / 自更新 MC2 会把路由器上的面板悄悄退回旧版(09-29 发现包里还是 3.24,路由器已是 3.28)。
  换法:`gh release download <tag> --repo wawnnzxd/zashboard --pattern dist.zip`,解压后用 `dist/` 整个替换
  `merlinclash/dashboard/zashboard/`(旧目录挪废纸篓);目录不进 git,打包前 build.sh 会查 iCloud 冲突副本。
- ⚠️ **别装上游 Zephyruso/zashboard** —— 2026-08-25 误装过一次。判据很直观:
  **fork 版页面 `<title>` 是 `Desire`,上游版是 `zashboard`**,浏览器标签页一眼可辨。
  另外两版目录结构不同:上游 dist 是**平铺**(index.html 在根),
  MC2 要的是 `dashboard/zashboard/` 子目录结构(external-ui 指向那里),
  平铺直接解压会让 `/ui/zashboard/` 404。
- 手工重放:`gh release download <tag> --repo wawnnzxd/zashboard --pattern dist.zip`
  解压后把 `dist/` 内容整个替换 `merlinclash/dashboard/zashboard/`
- 为什么:MC2 上游 1.2.2 自带的 zashboard 是老架构(单文件打包,无 EarthGlobe/BackendSettings 等拆分页),
  功能落后于 fork。**每次上游更新都会把面板覆盖回老版**,本仓库固化 fork 版,安装即正确。

## ★★ 面板里那个「升级」按钮:提示对、动作错(2026-09-01 修)

fork 版面板的升级是**两段、各走各的**,这两段以前是错配的:

| 步骤 | 面板实际干的事 | 修之前的结果 |
|---|---|---|
| 检查更新 | `GET api.github.com/repos/**wawnnzxd**/zashboard/releases/latest` | ✅ 认 fork,会正确提示新版本号 |
| 点升级 | `POST /upgrade/ui` → **内核**按 `external-ui-url` 下载解压 | ❌ 那个 URL 指向**上游**,把 fork 覆盖成上游版 |

⇒ 症状会非常骗人:**面板明明提示的是我们 fork 的版本号,升完却变成上游版**
(`<title>` 由 `Desire` 变 `zashboard`,自家主题 `desire`/`desire-dark` 消失)。

已把 `external-ui-url` 改成 fork 的资产:

```yaml
external-ui: dashboard
external-ui-name: zashboard          # 内核据此解压到 dashboard/zashboard/
external-ui-url: https://github.com/wawnnzxd/zashboard/releases/latest/download/dist.zip
```

- ⚠️ **资产名是 `dist.zip` 不是 `dist-cdn-fonts.zip`** —— 后者是上游才有的变体;
  fork 只发 `dist.zip`(字体内嵌,路由器上不依赖外部 CDN,更稳)。
- ⚠️ **实际生效的是路由器上的 `merlinclash/yaml_basic/head.yaml`**。
  MC2 订阅时会把 `external-ui-*` 从配置里剥掉(跟 `dns`/`sniffer`/`hosts` 一样),
  所以 `merlinclash-config/AP_*.yaml` 里那份**只是母版/备忘录,改了不生效**。
  → **两处都要改**,否则白改。`yaml_bak` 里没有这几个键,不用管。
- ⚠️ `head.yaml` 是 MC2 自己的文件。2026-09-23 起两个安装器升级时**只补缺失文件、不覆盖** head.yaml;真正会用到包里那份的是**全新安装**和 koolshare 线**卸载后重装**(卸载会清空 yaml_basic)。
  2026-10-17 前,本仓库 `merlinclash/yaml_basic/head.yaml` 仍是上游 URL(只有 GT-BE19000AI/mc2-merlin/plugin 副本改了),已改成 fork 并在 check.sh 里加断言(不许出现 `Zephyruso`)。
  备份留在 `yaml_basic/head.yaml.bak-zash-20260901`。
- 内核的解压是对的:zip 里是 `dist/` 单顶层目录,内核会**自动剥掉这层**再放进
  `dashboard/zashboard/`,不会出现 `zashboard/dist/index.html` 那种嵌套。2026-09-01 实测。

### 升级流程(改完 URL 之后)

面板上直接点升级就行。命令行等价物:

```bash
curl -X POST -H 'Authorization: Bearer clash' http://192.168.0.1:9990/upgrade/ui
```

验收三件事:`<title>` 仍是 `Desire`、`assets/*.js` 里能 grep 到新版本号、
`http://192.168.0.1:9990/ui/zashboard/` 返回 200 且主 JS 能加载。
升级前先备份:`tar czf /jffs/koolshare/backup-zashboard-<版本>.tar.gz -C <dashboard目录> zashboard`。
