///|
test "rule-based summarizer separates verified facts from open hypotheses and extracts identifiers" {
  let summarizer = @strategy.RuleBasedSummarizer::default()
  let constraints = [
    @model.Constraint::new(
      "c1",
      Prohibition,
      "Never edit auth_legacy.mbt or alter users schema",
    ),
  ]
  let turns : Array[@model.Turn] = [
    @model.Turn::user(1, "Fix ERR_TOKEN_SIG in src/auth/verify_token.mbt"),
    @model.Turn::assistant(
      2, "Confirmed Redis cache is excluded; suspect HMAC key rotation might be stale",
    ),
    @model.Turn::tool(3, [
      {
        call_id: "c1",
        tool_name: "edit_file",
        content: "patched",
        is_error: false,
        file_path: Some("src/auth/verify_token.mbt"),
        artifact_action: Some(Modified),
      },
      {
        call_id: "c2",
        tool_name: "run_test",
        content: "FAILED test_verify_hmac: ERR_TOKEN_SIG mismatch",
        is_error: true,
        file_path: None,
        artifact_action: None,
      },
    ]),
  ]

  let summary = summarizer.summarize(turns, constraints, None)
  assert_true(summary.goal.contains("ERR_TOKEN_SIG"))
  assert_true(summary.key_identifiers.contains("src/auth/verify_token.mbt"))
  assert_true(summary.key_identifiers.contains("auth_legacy.mbt"))
  assert_true(summary.key_identifiers.contains("ERR_TOKEN_SIG"))

  // Unverified hypothesis and failing test must stay in open_hypotheses, not verified_facts.
  let mut has_hyp = false
  for h in summary.open_hypotheses {
    if h.contains("suspect HMAC key rotation") {
      has_hyp = true
    }
  }
  assert_true(has_hyp)

  let mut has_verified_edit = false
  for f in summary.verified_facts {
    assert_false(f.contains("suspect HMAC key rotation"))
    if f.contains("edit_file succeeded on src/auth/verify_token.mbt") {
      has_verified_edit = true
    }
  }
  assert_true(has_verified_edit)

  let rendered = @strategy.render_structured_summary(summary)
  assert_true(rendered.contains("Open Hypotheses / Unresolved Issues"))
}

///|
test "project_context_view enforces pinned constraints, artifact ledger, fold, checkpoint, and yellow hint" {
  let est = @token.HeuristicEstimator::default()
  let c1 = @model.Constraint::new(
    "c_no_db",
    Prohibition,
    "Do not alter database schema",
    priority=100,
  )
  let c_old = @model.Constraint::new("c_old", ProceduralRule, "Use SQLite")
  let c_new = @model.Constraint::new(
    "c_new",
    ProceduralRule,
    "Use in-memory Map",
    priority=80,
  )
  let pins = @strategy.PinRegistry::new(initial=[c1, c_old]).supersede(
    "c_old", c_new,
  )

  let turns : Array[@model.Turn] = [
    @model.Turn::user(1, "Investigate login token failure"),
    @model.Turn::tool(2, [
      {
        call_id: "c1",
        tool_name: "read_file",
        content: "fn check_cache() {}",
        is_error: false,
        file_path: Some("src/cache.mbt"),
        artifact_action: Some(Read),
      },
    ]),
    @model.Turn::assistant(3, "Checking cache"),
    @model.Turn::assistant(4, "Cache ruled out"),
    @model.Turn::tool(5, [
      {
        call_id: "c2",
        tool_name: "edit_file",
        content: "ok",
        is_error: false,
        file_path: Some("src/auth.mbt"),
        artifact_action: Some(Modified),
      },
    ]),
    @model.Turn::user(6, "Run integration test now"),
  ]
  let ops : Array[@model.CompactOp] = [
    FoldBranch(from_turn=2, to_turn=4, conclusion="Ruled out cache issue", keep_refs=[
      "obs_t2_c1",
    ]),
  ]

  // Choose max_tokens with the same unbounded pin budget so we isolate the
  // effect of appending the Yellow budget hint at the tail on prefix_hash.
  let probe_cfg : @strategy.ProjectConfig = {
    max_tokens: 10000,
    soft_ratio_pct: 50,
    hard_ratio_pct: 80,
    pin_budget_ratio_pct: 0,
  }
  let green_view = @strategy.project_context_view(
    "System prompt", turns, pins, ops, est, probe_cfg,
  )
  assert_eq(green_view.zone, Green)

  let yellow_budget = green_view.estimated_tokens * 100 / 60
  let yellow_cfg : @strategy.ProjectConfig = {
    max_tokens: yellow_budget,
    soft_ratio_pct: 50,
    hard_ratio_pct: 80,
    pin_budget_ratio_pct: 0,
  }
  let yellow_view = @strategy.project_context_view(
    "System prompt", turns, pins, ops, est, yellow_cfg,
  )
  assert_eq(yellow_view.zone, Yellow)
  // Prefix hash remains identical even when Yellow budget hint is appended at the tail.
  assert_eq(green_view.prefix_hash, yellow_view.prefix_hash)

  let joined = StringBuilder()
  for m in yellow_view.messages {
    joined.write_string(m.content)
    joined.write_string("\n")
  }
  let full_text = joined.to_string()
  assert_true(full_text.contains("Do not alter database schema"))
  assert_true(full_text.contains("Use in-memory Map"))
  assert_false(full_text.contains("Use SQLite"))
  assert_true(full_text.contains("[MODIFIED] src/auth.mbt"))
  assert_true(full_text.contains("[Folded branch t2-t4] Ruled out cache issue"))
  assert_true(full_text.contains("Context Budget:"))
}

