///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct EngineConfig {
  max_tokens : Int32
  soft_ratio_pct : Int32
  hard_ratio_pct : Int32
  target_ratio_pct : Int32
  min_compact_interval : Int32
  keep_recent_turns : Int32
  pin_budget_ratio_pct : Int32
  l1 : @strategy.L1Config
}

///|
pub fn EngineConfig::default(max_tokens~ : Int32 = 8000) -> EngineConfig {
  {
    max_tokens,
    soft_ratio_pct: 50,
    hard_ratio_pct: 80,
    target_ratio_pct: 65,
    min_compact_interval: 4,
    keep_recent_turns: 4,
    pin_budget_ratio_pct: 10,
    l1: @strategy.L1Config::default(),
  }
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct EngineMetrics {
  current_tokens : Int32
  peak_tokens : Int32
  cumulative_view_tokens : Int32
  l1_ops_count : Int32
  l2_ops_count : Int32
  l3_ops_count : Int32
  llm_summary_calls : Int32
  prefix_invalidations : Int32
  active_pin_count : Int32
  artifact_count : Int32
}

///|
/// Unified stateful context manager ("context butler") combining L0–L3 strategies,
/// model-callable tool handling, cooldown debouncing, and 3-zone guardrails.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct ContextEngine {
  config : EngineConfig
  system_prompt : String
  raw_turns : Array[@model.Turn]
  mut pins : @strategy.PinRegistry
  mut offload_store : @strategy.OffloadStore
  ops : Array[@model.CompactOp]
  events : Array[@model.CompactEvent]
  mut last_compact_turn : Int32
  mut peak_tokens : Int32
  mut cumulative_view_tokens : Int32
  mut last_prefix_hash : String
  mut prefix_invalidations : Int32
}

///|
pub fn ContextEngine::new(
  system_prompt : String,
  initial_constraints~ : Array[@model.Constraint] = [],
  config~ : EngineConfig = EngineConfig::default(),
) -> ContextEngine {
  {
    config,
    system_prompt,
    raw_turns: [],
    pins: @strategy.PinRegistry::new(initial=initial_constraints),
    offload_store: @strategy.OffloadStore::new(),
    ops: [],
    events: [],
    last_compact_turn: -1000000,
    peak_tokens: 0,
    cumulative_view_tokens: 0,
    last_prefix_hash: "",
    prefix_invalidations: 0,
  }
}

///|
pub fn ContextEngine::tool_schemas(_self : ContextEngine) -> Json {
  compact_tool_schemas_json()
}

///|
pub fn ContextEngine::append_turn(
  self : ContextEngine,
  turn : @model.Turn,
) -> Unit {
  self.raw_turns.push(turn)
}

///|
pub fn ContextEngine::pin_constraint(
  self : ContextEngine,
  constraint : @model.Constraint,
) -> Unit {
  self.pins = self.pins.add(constraint)
}

///|
pub fn ContextEngine::supersede_constraint(
  self : ContextEngine,
  old_id : String,
  replacement : @model.Constraint,
) -> Unit {
  self.pins = self.pins.supersede(old_id, replacement)
}

///|
pub fn ContextEngine::unpin_constraint(
  self : ContextEngine,
  id : String,
) -> Unit {
  self.pins = self.pins.unpin(id)
}

///|
pub fn ContextEngine::artifact_ledger(
  self : ContextEngine,
) -> @model.ArtifactLedger {
  @strategy.extract_artifact_ledger(self.raw_turns)
}

///|
fn ContextEngine::current_turn_id(self : ContextEngine) -> Int32 {
  if self.raw_turns.is_empty() {
    0
  } else {
    self.raw_turns[self.raw_turns.length() - 1].id
  }
}

///|
fn ContextEngine::latest_checkpoint_turn(self : ContextEngine) -> Int32 {
  let mut max_turn = 0
  for op in self.ops {
    match op {
      Checkpoint(up_to_turn~, ..) =>
        if up_to_turn > max_turn {
          max_turn = up_to_turn
        }
      _ => ()
    }
  }
  max_turn
}

