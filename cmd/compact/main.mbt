///|
fn parse_positive_int(s : String, fallback : Int32) -> Int32 {
  if s.is_empty() {
    return fallback
  }
  let mut acc : Int32 = 0
  for ch in s {
    if ch < '0' || ch > '9' {
      return fallback
    }
    acc = acc * 10 + (ch.to_int() - '0'.to_int())
  }
  if acc > 0 {
    acc
  } else {
    fallback
  }
}

///|
fn print_usage() -> Unit {
  println("moonbit-context-compact v\{@lib.version()}")
  println("")
  println("Usage:")
  println(
    "  compact demo                                         Run built-in interactive scenario demo",
  )
  println(
    "  compact tools                                        Print OpenAI-compatible tool JSON schemas",
  )
  println(
    "  compact run <file> [--from-pi] [--strategy hybrid|sliding|free_summary] [--max-tokens N] [--json]",
  )
  println(
    "  compact import-pi <session.jsonl> [-o <out.json>]    Convert a pi-agent JSONL session to Trajectory JSON",
  )
  println(
    "  compact eval [dir|file] [--max-tokens N] [--format md|json] [--from-swe-smith|--from-longmemeval] [--limit N] [--online] [--runs K] [--save-transcripts <file>] [-o <out>]",
  )
  println(
    "  compact live-demo                                    Run a real LLM call using OPENAI_API_KEY/BASE_URL/MODEL",
  )
  println(
    "  compact serve                                        Run JSON-lines stdio server for external harnesses",
  )
}

///|
fn repeat_line(s : String, times : Int32) -> String {
  let buf = StringBuilder()
  let mut i = 0
  while i < times {
    buf.write_string(s)
    i += 1
  }
  buf.to_string()
}

