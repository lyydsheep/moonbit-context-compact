# Coding-Agent Benchmark Datasets (`examples/benchmarks/`)

This directory pairs **real open-source SWE-agent coding trajectories** with **targeted edge-case benchmarks** so every compaction strategy (`sliding_window`, `free_summary`, `l1_only`, `hybrid`) is tested fairly on authentic coding-agent workloads.

## 1. Real Open-Source Coding Trajectories: `SWE-bench/SWE-smith-trajectories` (MIT)

- **File**: `swe_smith_slice.json`
- **Source**: [`SWE-bench/SWE-smith-trajectories`](https://huggingface.co/datasets/SWE-bench/SWE-smith-trajectories) (NeurIPS 2025 Spotlight, MIT License, 60,000+ downloads)
- **Included records** (6 resolved multi-turn bugfix trajectories across 6 distinct open-source repositories, 35–49 turns each, containing real `bash` & `str_replace_editor` tool calls and multi-kilobyte terminal logs):
  1. `django-money__django-money` (49 turns)
  2. `marshmallow-code__apispec` (43 turns)
  3. `marshmallow-code__marshmallow` (49 turns)
  4. `tkrajina__gpxpy` (37 turns)
  5. `sloria__environs` (45 turns)
  6. `amueller__word_cloud` (35 turns)
- Ground truth (`expected_artifacts`, modified source paths, exact identifiers) is derived objectively from each trajectory's executed tool calls rather than hand-written labels. A uniform standing engineering prohibition is injected into the initial user prompt so every baseline sees identical input.
- You can also run `compact eval <path-to-swe-smith.json> --from-swe-smith --limit N` on additional rows downloaded from Hugging Face.

## 2. Targeted Coding-Agent Edge-Case Benchmarks

To cover fine-grained failure modes that occur rarely in single-issue SWE-smith runs, 4 focused coding trajectories are included:

1. `bench_debug_offload.json`: Large error logs (L1 lossless offload + exact error code preservation), dead-end branch folding, and verified-fact vs open-hypothesis separation.
2. `bench_constraint_supersede.json`: Mid-session constraint superseding (old rule invalidated by new rule) and procedural rule compliance.
3. `bench_artifact_multifile.json`: Multi-file `Read` / `Modified` / `Created` / `Deleted` operations mixed with **failed** edits across iterative multi-round compaction.
4. `bench_pi_real_session.json`: Grounded in real `pi-agent v1.10` tool-call transcript structure (`read` / `edit` / `bash`) with standing constraints and dead-end exploration.

## Scope & Fairness Boundaries

- Compressors receive **only** raw turns and constraints; `ground_truth` and `probes` are strictly excluded from compressor inputs.
- Static trajectory replay + live LLM end-of-session probes (`compact eval --online`) isolate compaction quality cleanly without requiring a full Docker execution sandbox.
- `adapter/longmemeval.mbt` remains available for optional general-dialogue stress tests (`--from-longmemeval`), but is excluded from the default coding-agent suite because personal chitchat QA does not exercise coding-agent tool outputs or artifact tracking.
