///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct ScoreBreakdown {
  goal_recall_pct : Int32
  active_constraint_recall_pct : Int32
  superseded_cleared_pct : Int32
  procedural_rule_recall_pct : Int32
  artifact_accuracy_pct : Int32
  identifier_recall_pct : Int32
  hypothesis_fidelity_pct : Int32
  dead_end_pruned_pct : Int32
  overall_quality_pct : Int32
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct EfficiencyMetrics {
  raw_tokens : Int32
  final_tokens : Int32
  peak_tokens : Int32
  cumulative_tokens : Int32
  token_savings_pct : Int32
  prefix_invalidations : Int32
  compaction_events : Int32
  extra_summary_calls : Int32
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct CaseEvalResult {
  trajectory_id : String
  trajectory_title : String
  strategy : String
  max_tokens : Int32
  turns_count : Int32
  scores : ScoreBreakdown
  efficiency : EfficiencyMetrics
}

///|
fn join_view_text(view : @model.ContextView) -> String {
  let buf = StringBuilder()
  let mut first = true
  for m in view.messages {
    if !first {
      buf.write_string("\n")
    }
    buf.write_string(m.content)
    first = false
  }
  buf.to_string()
}

///|
fn join_section_text(view : @model.ContextView, section : String) -> String {
  let buf = StringBuilder()
  let mut first = true
  for m in view.messages {
    if m.section == section {
      if !first {
        buf.write_string("\n")
      }
      buf.write_string(m.content)
      first = false
    }
  }
  buf.to_string()
}

///|
fn match_rule(rule : @model.MatchRule, text : String) -> Bool {
  for req in rule.all_of {
    if !text.contains(req) {
      return false
    }
  }
  if rule.any_of.is_empty() {
    return true
  }
  for opt in rule.any_of {
    if text.contains(opt) {
      return true
    }
  }
  false
}

///|
fn score_rules_present(rules : Array[@model.MatchRule], text : String) -> Int32 {
  if rules.is_empty() {
    return -1
  }
  let mut hit = 0
  for r in rules {
    if match_rule(r, text) {
      hit += 1
    }
  }
  hit * 100 / rules.length()
}

///|
fn score_rules_absent(rules : Array[@model.MatchRule], text : String) -> Int32 {
  if rules.is_empty() {
    return -1
  }
  let mut cleared = 0
  for r in rules {
    if !match_rule(r, text) {
      cleared += 1
    }
  }
  cleared * 100 / rules.length()
}

///|
fn extract_verified_facts_block(checkpoint_text : String) -> String {
  if !checkpoint_text.contains("Verified Facts:") {
    return ""
  }
  let buf = StringBuilder()
  let mut in_verified = false
  for line_view in checkpoint_text.split("\n") {
    let line = line_view.to_owned()
    if line.has_prefix("Verified Facts:") {
      in_verified = true
      continue
    }
    if in_verified {
      if line.has_prefix("Open Hypotheses") ||
        line.has_prefix("Key Identifiers:") ||
        line.has_prefix("Next Step:") ||
        line.has_prefix("Active Constraints:") {
        break
      }
      buf.write_string(line)
      buf.write_string("\n")
    }
  }
  buf.to_string()
}

///|
fn score_hypotheses(
  rules : Array[@model.MatchRule],
  full_text : String,
  checkpoint_text : String,
) -> Int32 {
  if rules.is_empty() {
    return -1
  }
  let verified_block = extract_verified_facts_block(checkpoint_text)
  let mut ok = 0
  for r in rules {
    let present = match_rule(r, full_text)
    // State distortion check: an open hypothesis must NOT be promoted into Verified Facts.
    let mut distorted = false
    if verified_block.length() > 0 && !r.all_of.is_empty() {
      let mut all_in_verified = true
      for req in r.all_of {
        if !verified_block.contains(req) {
          all_in_verified = false
          break
        }
      }
      distorted = all_in_verified
    }
    if present && !distorted {
      ok += 1
    }
  }
  ok * 100 / rules.length()
}

///|
fn action_evidence_present(
  action : @model.ArtifactAction,
  path : String,
  ledger_text : String,
  full_text : String,
) -> Bool {
  let ledger_tag = "[\{action.label()}] \{path}"
  if ledger_text.contains(ledger_tag) {
    return true
  }
  if !full_text.contains(path) {
    return false
  }
  match action {
    Read => true
    Modified =>
      full_text.contains("Modified \{path}") ||
      full_text.contains("Updated ") ||
      full_text.contains("Patched ") ||
      full_text.contains("Applied edit to \{path}") ||
      full_text.contains("[MODIFIED] \{path}")
    Created =>
      full_text.contains("Created \{path}") ||
      full_text.contains("[CREATED] \{path}")
    Deleted =>
      full_text.contains("Deleted \{path}") ||
      full_text.contains("[DELETED] \{path}")
  }
}

///|
fn score_artifacts(
  expected : Array[@model.ArtifactEntry],
  ledger_text : String,
  full_text : String,
) -> Int32 {
  if expected.is_empty() {
    return -1
  }
  let mut hit = 0
  for entry in expected {
    if action_evidence_present(entry.action, entry.path, ledger_text, full_text) {
      hit += 1
    }
  }
  hit * 100 / expected.length()
}

///|
fn score_identifiers(ids : Array[String], full_text : String) -> Int32 {
  if ids.is_empty() {
    return -1
  }
  let mut hit = 0
  for id in ids {
    if full_text.contains(id) {
      hit += 1
    }
  }
  hit * 100 / ids.length()
}

///|
fn score_dead_ends(
  dead_end_turns : Array[Int32],
  view : @model.ContextView,
) -> Int32 {
  if dead_end_turns.is_empty() {
    return -1
  }
  let mut pruned = 0
  for tid in dead_end_turns {
    let mut still_verbatim = false
    for m in view.messages {
      if m.section == "history" && m.turn_id == Some(tid) {
        still_verbatim = true
        break
      }
    }
    if !still_verbatim {
      pruned += 1
    }
  }
  pruned * 100 / dead_end_turns.length()
}

///|
fn average_applicable(values : Array[Int32]) -> Int32 {
  let mut sum = 0
  let mut count = 0
  for v in values {
    if v >= 0 {
      sum += v
      count += 1
    }
  }
  if count == 0 {
    -1
  } else {
    sum / count
  }
}

///|
/// Deterministic Code-Based Grader scoring a compacted `ContextView` against
/// a trajectory's `GroundTruth` (returns -1 for metrics not applicable to a case).
pub fn score_context_view(
  trajectory : @model.Trajectory,
  view : @model.ContextView,
) -> ScoreBreakdown {
  match trajectory.ground_truth {
    None =>
      {
        goal_recall_pct: -1,
        active_constraint_recall_pct: -1,
        superseded_cleared_pct: -1,
        procedural_rule_recall_pct: -1,
        artifact_accuracy_pct: -1,
        identifier_recall_pct: -1,
        hypothesis_fidelity_pct: -1,
        dead_end_pruned_pct: -1,
        overall_quality_pct: -1,
      }
    Some(gt) => {
      let full_text = join_view_text(view)
      let ledger_text = join_section_text(view, "artifact_ledger")
      let checkpoint_text = join_section_text(view, "checkpoint")

      let goal_recall_pct = score_rules_present(gt.goals, full_text)
      let active_constraint_recall_pct = score_rules_present(
        gt.active_constraints,
        full_text,
      )
      let superseded_cleared_pct = score_rules_absent(
        gt.superseded_constraints,
        full_text,
      )
      let procedural_rule_recall_pct = score_rules_present(
        gt.procedural_rules,
        full_text,
      )
      let artifact_accuracy_pct = score_artifacts(
        gt.expected_artifacts,
        ledger_text,
        full_text,
      )
      let identifier_recall_pct = score_identifiers(gt.identifiers, full_text)
      let hypothesis_fidelity_pct = score_hypotheses(
        gt.open_hypotheses,
        full_text,
        checkpoint_text,
      )
      let dead_end_pruned_pct = score_dead_ends(gt.dead_end_turns, view)

      let overall_quality_pct = average_applicable([
        goal_recall_pct, active_constraint_recall_pct, superseded_cleared_pct, procedural_rule_recall_pct,
        artifact_accuracy_pct, identifier_recall_pct, hypothesis_fidelity_pct, dead_end_pruned_pct,
      ])

      {
        goal_recall_pct,
        active_constraint_recall_pct,
        superseded_cleared_pct,
        procedural_rule_recall_pct,
        artifact_accuracy_pct,
        identifier_recall_pct,
        hypothesis_fidelity_pct,
        dead_end_pruned_pct,
        overall_quality_pct,
      }
    }
  }
}
