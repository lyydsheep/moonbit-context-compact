///|
/// Pluggable summarizer interface used by L3 fallback compaction.
/// Core package provides a deterministic offline rule-based implementation;
/// outer adapters can plug in an OpenAI-compatible LLM summarizer.
pub(open) trait Summarizer {
  fn summarize(
    Self,
    Array[@model.Turn],
    Array[@model.Constraint],
    @model.StructuredSummary?,
  ) -> @model.StructuredSummary
}

///|
/// Deterministic offline summarizer that strictly separates verified facts from
/// open hypotheses and extracts technical identifiers without external IO.
#derive(Eq, Debug)
pub(all) struct RuleBasedSummarizer {
  max_facts : Int32
  max_hypotheses : Int32
  max_identifiers : Int32
}

///|
pub fn RuleBasedSummarizer::default() -> RuleBasedSummarizer {
  { max_facts: 8, max_hypotheses: 6, max_identifiers: 16, }
}

///|
fn push_unique_bounded(
  dst : Array[String],
  item : String,
  limit : Int32,
) -> Unit {
  if item.is_empty() || dst.length() >= limit {
    return
  }
  for existing in dst {
    if existing == item {
      return
    }
  }
  dst.push(item)
}

///|
fn is_ident_char(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') ||
  (ch >= 'A' && ch <= 'Z') ||
  (ch >= '0' && ch <= '9') ||
  ch == '_' ||
  ch == '/' ||
  ch == '.' ||
  ch == '-' ||
  ch == ':'
}

///|
fn trim_ident_edges(token : String) -> String {
  let chars : Array[Char] = []
  for ch in token {
    chars.push(ch)
  }
  let mut start = 0
  let mut end = chars.length()
  while start < end &&
        (
          chars[start] == '.' ||
          chars[start] == ':' ||
          chars[start] == '-' ||
          chars[start] == '/'
        ) {
    start += 1
  }
  while end > start &&
        (
          chars[end - 1] == '.' ||
          chars[end - 1] == ':' ||
          chars[end - 1] == '-' ||
          chars[end - 1] == '/'
        ) {
    end -= 1
  }
  let buf = StringBuilder()
  let mut i = start
  while i < end {
    buf.write_char(chars[i])
    i += 1
  }
  buf.to_string()
}

///|
fn looks_like_identifier(tok : String) -> Bool {
  if tok.length() < 3 {
    return false
  }
  // File paths, snake_case symbols, dotted filenames, or error codes like ERR_401 / E001.
  let has_slash = tok.contains("/")
  let has_underscore = tok.contains("_")
  let has_ext = tok.has_suffix(".mbt") ||
    tok.has_suffix(".go") ||
    tok.has_suffix(".ts") ||
    tok.has_suffix(".js") ||
    tok.has_suffix(".py") ||
    tok.has_suffix(".rs") ||
    tok.has_suffix(".json") ||
    tok.has_suffix(".md") ||
    tok.has_suffix(".sql")
  let has_err_code = tok.has_prefix("ERR_") ||
    tok.has_prefix("HTTP_") ||
    tok.has_prefix("E4") ||
    tok.has_prefix("E5")
  has_slash || has_underscore || has_ext || has_err_code
}

///|
/// Deterministically extracts file paths, snake_case symbols, and error codes.
pub fn extract_identifiers(text : String, limit~ : Int32 = 16) -> Array[String] {
  let out : Array[String] = []
  let cur = StringBuilder()
  let flush = fn() {
    let raw = cur.to_string()
    cur.reset()
    if raw.length() >= 3 {
      let cleaned = trim_ident_edges(raw)
      if looks_like_identifier(cleaned) {
        push_unique_bounded(out, cleaned, limit)
      }
    }
  }
  for ch in text {
    if is_ident_char(ch) {
      cur.write_char(ch)
    } else {
      flush()
    }
  }
  flush()
  out
}

///|
fn is_hypothesis_text(text : String) -> Bool {
  let markers = [
    "suspect", "hypothesis", "maybe", "might", "unverified", "todo", "not sure",
    "could be", "guessing", "猜测", "怀疑", "可能", "待验证", "尚未确认",
    "不确定",
  ]
  for m in markers {
    if text.contains(m) {
      return true
    }
  }
  false
}

///|
fn is_verified_text(text : String) -> Bool {
  let markers = [
    "confirmed", "verified", "excluded", "ruled out", "fixed", "passed", "updated",
    "modified", "已确认", "已排除", "已修复", "通过", "已修改",
  ]
  for m in markers {
    if text.contains(m) {
      return true
    }
  }
  false
}

///|
fn compact_snippet(text : String, max_chars : Int32) -> String {
  let buf = StringBuilder()
  let mut count = 0
  for ch in text {
    if count >= max_chars {
      break
    }
    if ch == '\n' || ch == '\r' {
      buf.write_char(' ')
    } else {
      buf.write_char(ch)
    }
    count += 1
  }
  buf.to_string()
}

///|
fn first_sentence_snippet(text : String, max_chars : Int32) -> String {
  let clean = compact_snippet(text, max_chars)
  let buf = StringBuilder()
  let mut prev_dot = false
  for ch in clean {
    if prev_dot && ch == ' ' {
      break
    }
    buf.write_char(ch)
    if ch == '。' {
      break
    }
    prev_dot = ch == '.'
  }
  buf.to_string().trim().to_owned()
}

