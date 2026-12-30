///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct OffloadStore {
  blobs : Array[@model.OffloadedBlob]
}

///|
pub fn OffloadStore::new() -> OffloadStore {
  { blobs: [], }
}

///|
pub fn count_lines(text : String) -> Int32 {
  if text.is_empty() {
    return 0
  }
  let mut lines = 1
  for ch in text {
    if ch == '\n' {
      lines += 1
    }
  }
  lines
}

///|
fn take_chars(text : String, max_chars : Int32) -> String {
  if max_chars <= 0 {
    return ""
  }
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
fn find_error_anchor(text : String) -> String? {
  let keywords = ["ERROR", "Error", "FAILED", "FAIL", "Exception", "panic"]
  for line_view in text.split("\n") {
    let line = line_view.to_owned()
    for kw in keywords {
      if line.contains(kw) {
        return Some(take_chars(line, 120))
      }
    }
  }
  None
}

///|
/// Generates a compact deterministic preview keeping head text and first error anchor.
pub fn make_offload_preview(
  text : String,
  preview_chars~ : Int32 = 160,
) -> String {
  let head = take_chars(text, preview_chars)
  match find_error_anchor(text) {
    Some(err_line) =>
      if head.contains(err_line) {
        head
      } else {
        "\{head} | error_anchor: \{err_line}"
      }
    None => head
  }
}

///|
pub fn make_ref_id(turn_id : Int32, call_id : String) -> String {
  "obs_t\{turn_id}_\{call_id}"
}

///|
/// Stores a raw tool output under a deterministic ref_id (idempotent on duplicate ref_id).
pub fn OffloadStore::put(
  self : OffloadStore,
  turn_id : Int32,
  call_id : String,
  tool_name : String,
  original_content : String,
  preview_chars~ : Int32 = 160,
) -> (OffloadStore, @model.OffloadedBlob) {
  let ref_id = make_ref_id(turn_id, call_id)
  for existing in self.blobs {
    if existing.ref_id == ref_id {
      return (self, existing)
    }
  }
  let preview = make_offload_preview(original_content, preview_chars~)
  let blob : @model.OffloadedBlob = {
    ref_id,
    turn_id,
    call_id,
    tool_name,
    original_content,
    char_count: original_content.length(),
    preview,
  }
  let next = self.blobs.copy()
  next.push(blob)
  ({ blobs: next, }, blob)
}

///|
pub fn OffloadStore::get(
  self : OffloadStore,
  ref_id : String,
) -> @model.OffloadedBlob? {
  for b in self.blobs {
    if b.ref_id == ref_id {
      return Some(b)
    }
  }
  None
}

///|
/// Lossless character-indexed slice read for `read_offloaded`.
pub fn OffloadStore::read_exact_slice(
  self : OffloadStore,
  ref_id : String,
  offset~ : Int32 = 0,
  limit~ : Int32 = 2000,
) -> String? {
  match self.get(ref_id) {
    None => None
    Some(blob) => {
      let start = if offset < 0 { 0 } else { offset }
      let max_take = if limit < 0 { 0 } else { limit }
      let buf = StringBuilder()
      let mut idx = 0
      let mut taken = 0
      for ch in blob.original_content {
        if idx >= start {
          if taken >= max_take {
            break
          }
          buf.write_char(ch)
          taken += 1
        }
        idx += 1
      }
      Some(buf.to_string())
    }
  }
}