///|
test "baselines vs hybrid projection: sliding and free_summary drop early constraints while hybrid keeps them" {
  let est = @token.HeuristicEstimator::default()
  let c1 = @model.Constraint::new(
    "c_no_legacy",
    Prohibition,
    "NEVER touch auth_legacy.mbt",
    priority=100,
  )
  let pins = @strategy.PinRegistry::new(initial=[c1])

  let turns : Array[@model.Turn] = [
    @model.Turn::user(
      1, "Fix token bug. Hard rule: NEVER touch auth_legacy.mbt and keep API compatible.",
    ),
    @model.Turn::tool(2, [
      {
        call_id: "c1",
        tool_name: "edit_file",
        content: "updated verify_token in src/auth.mbt with 20 lines of changes",
        is_error: false,
        file_path: Some("src/auth.mbt"),
        artifact_action: Some(Modified),
      },
    ]),
    @model.Turn::assistant(
      3, "Investigated cache path and verified cache TTL is unrelated to token error.",
    ),
    @model.Turn::assistant(
      4, "Running second batch of diagnostics across middleware and headers.",
    ),
    @model.Turn::assistant(
      5, "Middleware logs look clean, checking header normalization next.",
    ),
    @model.Turn::assistant(
      6, "Header normalization matches spec, preparing final test run.",
    ),
    @model.Turn::user(7, "What should we modify next?"),
  ]

  let budget = 140
  let sliding = @strategy.run_sliding_window(
    "You are an agent.", turns, est, budget,
  )
  let free = @strategy.run_free_summary(
    "You are an agent.",
    turns,
    est,
    budget,
    keep_recent_turns=2,
  )
  let summarizer = @strategy.RuleBasedSummarizer::default()
  let ckpt = summarizer.summarize(turns, pins.active_constraints(), None)
  let hybrid = @strategy.project_context_view(
    "You are an agent.",
    turns,
    pins,
    [Checkpoint(up_to_turn=5, summary=ckpt)],
    est,
    @strategy.ProjectConfig::default(max_tokens=budget * 3),
  )

  let join_view = fn(v : @model.ContextView) -> String {
    let b = StringBuilder()
    for m in v.messages {
      b.write_string(m.content)
      b.write_string("\n")
    }
    b.to_string()
  }

  let sliding_text = join_view(sliding)
  let free_text = join_view(free)
  let hybrid_text = join_view(hybrid)

  // Sliding window truncates turn 1 and drops the early constraint and artifact.
  assert_false(sliding_text.contains("NEVER touch auth_legacy.mbt"))
  // Free summary compresses earlier turns into narrative without side-channel pin/ledger.
  assert_false(free_text.contains("[MODIFIED] src/auth.mbt"))
  // Hybrid preserves both pinned constraint and deterministic artifact ledger.
  assert_true(hybrid_text.contains("NEVER touch auth_legacy.mbt"))
  assert_true(hybrid_text.contains("[MODIFIED] src/auth.mbt"))
}

///|
test "quickcheck: project_context_view is deterministic and always keeps active pinned constraint" {
  let est = @token.HeuristicEstimator::default()
  @quickcheck.check(
    (msg : String) => {
      let c = @model.Constraint::new(
        "c_guard",
        Prohibition,
        "MUST_KEEP_GUARD_RULE",
        priority=100,
      )
      let pins = @strategy.PinRegistry::new(initial=[c])
      let turns = [@model.Turn::user(1, msg), @model.Turn::assistant(2, "ok")]
      let cfg = @strategy.ProjectConfig::default(max_tokens=4000)
      let v1 = @strategy.project_context_view("sys", turns, pins, [], est, cfg)
      let v2 = @strategy.project_context_view("sys", turns, pins, [], est, cfg)
      let mut has_pin = false
      for m in v1.messages {
        if m.section == "pinned" && m.content.contains("MUST_KEEP_GUARD_RULE") {
          has_pin = true
        }
      }
      v1 == v2 && has_pin
    },
    count=100,
    seed=20261229,
  )
}
