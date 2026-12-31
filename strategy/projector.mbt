///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct ProjectConfig {
  max_tokens : Int32
  soft_ratio_pct : Int32
  hard_ratio_pct : Int32
  pin_budget_ratio_pct : Int32
}

///|
pub fn ProjectConfig::default(max_tokens~ : Int32 = 8000) -> ProjectConfig {
  {
    max_tokens,
    soft_ratio_pct: 50,
    hard_ratio_pct: 80,
    pin_budget_ratio_pct: 10,
  }
}

///|
pub fn classify_zone(
  tokens : Int32,
  max_tokens : Int32,
  soft_ratio_pct~ : Int32 = 50,
  hard_ratio_pct~ : Int32 = 80,
) -> @model.BudgetZone {
  if max_tokens <= 0 {
    return Green
  }
  let pct = tokens * 100 / max_tokens
  if pct >= hard_ratio_pct {
    Red
  } else if pct >= soft_ratio_pct {
    Yellow
  } else {
    Green
  }
}

///|
fn latest_checkpoint(
  ops : Array[@model.CompactOp],
) -> (Int32, @model.StructuredSummary)? {
  let mut best : (Int32, @model.StructuredSummary)? = None
  for op in ops {
    match op {
      Checkpoint(up_to_turn~, summary~) =>
        match best {
          None => best = Some((up_to_turn, summary))
          Some((prev_turn, _)) =>
            if up_to_turn >= prev_turn {
              best = Some((up_to_turn, summary))
            }
        }
      _ => ()
    }
  }
  best
}

///|
fn find_fold_covering(
  ops : Array[@model.CompactOp],
  turn_id : Int32,
) -> (Int32, Int32, String, Array[String])? {
  // Latest matching fold takes precedence.
  let mut found : (Int32, Int32, String, Array[String])? = None
  for op in ops {
    match op {
      FoldBranch(from_turn~, to_turn~, conclusion~, keep_refs~) =>
        if turn_id >= from_turn && turn_id <= to_turn {
          found = Some((from_turn, to_turn, conclusion, keep_refs))
        }
      _ => ()
    }
  }
  found
}

///|
fn find_l1_placeholder(
  ops : Array[@model.CompactOp],
  turn_id : Int32,
  call_id : String,
) -> String? {
  let mut found : String? = None
  for op in ops {
    match op {
      OffloadOutput(turn_id=tid, call_id=cid, placeholder~, ..) =>
        if tid == turn_id && cid == call_id {
          found = Some(placeholder)
        }
      MaskObservation(turn_id=tid, call_id=cid, placeholder~) =>
        if tid == turn_id && cid == call_id {
          found = Some(placeholder)
        }
      _ => ()
    }
  }
  found
}

///|
fn render_turn_content(
  turn : @model.Turn,
  ops : Array[@model.CompactOp],
) -> String {
  let buf = StringBuilder()
  buf.write_string("[t\{turn.id}] ")
  if turn.content.length() > 0 {
    buf.write_string(turn.content)
  }
  for call in turn.tool_calls {
    if turn.content.length() > 0 || !turn.tool_results.is_empty() {
      buf.write_string("\n")
    }
    buf.write_string("[tool_call \{call.id}: \{call.name}(\{call.arguments})]")
  }
  for res in turn.tool_results {
    if buf.to_string().length() > 6 {
      buf.write_string("\n")
    }
    match find_l1_placeholder(ops, turn.id, res.call_id) {
      Some(placeholder) => buf.write_string(placeholder)
      None => {
        let status = if res.is_error { "ERROR" } else { "OK" }
        buf.write_string(
          "[tool_result \{res.call_id} · \{res.tool_name} · \{status}] \{res.content}",
        )
      }
    }
  }
  buf.to_string()
}