///|
fn ContextEngine::latest_summary(
  self : ContextEngine,
) -> @model.StructuredSummary? {
  let mut best_turn = -1
  let mut best : @model.StructuredSummary? = None
  for op in self.ops {
    match op {
      Checkpoint(up_to_turn~, summary~) =>
        if up_to_turn >= best_turn {
          best_turn = up_to_turn
          best = Some(summary)
        }
      _ => ()
    }
  }
  best
}

///|
fn ContextEngine::project_config(
  self : ContextEngine,
) -> @strategy.ProjectConfig {
  {
    max_tokens: self.config.max_tokens,
    soft_ratio_pct: self.config.soft_ratio_pct,
    hard_ratio_pct: self.config.hard_ratio_pct,
    pin_budget_ratio_pct: self.config.pin_budget_ratio_pct,
  }
}

///|
/// Pure read-only projection of the current context view (does not mutate stats).
pub fn[E : @token.TokenEstimator] ContextEngine::peek_context(
  self : ContextEngine,
  estimator : E,
) -> @model.ContextView {
  @strategy.project_context_view(
    self.system_prompt,
    self.raw_turns,
    self.pins,
    self.ops,
    estimator,
    self.project_config(),
  )
}

///|
/// Builds the context view for an upcoming LLM turn and updates observability counters.
pub fn[E : @token.TokenEstimator] ContextEngine::build_context(
  self : ContextEngine,
  estimator : E,
) -> @model.ContextView {
  let view = self.peek_context(estimator)
  if view.estimated_tokens > self.peak_tokens {
    self.peak_tokens = view.estimated_tokens
  }
  self.cumulative_view_tokens += view.estimated_tokens
  if self.last_prefix_hash.length() > 0 &&
    self.last_prefix_hash != view.prefix_hash {
    self.prefix_invalidations += 1
  }
  self.last_prefix_hash = view.prefix_hash
  view
}

///|
fn ContextEngine::cooldown_remaining(self : ContextEngine) -> Int32 {
  let cur = self.current_turn_id()
  let elapsed = cur - self.last_compact_turn
  if elapsed < self.config.min_compact_interval {
    self.config.min_compact_interval - elapsed
  } else {
    0
  }
}

///|
fn ContextEngine::has_turn_in_range(
  self : ContextEngine,
  from_turn : Int32,
  to_turn : Int32,
) -> Bool {
  for t in self.raw_turns {
    if t.id >= from_turn && t.id <= to_turn {
      return true
    }
  }
  false
}

///|
fn ContextEngine::turns_between(
  self : ContextEngine,
  after_turn : Int32,
  up_to_turn : Int32,
) -> Array[@model.Turn] {
  let slice : Array[@model.Turn] = []
  for t in self.raw_turns {
    if t.id > after_turn && t.id <= up_to_turn {
      slice.push(t)
    }
  }
  slice
}

