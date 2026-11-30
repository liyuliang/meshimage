# MeshImage 项目开发规范（全局自动加载）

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
