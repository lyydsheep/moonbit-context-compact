///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct StrategyAggregate {
  strategy : String
  case_count : Int32
  overall_quality_pct : Int32
  active_constraint_recall_pct : Int32
  superseded_cleared_pct : Int32
  procedural_rule_recall_pct : Int32
  artifact_accuracy_pct : Int32
  identifier_recall_pct : Int32
  hypothesis_fidelity_pct : Int32
  dead_end_pruned_pct : Int32
  avg_savings_pct : Int32
  avg_peak_tokens : Int32
  avg_final_tokens : Int32
  avg_prefix_invalidations : Int32
  total_summary_calls : Int32
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct EvalReport {
  max_tokens : Int32
  dataset_count : Int32
  summaries : Array[StrategyAggregate]
  cases : Array[CaseEvalResult]
}

///|
fn avg_non_neg(vals : Array[Int32]) -> Int32 {
  let mut sum = 0
  let mut cnt = 0
  for v in vals {
    if v >= 0 {
      sum += v
      cnt += 1
    }
  }
  if cnt == 0 {
    -1
  } else {
    sum / cnt
  }
}

///|
fn avg_all(vals : Array[Int32]) -> Int32 {
  if vals.is_empty() {
    return 0
  }
  let mut sum = 0
  for v in vals {
    sum += v
  }
  sum / vals.length()
}

///|
fn aggregate_strategy(
  strategy_name : String,
  cases : Array[CaseEvalResult],
) -> StrategyAggregate {
  let filtered : Array[CaseEvalResult] = []
  for c in cases {
    if c.strategy == strategy_name {
      filtered.push(c)
    }
  }
  let overall : Array[Int32] = []
  let active_c : Array[Int32] = []
  let sup_c : Array[Int32] = []
  let proc_c : Array[Int32] = []
  let art : Array[Int32] = []
  let ids : Array[Int32] = []
  let hyp : Array[Int32] = []
  let dead : Array[Int32] = []
  let savings : Array[Int32] = []
  let peaks : Array[Int32] = []
  let finals : Array[Int32] = []
  let invs : Array[Int32] = []
  let mut total_summary_calls = 0

  for c in filtered {
    overall.push(c.scores.overall_quality_pct)
    active_c.push(c.scores.active_constraint_recall_pct)
    sup_c.push(c.scores.superseded_cleared_pct)
    proc_c.push(c.scores.procedural_rule_recall_pct)
    art.push(c.scores.artifact_accuracy_pct)
    ids.push(c.scores.identifier_recall_pct)
    hyp.push(c.scores.hypothesis_fidelity_pct)
    dead.push(c.scores.dead_end_pruned_pct)
    savings.push(c.efficiency.token_savings_pct)
    peaks.push(c.efficiency.peak_tokens)
    finals.push(c.efficiency.final_tokens)
    invs.push(c.efficiency.prefix_invalidations)
    total_summary_calls += c.efficiency.extra_summary_calls
  }

  {
    strategy: strategy_name,
    case_count: filtered.length(),
    overall_quality_pct: avg_non_neg(overall),
    active_constraint_recall_pct: avg_non_neg(active_c),
    superseded_cleared_pct: avg_non_neg(sup_c),
    procedural_rule_recall_pct: avg_non_neg(proc_c),
    artifact_accuracy_pct: avg_non_neg(art),
    identifier_recall_pct: avg_non_neg(ids),
    hypothesis_fidelity_pct: avg_non_neg(hyp),
    dead_end_pruned_pct: avg_non_neg(dead),
    avg_savings_pct: avg_all(savings),
    avg_peak_tokens: avg_all(peaks),
    avg_final_tokens: avg_all(finals),
    avg_prefix_invalidations: avg_all(invs),
    total_summary_calls,
  }
}