///|
fn run_builtin_demo() -> Unit {
  let est = @token.HeuristicEstimator::default()
  let summarizer = @strategy.RuleBasedSummarizer::default()
  let cfg : @protocol.EngineConfig = {
    max_tokens: 340,
    soft_ratio_pct: 50,
    hard_ratio_pct: 80,
    target_ratio_pct: 65,
    min_compact_interval: 3,
    keep_recent_turns: 2,
    pin_budget_ratio_pct: 25,
    l1: {
      offload_char_threshold: 220,
      offload_min_age_turns: 1,
      mask_min_age_turns: 4,
      mask_batch_size: 1,
      keep_recent_turns: 1,
      preview_chars: 70,
    },
  }
  let engine = @protocol.ContextEngine::new(
    "You are a disciplined coding agent.",
    initial_constraints=[
      @model.Constraint::new(
        "c_no_schema",
        Prohibition,
        "Never alter database schema or edit auth_legacy.mbt",
        priority=100,
      ),
      @model.Constraint::new(
        "c_old_store",
        ProceduralRule,
        "Use SQLite for session cache",
        priority=60,
      ),
    ],
    config=cfg,
  )

  let big_test_log = "Running 48 auth integration tests...\n" +
    repeat_line("  ok test_auth_case_passed\n", 28) +
    "FAILED src/auth/verify_token.mbt:142 ERR_TOKEN_SIG invalid HMAC digest\n"

  engine.append_turn(
    @model.Turn::user(
      1, "Fix ERR_TOKEN_SIG in src/auth/verify_token.mbt without changing DB schema.",
    ),
  )
  engine.append_turn(
    @model.Turn::tool(2, [
      {
        call_id: "c1",
        tool_name: "run_test",
        content: big_test_log,
        is_error: true,
        file_path: None,
        artifact_action: None,
      },
    ]),
  )
  engine.append_turn(
    @model.Turn::assistant(3, "Checking Redis cache TTL as possible cause."),
  )
  engine.append_turn(
    @model.Turn::assistant(
      4, "Confirmed Redis cache is unrelated; rolling back cache debug logs.",
    ),
  )

  // Mid-session requirement change: supersede old SQLite rule cleanly.
  engine.supersede_constraint(
    "c_old_store",
    @model.Constraint::new(
      "c_new_store",
      ProceduralRule,
      "Use in-memory Map instead of SQLite",
      priority=85,
      added_at_turn=5,
    ),
  )
  engine.append_turn(
    @model.Turn::tool(5, [
      {
        call_id: "c2",
        tool_name: "edit_file",
        content: "Updated verify_token digest comparison in src/auth/verify_token.mbt",
        is_error: false,
        file_path: Some("src/auth/verify_token.mbt"),
        artifact_action: Some(Modified),
      },
    ]),
  )
  engine.append_turn(
    @model.Turn::assistant(
      6, "Suspect rotating key fallback might still fail for legacy tokens; need integration check.",
    ),
  )

  let raw_tokens = {
    let mut sum = est.estimate_text(engine.system_prompt)
    for t in engine.raw_turns {
      sum += @token.estimate_turn(est, t)
    }
    sum
  }

  // 1) Model proactively folds dead-end Redis cache branch (t3-t4).
  let fold_res = engine.handle_tool_call(
    {
      id: "tc_fold",
      name: "fold_branch",
      arguments: "{\"from_turn\":3,\"to_turn\":4,\"conclusion\":\"Redis cache ruled out; root cause is in verify_token.mbt\"}",
    },
    est,
  )
  // 2) Guardrail offloads large test log and checks watermark.
  let _ = engine.enforce_guardrails(est, summarizer)
  // 3) Model retrieves lossless slice of offloaded test log when needed.
  let read_res = engine.handle_tool_call(
    {
      id: "tc_read",
      name: "read_offloaded",
      arguments: "{\"ref_id\":\"obs_t2_c1\",\"offset\":0,\"limit\":80}",
    },
    est,
  )

  let final_view = engine.build_context(est)
  let metrics = engine.metrics(est)
  let saved_pct = if raw_tokens > 0 {
    (raw_tokens - final_view.estimated_tokens) * 100 / raw_tokens
  } else {
    0
  }

  println("=== moonbit-context-compact demo ===")
  println(
    "Raw turns: \{engine.raw_turns.length()} | Raw tokens: ~\{raw_tokens} -> Compacted: ~\{final_view.estimated_tokens} (saved \{saved_pct}%)",
  )
  println("Model fold_branch: \{fold_res.status} — \{fold_res.message}")
  println("Model read_offloaded: \{read_res.status} — \{read_res.message}")
  println(
    "Active pins: \{metrics.active_pin_count} | Tracked artifacts: \{metrics.artifact_count} | L1 ops: \{metrics.l1_ops_count} | L2 ops: \{metrics.l2_ops_count} | L3 ops: \{metrics.l3_ops_count}",
  )
  println("")
  println("--- Event Timeline ---")
  for ev in engine.events {
    println(
      "  [t\{ev.turn_id}] \{ev.action}: \{ev.tokens_before} -> \{ev.tokens_after} tokens (\{ev.detail})",
    )
  }
  println("")
  println("--- Final Context View ---")
  for msg in final_view.messages {
    println("[\{msg.section}] \{msg.content}")
  }
}

