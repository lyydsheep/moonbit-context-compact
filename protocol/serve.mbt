///|
/// Pure JSON-lines session dispatcher backing `compact serve` for external
/// Agent Harnesses (e.g., pi-agent extensions, Python/TS agent loops).
pub struct ServeSession {
  mut engine : ContextEngine
  estimator : @token.HeuristicEstimator
  summarizer : @strategy.RuleBasedSummarizer
}

///|
pub fn ServeSession::new() -> ServeSession {
  {
    engine: ContextEngine::new(""),
    estimator: @token.HeuristicEstimator::default(),
    summarizer: @strategy.RuleBasedSummarizer::default(),
  }
}

///|
fn ok_response(op : String, payload : Array[(String, Json)]) -> String {
  let fields : Array[(String, Json)] = [
    ("ok", Json::boolean(true)),
    ("op", Json::string(op)),
  ]
  for pair in payload {
    fields.push(pair)
  }
  json_obj(fields).stringify()
}

///|
fn err_response(op : String, message : String) -> String {
  json_obj([
    ("ok", Json::boolean(false)),
    ("op", Json::string(op)),
    ("error", Json::string(message)),
  ]).stringify()
}

///|
/// Processes one JSON-line request and returns one JSON-line response.
pub fn ServeSession::handle_json_line(
  self : ServeSession,
  line : String,
) -> String {
  let parsed = Some(@json.parse(line)) catch { _ => None }
  let map = match parsed {
    Some(Object(m)) => m
    _ => return err_response("unknown", "Request must be a JSON object")
  }
  let op = match map.get("op") {
    Some(String(s)) => s
    _ => return err_response("unknown", "Missing string field 'op'")
  }

  match op {
    "tool_schemas" => ok_response(op, [("tools", self.engine.tool_schemas())])
    "init" => {
      let system_prompt = match map.get("system_prompt") {
        Some(String(s)) => s
        _ => ""
      }
      let max_tokens = match map.get("max_tokens") {
        Some(Number(n, ..)) => n.to_int()
        _ => 8000
      }
      let constraints : Array[@model.Constraint] = match
        map.get("constraints") {
        Some(j) =>
          @json.from_json(j) catch {
            _ => return err_response(op, "Invalid 'constraints' array")
          }
        None => []
      }
      let config = match map.get("config") {
        Some(j) =>
          @json.from_json(j) catch {
            _ => return err_response(op, "Invalid 'config' object")
          }
        None => EngineConfig::default(max_tokens~)
      }
      self.engine = ContextEngine::new(
        system_prompt,
        initial_constraints=constraints,
        config~,
      )
      ok_response(op, [("tools", self.engine.tool_schemas())])
    }
    "append_turn" =>
      match map.get("turn") {
        Some(j) => {
          let turn : @model.Turn = @json.from_json(j) catch {
            _ => return err_response(op, "Invalid 'turn' payload")
          }
          self.engine.append_turn(turn)
          ok_response(op, [
            (
              "turn_count",
              Json::number(self.engine.raw_turns.length().to_double()),
            ),
          ])
        }
        None => err_response(op, "Missing 'turn' field")
      }
    "pin_constraint" =>
      match map.get("constraint") {
        Some(j) => {
          let c : @model.Constraint = @json.from_json(j) catch {
            _ => return err_response(op, "Invalid 'constraint' payload")
          }
          self.engine.pin_constraint(c)
          ok_response(op, [
            (
              "active_pins",
              Json::number(
                self.engine.pins.active_constraints().length().to_double(),
              ),
            ),
          ])
        }
        None => err_response(op, "Missing 'constraint' field")
      }
    "supersede_constraint" => {
      let old_id = match map.get("old_id") {
        Some(String(s)) => s
        _ => return err_response(op, "Missing 'old_id' string")
      }
      match map.get("constraint") {
        Some(j) => {
          let c : @model.Constraint = @json.from_json(j) catch {
            _ => return err_response(op, "Invalid 'constraint' payload")
          }
          self.engine.supersede_constraint(old_id, c)
          ok_response(op, [
            (
              "active_pins",
              Json::number(
                self.engine.pins.active_constraints().length().to_double(),
              ),
            ),
          ])
        }
        None => err_response(op, "Missing 'constraint' field")
      }
    }
    "unpin_constraint" =>
      match map.get("id") {
        Some(String(id)) => {
          self.engine.unpin_constraint(id)
          ok_response(op, [
            (
              "active_pins",
              Json::number(
                self.engine.pins.active_constraints().length().to_double(),
              ),
            ),
          ])
        }
        _ => err_response(op, "Missing 'id' string")
      }
    "build_context" => {
      let view = self.engine.build_context(self.estimator)
      ok_response(op, [("view", @json.to_json(view))])
    }
    "tool_call" =>
      match map.get("call") {
        Some(j) => {
          let call : @model.ToolCall = @json.from_json(j) catch {
            _ => return err_response(op, "Invalid 'call' payload")
          }
          let outcome = self.engine.handle_tool_call(call, self.estimator)
          ok_response(op, [("outcome", @json.to_json(outcome))])
        }
        None => err_response(op, "Missing 'call' field")
      }
    "enforce_guardrails" => {
      let events = self.engine.enforce_guardrails(
        self.estimator,
        self.summarizer,
      )
      ok_response(op, [
        ("events", @json.to_json(events)),
        ("view", @json.to_json(self.engine.peek_context(self.estimator))),
      ])
    }
    "before_compact" => {
      // Designed for external harness hooks such as `pi.on("session_before_compact")`.
      let summary = self.summarizer.summarize(
        self.engine.raw_turns,
        self.engine.pins.active_constraints(),
        self.engine.latest_summary(),
      )
      let pin_sel = self.engine.pins.select_for_context(self.estimator, 0)
      let ledger_text = self.engine.artifact_ledger().render()
      let summary_text = @strategy.render_structured_summary(summary)
      let combined = StringBuilder()
      if pin_sel.rendered.length() > 0 {
        combined.write_string(pin_sel.rendered)
        combined.write_string("\n")
      }
      if ledger_text.length() > 0 {
        combined.write_string(ledger_text)
        combined.write_string("\n")
      }
      combined.write_string(summary_text)
      ok_response(op, [
        ("summary", @json.to_json(summary)),
        ("rendered", Json::string(combined.to_string())),
      ])
    }
    "metrics" =>
      ok_response(op, [
        ("metrics", @json.to_json(self.engine.metrics(self.estimator))),
      ])
    _ => err_response(op, "Unsupported op '\{op}'")
  }
}