///|
/// Pure Event-Sourced projection from immutable raw turns, pinned constraints,
/// and CompactOps to a deterministic, prompt-cache-friendly ContextView.
pub fn[E : @token.TokenEstimator] project_context_view(
  system_prompt : String,
  raw_turns : Array[@model.Turn],
  pin_registry : PinRegistry,
  ops : Array[@model.CompactOp],
  estimator : E,
  config : ProjectConfig,
) -> @model.ContextView {
  let messages : Array[@model.ViewMessage] = []
  let prefix_parts : Array[String] = []

  // 1. Stable prefix: System Prompt
  if system_prompt.length() > 0 {
    messages.push({
      section: "system",
      turn_id: None,
      role: System,
      content: system_prompt,
    })
    prefix_parts.push(system_prompt)
  }

  // 2. Stable prefix: L0 Active Pinned Constraints (bypasses summarization)
  let pin_budget = if config.max_tokens > 0 && config.pin_budget_ratio_pct > 0 {
    let ratio_budget = config.max_tokens * config.pin_budget_ratio_pct / 100
    let cap_third = config.max_tokens / 3
    let min_floor = if cap_third < 80 { cap_third } else { 80 }
    if ratio_budget < min_floor {
      min_floor
    } else {
      ratio_budget
    }
  } else {
    0
  }
  let pin_sel = pin_registry.select_for_context(estimator, pin_budget)
  if pin_sel.rendered.length() > 0 {
    messages.push({
      section: "pinned",
      turn_id: None,
      role: System,
      content: pin_sel.rendered,
    })
    prefix_parts.push(pin_sel.rendered)
  }

  // 3. Stable prefix: Deterministic Artifact Ledger (bypasses summarization)
  let ledger = extract_artifact_ledger(raw_turns)
  let ledger_text = ledger.render()
  if ledger_text.length() > 0 {
    messages.push({
      section: "artifact_ledger",
      turn_id: None,
      role: System,
      content: ledger_text,
    })
    prefix_parts.push(ledger_text)
  }

  // 4. Latest L3 Checkpoint Summary (if any)
  let checkpoint_turn = match latest_checkpoint(ops) {
    Some((up_to_turn, summary)) => {
      let rendered = render_structured_summary(summary)
      messages.push({
        section: "checkpoint",
        turn_id: Some(up_to_turn),
        role: System,
        content: rendered,
      })
      prefix_parts.push(rendered)
      up_to_turn
    }
    None => 0
  }

  // 5. Active History (turns after checkpoint, with L1 masks/offloads and L2 folds)
  let mut emitted_fold_end = 0
  for turn in raw_turns {
    if turn.id <= checkpoint_turn {
      continue
    }
    if turn.id <= emitted_fold_end {
      continue
    }
    match find_fold_covering(ops, turn.id) {
      Some((from_turn, to_turn, conclusion, keep_refs)) => {
        let refs_note = if keep_refs.is_empty() {
          ""
        } else {
          let rbuf = StringBuilder()
          rbuf.write_string(" · refs: ")
          let mut first = true
          for r in keep_refs {
            if !first {
              rbuf.write_string(", ")
            }
            rbuf.write_string(r)
            first = false
          }
          rbuf.to_string()
        }
        let fold_text = "[Folded branch t\{from_turn}-t\{to_turn}] \{conclusion}\{refs_note}"
        messages.push({
          section: "folded_branch",
          turn_id: Some(from_turn),
          role: Assistant,
          content: fold_text,
        })
        if to_turn > emitted_fold_end {
          emitted_fold_end = to_turn
        }
      }
      None =>
        messages.push({
          section: "history",
          turn_id: Some(turn.id),
          role: turn.role,
          content: render_turn_content(turn, ops),
        })
    }
  }

  let base_tokens = @token.estimate_view_messages(estimator, messages)
  let zone = classify_zone(
    base_tokens,
    config.max_tokens,
    soft_ratio_pct=config.soft_ratio_pct,
    hard_ratio_pct=config.hard_ratio_pct,
  )

  // 6. Dynamic budget hint appended at the tail in Yellow zone only (cache-friendly).
  let final_tokens = match zone {
    Yellow => {
      let pct = if config.max_tokens > 0 {
        base_tokens * 100 / config.max_tokens
      } else {
        0
      }
      let hint = "[Context Budget: \{pct}% (\{base_tokens}/\{config.max_tokens} tokens). Consider calling fold_branch on finished explorations or compress_checkpoint after milestones.]"
      let hint_msg : @model.ViewMessage = {
        section: "budget_hint",
        turn_id: None,
        role: System,
        content: hint,
      }
      messages.push(hint_msg)
      base_tokens + @token.estimate_view_message(estimator, hint_msg)
    }
    Green | Red => base_tokens
  }

  {
    messages,
    estimated_tokens: final_tokens,
    prefix_hash: prefix_hash(prefix_parts),
    zone,
  }
}