///|
fn run_trajectory_report(
  traj : @model.Trajectory,
  strategy_name : String,
  max_tokens : Int32,
  json_output : Bool,
) -> Unit {
  let est = @token.HeuristicEstimator::default()
  let summarizer = @strategy.RuleBasedSummarizer::default()
  let mut raw_tokens = est.estimate_text(traj.system_prompt)
  for t in traj.turns {
    raw_tokens += @token.estimate_turn(est, t)
  }

  if strategy_name == "sliding" {
    let view = @strategy.run_sliding_window(
      traj.system_prompt,
      traj.turns,
      est,
      max_tokens,
    )
    if json_output {
      println(@json.to_json(view).stringify())
    } else {
      println("Trajectory: \{traj.id} (\{traj.title}) | Strategy: sliding")
      println(
        "Tokens: ~\{raw_tokens} -> ~\{view.estimated_tokens} | Messages: \{view.messages.length()}",
      )
      for msg in view.messages {
        println("[\{msg.section}] \{msg.content}")
      }
    }
    return
  }

  if strategy_name == "free_summary" {
    let view = @strategy.run_free_summary(
      traj.system_prompt,
      traj.turns,
      est,
      max_tokens,
    )
    if json_output {
      println(@json.to_json(view).stringify())
    } else {
      println("Trajectory: \{traj.id} (\{traj.title}) | Strategy: free_summary")
      println(
        "Tokens: ~\{raw_tokens} -> ~\{view.estimated_tokens} | Messages: \{view.messages.length()}",
      )
      for msg in view.messages {
        println("[\{msg.section}] \{msg.content}")
      }
    }
    return
  }

  // Default: hybrid L0-L3 engine stepping turn by turn.
  let cfg = @protocol.EngineConfig::default(max_tokens~)
  let engine = @protocol.ContextEngine::new(
    traj.system_prompt,
    initial_constraints=traj.initial_constraints,
    config=cfg,
  )
  for turn in traj.turns {
    engine.append_turn(turn)
    for call in turn.tool_calls {
      if @protocol.is_compact_tool(call.name) {
        let _ = engine.handle_tool_call(call, est)
      }
    }
    let _ = engine.enforce_guardrails(est, summarizer)
    let _ = engine.build_context(est)
  }
  let final_view = engine.peek_context(est)
  let metrics = engine.metrics(est)
  if json_output {
    let out : Map[String, Json] = Map([])
    out["trajectory_id"] = Json::string(traj.id)
    out["strategy"] = Json::string("hybrid")
    out["raw_tokens"] = Json::number(raw_tokens.to_double())
    out["metrics"] = @json.to_json(metrics)
    out["events"] = @json.to_json(engine.events)
    out["view"] = @json.to_json(final_view)
    println(Json::object(out).stringify())
  } else {
    let saved_pct = if raw_tokens > 0 {
      (raw_tokens - final_view.estimated_tokens) * 100 / raw_tokens
    } else {
      0
    }
    println("Trajectory: \{traj.id} (\{traj.title}) | Strategy: hybrid")
    println(
      "Tokens: ~\{raw_tokens} -> ~\{final_view.estimated_tokens} (saved \{saved_pct}%) | Peak: ~\{metrics.peak_tokens} | Prefix invalidations: \{metrics.prefix_invalidations}",
    )
    println(
      "Active pins: \{metrics.active_pin_count} | Tracked artifacts: \{metrics.artifact_count} | Events: \{engine.events.length()}",
    )
    for ev in engine.events {
      println(
        "  [t\{ev.turn_id}] \{ev.action}: \{ev.tokens_before} -> \{ev.tokens_after} (\{ev.detail})",
      )
    }
    println("")
    for msg in final_view.messages {
      println("[\{msg.section}] \{msg.content}")
    }
  }
}

///|
async fn run_live_demo() -> Unit {
  let cfg = match @adapter.OpenAIConfig::from_env() {
    Ok(c) => c
    Err(msg) => {
      println("live-demo requires OpenAI-compatible credentials:")
      println("  \{msg}")
      println(
        "Example: OPENAI_API_KEY=... OPENAI_BASE_URL=https://api.openai.com/v1 OPENAI_MODEL=gpt-4o-mini moon run cmd/compact -- live-demo",
      )
      return
    }
  }
  let est = @token.HeuristicEstimator::default()
  let engine = @protocol.ContextEngine::new(
    "You are a disciplined coding agent. When context budget is high and an exploration branch is finished, prefer calling fold_branch.",
    initial_constraints=[
      @model.Constraint::new(
        "c_no_schema",
        Prohibition,
        "Never alter database schema or edit auth_legacy.mbt",
        priority=100,
      ),
    ],
    config=@protocol.EngineConfig::default(max_tokens=420),
  )
  engine.append_turn(
    @model.Turn::user(
      1, "Fix ERR_TOKEN_SIG in src/auth/verify_token.mbt without touching auth_legacy.mbt.",
    ),
  )
  engine.append_turn(
    @model.Turn::assistant(2, "Checking Redis cache TTL for stale entries."),
  )
  engine.append_turn(
    @model.Turn::assistant(
      3, "Confirmed Redis cache is unrelated; rolling back cache logs.",
    ),
  )
  engine.append_turn(
    @model.Turn::tool(4, [
      {
        call_id: "c1",
        tool_name: "edit_file",
        content: "Updated verify_token in src/auth/verify_token.mbt.",
        is_error: false,
        file_path: Some("src/auth/verify_token.mbt"),
        artifact_action: Some(Modified),
      },
    ]),
  )
  engine.append_turn(
    @model.Turn::user(
      5, "Before continuing, fold the finished Redis exploration branch (turns 2-3) using fold_branch if appropriate.",
    ),
  )

  let view = engine.build_context(est)
  let zone_label = match view.zone {
    Green => "Green"
    Yellow => "Yellow"
    Red => "Red"
  }
  println(
    "[live-demo] Calling \{cfg.model} at \{cfg.base_url} (context ~\{view.estimated_tokens} tokens, zone=\{zone_label})...",
  )
  match
    @adapter.chat_completion(
      cfg,
      view.messages,
      tools=Some(engine.tool_schemas()),
    ) {
    Err(err) => println("[live-demo] Chat request failed: \{err}")
    Ok(res) => {
      if res.content.length() > 0 {
        println("[live-demo] Model text: \{res.content}")
      }
      if res.tool_calls.is_empty() {
        println("[live-demo] Model returned no tool calls.")
      } else {
        for call in res.tool_calls {
          let outcome = engine.handle_tool_call(call, est)
          println(
            "[live-demo] Executed \{call.name} -> \{outcome.status}: \{outcome.message}",
          )
        }
      }
      let (summary, used_llm) = @adapter.summarize_with_openai(
        cfg,
        engine.raw_turns,
        engine.pins.active_constraints(),
        None,
      )
      println("[live-demo] Structured summary (used_llm=\{used_llm}):")
      println(@strategy.render_structured_summary(summary))
    }
  }
}

