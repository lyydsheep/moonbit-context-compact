///|
test "compact tool definitions export 3 valid OpenAI-compatible function schemas" {
  let defs = @protocol.compact_tool_definitions()
  assert_eq(defs.length(), 3)
  assert_true(@protocol.is_compact_tool("fold_branch"))
  assert_true(@protocol.is_compact_tool("compress_checkpoint"))
  assert_true(@protocol.is_compact_tool("read_offloaded"))
  assert_false(@protocol.is_compact_tool("read_file"))

  let schema_str = @protocol.compact_tool_schemas_json().stringify()
  assert_true(schema_str.contains("\"fold_branch\""))
  assert_true(schema_str.contains("\"compress_checkpoint\""))
  assert_true(schema_str.contains("\"read_offloaded\""))
  assert_true(schema_str.contains("\"verified_facts\""))
  assert_true(schema_str.contains("\"open_hypotheses\""))
}

///|
test "parse_compact_tool_call parses valid payloads and rejects malformed arguments safely" {
  let fold_call : @model.ToolCall = {
    id: "tc1",
    name: "fold_branch",
    arguments: "{\"from_turn\":3,\"to_turn\":6,\"conclusion\":\"Redis cache ruled out\",\"keep_refs\":[\"obs_t3_c1\"]}",
  }
  assert_eq(
    @protocol.parse_compact_tool_call(fold_call),
    Ok(
      FoldBranchReq(
        from_turn=3,
        to_turn=6,
        conclusion="Redis cache ruled out",
        keep_refs=["obs_t3_c1"],
      ),
    ),
  )

  let ckpt_call : @model.ToolCall = {
    id: "tc2",
    name: "compress_checkpoint",
    arguments: "{\"goal\":\"Fix HMAC\",\"verified_facts\":[\"Edited src/auth.mbt\"],\"open_hypotheses\":[\"Key rotation unverified\"],\"next_step\":\"Run tests\"}",
  }
  assert_eq(
    @protocol.parse_compact_tool_call(ckpt_call),
    Ok(
      CompressCheckpointReq(
        goal="Fix HMAC",
        verified_facts=["Edited src/auth.mbt"],
        open_hypotheses=["Key rotation unverified"],
        next_step="Run tests",
      ),
    ),
  )

  let read_call : @model.ToolCall = {
    id: "tc3",
    name: "read_offloaded",
    arguments: "{\"ref_id\":\"obs_t3_c1\"}",
  }
  assert_eq(
    @protocol.parse_compact_tool_call(read_call),
    Ok(ReadOffloadedReq(ref_id="obs_t3_c1", offset=0, limit=2000)),
  )

  // Malformed JSON and missing required fields never crash.
  let bad_json : @model.ToolCall = {
    id: "tc4",
    name: "fold_branch",
    arguments: "{not json",
  }
  assert_true(@protocol.parse_compact_tool_call(bad_json) is Err(_))

  let missing_field : @model.ToolCall = {
    id: "tc5",
    name: "fold_branch",
    arguments: "{\"from_turn\":1,\"to_turn\":2}",
  }
  assert_true(@protocol.parse_compact_tool_call(missing_field) is Err(_))
}
