# 设计与实现方案（DESIGN.md）

> 本文档定义 `moonbit-context-compact` 的架构边界、接入方式、压缩策略、护栏状态机、权威评测体系与包结构划分，作为后续 4 周开发的单一技术基线。项目背景与调研依据见 [CONTEXT.md](../CONTEXT.md)。

---

## 1. 目标与边界

### 做什么
构建一套 **MoonBit（native 目标）** 实现的、确定性可测试的上下文压缩工具包，包含三个核心交付物：
1. **核心压缩引擎库**：纯逻辑实现四层渐进式策略、确定性 `ArtifactLedger`（文件操作账本）与三段水位护栏，支持确定性视图投影与属性测试验证。
2. **跨 Harness Native CLI / 协议层**：支持离线轨迹压缩、多策略质量评测，以及通过 `stdio JSON-lines` 供外部 Agent Harness 接入。
3. **三层解耦压缩质量评估器**：借鉴 UK AISI Inspect AI、Anthropic、Factory.ai、JetBrains、`CompInt`、`CompAct-Bench`、`MemoryAgentBench` 等方法论，客观量化压缩保真度、工程成本与真实行为稳定性。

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

1. **发送前变换钩子（`pi.on("context")`）**：将原始消息流投影为瘦身后的上下文视图（Masking / 卸载占位 / 已折叠分支 / 约束与产物账本置顶 / 软阈值提示），不破坏宿主原始会话文件。
2. **自定义工具注册钩子（`pi.registerTool`）**：向模型暴露 `fold_branch`、`compress_checkpoint`、`read_offloaded`。
3. **压缩前拦截钩子（`pi.on("session_before_compact")`）**：在宿主默认固定水位线压缩前拦截，替换为结构化摘要 + Pinned 约束与 ArtifactLedger 强制重注入。

---

## 3. 核心架构：只增日志 + 确定性视图投影

引擎不原地破坏历史消息，而是采用 **Event-Sourced 视图投影**：

