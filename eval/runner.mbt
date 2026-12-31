///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) enum EvalStrategy {
  SlidingWindow
  FreeSummary
  L1Only
  Hybrid
}

///|
pub fn EvalStrategy::name(self : EvalStrategy) -> String {
  match self {
    SlidingWindow => "sliding_window"
    FreeSummary => "free_summary"
    L1Only => "l1_only"
    Hybrid => "hybrid"
  }
}

///|
pub fn all_strategies() -> Array[EvalStrategy] {
  [SlidingWindow, FreeSummary, L1Only, Hybrid]
}

///|
/// Computes a KV-cache prefix signature capturing both static prefix sections
/// and the earliest retained history turn id (so sliding-window front drops
/// accurately register as cache prefix invalidations).
fn cache_prefix_signature(view : @model.ContextView) -> String {
  let mut first_hist_id = "none"
  for m in view.messages {
    if m.section == "history" {
      match m.turn_id {
        Some(tid) => {
          first_hist_id = tid.to_string()
          break
        }
        None => ()
      }
    }
  }
  "\{view.prefix_hash}|h:\{first_hist_id}"
}

///|
fn render_l1_only_view(
  system_prompt : String,
  turns : Array[@model.Turn],
  ops : Array[@model.CompactOp],
  estimator : @token.HeuristicEstimator,
  max_tokens : Int32,
) -> @model.ContextView {
  // Isolate pure L1 offload/masking ablation: no L0 pin registry, no artifact ledger, no L2/L3.
  let messages : Array[@model.ViewMessage] = []
  let prefix_parts : Array[String] = []
  if system_prompt.length() > 0 {
    messages.push({
      section: "system",
      turn_id: None,
      role: System,
      content: system_prompt,
    })
    prefix_parts.push(system_prompt)
  }
  for turn in turns {
    let buf = StringBuilder()
    buf.write_string("[t\{turn.id}] ")
    if turn.content.length() > 0 {
      buf.write_string(turn.content)
    }
    for call in turn.tool_calls {
      if turn.content.length() > 0 || !turn.tool_results.is_empty() {
        buf.write_string("\n")
      }
      buf.write_string(
        "[tool_call \{call.id}: \{call.name}(\{call.arguments})]",
      )
    }
    for res in turn.tool_results {
      if buf.to_string().length() > 6 {
        buf.write_string("\n")
      }
      let mut placeholder : String? = None
      for op in ops {
        match op {
          OffloadOutput(turn_id=tid, call_id=cid, placeholder=p, ..) =>
            if tid == turn.id && cid == res.call_id {
              placeholder = Some(p)
            }
          MaskObservation(turn_id=tid, call_id=cid, placeholder=p) =>
            if tid == turn.id && cid == res.call_id {
              placeholder = Some(p)
            }
          _ => ()
        }
      }
      match placeholder {
        Some(p) => buf.write_string(p)
        None => {
          let status = if res.is_error { "ERROR" } else { "OK" }
          buf.write_string(
            "[tool_result \{res.call_id} · \{res.tool_name} · \{status}] \{res.content}",
          )
        }
      }
    }
    messages.push({
      section: "history",
      turn_id: Some(turn.id),
      role: turn.role,
      content: buf.to_string(),
    })
  }
  let est = @token.estimate_view_messages(estimator, messages)
  let zone = @strategy.classify_zone(est, max_tokens)
  {
    messages,
    estimated_tokens: est,
    prefix_hash: @strategy.prefix_hash(prefix_parts),
    zone,
  }
}

///|
fn calc_savings_pct(raw_tokens : Int32, final_tokens : Int32) -> Int32 {
  if raw_tokens <= 0 {
    0
  } else {
    (raw_tokens - final_tokens) * 100 / raw_tokens
  }
}

