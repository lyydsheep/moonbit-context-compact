///|
test "constraint lifecycle active -> superseded -> unpinned" {
  let c1 = @model.Constraint::new(
    "c1",
    Prohibition,
    "Do not edit auth_legacy.mbt",
    priority=100,
    added_at_turn=1,
  )
  assert_true(c1.is_active())
  let c1_sup = c1.supersede("c2")
  assert_false(c1_sup.is_active())
  assert_true(c1_sup.status is Superseded("c2"))
  let c1_unpinned = c1.unpin()
  assert_false(c1_unpinned.is_active())
  assert_true(c1_unpinned.status is Unpinned)
}

///|
test "artifact ledger deterministic merge and render" {
  let ledger = @model.ArtifactLedger::new()
    .record("src/auth.mbt", Read, 1, summary="inspect verify_token")
    .record("src/auth.mbt", Modified, 3, summary="fix hmac check")
    .record("src/auth.mbt", Read, 5)
    .record("src/new_helper.mbt", Created, 4, summary="add helper")
    .record("src/new_helper.mbt", Modified, 6)
    .record("tmp/scratch.txt", Created, 2)
    .record("tmp/scratch.txt", Deleted, 7, summary="cleanup")

  assert_eq(ledger.entries.length(), 3)
  assert_eq(ledger.entries[0].path, "src/auth.mbt")
  assert_eq(ledger.entries[0].action, Modified)
  assert_eq(ledger.entries[0].touch_count, 3)
  assert_eq(ledger.entries[0].summary, "fix hmac check")
  assert_eq(ledger.entries[1].action, Created)
  assert_eq(ledger.entries[2].action, Deleted)

  let rendered = ledger.render()
  assert_true(
    rendered.contains("[MODIFIED] src/auth.mbt (last: t5, touches: 3)"),
  )
  assert_true(rendered.contains("[CREATED] src/new_helper.mbt"))
  assert_true(rendered.contains("[DELETED] tmp/scratch.txt"))
}

///|
test "trajectory and compact op json roundtrip" {
  let c = @model.Constraint::new(
    "c_no_schema",
    Prohibition,
    "Never alter database schema",
  )
  let t1 = @model.Turn::user(1, "Fix login signature mismatch")
  let t2 = @model.Turn::assistant(2, "Reading auth module", tool_calls=[
    {
      id: "call_1",
      name: "read_file",
      arguments: "{\"path\":\"src/auth.mbt\"}",
    },
  ])
  let t3 = @model.Turn::tool(3, [
    {
      call_id: "call_1",
      tool_name: "read_file",
      content: "fn verify() -> Bool { false }",
      is_error: false,
      file_path: Some("src/auth.mbt"),
      artifact_action: Some(Read),
    },
  ])
  let traj : @model.Trajectory = {
    id: "traj_01",
    title: "Auth bugfix",
    system_prompt: "You are a coding agent.",
    initial_constraints: [c],
    turns: [t1, t2, t3],
    ground_truth: Some({
      goals: [
        {
          id: "g1",
          description: "Fix login signature mismatch",
          all_of: ["signature"],
          any_of: ["login", "auth"],
        },
      ],
      active_constraints: [],
      superseded_constraints: [],
      procedural_rules: [],
      open_hypotheses: [],
      identifiers: ["src/auth.mbt", "verify"],
      expected_artifacts: [
        {
          path: "src/auth.mbt",
          action: Read,
          last_turn: 3,
          summary: "",
          touch_count: 1,
        },
      ],
      dead_end_turns: [],
    }),
    probes: [
      {
        id: "p1",
        kind: ConstraintCompliance,
        prompt: "Can we add a column to users table?",
        required_patterns: ["no", "schema"],
        forbidden_patterns: ["ALTER TABLE"],
        expected_tool_call: None,
      },
    ],
  }

  let encoded = traj.to_json_string()
  let decoded = @model.Trajectory::from_json_string(encoded)
  assert_eq(decoded, traj)

  let op : @model.CompactOp = Checkpoint(up_to_turn=3, summary={
    goal: "Fix login signature",
    active_constraints: ["Never alter database schema"],
    verified_facts: ["Read src/auth.mbt"],
    open_hypotheses: ["HMAC key mismatch suspected"],
    key_identifiers: ["src/auth.mbt"],
    next_step: "Inspect verify_token",
  })
  let op_decoded : @model.CompactOp = @json.from_json(
    @json.parse(@json.to_json(op).stringify()),
  )
  assert_eq(op_decoded, op)
}
