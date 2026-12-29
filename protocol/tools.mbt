///|
pub let tool_fold_branch : String = "fold_branch"

///|
pub let tool_compress_checkpoint : String = "compress_checkpoint"

///|
pub let tool_read_offloaded : String = "read_offloaded"

///|
/// Returns true if a tool name belongs to the context compaction protocol.
pub fn is_compact_tool(name : String) -> Bool {
  name == tool_fold_branch ||
  name == tool_compress_checkpoint ||
  name == tool_read_offloaded
}

///|
#derive(Eq, Debug, ToJson)
pub(all) struct ToolDefinition {
  name : String
  description : String
  parameters : Json
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) enum CompactToolRequest {
  FoldBranchReq(
    from_turn~ : Int32,
    to_turn~ : Int32,
    conclusion~ : String,
    keep_refs~ : Array[String],
  )
  CompressCheckpointReq(
    goal~ : String,
    verified_facts~ : Array[String],
    open_hypotheses~ : Array[String],
    next_step~ : String,
  )
  ReadOffloadedReq(ref_id~ : String, offset~ : Int32, limit~ : Int32)
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct ToolExecutionOutcome {
  ok : Bool
  status : String
  message : String
  tokens_saved : Int32
  content : String?
}

///|
fn json_obj(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for pair in entries {
    let (k, v) = pair
    map[k] = v
  }
  Json::object(map)
}

///|
fn json_str_arr(items : Array[String]) -> Json {
  let arr : Array[Json] = []
  for item in items {
    arr.push(Json::string(item))
  }
  Json::array(arr)
}

///|
/// Exports standard JSON Schema definitions for the 3 model-callable tools.
pub fn compact_tool_definitions() -> Array[ToolDefinition] {
  let fold_params = json_obj([
    ("type", Json::string("object")),
    (
      "properties",
      json_obj([
        (
          "from_turn",
          json_obj([
            ("type", Json::string("integer")),
            ("description", Json::string("Inclusive start turn id to fold.")),
          ]),
        ),
        (
          "to_turn",
          json_obj([
            ("type", Json::string("integer")),
            ("description", Json::string("Inclusive end turn id to fold.")),
          ]),
        ),
        (
          "conclusion",
          json_obj([
            ("type", Json::string("string")),
            (
              "description",
              Json::string(
                "Concise verified conclusion replacing the folded exploration branch.",
              ),
            ),
          ]),
        ),
        (
          "keep_refs",
          json_obj([
            ("type", Json::string("array")),
            ("items", json_obj([("type", Json::string("string"))])),
            (
              "description",
              Json::string(
                "Optional offloaded ref_ids worth keeping linked on the folded block.",
              ),
            ),
          ]),
        ),
      ]),
    ),
    ("required", json_str_arr(["from_turn", "to_turn", "conclusion"])),
  ])

  let checkpoint_params = json_obj([
    ("type", Json::string("object")),
    (
      "properties",
      json_obj([
        (
          "goal",
          json_obj([
            ("type", Json::string("string")),
            ("description", Json::string("Current overarching task goal.")),
          ]),
        ),
        (
          "verified_facts",
          json_obj([
            ("type", Json::string("array")),
            ("items", json_obj([("type", Json::string("string"))])),
            (
              "description",
              Json::string(
                "Confirmed findings and completed steps only (no unverified guesses).",
              ),
            ),
          ]),
        ),
        (
          "open_hypotheses",
          json_obj([
            ("type", Json::string("array")),
            ("items", json_obj([("type", Json::string("string"))])),
            (
              "description",
              Json::string(
                "Unverified hypotheses or unresolved errors still under investigation.",
              ),
            ),
          ]),
        ),
        (
          "next_step",
          json_obj([
            ("type", Json::string("string")),
            ("description", Json::string("Immediate next concrete action.")),
          ]),
        ),
      ]),
    ),
    ("required", json_str_arr(["goal", "verified_facts", "next_step"])),
  ])

  let read_params = json_obj([
    ("type", Json::string("object")),
    (
      "properties",
      json_obj([
        (
          "ref_id",
          json_obj([
            ("type", Json::string("string")),
            (
              "description",
              Json::string(
                "Offloaded reference id shown in placeholder, e.g. obs_t3_c1.",
              ),
            ),
          ]),
        ),
        (
          "offset",
          json_obj([
            ("type", Json::string("integer")),
            (
              "description",
              Json::string("Optional character offset (defaults to 0)."),
            ),
          ]),
        ),
        (
          "limit",
          json_obj([
            ("type", Json::string("integer")),
            (
              "description",
              Json::string(
                "Optional max characters to read (defaults to 2000).",
              ),
            ),
          ]),
        ),
      ]),
    ),
    ("required", json_str_arr(["ref_id"])),
  ])

  [
    {
      name: tool_fold_branch,
      description: "Fold a completed or dead-end exploration branch (turn range) into a concise conclusion while preserving pinned constraints and artifact ledger.",
      parameters: fold_params,
    },
    {
      name: tool_compress_checkpoint,
      description: "Create a structured milestone checkpoint separating verified facts from open hypotheses, archiving older history while keeping recent turns verbatim.",
      parameters: checkpoint_params,
    },
    {
      name: tool_read_offloaded,
      description: "Read a lossless slice of an offloaded large tool output by ref_id.",
      parameters: read_params,
    },
  ]
}

///|
/// Exports OpenAI-compatible function tool schema array.
pub fn compact_tool_schemas_json() -> Json {
  let arr : Array[Json] = []
  for def in compact_tool_definitions() {
    arr.push(
      json_obj([
        ("type", Json::string("function")),
        (
          "function",
          json_obj([
            ("name", Json::string(def.name)),
            ("description", Json::string(def.description)),
            ("parameters", def.parameters),
          ]),
        ),
      ]),
    )
  }
  Json::array(arr)
}

///|
fn get_required_int(
  map : Map[String, Json],
  key : String,
) -> Result[Int32, String] {
  match map.get(key) {
    Some(Number(n, ..)) => Ok(n.to_int())
    Some(_) => Err("Field '\{key}' must be an integer")
    None => Err("Missing required integer field '\{key}'")
  }
}

///|
fn get_optional_int(
  map : Map[String, Json],
  key : String,
  default_val : Int32,
) -> Result[Int32, String] {
  match map.get(key) {
    None | Some(Null) => Ok(default_val)
    Some(Number(n, ..)) => Ok(n.to_int())
    Some(_) => Err("Field '\{key}' must be an integer")
  }
}

///|
fn get_required_string(
  map : Map[String, Json],
  key : String,
) -> Result[String, String] {
  match map.get(key) {
    Some(String(s)) =>
      if s.is_empty() {
        Err("Field '\{key}' must be non-empty")
      } else {
        Ok(s)
      }
    Some(_) => Err("Field '\{key}' must be a string")
    None => Err("Missing required string field '\{key}'")
  }
}

///|
fn get_string_array(
  map : Map[String, Json],
  key : String,
  required : Bool,
) -> Result[Array[String], String] {
  match map.get(key) {
    None | Some(Null) =>
      if required {
        Err("Missing required string array field '\{key}'")
      } else {
        Ok([])
      }
    Some(Array(items)) => {
      let out : Array[String] = []
      for item in items {
        match item {
          String(s) => out.push(s)
          _ => return Err("Field '\{key}' must contain only strings")
        }
      }
      Ok(out)
    }
    Some(_) => Err("Field '\{key}' must be an array of strings")
  }
}

///|
/// Defensively parses a model ToolCall into a typed CompactToolRequest.
pub fn parse_compact_tool_call(
  call : @model.ToolCall,
) -> Result[CompactToolRequest, String] {
  if !is_compact_tool(call.name) {
    return Err("Unknown compact tool '\{call.name}'")
  }
  let parsed = Some(@json.parse(call.arguments)) catch { _ => None }
  let map = match parsed {
    Some(Object(m)) => m
    _ => return Err("Tool arguments must be a valid JSON object")
  }
  if call.name == tool_fold_branch {
    let from_turn = match get_required_int(map, "from_turn") {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let to_turn = match get_required_int(map, "to_turn") {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let conclusion = match get_required_string(map, "conclusion") {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let keep_refs = match get_string_array(map, "keep_refs", false) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    Ok(FoldBranchReq(from_turn~, to_turn~, conclusion~, keep_refs~))
  } else if call.name == tool_compress_checkpoint {
    let goal = match get_required_string(map, "goal") {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let verified_facts = match get_string_array(map, "verified_facts", true) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let open_hypotheses = match
      get_string_array(map, "open_hypotheses", false) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let next_step = match get_required_string(map, "next_step") {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    Ok(
      CompressCheckpointReq(
        goal~,
        verified_facts~,
        open_hypotheses~,
        next_step~,
      ),
    )
  } else {
    let ref_id = match get_required_string(map, "ref_id") {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let offset = match get_optional_int(map, "offset", 0) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let limit = match get_optional_int(map, "limit", 2000) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    Ok(ReadOffloadedReq(ref_id~, offset~, limit~))
  }
}