///|
pub fn RuleBasedSummarizer::summarize(
  self : RuleBasedSummarizer,
  turns : Array[@model.Turn],
  active_constraints : Array[@model.Constraint],
  previous : @model.StructuredSummary?,
) -> @model.StructuredSummary {
  let mut goal = match previous {
    Some(prev) => prev.goal
    None => ""
  }
  let verified_facts : Array[String] = []
  let open_hypotheses : Array[String] = []
  let key_identifiers : Array[String] = []
  let mut next_step = match previous {
    Some(prev) => prev.next_step
    None => ""
  }

  match previous {
    Some(prev) => {
      for f in prev.verified_facts {
        push_unique_bounded(verified_facts, f, self.max_facts)
      }
      for h in prev.open_hypotheses {
        push_unique_bounded(open_hypotheses, h, self.max_hypotheses)
      }
      for id in prev.key_identifiers {
        push_unique_bounded(key_identifiers, id, self.max_identifiers)
      }
    }
    None => ()
  }

  let active_constraint_texts : Array[String] = []
  for c in active_constraints {
    if c.is_active() {
      active_constraint_texts.push(c.text)
      for id in extract_identifiers(c.text, limit=self.max_identifiers) {
        push_unique_bounded(key_identifiers, id, self.max_identifiers)
      }
    }
  }

  for turn in turns {
    if goal.is_empty() && turn.role is User && turn.content.length() > 0 {
      goal = first_sentence_snippet(turn.content, 160)
    }
    if turn.content.length() > 0 {
      for id in extract_identifiers(turn.content, limit=self.max_identifiers) {
        push_unique_bounded(key_identifiers, id, self.max_identifiers)
      }
      // Strictly keep unverified hypotheses out of verified_facts (CompAct-Bench).
      if is_hypothesis_text(turn.content) {
        push_unique_bounded(
          open_hypotheses,
          "[t\{turn.id}] \{compact_snippet(turn.content, 140)}",
          self.max_hypotheses,
        )
      } else if turn.role is Assistant && is_verified_text(turn.content) {
        push_unique_bounded(
          verified_facts,
          "[t\{turn.id}] \{compact_snippet(turn.content, 140)}",
          self.max_facts,
        )
      }
      if turn.role is Assistant {
        next_step = compact_snippet(turn.content, 120)
      }
    }
    for call in turn.tool_calls {
      for id in extract_identifiers(call.arguments, limit=self.max_identifiers) {
        push_unique_bounded(key_identifiers, id, self.max_identifiers)
      }
    }
    for res in turn.tool_results {
      match res.file_path {
        Some(p) =>
          if p.length() > 0 {
            push_unique_bounded(key_identifiers, p, self.max_identifiers)
          }
        None => ()
      }
      for id in extract_identifiers(res.content, limit=self.max_identifiers) {
        push_unique_bounded(key_identifiers, id, self.max_identifiers)
      }
      if res.is_error {
        push_unique_bounded(
          open_hypotheses,
          "[t\{turn.id} unresolved error · \{res.tool_name}] \{make_offload_preview(res.content, preview_chars=100)}",
          self.max_hypotheses,
        )
      } else if res.artifact_action is Some(Modified) ||
        res.artifact_action is Some(Created) ||
        res.artifact_action is Some(Deleted) {
        let target = match res.file_path {
          Some(p) => p
          None => res.tool_name
        }
        push_unique_bounded(
          verified_facts,
          "[t\{turn.id}] \{res.tool_name} succeeded on \{target}",
          self.max_facts,
        )
      }
    }
  }

  {
    goal,
    active_constraints: active_constraint_texts,
    verified_facts,
    open_hypotheses,
    key_identifiers,
    next_step,
  }
}

///|
pub impl Summarizer for RuleBasedSummarizer with fn summarize(
  self,
  turns : Array[@model.Turn],
  active_constraints : Array[@model.Constraint],
  previous : @model.StructuredSummary?,
) -> @model.StructuredSummary {
  self.summarize(turns, active_constraints, previous)
}

///|
/// Renders a StructuredSummary with explicit separation between verified facts
/// and open hypotheses so downstream models never treat guesses as conclusions.
pub fn render_structured_summary(s : @model.StructuredSummary) -> String {
  let buf = StringBuilder()
  buf.write_string("[Structured Checkpoint Summary]\n")
  if s.goal.length() > 0 {
    buf.write_string("Goal: \{s.goal}\n")
  }
  if !s.verified_facts.is_empty() {
    buf.write_string("Verified Facts:\n")
    for f in s.verified_facts {
      buf.write_string("- \{f}\n")
    }
  }
  if !s.open_hypotheses.is_empty() {
    buf.write_string(
      "Open Hypotheses / Unresolved Issues (DO NOT treat as verified):\n",
    )
    for h in s.open_hypotheses {
      buf.write_string("- \{h}\n")
    }
  }
  if !s.key_identifiers.is_empty() {
    buf.write_string("Key Identifiers: ")
    let mut first = true
    for id in s.key_identifiers {
      if !first {
        buf.write_string(", ")
      }
      buf.write_string(id)
      first = false
    }
    buf.write_string("\n")
  }
  if s.next_step.length() > 0 {
    buf.write_string("Next Step: \{s.next_step}\n")
  }
  buf.to_string()
}
