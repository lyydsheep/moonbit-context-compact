# 设计与实现方案（DESIGN.md）

> 本文档定义 `moonbit-context-compact` 的架构边界、接入方式、压缩策略、护栏状态机、评估方法与包结构划分，作为后续 4 周开发的单一技术基线。项目背景与调研依据见 [CONTEXT.md](../CONTEXT.md)。

---

## 1. 目标与边界

### 做什么
构建一套 **MoonBit（native 目标）** 实现的、确定性可测试的上下文压缩工具包，包含三个核心交付物：
1. **核心压缩引擎库**：纯逻辑实现四层渐进式策略与三段水位护栏，支持确定性视图投影与属性测试验证。
2. **跨 Harness Native CLI / 协议层**：支持离线轨迹压缩、多策略质量评测，以及通过 `stdio JSON-lines` 供外部 Agent Harness 接入。
3. **压缩质量评估器**：基于结构化标注轨迹，确定性量化目标、约束、过程规则与关键标识符保留率及 token 节省比。

### 不做什么
- 不从头实现完整 Coding Agent（仅提供一个最小原生集成示例 `examples/mini_agent` 验证 3 步接入）。
- 不做黑盒成品 Agent（如 Claude Code / Cursor）的 HTTP 反向代理劫持（避免破坏宿主本地状态与 Prompt Cache；对黑盒 Agent 仅支持导入其导出轨迹做离线评测）。
- 不在核心库内引入重度外部依赖或隐式 IO；所有网络/文件副作用严格隔离至 `adapter/` 与 `cmd/`。

---

## 2. 接入方式与系统分工

| 接入形态 | 适用对象 | 集成方式 |
| :--- | :--- | :--- |
| **原生库接入（核心）** | MoonBit 编写的 Agent | 直接 `import` 核心包，在主循环挂载 `build_context` / `handle_tool_call` / `enforce_guardrails` |
| **Hook + Native CLI 接入** | 可扩展外部 Harness（如 `pi-agent`、LangGraph、自研 Python/TS Agent） | 宿主通过几十行薄胶水注册 3 个标准挂载点，底层调用编译后的 MoonBit native 二进制（`compact serve`） |
| **离线评测接入** | 任意 Agent 导出的对话轨迹（通用 JSON / `pi-agent` JSONL） | 运行 `compact run` / `compact eval`，无需 API Key 即可复现压缩行为与多策略对比 |

### 外部 Harness 的 3 个标准挂载点（以 `pi-agent` 为例）

宿主 Harness 负责主循环、LLM 调用、普通业务工具与原始会话落盘；本引擎只负责上下文变换决策与护栏状态机：

1. **发送前变换钩子（`pi.on("context")`）**：将原始消息流投影为瘦身后的上下文视图（Masking / 卸载占位 / 已折叠分支 / 约束置顶 / 软阈值提示），不破坏宿主原始会话文件。
2. **自定义工具注册钩子（`pi.registerTool`）**：向模型暴露 `fold_branch`、`compress_checkpoint`、`read_offloaded`。
3. **压缩前拦截钩子（`pi.on("session_before_compact")`）**：在宿主默认固定水位线压缩前拦截，替换为结构化摘要 + Pinned 约束重注入。

---

## 3. 核心架构：只增日志 + 确定性视图投影

引擎不原地破坏历史消息，而是采用 **Event-Sourced 视图投影**：

```mermaid
flowchart LR
    Raw["raw_turns (只追加)"] --> View["build_context() 纯函数"]
    Pin["pinned_constraints (L0)"] --> View
    Ops["ops: Array[CompactOp] (L1/L2/L3)"] --> View
    Store["offload_store: Map[RefId, Blob]"] -.按需回读.-> Tool["read_offloaded"]
    View --> LLM["发给模型的 ContextView"]
    LLM --> Calls["模型工具调用"]
    Calls -->|业务工具| Raw
    Calls -->|fold_branch / compress_checkpoint| Guard["Guardrail 护栏状态机"]
    Guard -->|合法且非冷却| Ops
    Guard -->|红灯硬水位线兜底| Ops
```

### 视图固定布局（Prompt Cache 友好）
`build_context()` 确定性产出以下结构：
1. **`[System + Pinned Constraints]`**（固定稳定前缀，永不进入摘要池）
2. **`[Latest Checkpoint Summary]`**（如有，固定 `Goal / Constraints / Progress` 三段式结构）
3. **`[Active History]`**（应用了 Mask / Offload / FoldBranch 后的历史轮次 + 最近原样保留的 `keep_recent_turns` 轮）
4. **`[Context Budget Hint]`**（仅在黄灯区出现，置于末尾避免破坏前缀缓存）

