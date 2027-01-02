///|
fn infer_action_from_tool_call(
  tool_name : String,
  arguments : String,
) -> @model.ArtifactAction? {
  if tool_name == "str_replace_editor" || tool_name == "editor" {
    let parsed = Some(@json.parse(arguments)) catch { _ => None }
    match parsed {
      Some(Object(map)) =>
        match map.get("command") {
          Some(String("view")) => return Some(Read)
          Some(String("create")) => return Some(Created)
          Some(String("str_replace"))
          | Some(String("insert"))
          | Some(String("undo_edit")) => return Some(Modified)
          _ => ()
        }
      _ => ()
    }
  }
  infer_action_from_tool_name(tool_name)
}

///|
fn infer_action_from_tool_name(name : String) -> @model.ArtifactAction? {
  match name {
    "read_file" | "view_file" | "open_file" | "cat" | "read" | "inspect_file" =>
      Some(Read)
    "edit_file"
    | "patch_file"
    | "replace_in_file"
    | "apply_patch"
    | "edit"
    | "multi_replace_file_content" => Some(Modified)
    "write_file" | "create_file" | "write_to_file" | "write" => Some(Created)
    "delete_file" | "remove_file" | "rm" | "unlink" => Some(Deleted)
    _ => None
  }
}

///|
fn extract_path_from_json_args(arguments : String) -> String? {
  let parsed = Some(@json.parse(arguments)) catch { _ => None }
  match parsed {
    Some(Object(map)) => {
      let keys = [
        "path", "file_path", "target_file", "Path", "TargetFile", "AbsolutePath",
      ]
      for k in keys {
        match map.get(k) {
          Some(String(p)) => if p.length() > 0 { return Some(p) }
          _ => ()
        }
      }
      None
    }
    _ => None
  }
}

///|
/// Deterministically derives an ArtifactLedger from raw turn tool calls/results.
/// Failed write/modify/delete calls are ignored so the ledger never hallucinates changes.
pub fn extract_artifact_ledger(
  turns : Array[@model.Turn],
) -> @model.ArtifactLedger {
  let call_map : Map[String, @model.ToolCall] = Map([])
  for turn in turns {
    for call in turn.tool_calls {
      call_map[call.id] = call
    }
  }
  let mut ledger = @model.ArtifactLedger::new()
  for turn in turns {
    for res in turn.tool_results {
      let action_opt = match res.artifact_action {
        Some(a) => Some(a)
        None =>
          match call_map.get(res.call_id) {
            Some(call) => infer_action_from_tool_call(call.name, call.arguments)
            None => infer_action_from_tool_name(res.tool_name)
          }
      }
      let path_opt = match res.file_path {
        Some(p) => if p.length() > 0 { Some(p) } else { None }
        None =>
          match call_map.get(res.call_id) {
            Some(call) => extract_path_from_json_args(call.arguments)
            None => None
          }
      }
      match (path_opt, action_opt) {
        (Some(path), Some(action)) => {
          // Do not record mutating actions that failed at runtime.
          let is_mutating = match action {
            Read => false
            Modified | Created | Deleted => true
          }
          if res.is_error && is_mutating {
            continue
          }
          let summary = if res.is_error { "read error" } else { res.tool_name }
          ledger = ledger.record(path, action, turn.id, summary~)
        }
        _ => ()
      }
    }
  }
  ledger
}
