///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) enum ArtifactAction {
  Read
  Modified
  Created
  Deleted
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct ArtifactEntry {
  path : String
  action : ArtifactAction
  last_turn : Int32
  summary : String
  touch_count : Int32
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct ArtifactLedger {
  entries : Array[ArtifactEntry]
}

///|
pub fn ArtifactLedger::new() -> ArtifactLedger {
  { entries: [], }
}

///|
fn merge_action(prev : ArtifactAction, next : ArtifactAction) -> ArtifactAction {
  match (prev, next) {
    (_, Deleted) => Deleted
    (Deleted, Created) => Created
    (Created, Modified) => Created
    (Created, Read) => Created
    (Modified, Read) => Modified
    (_, other) => other
  }
}

///|
/// Deterministic update preserving first-seen path ordering.
pub fn ArtifactLedger::record(
  self : ArtifactLedger,
  path : String,
  action : ArtifactAction,
  turn_id : Int32,
  summary~ : String = "",
) -> ArtifactLedger {
  let updated : Array[ArtifactEntry] = []
  let mut found = false
  for entry in self.entries {
    if entry.path == path {
      found = true
      let next_summary = if summary.length() > 0 {
        summary
      } else {
        entry.summary
      }
      updated.push({
        path,
        action: merge_action(entry.action, action),
        last_turn: turn_id,
        summary: next_summary,
        touch_count: entry.touch_count + 1,
      })
    } else {
      updated.push(entry)
    }
  }
  if !found {
    updated.push({ path, action, last_turn: turn_id, summary, touch_count: 1, })
  }
  { entries: updated, }
}

///|
pub fn ArtifactLedger::find(
  self : ArtifactLedger,
  path : String,
) -> ArtifactEntry? {
  for entry in self.entries {
    if entry.path == path {
      return Some(entry)
    }
  }
  None
}

///|
pub fn ArtifactAction::label(self : ArtifactAction) -> String {
  match self {
    Read => "READ"
    Modified => "MODIFIED"
    Created => "CREATED"
    Deleted => "DELETED"
  }
}

///|
pub fn ArtifactLedger::render(self : ArtifactLedger) -> String {
  if self.entries.is_empty() {
    return ""
  }
  let buf = StringBuilder()
  buf.write_string("[Artifact Ledger]\n")
  for entry in self.entries {
    buf.write_string("- [")
    buf.write_string(entry.action.label())
    buf.write_string("] ")
    buf.write_string(entry.path)
    buf.write_string(" (last: t")
    buf.write_string(entry.last_turn.to_string())
    buf.write_string(", touches: ")
    buf.write_string(entry.touch_count.to_string())
    buf.write_string(")")
    if entry.summary.length() > 0 {
      buf.write_string(" — ")
      buf.write_string(entry.summary)
    }
    buf.write_string("\n")
  }
  buf.to_string()
}
