///|
/// Minimal 3-step native MoonBit Agent loop integration example.
/// Run with: `moon run examples/mini_agent`
fn main {
  let estimator = @token.HeuristicEstimator::default()
  let summarizer = @strategy.RuleBasedSummarizer::default()

  // Step 1: Initialize the ContextEngine with standing constraints & budgets.
  let engine = @protocol.ContextEngine::new(
    "You are a MoonBit coding agent.",
    initial_constraints=[
      @model.Constraint::new(
        "c_no_legacy",
        Prohibition,
        "Never modify auth_legacy.mbt",
        priority=100,
      ),
      @model.Constraint::new(
        "c_run_test",
        ProceduralRule,
        "Run moon test after every edit",
        priority=90,
      ),
    ],
    config=@protocol.EngineConfig::default(max_tokens=450),
  )

  // Step 2: Export tool schemas to pass alongside your domain tools to the LLM.
  let compact_tools = engine.tool_schemas()
  println(
    "[mini_agent] Registered compact tools schema bytes: \{compact_tools.stringify().length()}",
  )

  // Step 3: Run the agent loop — build_context -> handle_tool_call -> enforce_guardrails.
  let scripted_turns : Array[@model.Turn] = [
    @model.Turn::user(1, "Fix signature check in src/auth.mbt"),
    @model.Turn::tool(2, [
      {
        call_id: "c1",
        tool_name: "read_file",
        content: "pub fn verify_token(sig : String) -> Bool { sig.length() > 0 }",
        is_error: false,
        file_path: Some("src/auth.mbt"),
        artifact_action: Some(Read),
      },
    ]),
    @model.Turn::assistant(
      3,
      "Investigated cache layer and ruled out cache staleness.",
      tool_calls=[
        {
          id: "tc_fold_1",
          name: "fold_branch",
          arguments: "{\"from_turn\":2,\"to_turn\":3,\"conclusion\":\"Read src/auth.mbt; ruled out cache staleness\"}",
        },
      ],
    ),
    @model.Turn::tool(4, [
      {
        call_id: "c2",
        tool_name: "edit_file",
        content: "Updated verify_token in src/auth.mbt to compare HMAC digest.",
        is_error: false,
        file_path: Some("src/auth.mbt"),
        artifact_action: Some(Modified),
      },
    ]),
  ]

  for turn in scripted_turns {
    engine.append_turn(turn)
    for call in turn.tool_calls {
      if @protocol.is_compact_tool(call.name) {
        let outcome = engine.handle_tool_call(call, estimator)
        println(
          "[mini_agent] Compact tool '\{call.name}' -> \{outcome.status}: \{outcome.message}",
        )
      }
    }
    let events = engine.enforce_guardrails(estimator, summarizer)
    for ev in events {
      println(
        "[mini_agent] Guardrail [t\{ev.turn_id}] \{ev.action}: \{ev.tokens_before} -> \{ev.tokens_after}",
      )
    }
    let view = engine.build_context(estimator)
    println(
      "[mini_agent] Turn \{turn.id} view ready: ~\{view.estimated_tokens} tokens, messages=\{view.messages.length()}",
    )
  }

  let metrics = engine.metrics(estimator)
  println(
    "[mini_agent] Done. Peak=~\{metrics.peak_tokens} tokens, active_pins=\{metrics.active_pin_count}, tracked_artifacts=\{metrics.artifact_count}",
  )
}