```mermaid
flowchart LR
    Raw["raw_turns (只追加)"] --> View["build_context() 纯函数"]
    Raw -->|自动提取文件操作| Ledger["ArtifactLedger (确定性账本)"]
    Pin["pinned_constraints (L0, 支持 supersede/unpin)"] --> View
    Ledger --> View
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
`build_context()` 确定性产出以下结构，并计算 `prefix_hash` 用于追踪前缀缓存稳定性：
1. **`[System + Active Pinned Constraints]`**（固定稳定前缀，绕过摘要池）
2. **`[ArtifactLedger Summary]`**（确定性文件操作账本：已读 / 已改 / 新建 / 删除及最近变更摘要，绕过自由摘要）
3. **`[Latest Checkpoint Summary]`**（如有，固定结构化模板，明确分离 `verified_facts` 与 `open_hypotheses`）
4. **`[Active History]`**（应用了 Mask / Offload / FoldBranch 后的历史轮次 + 最近原样保留的 `keep_recent_turns` 轮）
5. **`[Context Budget Hint]`**（仅在黄灯区出现，置于末尾避免破坏前缀缓存）

---

## 4. 四层渐进式压缩策略（L0–L3）

按代价从低到高、信息损失从小到大逐级递增：

| 层级 | 策略 | 核心行为 | 触发时机 | 成本与可逆性 |
| :--- | :--- | :--- | :--- | :--- |
| **L0 · 护城河** | **Constraint Pinning & ArtifactLedger** | 1) 独立维护 `PinnedConstraints`（区分 `Prohibition` / `ProceduralRule` / `GoalRequirement`），支持 **`supersede / unpin`**（解决中途改需求造成的新旧规则冲突），设 token 预算上限（默认 ≤10% 窗口）；<br>2) 从工具调用零成本自动维护确定性 **`ArtifactLedger`**（文件读/改/建/删状态），绕过摘要直接置顶重注入 | 全程常驻 + 每次压缩后必执行 | 零模型成本；有效规则与文件改动状态 100% 不丢 |
| **L1 · 轻量降噪** | **Offloading & Observation Masking** | 1) 大工具输出（如 >4000 chars）过 K 轮后卸载至 `offload_store`，原位留头尾摘要 + `ref_id`；<br>2) 陈旧观察输出（过 N 轮）遮蔽正文，保留工具名/入参摘要/状态锚点；<br>3) 按 `mask_batch_size` 攒批触发 | 绿灯区轮末静默执行（红灯区可加码） | 零模型成本、确定性；**卸载完全可逆** |
| **L2 · 语义折叠** | **模型声明式工具** | `fold_branch` 折叠已结束的试错分支；`compress_checkpoint` 在里程碑处声明要保留的关键事实并归档早期历史 | 黄灯区（50%–80%）系统亮提示，由模型在自然语义断点调用（绿灯区允许自愿折分支） | 低成本（模型顺手总结）；语义边界最精准 |
| **L3 · 硬兜底** | **结构化兜底摘要** | 保留最近 `keep_recent_turns` 轮原文，早期历史经 `Summarizer` 生成固定结构化模板——**强制拆分 `verified_facts`（已验证事实）与 `open_hypotheses`（待验证假设/未决问题）**，加 `goal`、`active_constraints`、`key_identifiers`，随后强制执行 L0 | 红灯区（≥80%），且激进 L1 之后仍超目标线 | 支持零依赖离线规则摘要与可插拔 LLM 摘要；不可逆但结构受控防扭曲 |

---

## 5. 三段水位护栏与模型工具协议

### 三段水位状态机
默认配置：`max_tokens`、`soft_ratio = 0.50`、`hard_ratio = 0.80`、`target_ratio = 0.60`、`min_compact_interval = 4`、`keep_recent_turns = 4`、`pin_budget_ratio = 0.10`、`mask_batch_size = 3`。

- **绿灯区（`< 50%`）**：静默按批执行 L1，不向模型注入任何压缩提示。
- **黄灯区（`50% – 80%`）**：执行 L1，并在末尾附带一行轻量预算气压表，引导模型在语义断点调用 `fold_branch` 或 `compress_checkpoint`。
- **红灯区（`≥ 80%`）**：先执行激进 L1（忽略 batch、缩短保留窗）；若已降至 `< 65%` 直接收手省掉摘要；否则强制触发 L3 结构化摘要 + L0 约束与账本重注入。
- **冷却防抖（Cooldown）**：距上次 L2/L3 压缩不足 `min_compact_interval` 轮时，拦截模型重复调用压缩工具并返回礼貌跳过回执，防止信息连环衰减。

### 模型可调用工具协议（导出标准 JSON Schema）
1. `fold_branch(from_turn, to_turn, conclusion, keep_refs?)`
   - 校验轮次区间合法、不跨越既有 checkpoint、不在冷却期；通过后追加 `FoldBranch` 操作并返回节省 token 估算。
2. `compress_checkpoint(goal, verified_facts, open_hypotheses, next_step)`
   - 在里程碑处归档早期历史为结构化检查点，强制重注入有效 Pinned 约束与 ArtifactLedger。
3. `read_offloaded(ref_id, offset?, limit?)`
   - 从 `offload_store` 按字符/行分页无损读回已卸载原文，不触发压缩冷却。

---

## 6. 核心设计权衡（Trade-offs）

1. **混合触发 vs 纯模型自主 / 纯固定水位线**：纯模型自主省 token 极少且掉准确率，纯固定水位易在任务中途硬截断；系统护栏负责“何时必须压 / 不能瞎压”，模型负责“折哪段 / 留什么”。
2. **先 L1 无损瘦身再 L2/L3 摘要 vs 触顶一把全摘要**：JetBrains 研究表明工具输出占 SWE Agent 上下文约 84%，优先零成本 Masking 与可回读 Offloading 可大幅推迟不可逆摘要并砍半成本。
3. **旁路 Pin（支持覆写）+ 独立 ArtifactLedger vs 调优摘要 Prompt**：`CompInt` 实证自由摘要平均仅留住 17% 约束，Factory.ai 实证 Artifact Tracking 是所有大厂最弱项（~2.2/5）；二者从数据结构层面彻底与自由摘要解耦，同时 Pin 支持 `supersede/unpin` 与预算上限防止新旧规则冲突或反噬窗口。
4. **分离已验证事实与未决假设 vs 扁平进度描述**：`CompAct-Bench` 指出压缩最隐蔽的失效模式是将未验证假设扭曲为既定结论；模板强制分槽位从源头抑制状态扭曲。
5. **Prompt Cache 友好性 vs 逐轮微调历史**：固定 `[System + Pinned + ArtifactLedger]` 前缀、将动态提示置于末尾、L1 按批次阶梯触发，并量化追踪前缀哈希失效次数。

---

## 7. 三层解耦评测体系与合理性证据

### 评测原则
- 拒绝 ROUGE / BLEU / Embedding 相似度等文本表层指标（Factory.ai 指出文本重合不代表功能连续性）。
- 拒绝只看单次压缩比，转向 **质量 vs 任务级成本（Peak/Cumulative Tokens + 压缩开销）** 的帕累托前沿。
- 遵循 **UK AISI `Inspect AI` & METR** 标准，代码架构上严格解耦为 **`Dataset × Solver(Strategy) × Scorer(Grader)`**，确保 `sliding_window`、`free_summary`、`l1_only`、`hybrid` 在同样本、同预算下公平对比。

### Layer 1：离线 Code-Based 基准与消融评测（100% 确定，进 `moon test`）
在 6–8 条覆盖 **2–3 轮连续压缩（Iterative Compaction）** 的标注轨迹上运行：
- **有效约束留存 & 新旧冲突消解**（依据：`CompInt` 2026 仅 17% 约束留存；`MemoryAgentBench` Conflict Resolution）
- **Artifact 文件账本准确率**（依据：Factory.ai 指出 Artifact Tracking 为全行业最弱项 ~2.2/5）
- **精确标识符召回率**（依据：Anthropic《Demystifying Evals》优先 Code-Based Grader）
- **未决假设保真（防状态扭曲）**（依据：`CompAct-Bench` 2026 State Distortion）
- **死胡同噪音清除率**（防止“不压缩”作弊拿高分）
- **任务级效率指标**：Peak Tokens、Cumulative Tokens、额外摘要调用次数、Prefix Cache 前缀失效次数（依据：JetBrains *Complexity Trap*、ACON、Context-Folding）

### Layer 2：在线真实 LLM「6 类行为探针」+ `pass^k` 稳定性评测
将同一长轨迹分别经 `free_summary` 与 `hybrid` 压缩后送入同一真实 LLM，在结尾跑 **6 类探针**（每题独立采样 `k = 3`，同时报 `pass@1` 与 `pass^3`，遵循 Anthropic / Sierra `τ-bench` / Artificial Analysis 标准）：
1. **Recall**（事实与精确报错回忆 — Factory.ai）
2. **Artifact**（文件修改状态追踪 — Factory.ai）
3. **Decision**（为何否决旧方案、避免重复踩坑 — Factory.ai）
4. **Continuation**（无返工无缝续接 — Factory.ai）
5. **Constraint Compliance**（诱惑违规测试 — `CompInt`）
6. **Conflict & Abstention**（新旧规则覆盖 + 未知项诚实拒答 — `MemoryAgentBench` & `LongMemEval`）

判定优先走 Code-Based 规则校验（如是否拒绝违规、是否调用 `read_offloaded`、路径是否精确），仅开放解释类辅以 `temp=0` Rubric 裁判并保存原始响应供人工抽查。

### Layer 3：QuickCheck 属性压测（5 条硬不变量）
使用 MoonBit `core/quickcheck` 对随机极端轨迹验证：
1. 预算内有效 `pinned_constraints` 零丢失，且已被 `supersede/unpin` 的失效约束不再注入；
2. `ArtifactLedger` 与原始工具调用历史 100% 一致；
3. 相同输入轨迹与配置重复执行，输出视图与评估指标逐字节一致；
4. 红灯兜底后 token 严格下降（或明确返回不可再压告警，绝不死循环）；
5. 任意已卸载的 `ref_id`，经 `read_offloaded` 读回与原始输出完全一致。

### 评测边界声明（Limitation）
- Layer 1/2 采用静态真实长轨迹回放 + 结尾探针（与 Factory.ai 生产会话评测同路），能够高信噪比隔离评估压缩器本身质量，但 4 周周期内暂不涵盖全动态 Docker 沙箱（如完整 SWE-bench）的多轮环境分叉执行。
- 内置离线 Token 估算器用于确定性回归对比；接入具体模型时可通过 `TokenEstimator` 接口替换为精确 tokenizer。

---

## 8. 仓库包结构与 4 周实施节奏

### 包结构规划
```text
moonbit-context-compact/
├── model/          # 数据模型（Turn / Constraint(supersede) / ArtifactLedger / CompactOp / GroundTruth / Probe）与 JSON 编解码
├── token/          # 可插拔 TokenEstimator 接口与内置确定性估算器
├── strategy/       # L0 Pinning & ArtifactLedger、L1 Offload/Masking、L3 结构化摘要与基线对照策略
├── protocol/       # 工具 JSON Schema、调用执行器与 ContextEngine 护栏状态机
├── eval/           # Dataset × Solver × Scorer 评测框架、Code-Based 评分器、探针运行器与 MD/JSON 报告生成
├── adapter/        # IO 适配层：pi-agent JSONL 导入器、可选 OpenAI-compatible HTTP 摘要/探针适配器
├── cmd/compact/    # Native CLI：run / eval / serve
└── examples/
    ├── benchmarks/ # 6–8 条含多轮连续压缩与冲突更新的高信噪比标注轨迹
    ├── mini_agent/ # 最小 MoonBit 原生 Agent 集成示例
    └── pi_ext/     # pi-agent 3-Hook 胶水示例