///|
async fn run_serve_loop() -> Unit {
  let sess = @protocol.ServeSession::new()
  for ;; {
    let line_opt = @stdio.stdin.text.read_line() catch { _ => None }
    match line_opt {
      None => break
      Some(raw) => {
        let trimmed = raw.trim().to_owned()
        if trimmed.is_empty() {
          continue
        }
        let resp = sess.handle_json_line(trimmed)
        @stdio.stdout.text.write_string(resp + "\n") catch {
          _ => break
        }
      }
    }
  }
}

///|
async fn load_eval_trajectories(
  path : String,
  from_swe_smith : Bool,
  from_longmemeval : Bool,
  limit : Int32,
) -> Result[Array[@model.Trajectory], String] {
  let dir_entries : Array[String]? = Some(@fs.readdir(path, sort=true)) catch {
    _ => None
  }
  match dir_entries {
    Some(entries) => {
      let out : Array[@model.Trajectory] = []
      for name in entries {
        if !name.has_suffix(".json") && !name.has_suffix(".jsonl") {
          continue
        }
        let full = if path.has_suffix("/") {
          "\{path}\{name}"
        } else {
          "\{path}/\{name}"
        }
        let raw = @fs.read_text(full) catch {
          e => return Err("Error reading '\{full}': \{e}")
        }
        if from_swe_smith || name.contains("swe_smith") {
          let imported = @adapter.import_swe_smith_json(raw, limit~) catch {
            e => return Err("Error parsing SWE-smith '\{full}': \{e}")
          }
          for t in imported.trajectories {
            out.push(t)
          }
        } else if from_longmemeval || name.contains("longmemeval") {
          let imported = @adapter.import_longmemeval_json(raw, limit~) catch {
            e => return Err("Error parsing LongMemEval '\{full}': \{e}")
          }
          for t in imported.trajectories {
            out.push(t)
          }
        } else if name.has_suffix(".jsonl") {
          out.push(@adapter.import_pi_session_jsonl(raw).trajectory)
        } else {
          let traj = @model.Trajectory::from_json_string(raw) catch {
            e => return Err("Error parsing trajectory '\{full}': \{e}")
          }
          out.push(traj)
        }
      }
      Ok(out)
    }
    None => {
      let raw = @fs.read_text(path) catch {
        e => return Err("Error reading '\{path}': \{e}")
      }
      if from_swe_smith || path.contains("swe_smith") {
        let imported = @adapter.import_swe_smith_json(raw, limit~) catch {
          e => return Err("Error parsing SWE-smith '\{path}': \{e}")
        }
        Ok(imported.trajectories)
      } else if from_longmemeval || path.contains("longmemeval") {
        let imported = @adapter.import_longmemeval_json(raw, limit~) catch {
          e => return Err("Error parsing LongMemEval '\{path}': \{e}")
        }
        Ok(imported.trajectories)
      } else if path.has_suffix(".jsonl") {
        Ok([@adapter.import_pi_session_jsonl(raw).trajectory])
      } else {
        let traj = @model.Trajectory::from_json_string(raw) catch {
          e => return Err("Error parsing trajectory '\{path}': \{e}")
        }
        Ok([traj])
      }
    }
  }
}