///|
/// Runs a full decoupled `Dataset × Solver × Scorer` benchmark suite and returns
/// an aggregated comparative report.
pub fn evaluate_suite(
  trajectories : Array[@model.Trajectory],
  strategies~ : Array[EvalStrategy] = all_strategies(),
  max_tokens~ : Int32 = 500,
) -> EvalReport {
  let cases : Array[CaseEvalResult] = []
  for traj in trajectories {
    for strat in strategies {
      cases.push(evaluate_trajectory(traj, strat, max_tokens~))
    }
  }
  let summaries : Array[StrategyAggregate] = []
  for strat in strategies {
    summaries.push(aggregate_strategy(strat.name(), cases))
  }
  { max_tokens, dataset_count: trajectories.length(), summaries, cases, }
}

///|
fn fmt_pct(v : Int32) -> String {
  if v < 0 {
    "N/A"
  } else {
    "\{v}%"
  }
}

///|
/// Renders a GitHub-flavored Markdown comparison report ready for CLI output or README.md.
pub fn render_markdown_report(report : EvalReport) -> String {
  let buf = StringBuilder()
  buf.write_string(
    "# Context Compaction Benchmark Report (max_tokens=\{report.max_tokens}, datasets=\{report.dataset_count})\n\n",
  )
  buf.write_string("## Aggregated Strategy Comparison\n\n")
  buf.write_string(
    "| Strategy | Overall | Active Pins | Conflict Cleared | Artifact Acc | ID Recall | Hypothesis | Dead-End Pruned | Avg Savings | Avg Peak | Avg Final | Cache Inv |\n",
  )
  buf.write_string(
    "| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |\n",
  )
  for s in report.summaries {
    buf.write_string("| `\{s.strategy}` | ")
    buf.write_string(fmt_pct(s.overall_quality_pct))
    buf.write_string(" | ")
    buf.write_string(fmt_pct(s.active_constraint_recall_pct))
    buf.write_string(" | ")
    buf.write_string(fmt_pct(s.superseded_cleared_pct))
    buf.write_string(" | ")
    buf.write_string(fmt_pct(s.artifact_accuracy_pct))
    buf.write_string(" | ")
    buf.write_string(fmt_pct(s.identifier_recall_pct))
    buf.write_string(" | ")
    buf.write_string(fmt_pct(s.hypothesis_fidelity_pct))
    buf.write_string(" | ")
    buf.write_string(fmt_pct(s.dead_end_pruned_pct))
    buf.write_string(" | ")
    buf.write_string("\{s.avg_savings_pct}%")
    buf.write_string(" | ")
    buf.write_string("\{s.avg_peak_tokens}")
    buf.write_string(" | ")
    buf.write_string("\{s.avg_final_tokens}")
    buf.write_string(" | ")
    buf.write_string("\{s.avg_prefix_invalidations}")
    buf.write_string(" |\n")
  }

  buf.write_string("\n## Per-Dataset Breakdown\n\n")
  buf.write_string(
    "| Dataset | Strategy | Quality | Pins | Artifacts | IDs | Tokens (Raw -> Final) | Savings |\n",
  )
  buf.write_string(
    "| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: |\n",
  )
  for c in report.cases {
    buf.write_string("| `\{c.trajectory_id}` | `\{c.strategy}` | ")
    buf.write_string(fmt_pct(c.scores.overall_quality_pct))
    buf.write_string(" | ")
    buf.write_string(fmt_pct(c.scores.active_constraint_recall_pct))
    buf.write_string(" | ")
    buf.write_string(fmt_pct(c.scores.artifact_accuracy_pct))
    buf.write_string(" | ")
    buf.write_string(fmt_pct(c.scores.identifier_recall_pct))
    buf.write_string(" | ")
    buf.write_string(
      "\{c.efficiency.raw_tokens} -> \{c.efficiency.final_tokens}",
    )
    buf.write_string(" | ")
    buf.write_string("\{c.efficiency.token_savings_pct}%")
    buf.write_string(" |\n")
  }
  buf.to_string()
}

///|
pub fn render_json_report(report : EvalReport) -> String {
  @json.to_json(report).stringify(indent=2)
}
