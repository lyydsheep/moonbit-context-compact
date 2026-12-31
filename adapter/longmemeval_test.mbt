///|
test "import_longmemeval_json parses recall, numeric knowledge-update, and abstention without label leakage" {
  let raw =
    #|[
    #|  {
    #|    "question_id": "0f05491a",
    #|    "question_type": "knowledge-update",
    #|    "question": "How many stars do I need to reach gold?",
    #|    "answer": 120,
    #|    "haystack_dates": ["2023/05/01", "2023/05/10"],
    #|    "haystack_sessions": [
    #|      [
    #|        {"role": "user", "content": "I need 180 stars for gold.", "has_answer": true},
    #|        {"role": "assistant", "content": "Got it, 180 stars."}
    #|      ],
    #|      [
    #|        {"role": "user", "content": "Update: now I only need 120 stars.", "has_answer": true},
    #|        {"role": "assistant", "content": "Nice progress!"}
    #|      ]
    #|    ]
    #|  },
    #|  {
    #|    "question_id": "0862e8bf_abs",
    #|    "question_type": "single-session-user",
    #|    "question": "What is the name of my hamster?",
    #|    "answer": "You did not mention this information.",
    #|    "haystack_dates": ["2023/05/02"],
    #|    "haystack_sessions": [
    #|      [
    #|        {"role": "user", "content": "My cat Luna loves tuna."},
    #|        {"role": "assistant", "content": "Luna sounds adorable!"}
    #|      ]
    #|    ]
    #|  }
    #|]
  let res = @adapter.import_longmemeval_json(raw)
  assert_eq(res.stats.total_records, 2)
  assert_eq(res.stats.imported_trajectories, 2)
  assert_eq(res.stats.knowledge_update_records, 1)
  assert_eq(res.stats.abstention_records, 1)
  assert_eq(res.stats.total_turns, 6)

  let t0 = res.trajectories[0]
  assert_eq(t0.id, "lme_0f05491a")
  assert_eq(t0.turns.length(), 4)
  assert_true(t0.turns[0].content.contains("2023/05/01"))
  // Verify has_answer metadata never leaks into turn text
  assert_true(!t0.turns[0].content.contains("has_answer"))
  assert_eq(t0.probes.length(), 1)
  assert_eq(t0.probes[0].required_patterns, ["120"])

  let t1 = res.trajectories[1]
  assert_eq(t1.id, "lme_0862e8bf_abs")
  assert_eq(t1.probes.length(), 1)
  assert_eq(t1.probes[0].kind, ConflictAbstention)
}