///|
fn run_sliding_window_replay(
  traj : @model.Trajectory,
  max_tokens : Int32,
  estimator : @token.HeuristicEstimator,
) -> (@model.ContextView, EfficiencyMetrics) {
  let raw_tokens = @strategy.run_sliding_window(
      traj.system_prompt,
      traj.turns,
      estimator,
      0,
    ).estimated_tokens

  let seen : Array[@model.Turn] = []
  let mut peak_tokens = 0
  let mut cumulative_tokens = 0
  let mut prefix_invalidations = 0
  let mut compaction_events = 0
  let mut last_sig = ""
  let mut last_view = @strategy.run_sliding_window(
    traj.system_prompt,
    [],
    estimator,
    max_tokens,
  )

  for turn in traj.turns {
    seen.push(turn)
    let view = @strategy.run_sliding_window(
      traj.system_prompt,
      seen,
      estimator,
      max_tokens,
    )
    if view.estimated_tokens > peak_tokens {
      peak_tokens = view.estimated_tokens
    }
    cumulative_tokens += view.estimated_tokens
    let sig = cache_prefix_signature(view)
    if last_sig.length() > 0 && sig != last_sig {
      prefix_invalidations += 1
      compaction_events += 1
    }
    last_sig = sig
    last_view = view
  }

  let eff : EfficiencyMetrics = {
    raw_tokens,
    final_tokens: last_view.estimated_tokens,
    peak_tokens,
    cumulative_tokens,
    token_savings_pct: calc_savings_pct(raw_tokens, last_view.estimated_tokens),
    prefix_invalidations,
    compaction_events,
    extra_summary_calls: 0,
  }
  (last_view, eff)
}

///|
fn run_free_summary_replay(
  traj : @model.Trajectory,
  max_tokens : Int32,
  estimator : @token.HeuristicEstimator,
) -> (@model.ContextView, EfficiencyMetrics) {
  let raw_tokens = @strategy.run_sliding_window(
      traj.system_prompt,
      traj.turns,
      estimator,
      0,
    ).estimated_tokens

  let seen : Array[@model.Turn] = []
  let mut peak_tokens = 0
  let mut cumulative_tokens = 0
  let mut prefix_invalidations = 0
  let mut compaction_events = 0
  let mut extra_summary_calls = 0
  let mut last_sig = ""
  let mut last_summary = ""
  let mut last_view = @strategy.run_free_summary(
    traj.system_prompt,
    [],
    estimator,
    max_tokens,
  )

  for turn in traj.turns {
    seen.push(turn)
    let view = @strategy.run_free_summary(
      traj.system_prompt,
      seen,
      estimator,
      max_tokens,
    )
    if view.estimated_tokens > peak_tokens {
      peak_tokens = view.estimated_tokens
    }
    cumulative_tokens += view.estimated_tokens
    let sig = cache_prefix_signature(view)
    if last_sig.length() > 0 && sig != last_sig {
      prefix_invalidations += 1
    }
    let mut cur_summary = ""
    for m in view.messages {
      if m.section == "summary" {
        cur_summary = m.content
        break
      }
    }
    if cur_summary.length() > 0 && cur_summary != last_summary {
      extra_summary_calls += 1
      compaction_events += 1
    }
    last_summary = cur_summary
    last_sig = sig
    last_view = view
  }

  let eff : EfficiencyMetrics = {
    raw_tokens,
    final_tokens: last_view.estimated_tokens,
    peak_tokens,
    cumulative_tokens,
    token_savings_pct: calc_savings_pct(raw_tokens, last_view.estimated_tokens),
    prefix_invalidations,
    compaction_events,
    extra_summary_calls,
  }
  (last_view, eff)
}

///|
fn run_l1_only_replay(
  traj : @model.Trajectory,
  max_tokens : Int32,
  estimator : @token.HeuristicEstimator,
) -> (@model.ContextView, EfficiencyMetrics) {
  let raw_tokens = @strategy.run_sliding_window(
      traj.system_prompt,
      traj.turns,
      estimator,
      0,
    ).estimated_tokens

  let seen : Array[@model.Turn] = []
  let mut ops : Array[@model.CompactOp] = []
  let mut store = @strategy.OffloadStore::new()
  let l1_cfg = @strategy.L1Config::default()
  let mut peak_tokens = 0
  let mut cumulative_tokens = 0
  let mut prefix_invalidations = 0
  let mut compaction_events = 0
  let mut last_sig = ""
  let mut last_view = render_l1_only_view(
    traj.system_prompt,
    [],
    ops,
    estimator,
    max_tokens,
  )

  for turn in traj.turns {
    seen.push(turn)
    let probe = render_l1_only_view(
      traj.system_prompt,
      seen,
      ops,
      estimator,
      max_tokens,
    )
    let aggressive = probe.zone is Red
    let plan = @strategy.plan_l1_ops(
      seen,
      ops,
      store,
      turn.id,
      l1_cfg,
      aggressive~,
    )
    if !plan.new_ops.is_empty() {
      let next_ops = ops.copy()
      for op in plan.new_ops {
        next_ops.push(op)
      }
      ops = next_ops
      store = plan.store
      compaction_events += 1
    }
    let view = render_l1_only_view(
      traj.system_prompt,
      seen,
      ops,
      estimator,
      max_tokens,
    )
    if view.estimated_tokens > peak_tokens {
      peak_tokens = view.estimated_tokens
    }
    cumulative_tokens += view.estimated_tokens
    let sig = cache_prefix_signature(view)
    if last_sig.length() > 0 && sig != last_sig {
      prefix_invalidations += 1
    }
    last_sig = sig
    last_view = view
  }

  let eff : EfficiencyMetrics = {
    raw_tokens,
    final_tokens: last_view.estimated_tokens,
    peak_tokens,
    cumulative_tokens,
    token_savings_pct: calc_savings_pct(raw_tokens, last_view.estimated_tokens),
    prefix_invalidations,
    compaction_events,
    extra_summary_calls: 0,
  }
  (last_view, eff)
}

