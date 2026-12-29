///|
test "heuristic estimator handles empty, english, code, and CJK text" {
  let est = @token.HeuristicEstimator::default()
  assert_eq(est.estimate_text(""), 0)
  assert_eq(est.estimate_text("a"), 1)
  let en = est.estimate_text("hello world this is a simple test sentence")
  let cjk = est.estimate_text(
    "这是一段用于上下文压缩测试的中文规则约束说明文本",
  )
  let code = est.estimate_text("fn verify(x: Int) -> Bool { x == 42 && true }")
  assert_true(en > 0)
  // CJK text of 23 chars should cost notably more tokens than 23 ASCII letters.
  assert_true(cjk > est.estimate_text("abcdefghijklmnopqrstuvw"))
  // Code with dense punctuation should cost more than plain letters of equal length.
  assert_true(
    code > est.estimate_text("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"),
  )
}

///|
test "estimate_turn includes content, tool calls, and tool results" {
  let est = @token.HeuristicEstimator::default()
  let t1 = @model.Turn::user(1, "Please fix auth bug")
  let t2 = @model.Turn::assistant(2, "Inspecting file", tool_calls=[
    { id: "c1", name: "read_file", arguments: "{\"path\":\"src/auth.mbt\"}", },
  ])
  let t3 = @model.Turn::tool(3, [
    {
      call_id: "c1",
      tool_name: "read_file",
      content: "pub fn verify() -> Bool { true }",
      is_error: false,
      file_path: Some("src/auth.mbt"),
      artifact_action: Some(Read),
    },
  ])
  assert_true(@token.estimate_turn(est, t1) > 4)
  assert_true(@token.estimate_turn(est, t2) > @token.estimate_turn(est, t1))
  assert_true(@token.estimate_turn(est, t3) > 8)
}

///|
test "quickcheck: estimator is non-negative, deterministic, and monotonic under concat" {
  let est = @token.HeuristicEstimator::default()
  @quickcheck.check(
    (pair : (String, String)) => {
      let (a, b) = pair
      let ta = est.estimate_text(a)
      let tb = est.estimate_text(b)
      let tab = est.estimate_text(a + b)
      let ta2 = est.estimate_text(a)
      ta >= 0 && tb >= 0 && ta == ta2 && tab >= ta && tab >= tb
    },
    count=150,
    seed=20261229,
  )
}