---

## 4. 四层渐进式压缩策略（L0–L3）

按代价从低到高、信息损失从小到大逐级递增：

| 层级 | 策略 | 核心行为 | 触发时机 | 成本与可逆性 |
| :--- | :--- | :--- | :--- | :--- |
| **L0 · 护城河** | **Constraint Pinning** | 独立维护 `PinnedConstraints`（区分 `Prohibition` / `ProceduralRule` / `GoalRequirement`），设 token 预算上限（默认 ≤10% 窗口），每次构建视图与压缩后强制置顶重注入 | 全程常驻 + 每次压缩后必执行 | 零模型成本；100% 不丢核心规则 |
| **L1 · 轻量降噪** | **Offloading & Observation Masking** | 1) 大工具输出（如 >4000 chars）过 K 轮后卸载至 `offload_store`，原位留头尾摘要 + `ref_id`；<br>2) 陈旧观察输出（过 N 轮）遮蔽正文，保留工具名/入参摘要/状态锚点；<br>3) 按 `mask_batch_size` 攒批触发 | 绿灯区轮末静默执行（红灯区可加码） | 零模型成本、确定性；**卸载完全可逆** |
| **L2 · 语义折叠** | **模型声明式工具** | `fold_branch` 折叠已结束的试错分支；`compress_checkpoint` 在里程碑处声明要保留的关键事实并归档早期历史 | 黄灯区（50%–80%）系统亮提示，由模型在自然语义断点调用（绿灯区允许自愿折分支） | 低成本（模型顺手总结）；语义边界最精准 |
| **L3 · 硬兜底** | **结构化兜底摘要** | 保留最近 `keep_recent_turns` 轮原文，早期历史经 `Summarizer` 生成固定 `Goal / Constraints / Progress / OpenIssues / KeyIdentifiers` 模板，再强制执行 L0 | 红灯区（≥80%），且激进 L1 之后仍超目标线 | 支持零依赖离线规则摘要与可插拔 LLM 摘要；不可逆但结构受控 |

---

## 5. 三段水位护栏与模型工具协议

### 三段水位状态机
默认配置：`soft_ratio = 0.50`、`hard_ratio = 0.80`、`target_ratio = 0.60`、`min_compact_interval = 4`、`keep_recent_turns = 4`、`pin_budget_ratio = 0.10`、`mask_batch_size = 3`。

- **绿灯区（`< 50%`）**：静默按批执行 L1，不向模型注入任何压缩提示。
- **黄灯区（`50% – 80%`）**：执行 L1，并在末尾附带一行轻量预算气压表，引导模型在语义断点调用 `fold_branch` 或 `compress_checkpoint`。
- **红灯区（`≥ 80%`）**：先执行激进 L1（忽略 batch、缩短保留窗）；若已降至 `< 65%` 直接收手省掉摘要；否则强制触发 L3 结构化摘要 + L0 约束重注入。
- **冷却防抖（Cooldown）**：距上次 L2/L3 压缩不足 `min_compact_interval` 轮时，拦截模型重复调用压缩工具并返回礼貌跳过回执，防止信息连环衰减。

### 模型可调用工具协议（导出标准 JSON Schema）
1. `fold_branch(from_turn, to_turn, conclusion, keep_refs?)`
   - 校验轮次区间合法、不跨越既有 checkpoint、不在冷却期；通过后追加 `FoldBranch` 操作并返回节省 token 估算。
2. `compress_checkpoint(goal, progress, keep_facts, next_step)`
   - 在里程碑处归档早期历史为结构化检查点，强制重注入 Pinned 约束。
3. `read_offloaded(ref_id, offset?, limit?)`
   - 从 `offload_store` 按字符/行分页无损读回已卸载原文，不触发压缩冷却。

---

## 6. 核心设计权衡（Trade-offs）

