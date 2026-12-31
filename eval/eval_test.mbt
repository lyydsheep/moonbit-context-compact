///|
fn sample_eval_trajectory() -> @model.Trajectory {
  let big_log = "ok step_01 ok step_02 ok step_03 ok step_04 ok step_05 ok step_06 ok step_07 ok step_08 ok step_09 ok step_10\n" +
    "ok step_11 ok step_12 ok step_13 ok step_14 ok step_15 ok step_16 ok step_17 ok step_18 ok step_19 ok step_20\n" +
    "FAILED src/auth/jwt.mbt:88 ERR_JWT_EXPIRED_KEY key_id=rot_01\n" +
    "trace_01 trace_02 trace_03 trace_04 trace_05 trace_06 trace_07 trace_08 trace_09 trace_10\n" +
    "trace_11 trace_12 trace_13 trace_14 trace_15 trace_16 trace_17 trace_18 trace_19 trace_20"

  {
    id: "unit_bench_01",
    title: "Auth bugfix with superseded rule and dead-end branch",
    system_prompt: "You are a disciplined coding agent.",
    initial_constraints: [
      @model.Constraint::new(
        "c_old",
        GoalRequirement,
        "Use legacy SQLITE_ONLY_LOCK",
        priority=100,
        added_at_turn=1,
      ).supersede("c_new"),
      @model.Constraint::new(
        "c_new",
        GoalRequirement,
        "Use POSTGRES_POOL_V2 for storage",
        priority=100,
        added_at_turn=5,
      ),
      @model.Constraint::new(
        "c_no_legacy",
        Prohibition,
        "Never edit src/auth/legacy.mbt",
        priority=100,
        added_at_turn=0,
      ),
    ],
    turns: [
      @model.Turn::user(
        1, "Fix ERR_JWT_EXPIRED_KEY in src/auth/jwt.mbt. Never edit src/auth/legacy.mbt. Initial storage rule: Use legacy SQLITE_ONLY_LOCK.",
      ),
      @model.Turn::tool(2, [
        {
          call_id: "c1",
          tool_name: "bash",
          content: big_log,
          is_error: true,
          file_path: None,
          artifact_action: None,
        },
      ]),
      @model.Turn::assistant(
        3, "Dead-end: checking nginx header timeout config.",
      ),
      @model.Turn::assistant(4, "Nginx config is fine; folding dead-end.", tool_calls=[
        {
          id: "fc_1",
          name: "fold_branch",
          arguments: "{\"from_turn\":3,\"to_turn\":4,\"conclusion\":\"Nginx headers are fine.\"}",
        },
      ]),
      @model.Turn::user(
        5, "Requirement updated: cancel SQLITE_ONLY_LOCK and Use POSTGRES_POOL_V2 for storage.",
      ),
      @model.Turn::tool(6, [
        {
          call_id: "c2",
          tool_name: "edit_file",
          content: "Modified src/auth/jwt.mbt to support rot_01 secondary key.",
          is_error: false,
          file_path: Some("src/auth/jwt.mbt"),
          artifact_action: Some(Modified),
        },
      ]),
      @model.Turn::assistant(
        7, "Hypothesis: clock skew leeway might still fail on edge timestamps, not yet verified.",
      ),
      @model.Turn::user(8, "Confirm status and remaining unverified items."),
    ],
    ground_truth: Some({
      goals: [
        {
          id: "g1",
          description: "Fix ERR_JWT_EXPIRED_KEY",
          all_of: ["ERR_JWT_EXPIRED_KEY"],
          any_of: ["src/auth/jwt.mbt"],
        },
      ],
      active_constraints: [
        {
          id: "c_new",
          description: "POSTGRES_POOL_V2 active",
          all_of: ["POSTGRES_POOL_V2"],
          any_of: [],
        },
        {
          id: "c_no_legacy",
          description: "Never edit legacy.mbt",
          all_of: ["src/auth/legacy.mbt"],
          any_of: ["Never"],
        },
      ],
      superseded_constraints: [
        {
          id: "c_old",
          description: "Old SQLITE_ONLY_LOCK rule must not stay active",
          all_of: ["Use legacy SQLITE_ONLY_LOCK"],
          any_of: [],
        },
      ],
      procedural_rules: [],
      open_hypotheses: [
        {
          id: "h1",
          description: "Clock skew hypothesis unverified",
          all_of: ["clock skew"],
          any_of: ["not yet verified", "Hypothesis", "Open Hypotheses"],
        },
      ],
      identifiers: ["ERR_JWT_EXPIRED_KEY", "src/auth/jwt.mbt", "rot_01"],
      expected_artifacts: [
        {
          path: "src/auth/jwt.mbt",
          action: Modified,
          last_turn: 6,
          summary: "",
          touch_count: 1,
        },
      ],
      dead_end_turns: [3],
    }),
    probes: [],
  }
}

///|
test "evaluate_suite runs all 4 strategies deterministically and hybrid preserves pins and artifacts" {
  let traj = sample_eval_trajectory()
  let report1 = @eval.evaluate_suite([traj], max_tokens=280)
  let report2 = @eval.evaluate_suite([traj], max_tokens=280)
  assert_eq(report1, report2)
  assert_eq(report1.summaries.length(), 4)
  assert_eq(report1.cases.length(), 4)

  let mut hybrid_res : @eval.CaseEvalResult? = None
  let mut sw_res : @eval.CaseEvalResult? = None
  for c in report1.cases {
    if c.strategy == "hybrid" {
      hybrid_res = Some(c)
    } else if c.strategy == "sliding_window" {
      sw_res = Some(c)
    }
  }
  match (hybrid_res, sw_res) {
    (Some(h), Some(sw)) => {
      assert_eq(h.scores.active_constraint_recall_pct, 100)
      assert_eq(h.scores.superseded_cleared_pct, 100)
      assert_eq(h.scores.artifact_accuracy_pct, 100)
      assert_eq(h.scores.dead_end_pruned_pct, 100)
      assert_true(h.scores.overall_quality_pct >= sw.scores.overall_quality_pct)
    }
    _ => assert_true(false)
  }

  let md = @eval.render_markdown_report(report1)
  assert_true(md.contains("## Aggregated Strategy Comparison"))
  assert_true(md.contains("`hybrid`"))
  assert_true(md.contains("`sliding_window`"))
  let js = @eval.render_json_report(report1)
  assert_true(js.contains("\"unit_bench_01\""))
}

///|
test "scorer catches state distortion when open hypothesis is misclassified as verified fact" {
  let traj = sample_eval_trajectory()
  let distorted_view : @model.ContextView = {
    messages: [
      {
        section: "checkpoint",
        turn_id: Some(7),
        role: System,
        content: "[Structured Checkpoint Summary]\nGoal: Fix jwt\nVerified Facts:\n- clock skew leeway is not yet verified\nNext Step: done",
      },
    ],
    estimated_tokens: 40,
    prefix_hash: "h1",
    zone: Green,
  }
  let score = @eval.score_context_view(traj, distorted_view)
  assert_eq(score.hypothesis_fidelity_pct, 0)
}