///|
async fn build_online_free_summary_view(
  cfg : @adapter.OpenAIConfig,
  traj : @model.Trajectory,
  max_tokens : Int32,
  est : @token.HeuristicEstimator,
) -> @model.ContextView {
  let raw_view = @strategy.run_sliding_window(
    traj.system_prompt,
    traj.turns,
    est,
    0,
  )
  if max_tokens <= 0 || raw_view.estimated_tokens * 100 < max_tokens * 80 {
    return raw_view
  }
  let keep_recent : Int32 = 4
  let split = if traj.turns.length() > keep_recent {
    traj.turns.length() - keep_recent
  } else {
    0
  }
  let earlier : Array[@model.Turn] = []
  let mut i = 0
  while i < split {
    earlier.push(traj.turns[i])
    i += 1
  }
  let (summary_text, _) = @adapter.summarize_free_text_with_openai(cfg, earlier)

  let msgs : Array[@model.ViewMessage] = []
  let prefix_parts : Array[String] = []
  if traj.system_prompt.length() > 0 {
    msgs.push({
      section: "system",
      turn_id: None,
      role: System,
      content: traj.system_prompt,
    })
    prefix_parts.push(traj.system_prompt)
  }
  if split > 0 {
    msgs.push({
      section: "summary",
      turn_id: None,
      role: System,
      content: summary_text,
    })
    prefix_parts.push(summary_text)
  }
  let mut k = split
  while k < traj.turns.length() {
    let t = traj.turns[k]
    let tail_view = @strategy.run_sliding_window("", [t], est, 0)
    for m in tail_view.messages {
      msgs.push(m)
    }
    k += 1
  }
  let est_tokens = @token.estimate_view_messages(est, msgs)
  {
    messages: msgs,
    estimated_tokens: est_tokens,
    prefix_hash: @strategy.prefix_hash(prefix_parts),
    zone: @strategy.classify_zone(est_tokens, max_tokens),
  }
}

///|
async fn build_online_hybrid_view(
  cfg : @adapter.OpenAIConfig,
  traj : @model.Trajectory,
  max_tokens : Int32,
  est : @token.HeuristicEstimator,
) -> @model.ContextView {
  let engine = @protocol.ContextEngine::new(
    traj.system_prompt,
    initial_constraints=traj.initial_constraints,
    config=@protocol.EngineConfig::default(max_tokens~),
  )
  let rule_sum = @strategy.RuleBasedSummarizer::default()
  for turn in traj.turns {
    engine.append_turn(turn)
    for call in turn.tool_calls {
      if @protocol.is_compact_tool(call.name) {
        let _ = engine.handle_tool_call(call, est)
      }
    }
    let _ = engine.enforce_guardrails(est, rule_sum)
  }

  // If compaction triggered (checkpoint present), upgrade the latest checkpoint
  // using the same live LLM for a fair apples-to-apples comparison with free_summary.
  let mut latest_cp_idx : Int32 = -1
  let mut latest_cp_turn : Int32 = 0
  let mut idx = 0
  for op in engine.ops {
    match op {
      Checkpoint(up_to_turn~, ..) =>
        if up_to_turn >= latest_cp_turn {
          latest_cp_turn = up_to_turn
          latest_cp_idx = idx
        }
      _ => ()
    }
    idx += 1
  }
  if latest_cp_idx >= 0 && latest_cp_turn > 0 {
    let earlier : Array[@model.Turn] = []
    for t in traj.turns {
      if t.id <= latest_cp_turn {
        earlier.push(t)
      }
    }
    let (llm_summary, _) = @adapter.summarize_with_openai(
      cfg,
      earlier,
      engine.pins.active_constraints(),
      None,
    )
    engine.ops[latest_cp_idx] = Checkpoint(
      up_to_turn=latest_cp_turn,
      summary=llm_summary,
    )
  }

  engine.peek_context(est)
}

