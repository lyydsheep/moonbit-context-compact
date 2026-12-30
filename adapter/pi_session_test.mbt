///|
test "import_pi_session_jsonl parses pi-coding-agent v1.10 format and derives artifact ledger" {
  let sample_jsonl =
    #|{"type":"session","version":3,"id":"sess_pi_01","timestamp":"2026-12-30T01:00:00Z","cwd":"/repo/demo"}
    #|{"type":"session_info","id":"e0","parentId":null,"timestamp":"2026-12-30T01:00:01Z","name":"Fix auth HMAC bug"}
    #|{"type":"model_change","id":"e1","parentId":"e0","timestamp":"2026-12-30T01:00:02Z","provider":"openai","modelId":"gpt-5"}
    #|{"type":"message","id":"e2","parentId":"e1","timestamp":"2026-12-30T01:00:03Z","message":{"role":"user","content":[{"type":"text","text":"Fix verify_token in src/auth.mbt. Never edit auth_legacy.mbt."}],"timestamp":1767056403000}}
    #|{"type":"message","id":"e3","parentId":"e2","timestamp":"2026-12-30T01:00:04Z","message":{"role":"assistant","content":[{"type":"thinking","thinking":"hidden chain"},{"type":"text","text":"Reading src/auth.mbt first."},{"type":"toolCall","id":"tc_1","name":"read","arguments":{"path":"src/auth.mbt"}}],"timestamp":1767056404000}}
    #|{"type":"message","id":"e4","parentId":"e3","timestamp":"2026-12-30T01:00:05Z","message":{"role":"toolResult","toolCallId":"tc_1","toolName":"read","content":[{"type":"text","text":"pub fn verify_token() -> Bool { false }"}],"isError":false,"timestamp":1767056405000}}
    #|{"type":"message","id":"e5","parentId":"e4","timestamp":"2026-12-30T01:00:06Z","message":{"role":"assistant","content":[{"type":"toolCall","id":"tc_2","name":"edit","arguments":{"path":"src/auth.mbt","oldText":"false","newText":"true"}}],"timestamp":1767056406000}}
    #|{"type":"message","id":"e6","parentId":"e5","timestamp":"2026-12-30T01:00:07Z","message":{"role":"toolResult","toolCallId":"tc_2","toolName":"edit","content":[{"type":"text","text":"Applied edit to src/auth.mbt"}],"isError":false,"timestamp":1767056407000}}
    #|{"type":"compaction","id":"e7","parentId":"e6","timestamp":"2026-12-30T01:00:08Z","summary":"old summary","firstKeptEntryId":"e5","tokensBefore":12000}
    #|not_valid_json_line
    #|

  let res = @adapter.import_pi_session_jsonl(sample_jsonl)
  assert_eq(res.trajectory.id, "sess_pi_01")
  assert_eq(res.trajectory.title, "Fix auth HMAC bug")
  assert_eq(res.stats.imported_turns, 5)
  assert_eq(res.stats.compaction_entries_seen, 1)
  assert_eq(res.trajectory.turns[0].role, User)
  assert_eq(res.trajectory.turns[1].role, Assistant)
  assert_eq(res.trajectory.turns[1].content, "Reading src/auth.mbt first.")
  assert_eq(res.trajectory.turns[1].tool_calls.length(), 1)
  assert_eq(res.trajectory.turns[1].tool_calls[0].name, "read")
  assert_eq(res.trajectory.turns[2].role, Tool)

  // Verify ArtifactLedger seamlessly extracts Read -> Modified from pi's read/edit calls.
  let ledger = @strategy.extract_artifact_ledger(res.trajectory.turns)
  match ledger.find("src/auth.mbt") {
    Some(entry) => {
      assert_eq(entry.action, Modified)
      assert_eq(entry.touch_count, 2)
    }
    None => assert_true(false)
  }
}

///|
test "import_pi_session_jsonl extracts system prompt from pi v1.10 sections object" {
  let jsonl =
    #|{"type":"session","version":3,"id":"sess_sec","timestamp":"2026-12-30T08:00:00Z","cwd":"/repo/app"}
    #|{"type":"message","id":"m1","parentId":null,"timestamp":"2026-12-30T08:00:01Z","message":{"role":"system","content":"","sections":{"preamble":"You are pi coding assistant.","rules":"<rules>\n- Be concise\n</rules>","cwd":"<cwd>\n/repo/app\n</cwd>"}}}
    #|{"type":"message","id":"m2","parentId":"m1","timestamp":"2026-12-30T08:00:02Z","message":{"role":"user","content":[{"type":"text","text":"hi"}]}}
    #|
  let res = @adapter.import_pi_session_jsonl(jsonl)
  assert_true(
    res.trajectory.system_prompt.contains("You are pi coding assistant."),
  )
  assert_true(res.trajectory.system_prompt.contains("Be concise"))
  assert_eq(res.stats.imported_turns, 1)
}