///|
/// Handles a model-initiated compact tool call with full validation and cooldown guardrails.
pub fn[E : @token.TokenEstimator] ContextEngine::handle_tool_call(
  self : ContextEngine,
  call : @model.ToolCall,
  estimator : E,
) -> ToolExecutionOutcome {
  let req = match parse_compact_tool_call(call) {
    Ok(r) => r
    Err(err) =>
      return {
        ok: false,
        status: "rejected_invalid",
        message: "Invalid tool call: \{err}",
        tokens_saved: 0,
        content: None,
      }
  }

  match req {
    ReadOffloadedReq(ref_id~, offset~, limit~) =>
      // Reading offloaded content is lossless and never blocked by cooldown.
      match self.offload_store.read_exact_slice(ref_id, offset~, limit~) {
        Some(slice) =>
          {
            ok: true,
            status: "read_ok",
            message: "Read \{slice.length()} chars from \{ref_id} at offset \{offset}.",
            tokens_saved: 0,
            content: Some(slice),
          }
        None =>
          {
            ok: false,
            status: "not_found",
            message: "Offloaded reference '\{ref_id}' was not found.",
            tokens_saved: 0,
            content: None,
          }
      }
    FoldBranchReq(from_turn~, to_turn~, conclusion~, keep_refs~) => {
      let cur = self.current_turn_id()
      let ckpt_turn = self.latest_checkpoint_turn()
      if from_turn > to_turn || from_turn <= ckpt_turn || to_turn > cur {
        return {
          ok: false,
          status: "rejected_invalid",
          message: "Invalid fold range t\{from_turn}-t\{to_turn} (must lie within (t\{ckpt_turn}, t\{cur}]).",
          tokens_saved: 0,
          content: None,
        }
      }
      if !self.has_turn_in_range(from_turn, to_turn) {
        return {
          ok: false,
          status: "rejected_invalid",
          message: "No turns found in range t\{from_turn}-t\{to_turn}.",
          tokens_saved: 0,
          content: None,
        }
      }
      let rem = self.cooldown_remaining()
      if rem > 0 {
        self.events.push({
          turn_id: cur,
          zone: self.peek_context(estimator).zone,
          action: "l2_fold_skipped_cooldown",
          tokens_before: self.peek_context(estimator).estimated_tokens,
          tokens_after: self.peek_context(estimator).estimated_tokens,
          llm_call_used: false,
          detail: "Cooldown active (\{rem} turns left)",
        })
        return {
          ok: false,
          status: "skipped_cooldown",
          message: "Skipped fold_branch: cooldown active (\{rem} turns remaining). Continue your task.",
          tokens_saved: 0,
          content: None,
        }
      }
      let before_view = self.peek_context(estimator)
      self.ops.push(FoldBranch(from_turn~, to_turn~, conclusion~, keep_refs~))
      self.last_compact_turn = cur
      let after_view = self.peek_context(estimator)
      let saved = before_view.estimated_tokens - after_view.estimated_tokens
      self.events.push({
        turn_id: cur,
        zone: before_view.zone,
        action: "l2_fold_branch",
        tokens_before: before_view.estimated_tokens,
        tokens_after: after_view.estimated_tokens,
        llm_call_used: false,
        detail: "Folded t\{from_turn}-t\{to_turn}",
      })
      {
        ok: true,
        status: "applied",
        message: "Folded turns t\{from_turn}-t\{to_turn} (saved \{saved} tokens). Pinned constraints and artifact ledger preserved.",
        tokens_saved: saved,
        content: None,
      }
    }
    CompressCheckpointReq(goal~, verified_facts~, open_hypotheses~, next_step~) => {
      let cur = self.current_turn_id()
      let ckpt_turn = self.latest_checkpoint_turn()
      let cutoff = cur - self.config.keep_recent_turns
      if cutoff <= ckpt_turn {
        return {
          ok: false,
          status: "rejected_invalid",
          message: "Not enough older turns before recent window (keep_recent=\{self.config.keep_recent_turns}) to checkpoint.",
          tokens_saved: 0,
          content: None,
        }
      }
      let rem = self.cooldown_remaining()
      if rem > 0 {
        let cur_view = self.peek_context(estimator)
        self.events.push({
          turn_id: cur,
          zone: cur_view.zone,
          action: "l2_checkpoint_skipped_cooldown",
          tokens_before: cur_view.estimated_tokens,
          tokens_after: cur_view.estimated_tokens,
          llm_call_used: false,
          detail: "Cooldown active (\{rem} turns left)",
        })
        return {
          ok: false,
          status: "skipped_cooldown",
          message: "Skipped compress_checkpoint: cooldown active (\{rem} turns remaining). Continue your task.",
          tokens_saved: 0,
          content: None,
        }
      }
      let before_view = self.peek_context(estimator)
      let archived = self.turns_between(ckpt_turn, cutoff)
      // Automatically merge extracted technical identifiers from archived turns.
      let extracted = @strategy.RuleBasedSummarizer::default().summarize(
        archived,
        self.pins.active_constraints(),
        self.latest_summary(),
      )
      let active_texts : Array[String] = []
      for c in self.pins.active_constraints() {
        active_texts.push(c.text)
      }
      let summary : @model.StructuredSummary = {
        goal,
        active_constraints: active_texts,
        verified_facts,
        open_hypotheses,
        key_identifiers: extracted.key_identifiers,
        next_step,
      }
      self.ops.push(Checkpoint(up_to_turn=cutoff, summary~))
      self.last_compact_turn = cur
      let after_view = self.peek_context(estimator)
      let saved = before_view.estimated_tokens - after_view.estimated_tokens
      self.events.push({
        turn_id: cur,
        zone: before_view.zone,
        action: "l2_compress_checkpoint",
        tokens_before: before_view.estimated_tokens,
        tokens_after: after_view.estimated_tokens,
        llm_call_used: false,
        detail: "Model checkpoint up to t\{cutoff}",
      })
      {
        ok: true,
        status: "applied",
        message: "Created checkpoint up to t\{cutoff} (saved \{saved} tokens). Pinned constraints and artifact ledger re-injected.",
        tokens_saved: saved,
        content: None,
      }
    }
  }
}

