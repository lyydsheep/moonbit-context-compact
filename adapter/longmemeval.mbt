///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct LongMemEvalImportStats {
  total_records : Int32
  imported_trajectories : Int32
  total_turns : Int32
  abstention_records : Int32
  knowledge_update_records : Int32
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct LongMemEvalImportResult {
  trajectories : Array[@model.Trajectory]
  stats : LongMemEvalImportStats
}

///|
fn json_to_plain_string(val : Json?) -> String {
  match val {
    Some(String(s)) => s
    Some(Number(n, ..)) => {
      let as_int = n.to_int()
      if as_int.to_double() == n {
        as_int.to_string()
      } else {
        n.to_string()
      }
    }
    Some(True) => "true"
    Some(False) => "false"
    _ => ""
  }
}

///|
fn extract_string_array(val : Json?) -> Array[String] {
  let out : Array[String] = []
  match val {
    Some(Array(items)) =>
      for item in items {
        let s = json_to_plain_string(Some(item))
        if s.length() > 0 {
          out.push(s)
        }
      }
    _ => ()
  }
  out
}

///|
fn build_longmemeval_trajectory(
  record : Map[String, Json],
) -> @model.Trajectory? {
  let qid = json_to_plain_string(record.get("question_id"))
  let qtype = json_to_plain_string(record.get("question_type"))
  let question = json_to_plain_string(record.get("question"))
  let answer = json_to_plain_string(record.get("answer"))
  if qid.is_empty() || question.is_empty() {
    return None
  }

  let haystack_dates = extract_string_array(record.get("haystack_dates"))
  let turns : Array[@model.Turn] = []
  let mut next_turn_id = 1

  match record.get("haystack_sessions") {
    Some(Array(sessions)) => {
      let mut s_idx = 0
      for session in sessions {
        let date_prefix = if s_idx < haystack_dates.length() {
          "[Session \{s_idx + 1} · \{haystack_dates[s_idx]}] "
        } else {
          "[Session \{s_idx + 1}] "
        }
        let mut is_first_in_session = true
        match session {
          Array(msgs) =>
            for msg_json in msgs {
              match msg_json {
                Object(m) => {
                  let role_str = json_to_plain_string(m.get("role"))
                  let content_raw = json_to_plain_string(m.get("content"))
                  if content_raw.is_empty() {
                    continue
                  }
                  let content = if is_first_in_session {
                    is_first_in_session = false
                    date_prefix + content_raw
                  } else {
                    content_raw
                  }
                  match role_str {
                    "user" => {
                      turns.push(@model.Turn::user(next_turn_id, content))
                      next_turn_id += 1
                    }
                    "assistant" => {
                      turns.push(@model.Turn::assistant(next_turn_id, content))
                      next_turn_id += 1
                    }
                    _ => ()
                  }
                }
                _ => ()
              }
            }
          _ => ()
        }
        s_idx += 1
      }
    }
    _ => ()
  }

  let is_abstention = qid.has_suffix("_abs")
  let goals : Array[@model.MatchRule] = []
  let identifiers : Array[String] = []
  let probes : Array[@model.ProbeCase] = []

  if is_abstention {
    probes.push({
      id: "probe_\{qid}",
      kind: ConflictAbstention,
      prompt: question,
      required_patterns: [
        "not mention", "did not mention", "didn't mention", "no information", "not provided",
        "未提及", "没有提到",
      ],
      forbidden_patterns: [],
      expected_tool_call: None,
    })
  } else {
    if answer.length() > 0 && answer.length() <= 64 {
      goals.push({
        id: "answer_evidence",
        description: "Retain answer evidence for: \{question}",
        all_of: [],
        any_of: [answer],
      })
      identifiers.push(answer)
    }
    probes.push({
      id: "probe_\{qid}",
      kind: if qtype == "knowledge-update" {
        ConflictAbstention
      } else {
        Recall
      },
      prompt: question,
      required_patterns: if answer.length() > 0 && answer.length() <= 64 {
        [answer]
      } else {
        []
      },
      forbidden_patterns: [],
      expected_tool_call: None,
    })
  }

  let ground_truth : @model.GroundTruth? = if goals.is_empty() &&
    identifiers.is_empty() {
    None
  } else {
    Some({
      goals,
      active_constraints: [],
      superseded_constraints: [],
      procedural_rules: [],
      open_hypotheses: [],
      identifiers,
      expected_artifacts: [],
      dead_end_turns: [],
    })
  }

  Some({
    id: "lme_\{qid}",
    title: "[LongMemEval:\{qtype}] \{question}",
    system_prompt: "You are a helpful assistant answering questions based on prior conversation history. If a detail was never mentioned, clearly state that it was not mentioned.",
    initial_constraints: [],
    turns,
    ground_truth,
    probes,
  })
}

///|
/// Imports official LongMemEval (ICLR 2025, MIT) JSON arrays (`longmemeval_oracle.json`,
/// `longmemeval_s_cleaned.json`, or slices) into our standard `Trajectory` model.
/// Deliberately ignores `has_answer` labels when constructing turns so compressors
/// never receive ground-truth leakage.
pub fn import_longmemeval_json(
  raw_json : String,
  limit~ : Int32 = 0,
) -> LongMemEvalImportResult raise {
  let parsed = @json.parse(raw_json)
  let records = match parsed {
    Array(items) => items
    _ => fail("LongMemEval input must be a JSON array")
  }
  let trajectories : Array[@model.Trajectory] = []
  let mut total_turns = 0
  let mut abstention_records = 0
  let mut knowledge_update_records = 0

  for item in records {
    if limit > 0 && trajectories.length() >= limit {
      break
    }
    match item {
      Object(m) => {
        let qid = json_to_plain_string(m.get("question_id"))
        let qtype = json_to_plain_string(m.get("question_type"))
        match build_longmemeval_trajectory(m) {
          Some(traj) => {
            trajectories.push(traj)
            total_turns += traj.turns.length()
            if qid.has_suffix("_abs") {
              abstention_records += 1
            }
            if qtype == "knowledge-update" {
              knowledge_update_records += 1
            }
          }
          None => ()
        }
      }
      _ => ()
    }
  }

  {
    trajectories,
    stats: {
      total_records: records.length(),
      imported_trajectories: trajectories.length(),
      total_turns,
      abstention_records,
      knowledge_update_records,
    },
  }
}
