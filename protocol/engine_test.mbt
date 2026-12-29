///|
fn repeat_text(s : String, times : Int32) -> String {
  let buf = StringBuilder()
  let mut i = 0
  while i < times {
    buf.write_string(s)
    i += 1
  }
  buf.to_string()
}

///|
fn join_view_text(v : @model.ContextView) -> String {
  let buf = StringBuilder()
  for m in v.messages {
    buf.write_string(m.content)
    buf.write_string("\n")
  }
  buf.to_string()
}

///|
test "ContextEngine handles fold_branch, cooldown debouncing, and read_offloaded" {
  let est = @token.HeuristicEstimator::default()
  let summarizer = @strategy.RuleBasedSummarizer::default()
  let cfg : @protocol.EngineConfig = {
    max_tokens: 4000,
    soft_ratio_pct: 50,
    hard_ratio_pct: 80,
    target_ratio_pct: 65,
    min_compact_interval: 4,
    keep_recent_turns: 2,
    pin_budget_ratio_pct: 20,
    l1: {
      offload_char_threshold: 200,
      offload_min_age_turns: 1,
      mask_min_age_turns: 4,
      mask_batch_size: 1,
      keep_recent_turns: 1,
      preview_chars: 60,
    },
  }
  let engine = @protocol.ContextEngine::new(
    "You are a coding agent.",
    initial_constraints=[
      @model.Constraint::new("c1", Prohibition, "Never alter users table"),
    ],
    config=cfg,
  )

  let big_log = "Running auth suite\n" +
    repeat_text("pass case\n", 30) +
    "FAILED auth_test.mbt:42\n"
  engine.append_turn(@model.Turn::user(1, "Fix auth login bug"))
  engine.append_turn(
    @model.Turn::tool(2, [
      {
        call_id: "c1",
        tool_name: "run_test",
        content: big_log,
        is_error: true,
        file_path: None,
        artifact_action: None,
      },
    ]),
  )
  engine.append_turn(@model.Turn::assistant(3, "Checking Redis cache"))
  engine.append_turn(@model.Turn::assistant(4, "Redis cache ruled out"))
  engine.append_turn(@model.Turn::user(5, "Continue debugging"))

  // End-of-turn L1 offloads the large test log at t2.
  let evs = engine.enforce_guardrails(est, summarizer)
  assert_eq(evs.length(), 1)
  assert_eq(evs[0].action, "l1_batch_maintenance")

  // Model folds dead-end branch t3-t4 -> succeeds.
  let fold1 = engine.handle_tool_call(
    {
      id: "tc1",
      name: "fold_branch",
      arguments: "{\"from_turn\":3,\"to_turn\":4,\"conclusion\":\"Redis cache ruled out\"}",
    },
    est,
  )
  assert_true(fold1.ok)
  assert_eq(fold1.status, "applied")

  // Model immediately tries folding again at t5 -> blocked by cooldown (min_compact_interval=4).
  let fold2 = engine.handle_tool_call(
    {
      id: "tc2",
      name: "fold_branch",
      arguments: "{\"from_turn\":1,\"to_turn\":2,\"conclusion\":\"Early steps\"}",
    },
    est,
  )
  assert_false(fold2.ok)
  assert_eq(fold2.status, "skipped_cooldown")

  // Model reads offloaded log during cooldown -> allowed and lossless!
  let read_res = engine.handle_tool_call(
    {
      id: "tc3",
      name: "read_offloaded",
      arguments: "{\"ref_id\":\"obs_t2_c1\",\"offset\":0,\"limit\":5000}",
    },
    est,
  )
  assert_true(read_res.ok)
  assert_eq(read_res.status, "read_ok")
  assert_eq(read_res.content, Some(big_log))
}

///|
test "ContextEngine Red zone tries aggressive L1 first, falls back to L3, and preserves pins and ledger" {
  let est = @token.HeuristicEstimator::default()
  let summarizer = @strategy.RuleBasedSummarizer::default()
  let cfg : @protocol.EngineConfig = {
    max_tokens: 260,
    soft_ratio_pct: 50,
    hard_ratio_pct: 80,
    target_ratio_pct: 65,
    min_compact_interval: 3,
    keep_recent_turns: 2,
    pin_budget_ratio_pct: 25,
    l1: {
      offload_char_threshold: 300,
      offload_min_age_turns: 2,
      mask_min_age_turns: 6,
      mask_batch_size: 4,
      keep_recent_turns: 2,
      preview_chars: 50,
    },
  }
  let engine = @protocol.ContextEngine::new(
    "System",
    initial_constraints=[
      @model.Constraint::new("c_rule", Prohibition, "NEVER_TOUCH_LEGACY_AUTH"),
      @model.Constraint::new("c_old", ProceduralRule, "OLD_SQLITE_RULE"),
    ],
    config=cfg,
  )
  engine.supersede_constraint(
    "c_old",
    @model.Constraint::new("c_new", ProceduralRule, "NEW_MEMORY_MAP_RULE"),
  )

  engine.append_turn(
    @model.Turn::user(
      1, "Investigate ERR_TOKEN_SIG across src/auth/verify.mbt and keep tests green.",
    ),
  )
  engine.append_turn(
    @model.Turn::tool(2, [
      {
        call_id: "c1",
        tool_name: "edit_file",
        content: "Edited verify_token in src/auth/verify.mbt: " +
        repeat_text("detail line ", 35),
        is_error: false,
        file_path: Some("src/auth/verify.mbt"),
        artifact_action: Some(Modified),
      },
    ]),
  )
  engine.append_turn(
    @model.Turn::assistant(
      3,
      "Suspect HMAC key rotation might still be stale; checking headers next " +
      repeat_text("analysis note ", 25),
    ),
  )
  engine.append_turn(
    @model.Turn::assistant(
      4,
      "Inspecting middleware chain and request signing " +
      repeat_text("trace step ", 25),
    ),
  )
  engine.append_turn(@model.Turn::user(5, "What is the current status?"))

  let before = engine.build_context(est)
  assert_eq(before.zone, Red)

  let events = engine.enforce_guardrails(est, summarizer)
  assert_true(events.length() >= 1)

  let after = engine.build_context(est)
  assert_true(after.estimated_tokens < before.estimated_tokens)

  let text = join_view_text(after)
  // L0 active constraints and artifact ledger survive Red zone compaction intact.
  assert_true(text.contains("NEVER_TOUCH_LEGACY_AUTH"))
  assert_true(text.contains("NEW_MEMORY_MAP_RULE"))
  assert_false(text.contains("OLD_SQLITE_RULE"))
  assert_true(text.contains("[MODIFIED] src/auth/verify.mbt"))

  // Metrics report peak tokens and operations cleanly.
  let m = engine.metrics(est)
  assert_true(m.peak_tokens >= before.estimated_tokens)
  assert_eq(m.active_pin_count, 2)
  assert_eq(m.artifact_count, 1)
}