///|
/// End-of-turn guardrail enforcement across Green / Yellow / Red watermarks.
/// In Red zone: tries aggressive L1 first to avoid summarization; falls back to
/// L3 structured summary if still above `target_ratio_pct`, with a strict floor guard.
pub fn[E : @token.TokenEstimator, S : @strategy.Summarizer] ContextEngine::enforce_guardrails(
  self : ContextEngine,
  estimator : E,
  summarizer : S,
  summarizer_uses_llm~ : Bool = false,
) -> Array[@model.CompactEvent] {
  let emitted : Array[@model.CompactEvent] = []
  let cur = self.current_turn_id()
  if cur <= 0 {
    return emitted
  }

  let initial_view = self.peek_context(estimator)
  if initial_view.estimated_tokens > self.peak_tokens {
    self.peak_tokens = initial_view.estimated_tokens
  }

  match initial_view.zone {
    Green | Yellow => {
      // Non-aggressive batched L1 keeps Prompt Cache stable.
      let plan = @strategy.plan_l1_ops(
        self.raw_turns,
        self.ops,
        self.offload_store,
        cur,
        self.config.l1,
        aggressive=false,
      )
      if !plan.new_ops.is_empty() {
        self.offload_store = plan.store
        for op in plan.new_ops {
          self.ops.push(op)
        }
        let after_view = self.peek_context(estimator)
        let ev : @model.CompactEvent = {
          turn_id: cur,
          zone: initial_view.zone,
          action: "l1_batch_maintenance",
          tokens_before: initial_view.estimated_tokens,
          tokens_after: after_view.estimated_tokens,
          llm_call_used: false,
          detail: "Applied \{plan.new_ops.length()} L1 ops",
        }
        self.events.push(ev)
        emitted.push(ev)
      }
      emitted
    }
    Red => {
      // Step 1: Aggressive L1 flush first (zero LLM cost).
      let l1_plan = @strategy.plan_l1_ops(
        self.raw_turns,
        self.ops,
        self.offload_store,
        cur,
        self.config.l1,
        aggressive=true,
      )
      if !l1_plan.new_ops.is_empty() {
        self.offload_store = l1_plan.store
        for op in l1_plan.new_ops {
          self.ops.push(op)
        }
        let post_l1 = self.peek_context(estimator)
        let ev : @model.CompactEvent = {
          turn_id: cur,
          zone: Red,
          action: "l1_aggressive_recovery",
          tokens_before: initial_view.estimated_tokens,
          tokens_after: post_l1.estimated_tokens,
          llm_call_used: false,
          detail: "Aggressive L1 applied \{l1_plan.new_ops.length()} ops",
        }
        self.events.push(ev)
        emitted.push(ev)

        // If aggressive L1 already dropped usage below target_ratio_pct, skip L3!
        if self.config.max_tokens > 0 &&
          post_l1.estimated_tokens * 100 <
          self.config.max_tokens * self.config.target_ratio_pct {
          return emitted
        }
      }

      // Step 2: Still above target -> L3 structured fallback checkpoint.
      let before_l3 = self.peek_context(estimator)
      let ckpt_turn = self.latest_checkpoint_turn()
      let preferred_cutoff = cur - self.config.keep_recent_turns
      let cutoff = if preferred_cutoff > ckpt_turn {
        preferred_cutoff
      } else if cur - 1 > ckpt_turn {
        // Emergency shrink when even the recent window exceeds hard watermark.
        cur - 1
      } else {
        0
      }

      if cutoff <= ckpt_turn {
        let ev : @model.CompactEvent = {
          turn_id: cur,
          zone: Red,
          action: "guardrail_floor_reached",
          tokens_before: before_l3.estimated_tokens,
          tokens_after: before_l3.estimated_tokens,
          llm_call_used: false,
          detail: "No further archivable turns; stopped to prevent loop",
        }
        self.events.push(ev)
        emitted.push(ev)
        return emitted
      }

      let to_archive = self.turns_between(ckpt_turn, cutoff)
      let summary = summarizer.summarize(
        to_archive,
        self.pins.active_constraints(),
        self.latest_summary(),
      )
      // Dry-run check: only commit L3 checkpoint if it strictly shrinks tokens.
      let candidate_op : @model.CompactOp = Checkpoint(
        up_to_turn=cutoff,
        summary~,
      )
      self.ops.push(candidate_op)
      let after_l3 = self.peek_context(estimator)
      if after_l3.estimated_tokens >= before_l3.estimated_tokens {
        let _ = self.ops.pop()
        let ev : @model.CompactEvent = {
          turn_id: cur,
          zone: Red,
          action: "guardrail_floor_reached",
          tokens_before: before_l3.estimated_tokens,
          tokens_after: before_l3.estimated_tokens,
          llm_call_used: summarizer_uses_llm,
          detail: "Skipped L3 checkpoint (summary would not shrink remaining context)",
        }
        self.events.push(ev)
        emitted.push(ev)
        return emitted
      }
      self.last_compact_turn = cur
      let ev : @model.CompactEvent = {
        turn_id: cur,
        zone: Red,
        action: "l3_fallback_checkpoint",
        tokens_before: before_l3.estimated_tokens,
        tokens_after: after_l3.estimated_tokens,
        llm_call_used: summarizer_uses_llm,
        detail: "Forced structured checkpoint up to t\{cutoff}",
      }
      self.events.push(ev)
      emitted.push(ev)
      emitted
    }
  }
}

