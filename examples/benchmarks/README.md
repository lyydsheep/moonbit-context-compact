# Benchmark Datasets (`examples/benchmarks/`)

This directory combines **established open-source multi-turn memory data** with **targeted coding-agent trajectories** so every strategy (`sliding_window`, `free_summary`, `l1_only`, `hybrid`) is evaluated fairly under identical inputs and budgets.

## 1. Open-Source External Slice: `LongMemEval` (ICLR 2025, MIT)

- **File**: `longmemeval_slice.json`
- **Source**: [`xiaowu0162/LongMemEval`](https://github.com/xiaowu0162/LongMemEval) / [`xiaowu0162/longmemeval-cleaned`](https://huggingface.co/datasets/xiaowu0162/longmemeval-cleaned) (`longmemeval_oracle.json`, MIT License, 1,300+ GitHub stars)
- **Included unmodified records** (3 tasks):
  1. `0f05491a` (`knowledge-update`, 24 turns): multi-session fact update conflict
  2. `66f24dbb` (`single-session-user`, 12 turns): early-turn factual recall
  3. `0862e8bf_abs` (`single-session-user` abstention, 12 turns): unmentioned detail abstention
- You can also run `compact eval <path-to-full-longmemeval.json> --from-longmemeval --limit 20` on the full official dataset file.

## 2. Targeted Coding-Agent Benchmarks (Covering Gaps Not Present in Dialogue QA)

`LongMemEval` evaluates multi-turn dialogue memory, not coding-agent tool outputs, file mutation tracking, or standing operational constraints. The following 4 trajectories specifically isolate those coding-agent failure modes:

1. `bench_debug_offload.json`: Large error logs (L1 lossless offload + exact error code preservation), dead-end branch folding, and verified-fact vs open-hypothesis separation.
2. `bench_constraint_supersede.json`: Standing prohibitions, mid-session constraint superseding (old rule invalidated by new rule), and procedural rule compliance.
3. `bench_artifact_multifile.json`: Multi-file `Read` / `Modified` / `Created` / `Deleted` operations mixed with **failed** edits across iterative multi-round compaction.
4. `bench_pi_real_session.json`: Grounded in real `pi-agent v1.10` tool-call transcript structure (`read` / `edit` / `bash`) with standing constraints and dead-end exploration.

## Scope & Fairness Boundaries

- Compressors receive **only** raw turns and system/pin state; `ground_truth`, `probes`, and LongMemEval `has_answer` labels are strictly excluded from compressor inputs.
- Static trajectory replay + end-of-session probes isolate compaction quality cleanly, without requiring a full Docker execution sandbox.
