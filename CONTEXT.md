# CONTEXT.md — 项目背景、设计上下文与当前进度

> 本文档供本地开发 Agent 与后续开发快速恢复上下文使用。项目对外提案见 [README.md](README.md)。

---

## 1. 项目一句话

**`moonbit-context-compact`**：模型可调用的上下文压缩工具包（MoonBit）。参加 **MoonBit 线上开源黑客松 2026-2027 十二月赛**，个人参赛，参与季度评选。

---

## 2. 背景与调研结论（2026-12-28 调研）

### 2.1 主流框架现状：清一色固定水位线触发

调研了 8 家主流 Agent 框架的上下文压缩机制——**Claude Code、Pi-Agent (`pi-mono`)、LangChain / LangGraph、OpenAI Agents SDK、Aider、Cursor、Gemini CLI、OpenHands**——结论一致：

- **全部采用「固定 token 水位线触发 + 手动命令兜底」**，没有任何一家把“何时压缩”交给模型自主决定。
- 典型参数示例：
  - **Pi-Agent (`pi-mono`)**：`reserveTokens` 默认 `16384`，`keepRecentTokens` 默认 `20000`
  - **Gemini CLI**：`compressionThreshold` 默认 `0.5`
  - **Aider**：历史聊天预算约 `8K` tokens
  - **Deep Agents**：达到上下文窗口 `85%` 时触发压缩

### 2.2 模型自主决定“何时压缩”效果差

- **Active Context Compression** 实验表明：纯 prompt 引导模型自主决定压缩时机时，每个任务平均只压缩 1–2 次，仅节省约 **6% token**，且任务准确率反而下降。
- **Context-Folding** 证明“模型决定压缩边界”上限可以很高（以 **32K** 上下文匹配 **327K** ReAct 基线，在 SWE-Bench Verified 上达到 **58.0%**），但该增益来自专门的 **RL 训练**，不能靠纯 prompt 直接获得。

### 2.3 有效形态是混合式：系统决定何时必须压，模型决定保留什么

- **Anthropic** 实测数据：引入 context editing 后性能提升 **+29%**；配合 memory tool 后提升 **+39%**；在 100-turn 搜索评估中减少 **84% token** 消耗。
- **MemGPT** 同样是「模型自编辑记忆 + 系统水位线兜底」的混合架构。
- 结论：工程上最可靠的分工是 **系统护栏负责触发与兜底，模型通过结构化工具声明保留内容与折叠边界**。

### 2.4 摘要式压缩存在系统性丢约束问题

- 自由文本摘要式的首次 compaction 平均会丢失约 **1/3 的约束规则**。
- **过程指令（procedural instructions）** 被丢失的概率约为功能需求（functional requirements）的 **6 倍**。
- 因此，关键约束与过程规则必须从机制上与摘要解耦（pin 住并重注入），而不是寄希望于摘要 prompt。

### 2.5 关键参考来源

- Anthropic — Effective context engineering for AI agents: https://www.anthropic.com/research/effective-context-engineering-for-ai-agents
- Context-Folding (arXiv:2510.11967): https://arxiv.org/abs/2510.11967
- Active Context Compression (arXiv:2601.07190): https://arxiv.org/abs/2601.07190
- ACON (arXiv:2510.00615): https://arxiv.org/abs/2510.00615
- MemGPT (arXiv:2310.08560): https://arxiv.org/html/2310.08560
- Manus — Context Engineering for AI Agents: Lessons from Building Manus: https://manus.im/blog/Context-Engineering-for-AI-Agents-Lessons-from-Building-Manus

---

## 3. 项目三件套设计

### 3.1 压缩策略引擎（核心库，纯逻辑）

与具体 Agent 运行时和 IO 解耦的纯函数核心库，保证**确定性（deterministic）、可测、可复现**：

- **Observation Masking**：按策略遮蔽陈旧或低价值的工具观察输出，保留调用骨架。
- **工具结果清理 / 卸载（Pruning & Offloading）**：对大体积 tool output 做清理或卸载为轻量引用，避免撑爆上下文。
- **结构化摘要模板**：强制按 `Goal / Constraints / Progress` 结构组织摘要，替代自由文本压缩。
- **约束 Pin 机制**：将显式约束与过程规则 pin 住、不进入摘要流程，防止摘要稀释规则。

### 3.2 模型可调用的 `compress` 工具协议 + 参考实现

将混合式压缩落为清晰的工具协议与带护栏的执行器：

- **声明式压缩工具**：提供 `compress_checkpoint`、`fold_branch` 等工具协议（schema + 参考实现），由模型指定检查点保留项或折叠已完成的探索分支。
- **系统护栏（System Guardrails）**：
  - **水位线兜底**：模型未及时压缩且触发硬阈值时，由系统强制兜底执行。
  - **最小压缩间隔**：防止短时间内连续触发无效压缩导致信息衰减。
  - **压缩后约束重注入**：每次压缩完成后自动校验并重新注入 pinned 约束。

### 3.3 压缩质量评估（差异化亮点）

给定 Agent 原始轨迹（trajectory）与压缩结果，量化输出评估报告：

- **核心指标**：目标（Goal）、约束（Constraints）、关键标识符（Identifiers）、过程规则（Procedural Rules）的保留率，以及 token 节省量 / 压缩比。
- **定位**：补齐现有文献与开源框架中普遍缺失的**对照实验与回归评估工具**，是本项目的核心差异化亮点。

---

## 4. 技术约束与验收要求

- **主要语言与编译目标**：MoonBit 为主要语言，面向 `native` 目标。
- **标准库与 IO 边界**：
  - `core/json` 稳定，用于轨迹、协议、配置与报告的序列化/反序列化。
  - HTTP 能力位于 `core/async/http`（目前属实验性，有官方 `code-agent` 示例可参考）；**所有 IO 必须收敛到少数适配模块**，核心策略引擎与评估器保持纯逻辑。