///|
pub fn[E : @token.TokenEstimator] ContextEngine::metrics(
  self : ContextEngine,
  estimator : E,
) -> EngineMetrics {
  let cur_view = self.peek_context(estimator)
  let mut l1_cnt = 0
  let mut l2_cnt = 0
  let mut l3_cnt = 0
  let mut llm_calls = 0
  for op in self.ops {
    match op {
      MaskObservation(..) | OffloadOutput(..) => l1_cnt += 1
      FoldBranch(..) => l2_cnt += 1
      Checkpoint(..) => ()
    }
  }
  for ev in self.events {
    if ev.action == "l2_compress_checkpoint" {
      l2_cnt += 1
    } else if ev.action == "l3_fallback_checkpoint" {
      l3_cnt += 1
    }
    if ev.llm_call_used {
      llm_calls += 1
    }
  }
  {
    current_tokens: cur_view.estimated_tokens,
    peak_tokens: if cur_view.estimated_tokens > self.peak_tokens {
      cur_view.estimated_tokens
    } else {
      self.peak_tokens
    },
    cumulative_view_tokens: self.cumulative_view_tokens,
    l1_ops_count: l1_cnt,
    l2_ops_count: l2_cnt,
    l3_ops_count: l3_cnt,
    llm_summary_calls: llm_calls,
    prefix_invalidations: self.prefix_invalidations,
    active_pin_count: self.pins.active_constraints().length(),
    artifact_count: self.artifact_ledger().entries.length(),
  }
}