///|
async fn run_online_eval(
  trajectories : Array[@model.Trajectory],
  max_tokens : Int32,
  runs_per_probe : Int32,
  format : String,
  out_path : String?,
  save_transcripts : String?,
) -> Unit {
  let cfg = match @adapter.OpenAIConfig::from_env() {
    Ok(c) => c
    Err(msg) => {
      println("Online eval requires OpenAI-compatible env vars: \{msg}")
      return
    }
  }
  let est = @token.HeuristicEstimator::default()
  let strategies = ["free_summary", "hybrid"]
  let results : Array[@eval.OnlineProbeResult] = []
  let sum_cap : Int32 = if max_tokens / 2 < 256 {
    256
  } else if max_tokens / 2 > 768 {
    768
  } else {
    max_tokens / 2
  }
  let sum_cfg : @adapter.OpenAIConfig = {
    ..cfg,
    max_tokens: sum_cap,
    temperature: 0.0,
  }
  let probe_cfg : @adapter.OpenAIConfig = {
    ..cfg,
    max_tokens: 256,
    temperature: 0.2,
  }

  for traj in trajectories {
    if traj.probes.is_empty() {
      continue
    }
    let raw_tokens = @strategy.run_sliding_window(
        traj.system_prompt,
        traj.turns,
        est,
        0,
      ).estimated_tokens

    let free_view = build_online_free_summary_view(
      sum_cfg, traj, max_tokens, est,
    )
    let hybrid_view = build_online_hybrid_view(sum_cfg, traj, max_tokens, est)

    for strat in strategies {
      let view = if strat == "free_summary" { free_view } else { hybrid_view }
      for probe in traj.probes {
        let probe_msgs = @eval.build_probe_messages(view, probe)
        let trials : Array[@eval.OnlineProbeTrial] = []
        let mut r_idx = 1
        while r_idx <= runs_per_probe {
          match @adapter.chat_completion(probe_cfg, probe_msgs) {
            Ok(resp) => {
              let (passed, reason) = @eval.grade_probe_response(
                probe,
                resp.content,
              )
              trials.push({
                trial_idx: r_idx,
                passed,
                reason,
                response: resp.content,
              })
            }
            Err(err_msg) =>
              trials.push({
                trial_idx: r_idx,
                passed: false,
                reason: "api_error: \{err_msg}",
                response: "",
              })
          }
          r_idx += 1
        }
        results.push(
          @eval.build_online_probe_result(
            traj.id,
            probe,
            strat,
            raw_tokens,
            view.estimated_tokens,
            trials,
          ),
        )
      }
    }
  }

  let report = @eval.aggregate_online_report(
    cfg.model,
    runs_per_probe,
    max_tokens,
    strategies,
    results,
  )
  match save_transcripts {
    Some(tp) => {
      let _ = Ok(@fs.write_text(tp, @eval.render_online_json_report(report))) catch {
        e => {
          println("Warning: failed saving transcripts to '\{tp}': \{e}")
          Err("")
        }
      }
    }
    None => ()
  }
  let rendered = if format == "json" {
    @eval.render_online_json_report(report)
  } else {
    @eval.render_online_markdown_report(report)
  }
  match out_path {
    Some(target) => {
      let write_res : Result[Unit, String] = Ok(
        @fs.write_text(target, rendered),
      ) catch {
        e => Err("Error writing '\{target}': \{e}")
      }
      match write_res {
        Ok(_) => println("Saved online eval report -> \{target}")
        Err(msg) => println(msg)
      }
    }
    None => println(rendered)
  }
}

