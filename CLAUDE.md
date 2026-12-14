# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## 仓库注意事项

- 更新版本前，检查项目 Github 该版本是否已经发布 Release，若未发布则继续在当前版本写。
- 更新版本要同时递增 `pubspec.yaml` 的版本号与构建号。
- 更新内容写在 `CHANGELOG.md` 。标题为完整版本号（如 `## 0.2.72+79`），每个版本的更新日志不得超过3500字。
- 每条更新日志只需简单描述，不需要具体的说明。
- 未验证的改动标为开发快照，提醒用户在对应平台进行实机测试，验证通过后，移除标记。
- 不新增解释性代码注释，必要的编译或工具指令除外。采用清晰命名和模块边界。
- 不为UI类内容编写单元测试，直接叫用户打开实际界面查看。
- 合并外部 PR 时，先用 `git merge --no-ff` 把 PR 原提交原样合进本地 `main`，合并提交只解决冲突（如 `CHANGELOG.md` 同版本标题去重），不改 PR 内容；需要的修订另起提交。不用 cherry-pick、squash 或 amend PR 提交，保证推送后 GitHub 将 PR 显示为 Merged。

## 站源

本体仅内置 `红果` 站源，站源是运行时加载的 JS 模块，由 GitHub 组织 `guoapp-modules` 统一管理。

## 模块发布（必读）

模块有**两条互不相通的更新链**，改错地方等于没改。

### 判定

`maccms`、`hongguo` 是**内置模块**（CI 里 `BUNDLED_MODULES` 注入），走**云更新通道**：
App 只读 `{UPDATE_SERVER_URL}/v1/modules/{id}/latest.json`，对 zip 做 SHA256 + Ed25519 校验。
**推 GitHub 仓库对它们完全无效。**

其余模块走 **GitHub 索引**：`wangluoba12/guoapp-index` 的 `index.json` 指向各模块仓库的 tag。

### 统一发布工具

```bash
cd /root/deek
python3 publish_module.py {id} --dir ./模块目录 --bump patch   # 发布
python3 publish_module.py {id} --dir ./模块目录 --dry-run       # 只校验
python3 publish_module.py --audit                              # 全量体检
```

工具自动分流：内置模块 → 打包+签名+部署 latest.json+同步站点根 zip；第三方模块 → 推仓库+打 tag+更新索引。两者都会先跑校验。

### 校验拦什么

- `id` 格式、`api` 必须为 1、`adult` 必须是布尔
- `capabilities` 必须命中 App 白名单（`native/core/module_loader.go` 的 `moduleCapabilityTypes`）；
  写了未知能力会导致**整个模块加载失败**并报「未知能力」
- 章节对象**禁止写 `pageUrl`**：App 的 `Episode.route` 会把它当线路名渲染成 URL。
  备用线路请用 `playPage`（App 不认此字段，在 `resolveMedia` 里读 `task.chapter.playPage`）
- `main.js` 不超过 4MB

### 版本号

云更新用 `newerModuleVersion(release, installed)` 严格递增比较，新版本必须高于已发布包。
版本号一旦发出就不能回退。