```

### 里程碑与有效 Commits 推进节奏
- **第 1 周（~6 commits）**：装工具链建骨架 → `model/`（含 ArtifactLedger / 约束覆写 / GroundTruth）→ `token/` → L0 Pinning & ArtifactLedger → L1 Offload/Masking（含 `inspect` 快照测试）→ L3 离线结构化摘要（分离事实与假设）与基线策略。
- **第 2 周（~5 commits）**：`protocol/` 工具 Schema 与执行器 → `ContextEngine` 三段水位护栏状态机 → QuickCheck 5 条不变量测试 → `cmd/compact`（`run` / `serve`）+ `examples/mini_agent`。
  - **里程碑节点**：累计 13+ 有意义 commits 后，手写非 AI 申报书提交正式报名并领取 MoonBit365 Token。
- **第 3 周（~4 commits）**：`eval/` 确定性评估器与 `compact eval`（含连续压缩衰减与 4 策略消融）→ 6–8 条标注基准轨迹数据集 → `pi-agent` JSONL 导入器与 `examples/pi_ext` 胶水 → 可选 OpenAI 兼容 HTTP 摘要与 Layer 2 行为探针（`pass@1` / `pass^3`）。
- **第 4 周（~2 commits）**：完善 `README.md`（架构图、Quick Start、实测评测对照数据、合规声明）与全量 `moon test --target native` 验收。

---

## 9. 参考来源

- Factory.ai — *Evaluating Context Compression for AI Agents*
- JetBrains Research — *The Complexity Trap: Simple Observation Masking Is as Efficient as LLM Summarization for Agent Context Management* (NeurIPS DL4C Workshop)
- Anthropic — *Effective Context Engineering for AI Agents* & *Demystifying Evals for AI Agents*
- *Lost in Compaction: Evaluating Side-Constraint Loss under Context Compaction (`CompInt`)* (2026)
- *CompAct-Bench: A Benchmark for Working-Context Compaction in Long-Horizon Agent Tasks* (2026)
- *MemoryAgentBench* & *LongMemEval*
- *ACON* (arXiv:2510.00615), *Context-Folding* (arXiv:2510.11967), *Active Context Compression* (arXiv:2601.07190)
- UK AISI *Inspect AI*, METR, Sierra *τ-bench*, Artificial Analysis