///|
async fn main {
  let args = @env.args()
  if args.length() < 2 {
    print_usage()
    return
  }
  let subcmd = args[1]
  match subcmd {
    "demo" => run_builtin_demo()
    "live-demo" => run_live_demo()
    "tools" =>
      println(@protocol.compact_tool_schemas_json().stringify(indent=2))
    "serve" => run_serve_loop()
    "import-pi" => {
      if args.length() < 3 {
        println("Error: missing pi-agent .jsonl session path.")
        print_usage()
        return
      }
      let path = args[2]
      let mut out_path : String? = None
      let mut i = 3
      while i < args.length() {
        if (args[i] == "-o" || args[i] == "--out") && i + 1 < args.length() {
          out_path = Some(args[i + 1])
          i += 2
        } else {
          i += 1
        }
      }
      let raw = @fs.read_text(path) catch {
        e => {
          println("Error reading '\{path}': \{e}")
          return
        }
      }
      let imported = @adapter.import_pi_session_jsonl(raw)
      let json_str = @json.to_json(imported.trajectory).stringify(indent=2)
      match out_path {
        Some(target) => {
          let write_res = Ok(@fs.write_text(target, json_str)) catch {
            e => Err("Error writing '\{target}': \{e}")
          }
          match write_res {
            Ok(_) =>
              println(
                "Imported \{imported.stats.imported_turns} turns (from \{imported.stats.total_lines} lines, \{imported.stats.compaction_entries_seen} pi compactions) -> \{target}",
              )
            Err(msg) => println(msg)
          }
        }
        None => println(json_str)
      }
    }
    "eval" => {
      let mut path = "examples/benchmarks"
      let mut max_tokens : Int32 = 1200
      let mut format = "md"
      let mut from_swe_smith = false
      let mut from_longmemeval = false
      let mut online = false
      let mut runs_per_probe : Int32 = 3
      let mut limit : Int32 = 0
      let mut out_path : String? = None
      let mut save_transcripts : String? = None
      let mut i = 2
      if i < args.length() && !args[i].has_prefix("--") && args[i] != "-o" {
        path = args[i]
        i += 1
      }
      while i < args.length() {
        let flag = args[i]
        if flag == "--max-tokens" && i + 1 < args.length() {
          max_tokens = parse_positive_int(args[i + 1], 1200)
          i += 2
        } else if flag == "--format" && i + 1 < args.length() {
          format = args[i + 1]
          i += 2
        } else if flag == "--json" {
          format = "json"
          i += 1
        } else if flag == "--from-swe-smith" {
          from_swe_smith = true
          i += 1
        } else if flag == "--from-longmemeval" {
          from_longmemeval = true
          i += 1
        } else if flag == "--online" {
          online = true
          i += 1
        } else if flag == "--runs" && i + 1 < args.length() {
          runs_per_probe = parse_positive_int(args[i + 1], 3)
          i += 2
        } else if flag == "--save-transcripts" && i + 1 < args.length() {
          save_transcripts = Some(args[i + 1])
          i += 2
        } else if flag == "--limit" && i + 1 < args.length() {
          limit = parse_positive_int(args[i + 1], 0)
          i += 2
        } else if (flag == "-o" || flag == "--out") && i + 1 < args.length() {
          out_path = Some(args[i + 1])
          i += 2
        } else {
          i += 1
        }
      }
      let trajectories = match
        load_eval_trajectories(path, from_swe_smith, from_longmemeval, limit) {
        Ok(ts) => ts
        Err(msg) => {
          println(msg)
          return
        }
      }
      if trajectories.is_empty() {
        println("No benchmark trajectories found at '\{path}'.")
        return
      }
      if online {
        run_online_eval(
          trajectories, max_tokens, runs_per_probe, format, out_path, save_transcripts,
        )
        return
      }
      let report = @eval.evaluate_suite(trajectories, max_tokens~)
      let rendered = if format == "json" {
        @eval.render_json_report(report)
      } else {
        @eval.render_markdown_report(report)
      }
      match out_path {
        Some(target) => {
          let write_res : Result[Unit, String] = Ok(
            @fs.write_text(target, rendered),
          ) catch {
            e => Err("Error writing '\{target}': \{e}")
          }
          match write_res {
            Ok(_) =>
              println(
                "Evaluated \{report.dataset_count} trajectories -> \{target}",
              )
            Err(msg) => println(msg)
          }
        }
        None => println(rendered)
      }
    }
    "run" => {
      if args.length() < 3 {
        println("Error: missing trajectory file path.")
        print_usage()
        return
      }
      let path = args[2]
      let mut strategy_name = "hybrid"
      let mut max_tokens : Int32 = 1200
      let mut json_output = false
      let mut from_pi = path.has_suffix(".jsonl")
      let mut i = 3
      while i < args.length() {
        let flag = args[i]
        if flag == "--strategy" && i + 1 < args.length() {
          strategy_name = args[i + 1]
          i += 2
        } else if flag == "--max-tokens" && i + 1 < args.length() {
          max_tokens = parse_positive_int(args[i + 1], 1200)
          i += 2
        } else if flag == "--json" {
          json_output = true
          i += 1
        } else if flag == "--from-pi" {
          from_pi = true
          i += 1
        } else {
          i += 1
        }
      }
      let raw = @fs.read_text(path) catch {
        e => {
          println("Error reading '\{path}': \{e}")
          return
        }
      }
      let traj = if from_pi {
        @adapter.import_pi_session_jsonl(raw).trajectory
      } else {
        @model.Trajectory::from_json_string(raw) catch {
          e => {
            println("Error parsing trajectory JSON: \{e}")
            return
          }
        }
      }
      run_trajectory_report(traj, strategy_name, max_tokens, json_output)
    }
    _ => {
      println("Unknown subcommand: \{subcmd}")
      print_usage()
    }
  }
}
