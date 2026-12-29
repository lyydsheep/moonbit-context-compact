///|
fn render_raw_turn_plain(turn : @model.Turn) -> String {
  render_turn_content(turn, [])
}

///|
/// Baseline 1: Fixed sliding window keeping system prompt + most recent turns
/// that fit inside `max_tokens`. No pinning, no artifact ledger, no summary.
pub fn[E : @token.TokenEstimator] run_sliding_window(
  system_prompt : String,
  turns : Array[@model.Turn],
  estimator : E,
  max_tokens : Int32,
) -> @model.ContextView {
  let messages : Array[@model.ViewMessage] = []
  let prefix_parts : Array[String] = []
  let mut used = 0
  if system_prompt.length() > 0 {
    let sys_msg : @model.ViewMessage = {
      section: "system",
      turn_id: None,
      role: System,
      content: system_prompt,
    }
    messages.push(sys_msg)
    prefix_parts.push(system_prompt)
    used += @token.estimate_view_message(estimator, sys_msg)
  }

  // Fill from newest turn backwards until budget is reached.
  let kept_rev : Array[@model.ViewMessage] = []
  let mut idx = turns.length() - 1
  while idx >= 0 {
    let turn = turns[idx]
    let msg : @model.ViewMessage = {
      section: "history",
      turn_id: Some(turn.id),
      role: turn.role,
      content: render_raw_turn_plain(turn),
    }
    let cost = @token.estimate_view_message(estimator, msg)
    if max_tokens <= 0 || used + cost <= max_tokens || kept_rev.is_empty() {
      kept_rev.push(msg)
      used += cost
    } else {
      break
    }
    idx -= 1
  }

  let mut j = kept_rev.length() - 1
  while j >= 0 {
    messages.push(kept_rev[j])
    j -= 1
  }

  let zone = classify_zone(used, max_tokens)
  {
    messages,
    estimated_tokens: used,
    prefix_hash: prefix_hash(prefix_parts),
    zone,
  }
}

///|
/// Baseline 2: Conventional fixed-watermark free-text summarization without
/// side-channel constraint pinning or deterministic artifact tracking.
/// shortcut: offline deterministic simulation of free-text prose compaction;
/// online Layer 2 evaluation replaces this with a real LLM free-text summarizer.
pub fn[E : @token.TokenEstimator] run_free_summary(
  system_prompt : String,
  turns : Array[@model.Turn],
  estimator : E,
  max_tokens : Int32,
  hard_ratio_pct~ : Int32 = 80,
  keep_recent_turns~ : Int32 = 4,
) -> @model.ContextView {
  // First check raw size; if under watermark, pass through verbatim.
  let full_msgs : Array[@model.ViewMessage] = []
  let prefix_parts : Array[String] = []
  if system_prompt.length() > 0 {
    full_msgs.push({
      section: "system",
      turn_id: None,
      role: System,
      content: system_prompt,
    })
    prefix_parts.push(system_prompt)
  }
  for turn in turns {
    full_msgs.push({
      section: "history",
      turn_id: Some(turn.id),
      role: turn.role,
      content: render_raw_turn_plain(turn),
    })
  }
  let raw_tokens = @token.estimate_view_messages(estimator, full_msgs)
  if max_tokens <= 0 || raw_tokens * 100 < max_tokens * hard_ratio_pct {
    let zone = classify_zone(raw_tokens, max_tokens, hard_ratio_pct~)
    return {
      messages: full_msgs,
      estimated_tokens: raw_tokens,
      prefix_hash: prefix_hash(prefix_parts),
      zone,
    }
  }

  // Trigger free-text prose summary over older turns, keeping trailing recent turns.
  let split = if turns.length() > keep_recent_turns {
    turns.length() - keep_recent_turns
  } else {
    0
  }
  let prose = StringBuilder()
  prose.write_string("[Free-Text Summary] Earlier conversation covered: ")
  let mut topic_snippets = 0
  let mut i = 0
  while i < split {
    let t = turns[i]
    if t.content.length() > 0 && topic_snippets < 3 {
      if topic_snippets > 0 {
        prose.write_string("; ")
      }
      prose.write_string(compact_snippet(t.content, 60))
      topic_snippets += 1
    }
    i += 1
  }
  if split > 0 {
    prose.write_string(
      " (compressed \{split} earlier turns into narrative summary).",
    )
  }
  let summary_text = prose.to_string()

  let out : Array[@model.ViewMessage] = []
  let out_prefix : Array[String] = []
  if system_prompt.length() > 0 {
    out.push({
      section: "system",
      turn_id: None,
      role: System,
      content: system_prompt,
    })
    out_prefix.push(system_prompt)
  }
  if split > 0 {
    out.push({
      section: "summary",
      turn_id: None,
      role: System,
      content: summary_text,
    })
    out_prefix.push(summary_text)
  }
  let mut k = split
  while k < turns.length() {
    let t = turns[k]
    out.push({
      section: "history",
      turn_id: Some(t.id),
      role: t.role,
      content: render_raw_turn_plain(t),
    })
    k += 1
  }
  let est_tokens = @token.estimate_view_messages(estimator, out)
  let zone = classify_zone(est_tokens, max_tokens, hard_ratio_pct~)
  {
    messages: out,
    estimated_tokens: est_tokens,
    prefix_hash: prefix_hash(out_prefix),
    zone,
  }
}
