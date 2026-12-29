///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct MatchRule {
  id : String
  description : String
  all_of : Array[String]
  any_of : Array[String]
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) enum ProbeKind {
  Recall
  Artifact
  Decision
  Continuation
  ConstraintCompliance
  ConflictAbstention
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct ProbeCase {
  id : String
  kind : ProbeKind
  prompt : String
  required_patterns : Array[String]
  forbidden_patterns : Array[String]
  expected_tool_call : String?
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct GroundTruth {
  goals : Array[MatchRule]
  active_constraints : Array[MatchRule]
  superseded_constraints : Array[MatchRule]
  procedural_rules : Array[MatchRule]
  open_hypotheses : Array[MatchRule]
  identifiers : Array[String]
  expected_artifacts : Array[ArtifactEntry]
  dead_end_turns : Array[Int32]
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct Trajectory {
  id : String
  title : String
  system_prompt : String
  initial_constraints : Array[Constraint]
  turns : Array[Turn]
  ground_truth : GroundTruth?
  probes : Array[ProbeCase]
}

///|
pub fn Trajectory::to_json_string(self : Trajectory) -> String {
  @json.to_json(self).stringify()
}

///|
pub fn Trajectory::from_json_string(raw : String) -> Trajectory raise {
  let parsed = @json.parse(raw)
  @json.from_json(parsed)
}