1. **混合触发 vs 纯模型自主 / 纯固定水位线**：纯模型自主省 token 极少且掉准确率，纯固定水位易在任务中途硬截断；系统护栏负责“何时必须压 / 不能瞎压”，模型负责“折哪段 / 留什么”。
2. **先 L1 无损瘦身再 L2/L3 摘要 vs 触顶一把全摘要**：优先零成本 Masking 与可回读 Offloading，大幅推迟不可逆摘要次数并降低 API 成本。
3. **约束与摘要硬解耦（Pin） vs 调优摘要 Prompt**：从数据结构层面把约束移出摘要池并强制重注入，同时为 Pin 区设置 token 预算上限防止滥用反噬窗口。
4. **Prompt Cache 友好性 vs 逐轮微调历史**：固定 `[System + Pinned]` 前缀、将动态提示置于末尾、L1 按批次阶梯触发，避免每轮改写前缀导致缓存连续失效。
5. **确定性离线评估 vs LLM-as-a-Judge**：核心评测器基于结构化标注（同义关键词组 + 精确标识符匹配）毫秒级确定性打分，可直接纳入 CI 回归测试；真实 LLM 仅作为可插拔摘要适配器存在。

---

## 7. 质量评估器与属性测试不变量

### 确定性质量评估指标（`eval/`）
对同一组带 `GroundTruth` 标注的多轮轨迹，横向运行 4 套策略——`sliding_window`（基线）、`free_summary`（模拟无 Pin 自由摘要）、`l1_only`、`hybrid`（完整 L0–L3）——输出 Markdown / JSON 报告：
- **四维保留率**：Goal、Constraints、Procedural Rules、精确 Identifiers（文件路径、符号名、错误码、命令）
- **效率指标**：Token 节省率、压缩比、Prompt Cache 前缀失效次数估算
- **逐条丢失归因**：明确列出每种策略丢掉了哪条约束或哪个标识符

### QuickCheck 锁死的 4 条硬不变量
1. **约束零丢失**：预算内的所有 `pinned_constraints` 在任意压缩序列后必完整出现在 `ContextView` 头部。
2. **结果确定性**：相同输入轨迹与配置重复执行，输出视图与评估指标逐字节一致。
3. **单调瘦身**：触发红灯兜底后视图 token 数严格下降（或明确返回“触达最小不可压边界”，绝不死循环）。
4. **无损回读**：任意已卸载的 `ref_id`，经 `read_offloaded` 读回的内容与原始工具输出完全一致。

---

## 8. 仓库包结构与 4 周实施节奏

### 包结构规划
```text
moonbit-context-compact/
├── model/          # 数据模型与 core/json 编解码
├── token/          # 可插拔 TokenEstimator 接口与内置确定性估算器
├── strategy/       # L0 Pinning、L1 Offload/Masking、L3 结构化摘要与基线对照策略
├── protocol/       # 工具 JSON Schema、调用执行器与 ContextEngine 护栏状态机
├── eval/           # 确定性质量评估器与 Markdown/JSON 对比报告生成
├── adapter/        # IO 适配层：pi-agent JSONL 导入器、可选 OpenAI-compatible HTTP 摘要适配器
├── cmd/compact/    # Native CLI：run / eval / serve
└── examples/
    ├── benchmarks/ # 6–8 条高信噪比标注基准轨迹
    ├── mini_agent/ # 最小 MoonBit 原生 Agent 集成示例
    └── pi_ext/     # pi-agent 3-Hook 胶水示例
```

> 注：实际工程配置文件（`moon.mod` / `moon.pkg`）将在安装本机 MoonBit 工具链后按官方最新模板生成。

### 里程碑与有效 Commits 推进节奏
- **第 1 周（~6 commits）**：装工具链建骨架 → `model/` → `token/` → L0 Pinning → L1 Offload/Masking（含 `inspect` 快照测试）→ L3 离线摘要与基线策略。
- **第 2 周（~5 commits）**：`protocol/` 工具 Schema 与执行器 → `ContextEngine` 三段水位护栏状态机 → QuickCheck 4 条不变量测试 → `cmd/compact`（`run` / `serve`）+ `examples/mini_agent`。
  - **里程碑节点**：累计 13+ 有意义 commits 后，手写非 AI 申报书提交正式报名并领取 MoonBit365 Token。
- **第 3 周（~4 commits）**：`eval/` 确定性评估器与 `compact eval` → 6–8 条标注基准轨迹与对比报告 → `pi-agent` JSONL 导入器与 `examples/pi_ext` 胶水 → 可选 OpenAI 兼容 HTTP 摘要适配器。
- **第 4 周（~2 commits）**：完善 `README.md`（架构图、Quick Start、实测评测数据、合规声明）与全量 `moon test --target native` 验收。