///|
fn run_hybrid_replay(
  traj : @model.Trajectory,
  max_tokens : Int32,
  estimator : @token.HeuristicEstimator,
) -> (@model.ContextView, EfficiencyMetrics) {
  let raw_tokens = @strategy.run_sliding_window(
      traj.system_prompt,
      traj.turns,
      estimator,
      0,
    ).estimated_tokens

  let engine = @protocol.ContextEngine::new(
    traj.system_prompt,
    initial_constraints=traj.initial_constraints,
    config=@protocol.EngineConfig::default(max_tokens~),
  )
  let summarizer = @strategy.RuleBasedSummarizer::default()

  let mut peak_tokens = 0
  let mut cumulative_tokens = 0
  let mut prefix_invalidations = 0
  let mut last_sig = ""
  let mut last_view = engine.peek_context(estimator)

  for turn in traj.turns {
    engine.append_turn(turn)
    // Execute any model-requested compaction tool calls present in the trajectory.
    for call in turn.tool_calls {
      if @protocol.is_compact_tool(call.name) {
        let _ = engine.handle_tool_call(call, estimator)
      }
    }
    let _ = engine.enforce_guardrails(estimator, summarizer)
    let view = engine.build_context(estimator)
    if view.estimated_tokens > peak_tokens {
      peak_tokens = view.estimated_tokens
    }
    cumulative_tokens += view.estimated_tokens
    let sig = cache_prefix_signature(view)
    if last_sig.length() > 0 && sig != last_sig {
      prefix_invalidations += 1
    }
    last_sig = sig
    last_view = view
  }

  let mut extra_summary_calls = 0
  let mut compaction_events = 0
  for ev in engine.events {
    if ev.action == "l3_fallback_checkpoint" ||
      ev.action == "compress_checkpoint" {
      extra_summary_calls += 1
    }
    if ev.action != "guardrail_floor_reached" {
      compaction_events += 1
    }
  }

  let eff : EfficiencyMetrics = {
    raw_tokens,
    final_tokens: last_view.estimated_tokens,
    peak_tokens,
    cumulative_tokens,
    token_savings_pct: calc_savings_pct(raw_tokens, last_view.estimated_tokens),
    prefix_invalidations,
    compaction_events,
    extra_summary_calls,
  }
  (last_view, eff)
}

///|
/// Evaluates a single `Trajectory` under one `EvalStrategy` and token budget.
/// Compressors receive ONLY raw turns/constraints (never ground_truth or probes).
pub fn evaluate_trajectory(
  trajectory : @model.Trajectory,
  strategy : EvalStrategy,
  max_tokens~ : Int32 = 500,
) -> CaseEvalResult {
  let estimator = @token.HeuristicEstimator::default()
  let (final_view, efficiency) = match strategy {
    SlidingWindow =>
      run_sliding_window_replay(trajectory, max_tokens, estimator)
    FreeSummary => run_free_summary_replay(trajectory, max_tokens, estimator)
    L1Only => run_l1_only_replay(trajectory, max_tokens, estimator)
    Hybrid => run_hybrid_replay(trajectory, max_tokens, estimator)
  }
  let scores = score_context_view(trajectory, final_view)
  {
    trajectory_id: trajectory.id,
    trajectory_title: trajectory.title,
    strategy: strategy.name(),
    max_tokens,
    turns_count: trajectory.turns.length(),
    scores,
    efficiency,
  }
}
