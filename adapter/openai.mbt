///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct OpenAIConfig {
  base_url : String
  api_key : String
  model : String
  temperature : Double
  max_tokens : Int32
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct ChatUsage {
  prompt_tokens : Int32
  completion_tokens : Int32
  total_tokens : Int32
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct ChatCompletionResult {
  content : String
  tool_calls : Array[@model.ToolCall]
  usage : ChatUsage?
}

///|
fn strip_trailing_slash(url : String) -> String {
  if url.has_suffix("/") && url.length() > 1 {
    let chars : Array[Char] = []
    for ch in url {
      chars.push(ch)
    }
    let buf = StringBuilder()
    let mut i = 0
    while i < chars.length() - 1 {
      buf.write_char(chars[i])
      i += 1
    }
    buf.to_string()
  } else {
    url
  }
}

///|
pub fn OpenAIConfig::new(
  api_key : String,
  base_url~ : String = "https://api.openai.com/v1",
  model~ : String = "gpt-4o-mini",
  temperature~ : Double = 0.0,
  max_tokens~ : Int32 = 1024,
) -> OpenAIConfig {
  {
    base_url: strip_trailing_slash(base_url),
    api_key,
    model,
    temperature,
    max_tokens,
  }
}

///|
/// Reads OpenAI-compatible endpoint credentials from environment variables:
/// OPENAI_API_KEY (required), OPENAI_BASE_URL (optional), OPENAI_MODEL (optional).
pub fn OpenAIConfig::from_env() -> Result[OpenAIConfig, String] {
  let api_key = match @env.get_env_var("OPENAI_API_KEY") {
    Some(k) =>
      if k.trim().is_empty() {
        return Err("Environment variable OPENAI_API_KEY is empty")
      } else {
        k.trim().to_owned()
      }
    None =>
      return Err(
        "Missing OPENAI_API_KEY environment variable (optional: OPENAI_BASE_URL, OPENAI_MODEL)",
      )
  }
  let base_url = match @env.get_env_var("OPENAI_BASE_URL") {
    Some(u) =>
      if u.trim().is_empty() {
        "https://api.openai.com/v1"
      } else {
        u.trim().to_owned()
      }
    None => "https://api.openai.com/v1"
  }
  let model = match @env.get_env_var("OPENAI_MODEL") {
    Some(m) =>
      if m.trim().is_empty() {
        "gpt-4o-mini"
      } else {
        m.trim().to_owned()
      }
    None => "gpt-4o-mini"
  }
  Ok(OpenAIConfig::new(api_key, base_url~, model~))
}

///|
fn j_obj(entries : Array[(String, Json)]) -> Json {
  let m : Map[String, Json] = Map([])
  for pair in entries {
    let (k, v) = pair
    m[k] = v
  }
  Json::object(m)
}

///|
fn view_role_to_openai(role : @model.Role) -> String {
  match role {
    System => "system"
    User => "user"
    Assistant => "assistant"
    // Compacted tool observations are serialized as structured user-context turns
    // so OpenAI-compatible endpoints never reject missing historical tool_call_ids.
    Tool => "user"
  }
}

///|
/// Pure builder for an OpenAI `/chat/completions` JSON request payload.
pub fn build_chat_request_json(
  config : OpenAIConfig,
  messages : Array[@model.ViewMessage],
  tools~ : Json? = None,
  json_mode~ : Bool = false,
) -> Json {
  let msg_arr : Array[Json] = []
  for msg in messages {
    msg_arr.push(
      j_obj([
        ("role", Json::string(view_role_to_openai(msg.role))),
        ("content", Json::string(msg.content)),
      ]),
    )
  }
  let fields : Array[(String, Json)] = [
    ("model", Json::string(config.model)),
    ("temperature", Json::number(config.temperature)),
    ("max_tokens", Json::number(config.max_tokens.to_double())),
    ("messages", Json::array(msg_arr)),
  ]
  match tools {
    Some(t) => fields.push(("tools", t))
    None => ()
  }
  if json_mode {
    fields.push(
      ("response_format", j_obj([("type", Json::string("json_object"))])),
    )
  }
  j_obj(fields)
}

///|
fn get_opt_int(m : Map[String, Json], key : String) -> Int32 {
  match m.get(key) {
    Some(Number(n, ..)) => n.to_int()
    _ => 0
  }
}

///|
/// Pure parser for an OpenAI `/chat/completions` JSON response body.
pub fn parse_chat_response_json(
  raw : Json,
) -> Result[ChatCompletionResult, String] {
  let root = match raw {
    Object(m) => m
    _ => return Err("Response body must be a JSON object")
  }
  match root.get("error") {
    Some(Object(err_obj)) => {
      let msg = match err_obj.get("message") {
        Some(String(s)) => s
        _ => "API returned an error object"
      }
      return Err(msg)
    }
    _ => ()
  }
  let choices = match root.get("choices") {
    Some(Array(arr)) =>
      if arr.is_empty() {
        return Err("Response 'choices' array is empty")
      } else {
        arr
      }
    _ => return Err("Missing 'choices' array in response")
  }
  let first = match choices[0] {
    Object(m) => m
    _ => return Err("First choice is not a JSON object")
  }
  let msg = match first.get("message") {
    Some(Object(m)) => m
    _ => return Err("Missing 'message' object in first choice")
  }
  let content = match msg.get("content") {
    Some(String(s)) => s
    _ => ""
  }
  let tool_calls : Array[@model.ToolCall] = []
  match msg.get("tool_calls") {
    Some(Array(calls)) =>
      for item in calls {
        match item {
          Object(cm) => {
            let id = match cm.get("id") {
              Some(String(s)) => s
              _ => "call_\{tool_calls.length() + 1}"
            }
            match cm.get("function") {
              Some(Object(fn_obj)) => {
                let name = match fn_obj.get("name") {
                  Some(String(s)) => s
                  _ => ""
                }
                let arguments = match fn_obj.get("arguments") {
                  Some(String(s)) => s
                  Some(other) => other.stringify()
                  None => "{}"
                }
                if name.length() > 0 {
                  tool_calls.push({ id, name, arguments, })
                }
              }
              _ => ()
            }
          }
          _ => ()
        }
      }
    _ => ()
  }
  let usage : ChatUsage? = match root.get("usage") {
    Some(Object(um)) =>
      Some({
        prompt_tokens: get_opt_int(um, "prompt_tokens"),
        completion_tokens: get_opt_int(um, "completion_tokens"),
        total_tokens: get_opt_int(um, "total_tokens"),
      })
    _ => None
  }
  Ok({ content, tool_calls, usage, })
}

///|
/// Builds the structured-compaction prompt enforcing strict separation between
/// verified facts and open hypotheses.
pub fn build_summary_prompt_messages(
  turns : Array[@model.Turn],
  active_constraints : Array[@model.Constraint],
  previous : @model.StructuredSummary?,
) -> Array[@model.ViewMessage] {
  let sys = "You are a deterministic context compactor. Return ONLY a valid JSON object with keys: goal (string), verified_facts (string[]), open_hypotheses (string[]), key_identifiers (string[]), next_step (string). CRITICAL: Never promote unverified guesses or unresolved errors into verified_facts; keep them in open_hypotheses. Preserve exact file paths, symbol names, and error codes."

  let body = StringBuilder()
  match previous {
    Some(prev) => {
      body.write_string("Previous summary:\n")
      body.write_string(@strategy.render_structured_summary(prev))
      body.write_string("\n")
    }
    None => ()
  }
  if !active_constraints.is_empty() {
    body.write_string("Active standing constraints (preserved separately):\n")
    for c in active_constraints {
      if c.is_active() {
        body.write_string("- \{c.text}\n")
      }
    }
    body.write_string("\n")
  }
  body.write_string("Turns to summarize:\n")
  for t in turns {
    body.write_string("[t\{t.id}] ")
    if t.content.length() > 0 {
      body.write_string(t.content)
    }
    for res in t.tool_results {
      let st = if res.is_error { "ERROR" } else { "OK" }
      body.write_string(
        " [tool \{res.tool_name} \{st}: \{@strategy.make_offload_preview(res.content, preview_chars=180)}]",
      )
    }
    body.write_string("\n")
  }
  [
    { section: "system", turn_id: None, role: System, content: sys, },
    {
      section: "history",
      turn_id: None,
      role: User,
      content: body.to_string(),
    },
  ]
}

///|
fn extract_json_object_text(raw : String) -> String {
  let trimmed = raw.trim().to_owned()
  let chars : Array[Char] = []
  for ch in trimmed {
    chars.push(ch)
  }
  let mut start = -1
  let mut end = -1
  let mut i = 0
  while i < chars.length() {
    if chars[i] == '{' && start == -1 {
      start = i
    }
    if chars[i] == '}' {
      end = i
    }
    i += 1
  }
  if start >= 0 && end >= start {
    let buf = StringBuilder()
    let mut k = start
    while k <= end {
      buf.write_char(chars[k])
      k += 1
    }
    buf.to_string()
  } else {
    trimmed
  }
}

///|
fn read_str_field(m : Map[String, Json], key : String) -> String {
  match m.get(key) {
    Some(String(s)) => s
    _ => ""
  }
}

///|
fn read_str_list(m : Map[String, Json], key : String) -> Array[String] {
  let out : Array[String] = []
  match m.get(key) {
    Some(Array(items)) =>
      for item in items {
        match item {
          String(s) => if s.length() > 0 { out.push(s) }
          _ => ()
        }
      }
    _ => ()
  }
  out
}

///|
/// Parses LLM structured summary JSON (stripping markdown fences if present).
/// Falls back deterministically to `RuleBasedSummarizer` on malformed/empty output.
/// Returns `(summary, used_llm_output)`.
pub fn parse_structured_summary_or_fallback(
  raw_content : String,
  turns : Array[@model.Turn],
  active_constraints : Array[@model.Constraint],
  previous : @model.StructuredSummary?,
) -> (@model.StructuredSummary, Bool) {
  let fallback = @strategy.RuleBasedSummarizer::default().summarize(
    turns, active_constraints, previous,
  )
  let cleaned = extract_json_object_text(raw_content)
  let parsed = Some(@json.parse(cleaned)) catch { _ => None }
  let map = match parsed {
    Some(Object(m)) => m
    _ => return (fallback, false)
  }
  let goal = read_str_field(map, "goal")
  let verified_facts = read_str_list(map, "verified_facts")
  let open_hypotheses = read_str_list(map, "open_hypotheses")
  let key_identifiers = read_str_list(map, "key_identifiers")
  let next_step = read_str_field(map, "next_step")

  // Reject vacuous objects that failed to populate core fields.
  if goal.is_empty() && verified_facts.is_empty() && open_hypotheses.is_empty() {
    return (fallback, false)
  }

  // Merge deterministic identifiers so exact file paths/error codes are never dropped.
  for id in fallback.key_identifiers {
    if !key_identifiers.contains(id) {
      key_identifiers.push(id)
    }
  }
  let constraint_texts : Array[String] = []
  for c in active_constraints {
    if c.is_active() {
      constraint_texts.push(c.text)
    }
  }
  let summary : @model.StructuredSummary = {
    goal: if goal.is_empty() {
      fallback.goal
    } else {
      goal
    },
    active_constraints: constraint_texts,
    verified_facts,
    open_hypotheses,
    key_identifiers,
    next_step: if next_step.is_empty() {
      fallback.next_step
    } else {
      next_step
    },
  }
  (summary, true)
}

///|
/// Sends a real OpenAI-compatible `/chat/completions` POST request via core/async/http.
pub async fn chat_completion(
  config : OpenAIConfig,
  messages : Array[@model.ViewMessage],
  tools~ : Json? = None,
  json_mode~ : Bool = false,
) -> Result[ChatCompletionResult, String] {
  let url = "\{config.base_url}/chat/completions"
  let payload = build_chat_request_json(config, messages, tools~, json_mode~)
  let headers : Map[@http.CaseInsensitiveString, String] = Map([
    (@http.CaseInsensitiveString("Authorization"), "Bearer \{config.api_key}"),
    (@http.CaseInsensitiveString("Content-Type"), "application/json"),
  ])
  let res = Ok(@http.post_json(url, payload, headers~)) catch {
    e => Err("HTTP request failed: \{e}")
  }
  match res {
    Err(msg) => Err(msg)
    Ok((resp, body)) => {
      if resp.code < 200 || resp.code >= 300 {
        let err_text = body.text() catch { _ => "" }
        return Err("HTTP \{resp.code} \{resp.reason}: \{err_text}")
      }
      let body_json = Ok(body.json()) catch {
        e => Err("Invalid JSON response body: \{e}")
      }
      match body_json {
        Ok(j) => parse_chat_response_json(j)
        Err(msg) => Err(msg)
      }
    }
  }
}

///|
/// Runs LLM-backed structured summarization with automatic deterministic fallback
/// on network errors, non-2xx responses, or malformed JSON output.
pub async fn summarize_with_openai(
  config : OpenAIConfig,
  turns : Array[@model.Turn],
  active_constraints : Array[@model.Constraint],
  previous : @model.StructuredSummary?,
) -> (@model.StructuredSummary, Bool) {
  let prompt_msgs = build_summary_prompt_messages(
    turns, active_constraints, previous,
  )
  let first_try = chat_completion(config, prompt_msgs, json_mode=true)
  let final_try = match first_try {
    Ok(res) => Ok(res)
    // Some Claude/Anthropic-backed OpenAI proxies reject response_format=json_object.
    Err(_) => chat_completion(config, prompt_msgs, json_mode=false)
  }
  match final_try {
    Ok(res) =>
      parse_structured_summary_or_fallback(
        res.content,
        turns,
        active_constraints,
        previous,
      )
    Err(_) =>
      (
        @strategy.RuleBasedSummarizer::default().summarize(
          turns, active_constraints, previous,
        ),
        false,
      )
  }
}

///|
/// Generates a conventional free-text narrative summary using the same LLM,
/// used as a fair real-LLM baseline (`free_summary`) in online Layer 2 evaluation.
pub async fn summarize_free_text_with_openai(
  config : OpenAIConfig,
  turns : Array[@model.Turn],
) -> (String, Bool) {
  let sys = "Summarize the earlier coding conversation concisely in 1-2 short paragraphs so another engineer can continue the task."
  let body = StringBuilder()
  body.write_string("Earlier conversation:\n")
  for t in turns {
    body.write_string("[t\{t.id}] ")
    if t.content.length() > 0 {
      body.write_string(
        @strategy.make_offload_preview(t.content, preview_chars=360),
      )
    }
    for res in t.tool_results {
      let st = if res.is_error { "ERROR" } else { "OK" }
      body.write_string(
        " [tool \{res.tool_name} \{st}: \{@strategy.make_offload_preview(res.content, preview_chars=180)}]",
      )
    }
    body.write_string("\n")
  }
  let msgs : Array[@model.ViewMessage] = [
    { section: "system", turn_id: None, role: System, content: sys, },
    {
      section: "history",
      turn_id: None,
      role: User,
      content: body.to_string(),
    },
  ]
  match chat_completion(config, msgs, json_mode=false) {
    Ok(res) =>
      if res.content.trim().length() > 0 {
        ("[Free-Text Summary]\n" + res.content.trim().to_owned(), true)
      } else {
        ("[Free-Text Summary] Earlier conversation compressed.", false)
      }
    Err(_) => ("[Free-Text Summary] Earlier conversation compressed.", false)
  }
}
