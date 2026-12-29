///|
/// Pluggable token estimator interface.
/// Callers can substitute an exact model tokenizer while keeping core logic pure.
pub(open) trait TokenEstimator {
  fn estimate_text(Self, String) -> Int32
}

///|
/// Deterministic heuristic estimator calibrated for mixed English, CJK, and source code.
/// shortcut: heuristic weights (ASCII ~4 chars/tok, code punctuation ~2 chars/tok,
/// non-ASCII/CJK ~1.33 chars/tok); replace via `TokenEstimator` when exact BPE counts are required.
#derive(Eq, Debug)
pub(all) struct HeuristicEstimator {
  message_overhead : Int32
}

///|
pub fn HeuristicEstimator::default() -> HeuristicEstimator {
  { message_overhead: 4, }
}

///|
fn is_code_punct(c : Char) -> Bool {
  match c {
    '{'
    | '}'
    | '['
    | ']'
    | '('
    | ')'
    | '<'
    | '>'
    | '/'
    | '\\'
    | ':'
    | ';'
    | '='
    | '.'
    | ','
    | '"'
    | '\''
    | '`'
    | '|'
    | '&'
    | '!'
    | '?'
    | '*'
    | '+'
    | '-'
    | '_' => true
    _ => false
  }
}

///|
/// Accumulates weighted quarter-tokens so integer arithmetic stays deterministic.
pub fn HeuristicEstimator::estimate_text(
  _self : HeuristicEstimator,
  text : String,
) -> Int32 {
  if text.is_empty() {
    return 0
  }
  let mut units = 0
  for ch in text {
    let code = ch.to_int()
    if code > 127 {
      // CJK and multibyte Unicode tokens typically cost ~0.75 tokens per char.
      units += 3
    } else if is_code_punct(ch) {
      // Code delimiters and operators split more finely in BPE vocabularies.
      units += 2
    } else {
      units += 1
    }
  }
  let est = (units + 3) / 4
  if est < 1 {
    1
  } else {
    est
  }
}

///|
pub impl TokenEstimator for HeuristicEstimator with fn estimate_text(
  self,
  text : String,
) -> Int32 {
  self.estimate_text(text)
}

///|
pub fn[E : TokenEstimator] estimate_turn(
  estimator : E,
  turn : @model.Turn,
  overhead~ : Int32 = 4,
) -> Int32 {
  let mut total = overhead + estimator.estimate_text(turn.content)
  for call in turn.tool_calls {
    total += 4 +
      estimator.estimate_text(call.name) +
      estimator.estimate_text(call.arguments)
  }
  for res in turn.tool_results {
    total += 4 +
      estimator.estimate_text(res.tool_name) +
      estimator.estimate_text(res.content)
  }
  total
}

///|
pub fn[E : TokenEstimator] estimate_view_message(
  estimator : E,
  msg : @model.ViewMessage,
  overhead~ : Int32 = 4,
) -> Int32 {
  overhead + estimator.estimate_text(msg.content)
}

///|
pub fn[E : TokenEstimator] estimate_view_messages(
  estimator : E,
  messages : Array[@model.ViewMessage],
  overhead~ : Int32 = 4,
) -> Int32 {
  let mut total = 0
  for msg in messages {
    total += estimate_view_message(estimator, msg, overhead~)
  }
  total
}
