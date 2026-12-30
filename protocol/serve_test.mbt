///|
test "ServeSession handles init, turns, build_context, tool_call, before_compact, and metrics" {
  let sess = @protocol.ServeSession::new()
  let r1 = sess.handle_json_line(
    "{\"op\":\"init\",\"system_prompt\":\"Agent sys\",\"max_tokens\":2000,\"constraints\":[{\"id\":\"c1\",\"kind\":\"Prohibition\",\"priority\":100,\"text\":\"Never drop table\",\"added_at_turn\":0,\"status\":\"Active\"}]}",
  )
  assert_true(r1.contains("\"ok\":true"))
  assert_true(r1.contains("\"fold_branch\""))

  let t1_json = @json.to_json(
    @model.Turn::user(1, "Fix auth error in src/auth.mbt"),
  ).stringify()
  let r2 = sess.handle_json_line("{\"op\":\"append_turn\",\"turn\":\{t1_json}}")
  assert_true(r2.contains("\"turn_count\":1"))

  let t2 = @model.Turn::tool(2, [
    {
      call_id: "c1",
      tool_name: "edit_file",
      content: "patched verify_token",
      is_error: false,
      file_path: Some("src/auth.mbt"),
      artifact_action: Some(Modified),
    },
  ])
  let t2_json = @json.to_json(t2).stringify()
  let _ = sess.handle_json_line("{\"op\":\"append_turn\",\"turn\":\{t2_json}}")

  let r_ctx = sess.handle_json_line("{\"op\":\"build_context\"}")
  assert_true(r_ctx.contains("Never drop table"))
  assert_true(r_ctx.contains("[MODIFIED] src/auth.mbt"))

  let r_bc = sess.handle_json_line("{\"op\":\"before_compact\"}")
  assert_true(r_bc.contains("Never drop table"))
  assert_true(r_bc.contains("[MODIFIED] src/auth.mbt"))
  assert_true(r_bc.contains("[Structured Checkpoint Summary]"))

  let r_metrics = sess.handle_json_line("{\"op\":\"metrics\"}")
  assert_true(r_metrics.contains("\"active_pin_count\":1"))
  assert_true(r_metrics.contains("\"artifact_count\":1"))

  let r_bad = sess.handle_json_line("not valid json")
  assert_true(r_bad.contains("\"ok\":false"))
}
