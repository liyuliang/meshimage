# MeshImage 项目开发规范（全局自动加载）

## 0. 关联全局规范（每次对话必须加载并遵守）

- 每次对话开始或执行开发/发布任务前，**必须**读取 `D:\code\` 目录下的所有 `.md` 文件并遵守其中的规范（例如 `git.md`、`performance.md`、`ui.md`、`upgrade.md` 等，以该目录下实际存在的 `.md` 文件为准）。
- **严格限制扫描范围**：仅读取 `D:\code\` 这一级目录下的 `.md` 文件，**严禁递归扫描子文件夹**（即仅匹配 `D:\code\*.md`，不进入任何子目录）。

## 1. 代码变更必须在 `docs/` 下留痕（强制规则）

每次对本项目进行代码改动（包括新增功能、修复缺陷、重构、修改接口/配置/数据库结构、增删模块或客户端工程），在交付或提交前**必须**同步更新 `docs/` 目录留下完整记录：

1. **变更日志（必更新）**：在 [`docs/changelog.md`](./docs/changelog.md) 顶部或最新日期条目下追加本次变更记录，包含：
   - 变更日期与主题
   - 改动范围与核心实现说明（列明涉及的关键目录/文件）
   - 测试与验证结果（执行的命令与通过情况）
2. **专项文档同步（按需更新）**：
   - 新增/删除/调整目录或模块结构时，同步更新 [`docs/structure.md`](./docs/structure.md)。
   - 修改系统架构、存储调度、生命周期策略或协议接口时，同步更新 [`docs/architecture.md`](./docs/architecture.md) 或 [`docs/app.md`](./docs/app.md)。
   - 完成里程碑或调整待办任务时，同步更新 [`docs/roadmap.md`](./docs/roadmap.md)。
   - 新增功能测试或回归验证时，同步更新对应测试报告（如 [`docs/phase3-4-test-report.md`](./docs/phase3-4-test-report.md)）。

## 2. 安全与凭据保护

- 严禁将 `config.yaml`、`*.local.yaml`、`.env` 等包含真实密钥的文件提交到版本库，也严禁在文档或日志中输出任何明文 AccessKey / Secret。
- 对云对象存储进行连通性测试时，严禁上传超过 10MB 的测试文件，测试完成后必须清理测试对象。

## 3. 构建产物必须同步发布到 GitHub Release（强制规则）

每次完成版本发布或向 `main` 推送重要功能构建后，**必须**将全部最新构建产物打包并上传至 GitHub Release：

1. **构建与打包**：执行 `make build`（及 `make build-mobile`）生成最新服务端与多端产物，并将 `bin/web/` 打包为 `bin/meshimage-web.zip`。
2. **发布到 GitHub Release**：使用 `gh release create <tag>`（或 `gh release upload <tag> --clobber`）上传全部构建物，包括：
   - `bin/control-plane.exe`
   - `bin/storage-agent.exe`
   - `bin/meshimage-desktop.exe`（及 `bin/meshimage-desktop.exe.meta.json`）
   - `bin/downloads/meshimage-android.apk`（及 `bin/downloads/meshimage-android.apk.meta.json`）
   - `bin/meshimage-web.zip`
3. **安全检查**：严禁将 `config.yaml`、`*.local.yaml`、`.env` 或任何含密钥的文件打入 Release 附件。

## 4. CI 触发规则（“要 ci” 即合并到主分支）

- 当用户明确表示「**要 ci**」（或「ci」/「触发 ci」）时，**必须**执行以下流程：
  1. 确认当前分支（如 `dev`）已提交并推送；
  2. 将当前分支合并到主分支（存在 `master` 分支则合并到 `master`，否则合并到 `main`）并推送至远端，以触发 GitHub Actions CI（[`.github/workflows/release.yml`](./.github/workflows/release.yml)）执行全量测试与多端构建发布；
  3. 推送完成后切回原工作分支，继续开发并汇报结果。