- **测试体系**：充分利用 MoonBit 内置 `test`、快照测试（snapshot testing）与属性测试（property-based testing）。
- **工具链**：锁定 MoonBit 工具链版本，确保构建与测试可复现。
- **黑客松验收要求**：
  - 完整的 `README.md` + 可运行示例 + 必要测试
  - 以 MoonBit 为主要实现语言
  - 仓库公开且持续提交
  - MIT 许可证（已添加 `LICENSE`）

---

## 5. 当前进度（2026-12-29）

### 5.1 仓库进度

- **第 1 周核心策略引擎 + 第 2 周工具协议、总控管家与 CLI 均已完成并跑通 native 测试（28/28 passed, 0 warnings）**：
  - 工程骨架与锁定工具链（`moon 0.1.20261218` / `moonc v1.0.0-rc3`）
  - `model/`：核心数据模型（Turn、支持 `supersede/unpin` 的 Constraint、ArtifactLedger、CompactOp、GroundTruth/Probe）与 JSON 编解码
  - `token/`：可插拔 `TokenEstimator` 与确定性中英/代码混合估算器（含 QuickCheck）
  - `strategy/`：L0 约束置顶/覆写与确定性 ArtifactLedger 自动提取、L1 无损卸载与批处理 Observation Masking（含 `debug_inspect` 快照与 QuickCheck 无损回读）、L3 离线结构化摘要（分离 `verified_facts` / `open_hypotheses`）、确定性 `ContextView` 投影器、以及 `sliding_window` / `free_summary` 对照基线
  - `protocol/`：3 个模型工具 JSON Schema 导出与容错解析、`ContextEngine` 三段水位护栏状态机（含冷却防抖与 L3 防膨胀预演）、5 条全链路 QuickCheck 底线压测、以及 `ServeSession` JSON-lines 协议分发器
  - `cmd/compact/` 与 `examples/`：可运行的 native CLI（`demo` / `live-demo` / `tools` / `run` / `import-pi` / `serve`）、最小原生 Agent 示例（`examples/mini_agent`）、`pi-agent` 3 钩子扩展胶水（`examples/pi_ext`）与示例排错轨迹（`examples/sample_debug_session.json`）
  - `adapter/`（模块 A 已完成，32/32 passed, 0 warnings）：OpenAI 兼容原生 HTTPS 客户端与结构化摘要降级解析、`pi-agent v1.10` JSONL 会话导入器，并完成 Node ↔ MoonBit release 二进制的 `pi-agent` 3 钩子端到端真机桥接验证
- **设计基线**：详见 [docs/DESIGN.md](docs/DESIGN.md)（含三层权威评测体系与架构设计）。
- **下一步**：将 `feat/faizili_real-adapters` 合并入 `main`，接着推进 **模块 B（`eval/` 确定性质量评测器与对比报告）**。

### 5.2 赛事官网核对要点与后续流程

- **赛程窗口**：十二月赛属于 **第二赛季度（11 月–次年 1 月）** 与 **上半年度（8 月–次年 1 月）** 收官期；验收通过后可进入季度与半年度评选，多周期奖金可叠加，晋级季度决赛可获 MoonBit MVP 免笔试资格。
- **过程留痕要求**：官网验收强调清晰边界、可靠测试、完整文档与真实可用性，并建议保留连续可追溯的 **commits、Issues、PR** 与更新记录。
- **MoonBit365 Token 合规**：初审通过次日发放 300 元额度（有效期 3 个月），仅限本人用于本次参赛项目，平台会留存使用记录以核查滥用。
- **飞书报名表**：已填写大部分，**待补材料**：
  - 身份证照片 / 身份证号
  - 项目申报书（Markdown，一页以内；**要求不使用 AI 编写**；提交前仓库需累计**不少于 10 个有效 commits**）
  - 银行卡信息
  - 学信网报告
  - 承诺书勾选
- **执行顺序**：先在本地推进第 1–2 周开发，自然攒够 **10+ 有效 commits** 后，再补齐材料提交正式报名。
- **报名提交后待办**：
  1. 使用报名所用的 GitHub 账号注册并登录 **MoonBit365**，领取 **300 元 Token**（初审通过后次日发放）。
  2. 加入赛事交流群，并将群昵称修改为 **`lyydsheep`**（硬要求，否则影响奖金发放）。
- **结项激励**：完成项目验收后发放 **500 元现金**。

---

## 6. 里程碑规划（4 周）

| 周期 | 目标与交付重点 |
| :--- | :--- |
| **第 1 周** | **策略引擎与数据模型**：定义轨迹/消息/约束数据模型，实现核心策略引擎与单元测试（**建议从 observation masking 切入**，尽快跑通闭环）。 |
| **第 2 周** | **`compress` 工具协议与参考实现**：实现 `compress_checkpoint` / `fold_branch` 协议、系统护栏（水位线兜底、最小间隔、约束重注入）及 HTTP 摘要适配层。 |
| **第 3 周** | **评估工具与示例轨迹**：实现压缩质量评估器（目标/约束/标识符/过程规则保留率 + token 节省）及对照示例轨迹数据集。 |
| **第 4 周** | **文档、示例与验收材料**：补齐使用文档、端到端可运行示例、对比评估报告与黑客松验收材料。 |

---

## 7. 开发约定

- **开发环境**：代码开发在本地电脑进行。
- **提交规范**：每次 commit 必须对应有意义的增量改动，**不得无意义拆分或提交空 commit**（同时确保在正式报名前自然积累 10+ 有效 commits）。
- **申报书原则**：项目申报书由参赛者本人手写，严禁使用 AI 代写。
