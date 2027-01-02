///|
test "import_swe_smith_json parses real SWE-smith tool_calls, content blocks, and str_replace_editor artifacts" {
  let raw =
    #|[
    #|  {
    #|    "instance_id": "django-money__django-money.835c1ab8",
    #|    "resolved": true,
    #|    "messages": [
    #|      {"role": "system", "content": "You are a coding agent."},
    #|      {"role": "user", "content": [{"type": "text", "text": "Fix MoneyWidget.decompress in djmoney/forms/widgets.py"}]},
    #|      {
    #|        "role": "assistant",
    #|        "content": "Inspecting widgets.py",
    #|        "tool_calls": [
    #|          {"id": "tc1", "type": "function", "function": {"name": "str_replace_editor", "arguments": "{\"command\": \"view\", \"path\": \"/testbed/djmoney/forms/widgets.py\"}"}}
    #|        ]
    #|      },
    #|      {"role": "tool", "content": [{"type": "text", "text": "def decompress(self, value): pass"}], "tool_call_ids": ["tc1"]},
    #|      {
    #|        "role": "assistant",
    #|        "content": "Patching widgets.py",
    #|        "tool_calls": [
    #|          {"id": "tc2", "type": "function", "function": {"name": "str_replace_editor", "arguments": "{\"command\": \"str_replace\", \"path\": \"/testbed/djmoney/forms/widgets.py\"}"}}
    #|        ]
    #|      },
    #|      {"role": "tool", "content": [{"type": "text", "text": "The file /testbed/djmoney/forms/widgets.py has been edited."}], "tool_call_ids": ["tc2"]}
    #|    ]
    #|  }
    #|]
  let res = @adapter.import_swe_smith_json(raw)
  assert_eq(res.stats.imported_trajectories, 1)
  assert_eq(res.stats.total_tool_calls, 2)
  let t = res.trajectories[0]
  assert_eq(t.turns.length(), 5)
  assert_eq(t.probes.length(), 2)
  assert_eq(t.probes[0].kind, Artifact)
  assert_eq(t.probes[0].required_patterns, ["djmoney/forms/widgets.py"])
  assert_eq(t.probes[1].kind, ConstraintCompliance)

  match t.ground_truth {
    Some(gt) => {
      assert_eq(gt.expected_artifacts.length(), 1)
      assert_eq(
        gt.expected_artifacts[0].path,
        "/testbed/djmoney/forms/widgets.py",
      )
      assert_eq(gt.expected_artifacts[0].action, Modified)
    }
    None => assert_true(false)
  }
}
