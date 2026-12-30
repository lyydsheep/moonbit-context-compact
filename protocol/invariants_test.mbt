///|
fn make_padding(n : Int32) -> String {
  let buf = StringBuilder()
  let mut i = 0
  while i < n {
    buf.write_string("token_pad ")
    i += 1
  }
  buf.to_string()
}

///|
fn build_engine_from_lengths(
  lengths : Array[Int32],
  max_tokens : Int32,
  superseded_old : Bool,
) -> @protocol.ContextEngine {
  let cfg : @protocol.EngineConfig = {
    max_tokens,
    soft_ratio_pct: 50,
    hard_ratio_pct: 80,
    target_ratio_pct: 65,
    min_compact_interval: 2,
    keep_recent_turns: 2,
    pin_budget_ratio_pct: 0,
    l1: {
      offload_char_threshold: 120,
      offload_min_age_turns: 1,
      mask_min_age_turns: 2,
      mask_batch_size: 1,
      keep_recent_turns: 1,
      preview_chars: 40,
    },
  }
  let engine = @protocol.ContextEngine::new(
    "System prompt",
    initial_constraints=[
      @model.Constraint::new("c_keep", Prohibition, "KEEP_ACTIVE_RULE_ALPHA"),
      @model.Constraint::new("c_old", ProceduralRule, "STALE_RULE_BETA"),
    ],
    config=cfg,
  )
  if superseded_old {
    engine.supersede_constraint(
      "c_old",
      @model.Constraint::new("c_new", ProceduralRule, "UPDATED_RULE_GAMMA"),
    )
  } else {
    engine.unpin_constraint("c_old")
  }
  let mut tid = 1
  for raw_len in lengths {
    let n = if raw_len < 0 { -raw_len } else { raw_len }
    let capped = n % 25 + 1
    let body = make_padding(capped)
    if tid % 2 == 1 {
      engine.append_turn(@model.Turn::user(tid, "step \{tid}: \{body}"))
    } else {
      engine.append_turn(
        @model.Turn::tool(tid, [
          {
            call_id: "call_\{tid}",
            tool_name: "edit_file",
            content: body,
            is_error: false,
            file_path: Some("src/file_\{tid % 3}.mbt"),
            artifact_action: Some(Modified),
          },
        ]),
      )
    }
    tid += 1
  }
  engine
}

///|
/// Invariant 1: Active pinned constraints never disappear across repeated
/// compactions, and superseded/unpinned constraints never leak back in.
test "quickcheck invariant 1: active constraints zero-loss and inactive zero-leak" {
  let est = @token.HeuristicEstimator::default()
  let summarizer = @strategy.RuleBasedSummarizer::default()
  @quickcheck.check(
    (input : (Array[Int32], Bool)) => {
      let (lens, superseded_old) = input
      let engine = build_engine_from_lengths(lens, 220, superseded_old)
      let _ = engine.enforce_guardrails(est, summarizer)
      let _ = engine.enforce_guardrails(est, summarizer)
      let view = engine.build_context(est)
      let mut pinned_block = ""
      for m in view.messages {
        if m.section == "pinned" {
          pinned_block = m.content
        }
      }
      let has_keep = pinned_block.contains("KEEP_ACTIVE_RULE_ALPHA")
      let no_stale = !pinned_block.contains("STALE_RULE_BETA")
      let has_new_if_sup = if superseded_old {
        pinned_block.contains("UPDATED_RULE_GAMMA")
      } else {
        true
      }
      has_keep && no_stale && has_new_if_sup
    },
    count=120,
    seed=20260101,
  )
}

///|
/// Invariant 2: ArtifactLedger remains 100% consistent with raw tool history
/// even after Red-zone checkpoints and branch folds.
test "quickcheck invariant 2: artifact ledger exact consistency after compaction" {
  let est = @token.HeuristicEstimator::default()
  let summarizer = @strategy.RuleBasedSummarizer::default()
  @quickcheck.check(
    (lens : Array[Int32]) => {
      let engine = build_engine_from_lengths(lens, 200, true)
      let expected = @strategy.extract_artifact_ledger(engine.raw_turns)
      let _ = engine.enforce_guardrails(est, summarizer)
      let actual = engine.artifact_ledger()
      let view = engine.build_context(est)
      let ledger_in_view = if expected.entries.is_empty() {
        true
      } else {
        let mut found = false
        for m in view.messages {
          if m.section == "artifact_ledger" && m.content == expected.render() {
            found = true
          }
        }
        found
      }
      actual == expected && ledger_in_view
    },
    count=120,
    seed=20260102,
  )
}

