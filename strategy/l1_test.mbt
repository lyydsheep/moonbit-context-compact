///|
fn repeat_str(s : String, times : Int32) -> String {
  let buf = StringBuilder()
  let mut i = 0
  while i < times {
    buf.write_string(s)
    i += 1
  }
  buf.to_string()
}

///|
test "L1 batches candidates in normal mode and flushes immediately in aggressive mode" {
  let large_log = "Running test suite...\n" +
    repeat_str("ok test_case_passed\n", 80) +
    "FAILED auth_test.mbt:42 expected true got false\n"
  let turns : Array[@model.Turn] = [
    @model.Turn::user(1, "Debug failing tests"),
    @model.Turn::tool(2, [
      {
        call_id: "c1",
        tool_name: "run_test",
        content: large_log,
        is_error: true,
        file_path: None,
        artifact_action: None,
      },
    ]),
    @model.Turn::tool(3, [
      {
        call_id: "c2",
        tool_name: "read_file",
        content: "fn verify() -> Bool { false }",
        is_error: false,
        file_path: Some("src/auth.mbt"),
        artifact_action: Some(Read),
      },
    ]),
    @model.Turn::user(9, "Still investigating"),
  ]
  let cfg : @strategy.L1Config = {
    offload_char_threshold: 500,
    offload_min_age_turns: 2,
    mask_min_age_turns: 5,
    mask_batch_size: 3,
    keep_recent_turns: 2,
    preview_chars: 60,
  }

  // Only 2 candidates (< batch_size 3), so non-aggressive defers to protect Prompt Cache.
  let deferred = @strategy.plan_l1_ops(
    turns,
    [],
    @strategy.OffloadStore::new(),
    9,
    cfg,
    aggressive=false,
  )
  assert_eq(deferred.new_ops.length(), 0)
  assert_eq(deferred.pending_candidates, 2)

  // Aggressive (Red zone) flushes immediately: t2 offloaded with error anchor, t3 masked.
  let flushed = @strategy.plan_l1_ops(
    turns,
    [],
    @strategy.OffloadStore::new(),
    9,
    cfg,
    aggressive=true,
  )
  assert_eq(flushed.new_ops.length(), 2)
  assert_eq(flushed.pending_candidates, 0)
  match flushed.new_ops[0] {
    OffloadOutput(ref_id~, placeholder~, ..) => {
      assert_eq(ref_id, "obs_t2_c1")
      assert_true(placeholder.contains("FAILED auth_test.mbt:42"))
      assert_true(placeholder.contains("read_offloaded(\"obs_t2_c1\")"))
      // Verify lossless retrieval from store.
      assert_eq(
        flushed.store.read_exact_slice(ref_id, offset=0, limit=10000),
        Some(large_log),
      )
    }
    _ => assert_true(false)
  }
  match flushed.new_ops[1] {
    MaskObservation(placeholder~, ..) =>
      assert_true(placeholder.contains("tool=read_file"))
    _ => assert_true(false)
  }
}

///|
test "L1 snapshot of offload and mask placeholders" {
  let turns : Array[@model.Turn] = [
    @model.Turn::tool(1, [
      {
        call_id: "c1",
        tool_name: "run_test",
        content: "header line\n" +
        repeat_str("x", 600) +
        "\nERROR: token expired at line 88",
        is_error: true,
        file_path: None,
        artifact_action: None,
      },
    ]),
    @model.Turn::tool(2, [
      {
        call_id: "c2",
        tool_name: "grep",
        content: "src/auth.mbt:10: verify_token",
        is_error: false,
        file_path: None,
        artifact_action: None,
      },
    ]),
  ]
  let cfg : @strategy.L1Config = {
    offload_char_threshold: 500,
    offload_min_age_turns: 1,
    mask_min_age_turns: 1,
    mask_batch_size: 2,
    keep_recent_turns: 1,
    preview_chars: 24,
  }
  let res = @strategy.plan_l1_ops(
    turns,
    [],
    @strategy.OffloadStore::new(),
    6,
    cfg,
  )
  debug_inspect(
    res.new_ops,
    content=(
      #|[
      #|  OffloadOutput(
      #|    turn_id=1,
      #|    call_id="c1",
      #|    ref_id="obs_t1_c1",
      #|    placeholder="[obs_t1_c1 offloaded: 644 chars, 3 lines · tool=run_test · status=ERROR · preview: \"header line xxxxxxxxxxxx | error_anchor: ERROR: token expired at line 88\" · call read_offloaded(\"obs_t1_c1\") for full output]",
      #|  ),
      #|  MaskObservation(
      #|    turn_id=2,
      #|    call_id="c2",
      #|    placeholder="[observation masked: t2 c2 · tool=grep · status=OK · 29 chars]",
      #|  ),
      #|]
    ),
  )
}

///|
test "quickcheck: offload store read_exact_slice is lossless under paged reads" {
  @quickcheck.check(
    (payload : String) => {
      let (store, blob) = @strategy.OffloadStore::new().put(
        1, "c1", "bash", payload,
      )
      let page = 7
      let reconstructed = StringBuilder()
      let mut offset = 0
      let mut guard_steps = 0
      while guard_steps < 10000 {
        match store.read_exact_slice(blob.ref_id, offset~, limit=page) {
          Some(chunk) => {
            if chunk.is_empty() {
              break
            }
            reconstructed.write_string(chunk)
            offset += page
          }
          None => return false
        }
        guard_steps += 1
      }
      reconstructed.to_string() == payload
    },
    count=120,
    seed=20261231,
  )
}
