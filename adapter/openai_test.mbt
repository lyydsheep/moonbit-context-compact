///|
test "build_chat_request_json formats messages, tools, and json_mode cleanly" {
  let cfg = @adapter.OpenAIConfig::new(
    "sk-test",
    base_url="https://api.example.com/v1/",
    model="test-model",
  )
  assert_eq(cfg.base_url, "https://api.example.com/v1")
  let msgs : Array[@model.ViewMessage] = [
    { section: "system", turn_id: None, role: System, content: "Be concise.", },
    { section: "history", turn_id: Some(1), role: User, content: "Fix bug", },
    {
      section: "history",
      turn_id: Some(2),
      role: Tool,
      content: "[tool_result ok]",
    },
  ]
  let req = @adapter.build_chat_request_json(cfg, msgs, json_mode=true).stringify()
  assert_true(req.contains("\"model\":\"test-model\""))
  assert_true(req.contains("\"json_object\""))
  assert_true(req.contains("\"role\":\"system\""))
  assert_true(req.contains("[tool_result ok]"))
}

///|
test "parse_chat_response_json extracts text, tool_calls, and usage" {
  let raw = @json.parse(
    "{\"choices\":[{\"message\":{\"content\":\"Folding finished branch.\",\"tool_calls\":[{\"id\":\"call_42\",\"type\":\"function\",\"function\":{\"name\":\"fold_branch\",\"arguments\":\"{\\\"from_turn\\\":2,\\\"to_turn\\\":4,\\\"conclusion\\\":\\\"Cache ruled out\\\"}\"}}]}}],\"usage\":{\"prompt_tokens\":310,\"completion_tokens\":45,\"total_tokens\":355}}",
  )
  match @adapter.parse_chat_response_json(raw) {
    Ok(res) => {
      assert_eq(res.content, "Folding finished branch.")
      assert_eq(res.tool_calls.length(), 1)
      assert_eq(res.tool_calls[0].id, "call_42")
      assert_eq(res.tool_calls[0].name, "fold_branch")
      assert_true(res.tool_calls[0].arguments.contains("Cache ruled out"))
      assert_eq(
        res.usage,
        Some({ prompt_tokens: 310, completion_tokens: 45, total_tokens: 355, }),
      )
    }
    Err(_) => assert_true(false)
  }

  let err_raw = @json.parse(
    "{\"error\":{\"message\":\"invalid api key\",\"type\":\"auth_error\"}}",
  )
  assert_true(@adapter.parse_chat_response_json(err_raw) is Err(_))
}

///|
test "parse_structured_summary_or_fallback strips markdown fences and falls back cleanly on bad JSON" {
  let constraints = [
    @model.Constraint::new("c1", Prohibition, "Never touch auth_legacy.mbt"),
  ]
  let turns : Array[@model.Turn] = [
    @model.Turn::user(1, "Fix ERR_TOKEN_SIG in src/auth.mbt"),
    @model.Turn::assistant(2, "Suspect clock skew might fail edge tokens"),
  ]

  let fenced = "```json\n{\"goal\":\"Fix ERR_TOKEN_SIG\",\"verified_facts\":[\"Inspected src/auth.mbt\"],\"open_hypotheses\":[\"Clock skew unverified\"],\"key_identifiers\":[\"ERR_TOKEN_SIG\"],\"next_step\":\"Run suite\"}\n```"
  let (sum_ok, used_llm) = @adapter.parse_structured_summary_or_fallback(
    fenced,
    turns,
    constraints,
    None,
  )
  assert_true(used_llm)
  assert_eq(sum_ok.goal, "Fix ERR_TOKEN_SIG")
  assert_eq(sum_ok.verified_facts, ["Inspected src/auth.mbt"])
  assert_eq(sum_ok.open_hypotheses, ["Clock skew unverified"])
  // Deterministic identifiers from turns/constraints are merged automatically.
  assert_true(sum_ok.key_identifiers.contains("src/auth.mbt"))
  assert_true(sum_ok.key_identifiers.contains("auth_legacy.mbt"))

  let (sum_fb, used_llm_fb) = @adapter.parse_structured_summary_or_fallback(
    "Sorry, I cannot output JSON right now.",
    turns,
    constraints,
    None,
  )
  assert_false(used_llm_fb)
  assert_true(sum_fb.goal.contains("ERR_TOKEN_SIG"))
  assert_true(sum_fb.open_hypotheses.length() >= 1)
}