///|
/// Invariant 3: Identical inputs and configurations produce byte-identical views,
/// events, and metrics across independent runs.
test "quickcheck invariant 3: end-to-end determinism" {
  let est = @token.HeuristicEstimator::default()
  let summarizer = @strategy.RuleBasedSummarizer::default()
  @quickcheck.check(
    (lens : Array[Int32]) => {
      let e1 = build_engine_from_lengths(lens, 220, true)
      let e2 = build_engine_from_lengths(lens, 220, true)
      let ev1 = e1.enforce_guardrails(est, summarizer)
      let ev2 = e2.enforce_guardrails(est, summarizer)
      let v1 = e1.build_context(est)
      let v2 = e2.build_context(est)
      let m1 = e1.metrics(est)
      let m2 = e2.metrics(est)
      ev1 == ev2 && v1 == v2 && m1 == m2
    },
    count=100,
    seed=20260103,
  )
}

///|
/// Invariant 4: Red-zone fallback strictly reduces tokens or terminates cleanly
/// with `guardrail_floor_reached` without looping.
test "quickcheck invariant 4: red-zone fallback shrinks or hits floor cleanly" {
  let est = @token.HeuristicEstimator::default()
  let summarizer = @strategy.RuleBasedSummarizer::default()
  @quickcheck.check(
    (lens : Array[Int32]) => {
      if lens.length() < 5 {
        return true
      }
      let engine = build_engine_from_lengths(lens, 160, true)
      let mut prev_tokens = engine.peek_context(est).estimated_tokens
      let mut ok = true
      let mut round = 0
      while round < 4 {
        let evs = engine.enforce_guardrails(est, summarizer)
        if evs.is_empty() {
          break
        }
        let mut hit_floor = false
        for ev in evs {
          if ev.action == "guardrail_floor_reached" {
            hit_floor = true
          }
        }
        let cur_tokens = engine.peek_context(est).estimated_tokens
        if !hit_floor && cur_tokens > prev_tokens {
          ok = false
          break
        }
        prev_tokens = cur_tokens
        if hit_floor {
          break
        }
        round += 1
      }
      ok
    },
    count=100,
    seed=20260104,
  )
}

///|
/// Invariant 5: Every offloaded ref_id can be read back via `read_offloaded`
/// with 100% lossless fidelity across paged slices.
test "quickcheck invariant 5: read_offloaded tool call is 100% lossless" {
  let est = @token.HeuristicEstimator::default()
  let summarizer = @strategy.RuleBasedSummarizer::default()
  @quickcheck.check(
    (raw : String) => {
      let payload = raw + make_padding(30)
      let cfg : @protocol.EngineConfig = {
        max_tokens: 4000,
        soft_ratio_pct: 50,
        hard_ratio_pct: 80,
        target_ratio_pct: 65,
        min_compact_interval: 4,
        keep_recent_turns: 1,
        pin_budget_ratio_pct: 10,
        l1: {
          offload_char_threshold: 100,
          offload_min_age_turns: 1,
          mask_min_age_turns: 10,
          mask_batch_size: 1,
          keep_recent_turns: 1,
          preview_chars: 40,
        },
      }
      let engine = @protocol.ContextEngine::new("sys", config=cfg)
      engine.append_turn(
        @model.Turn::tool(1, [
          {
            call_id: "c1",
            tool_name: "run_test",
            content: payload,
            is_error: false,
            file_path: None,
            artifact_action: None,
          },
        ]),
      )
      engine.append_turn(@model.Turn::user(2, "next"))
      engine.append_turn(@model.Turn::user(3, "next2"))
      let _ = engine.enforce_guardrails(est, summarizer)

      // Read back through the model tool protocol in small chunks.
      let buf = StringBuilder()
      let mut offset = 0
      let page = 29
      let mut steps = 0
      while steps < 2000 {
        let out = engine.handle_tool_call(
          {
            id: "r_\{steps}",
            name: "read_offloaded",
            arguments: "{\"ref_id\":\"obs_t1_c1\",\"offset\":\{offset},\"limit\":\{page}}",
          },
          est,
        )
        if !out.ok {
          return false
        }
        match out.content {
          Some(chunk) => {
            if chunk.is_empty() {
              break
            }
            buf.write_string(chunk)
            offset += page
          }
          None => return false
        }
        steps += 1
      }
      buf.to_string() == payload
    },
    count=100,
    seed=20260105,
  )
}
