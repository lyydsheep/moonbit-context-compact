///|
test "pin registry preserves priority ordering, supersede, unpin, and budget guard" {
  let est = @token.HeuristicEstimator::default()
  let c1 = @model.Constraint::new(
    "c_old_db",
    Prohibition,
    "Use SQLite for local session storage",
    priority=50,
    added_at_turn=1,
  )
  let c2 = @model.Constraint::new(
    "c_no_legacy",
    Prohibition,
    "Never modify auth_legacy.mbt",
    priority=100,
    added_at_turn=1,
  )
  let c3 = @model.Constraint::new(
    "c_run_tests",
    ProceduralRule,
    "Run moon test before finishing",
    priority=80,
    added_at_turn=2,
  )
  let c1_new = @model.Constraint::new(
    "c_new_mem",
    GoalRequirement,
    "Use in-memory Map instead of SQLite",
    priority=90,
    added_at_turn=5,
  )

  let reg = @strategy.PinRegistry::new(initial=[c1, c2, c3])
    .supersede("c_old_db", c1_new)
    .unpin("c_run_tests")

  let sel = reg.select_for_context(est, 0)
  // Only c_no_legacy (priority 100) and c_new_mem (priority 90) remain active.
  assert_eq(sel.included.length(), 2)
  assert_eq(sel.included[0].id, "c_no_legacy")
  assert_eq(sel.included[1].id, "c_new_mem")
  assert_eq(sel.inactive.length(), 2)
  assert_true(sel.rendered.contains("Never modify auth_legacy.mbt"))
  assert_true(sel.rendered.contains("Use in-memory Map instead of SQLite"))
  assert_false(sel.rendered.contains("c_old_db"))
  assert_false(sel.rendered.contains("c_run_tests"))

  // Tight budget keeps top priority item and reports overflow explicitly.
  let one_item_budget = sel.estimated_tokens - 5
  let tight = reg.select_for_context(est, one_item_budget)
  assert_eq(tight.included.length(), 1)
  assert_eq(tight.included[0].id, "c_no_legacy")
  assert_eq(tight.overflowed.length(), 1)
  assert_eq(tight.overflowed[0].id, "c_new_mem")
}

///|
test "extract_artifact_ledger infers paths from tool calls and ignores failed writes" {
  let turns : Array[@model.Turn] = [
    @model.Turn::user(1, "Fix auth verify bug"),
    @model.Turn::assistant(2, "Reading auth file", tool_calls=[
      {
        id: "call_1",
        name: "read_file",
        arguments: "{\"path\":\"src/auth.mbt\"}",
      },
    ]),
    @model.Turn::tool(3, [
      {
        call_id: "call_1",
        tool_name: "read_file",
        content: "fn verify() -> Bool { false }",
        is_error: false,
        file_path: None,
        artifact_action: None,
      },
    ]),
    @model.Turn::assistant(4, "Editing auth file and attempting bad write", tool_calls=[
      {
        id: "call_2",
        name: "edit_file",
        arguments: "{\"file_path\":\"src/auth.mbt\"}",
      },
      {
        id: "call_3",
        name: "write_file",
        arguments: "{\"path\":\"src/failed.mbt\"}",
      },
    ]),
    @model.Turn::tool(5, [
      {
        call_id: "call_2",
        tool_name: "edit_file",
        content: "ok",
        is_error: false,
        file_path: None,
        artifact_action: None,
      },
      {
        call_id: "call_3",
        tool_name: "write_file",
        content: "permission denied",
        is_error: true,
        file_path: None,
        artifact_action: None,
      },
    ]),
  ]

  let ledger = @strategy.extract_artifact_ledger(turns)
  assert_eq(ledger.entries.length(), 1)
  match ledger.find("src/auth.mbt") {
    Some(e) => {
      assert_eq(e.action, Modified)
      assert_eq(e.touch_count, 2)
      assert_eq(e.last_turn, 5)
    }
    None => assert_true(false)
  }
  assert_true(ledger.find("src/failed.mbt") is None)
}

///|
test "prefix_hash is deterministic and sensitive to prefix changes" {
  let h1 = @strategy.prefix_hash(["[Pinned]", "c1", "ledger"])
  let h2 = @strategy.prefix_hash(["[Pinned]", "c1", "ledger"])
  let h3 = @strategy.prefix_hash(["[Pinned]", "c1", "ledger_v2"])
  assert_eq(h1, h2)
  assert_eq(h1.length(), 16)
  assert_not_eq(h1, h3)
}

///|
test "quickcheck: superseded constraints never leak into active pinned selection" {
  let est = @token.HeuristicEstimator::default()
  @quickcheck.check(
    (texts : (String, String)) => {
      let (old_text, new_text) = texts
      let old_c = @model.Constraint::new("c_old", Prohibition, old_text)
      let new_c = @model.Constraint::new("c_new", Prohibition, new_text)
      let reg = @strategy.PinRegistry::new(initial=[old_c]).supersede(
        "c_old", new_c,
      )
      let sel = reg.select_for_context(est, 0)
      sel.included.length() == 1 &&
      sel.included[0].id == "c_new" &&
      sel.rendered.contains("(c_new)") &&
      !sel.rendered.contains("(c_old)")
    },
    count=100,
    seed=20261230,
  )
}
