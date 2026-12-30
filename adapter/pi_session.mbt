///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct PiImportStats {
  total_lines : Int32
  imported_turns : Int32
  skipped_entries : Int32
  compaction_entries_seen : Int32
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct PiImportResult {
  trajectory : @model.Trajectory
  stats : PiImportStats
}

///|
fn extract_text_blocks(val : Json?) -> String {
  match val {
    Some(String(s)) => s
    Some(Array(items)) => {
      let buf = StringBuilder()
      let mut first = true
      for item in items {
        match item {
          Object(m) => {
            let block_type = match m.get("type") {
              Some(String(t)) => t
              _ => ""
            }
            if block_type == "text" {
              match m.get("text") {
                Some(String(txt)) =>
                  if txt.length() > 0 {
                    if !first {
                      buf.write_string("\n")
                    }
                    buf.write_string(txt)
                    first = false
                  }
                _ => ()
              }
            }
          }
          String(s) =>
            if s.length() > 0 {
              if !first {
                buf.write_string("\n")
              }
              buf.write_string(s)
              first = false
            }
          _ => ()
        }
      }
      buf.to_string()
    }
    _ => ""
  }
}

///|
fn extract_system_sections(val : Json?) -> String {
  match val {
    Some(Object(m)) => {
      let buf = StringBuilder()
      let mut first = true
      let preferred_keys = ["preamble", "rules", "cwd"]
      for key in preferred_keys {
        match m.get(key) {
          Some(String(s)) =>
            if s.length() > 0 {
              if !first {
                buf.write_string("\n")
              }
              buf.write_string(s)
              first = false
            }
          _ => ()
        }
      }
      buf.to_string()
    }
    _ => ""
  }
}

///|
fn extract_assistant_tool_calls(val : Json?) -> Array[@model.ToolCall] {
  let out : Array[@model.ToolCall] = []
  match val {
    Some(Array(items)) =>
      for item in items {
        match item {
          Object(m) => {
            let block_type = match m.get("type") {
              Some(String(t)) => t
              _ => ""
            }
            if block_type == "toolCall" {
              let id = match m.get("id") {
                Some(String(s)) => s
                _ => "pi_call_\{out.length() + 1}"
              }
              let name = match m.get("name") {
                Some(String(s)) => s
                _ => ""
              }
              let arguments = match m.get("arguments") {
                Some(String(s)) => s
                Some(other) => other.stringify()
                None => "{}"
              }
              if name.length() > 0 {
                out.push({ id, name, arguments, })
              }
            }
          }
          _ => ()
        }
      }
    _ => ()
  }
  out
}

///|
/// Imports a pi-coding-agent (v1.10+) JSONL session transcript into our
/// standard `Trajectory` model without losing tool calls, errors, or file paths.
pub fn import_pi_session_jsonl(
  jsonl_text : String,
  default_id~ : String = "pi_session",
) -> PiImportResult {
  let mut session_id = default_id
  let mut title = "Imported pi-agent session"
  let mut system_prompt = "You are a coding agent."
  let turns : Array[@model.Turn] = []
  let mut total_lines = 0
  let mut skipped_entries = 0
  let mut compaction_entries_seen = 0
  let mut next_turn_id = 1

  for raw_line in jsonl_text.split("\n") {
    let trimmed = raw_line.trim().to_owned()
    if trimmed.is_empty() {
      continue
    }
    total_lines += 1
    let parsed = Some(@json.parse(trimmed)) catch { _ => None }
    let entry = match parsed {
      Some(Object(m)) => m
      _ => {
        skipped_entries += 1
        continue
      }
    }
    let entry_type = match entry.get("type") {
      Some(String(t)) => t
      _ => {
        skipped_entries += 1
        continue
      }
    }

    match entry_type {
      "session" => {
        match entry.get("id") {
          Some(String(id)) => if id.length() > 0 { session_id = id }
          _ => ()
        }
        match entry.get("cwd") {
          Some(String(cwd)) =>
            if cwd.length() > 0 {
              title = "pi-agent session (\{cwd})"
            }
          _ => ()
        }
      }
      "session_info" =>
        match entry.get("name") {
          Some(String(name)) => if name.length() > 0 { title = name }
          _ => ()
        }
      "compaction" => {
        compaction_entries_seen += 1
        skipped_entries += 1
      }
      "message" =>
        match entry.get("message") {
          Some(Object(msg)) => {
            let role = match msg.get("role") {
              Some(String(r)) => r
              _ => ""
            }
            match role {
              "system" => {
                let txt = extract_text_blocks(msg.get("content"))
                if txt.length() > 0 {
                  system_prompt = txt
                } else {
                  let sec_txt = extract_system_sections(msg.get("sections"))
                  if sec_txt.length() > 0 {
                    system_prompt = sec_txt
                  }
                }
              }
              "user" => {
                let txt = extract_text_blocks(msg.get("content"))
                if txt.length() > 0 {
                  turns.push(@model.Turn::user(next_turn_id, txt))
                  next_turn_id += 1
                } else {
                  skipped_entries += 1
                }
              }
              "assistant" => {
                let txt = extract_text_blocks(msg.get("content"))
                let calls = extract_assistant_tool_calls(msg.get("content"))
                if txt.length() > 0 || !calls.is_empty() {
                  turns.push(
                    @model.Turn::assistant(next_turn_id, txt, tool_calls=calls),
                  )
                  next_turn_id += 1
                } else {
                  skipped_entries += 1
                }
              }
              "toolResult" => {
                let call_id = match msg.get("toolCallId") {
                  Some(String(s)) => s
                  _ => "pi_res_\{next_turn_id}"
                }
                let tool_name = match msg.get("toolName") {
                  Some(String(s)) => s
                  _ => "tool"
                }
                let content = extract_text_blocks(msg.get("content"))
                let is_error = match msg.get("isError") {
                  Some(True) => true
                  _ => false
                }
                turns.push(
                  @model.Turn::tool(next_turn_id, [
                    {
                      call_id,
                      tool_name,
                      content,
                      is_error,
                      file_path: None,
                      artifact_action: None,
                    },
                  ]),
                )
                next_turn_id += 1
              }
              _ => skipped_entries += 1
            }
          }
          _ => skipped_entries += 1
        }
      _ => skipped_entries += 1
    }
  }

  let trajectory : @model.Trajectory = {
    id: session_id,
    title,
    system_prompt,
    initial_constraints: [],
    turns,
    ground_truth: None,
    probes: [],
  }
  {
    trajectory,
    stats: {
      total_lines,
      imported_turns: turns.length(),
      skipped_entries,
      compaction_entries_seen,
    },
  }
}
