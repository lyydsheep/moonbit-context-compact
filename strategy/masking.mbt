///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct L1Config {
  offload_char_threshold : Int32
  offload_min_age_turns : Int32
  mask_min_age_turns : Int32
  mask_batch_size : Int32
  keep_recent_turns : Int32
  preview_chars : Int32
}

///|
pub fn L1Config::default() -> L1Config {
  {
    offload_char_threshold: 1200,
    offload_min_age_turns: 2,
    mask_min_age_turns: 5,
    mask_batch_size: 3,
    keep_recent_turns: 4,
    preview_chars: 160,
  }
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct L1PlanResult {
  new_ops : Array[@model.CompactOp]
  store : OffloadStore
  pending_candidates : Int32
}

///|
fn max_checkpoint_turn(ops : Array[@model.CompactOp]) -> Int32 {
  let mut max_turn = 0
  for op in ops {
    match op {
      Checkpoint(up_to_turn~, ..) =>
        if up_to_turn > max_turn {
          max_turn = up_to_turn
        }
      _ => ()
    }
  }
  max_turn
}

///|
fn is_turn_folded(ops : Array[@model.CompactOp], turn_id : Int32) -> Bool {
  for op in ops {
    match op {
      FoldBranch(from_turn~, to_turn~, ..) =>
        if turn_id >= from_turn && turn_id <= to_turn {
          return true
        }
      _ => ()
    }
  }
  false
}

///|
fn has_l1_op_for(
  ops : Array[@model.CompactOp],
  turn_id : Int32,
  call_id : String,
) -> Bool {
  for op in ops {
    match op {
      MaskObservation(turn_id=tid, call_id=cid, ..) =>
        if tid == turn_id && cid == call_id {
          return true
        }
      OffloadOutput(turn_id=tid, call_id=cid, ..) =>
        if tid == turn_id && cid == call_id {
          return true
        }
      _ => ()
    }
  }
  false
}

///|
priv struct L1Candidate {
  turn_id : Int32
  result : @model.ToolResult
  should_offload : Bool
}

///|
/// Plans deterministic L1 Offload and Observation Masking operations.
/// In non-aggressive mode, operations are batched by `mask_batch_size` to avoid
/// invalidating the LLM prompt prefix cache on every single turn.
pub fn plan_l1_ops(
  turns : Array[@model.Turn],
  existing_ops : Array[@model.CompactOp],
  store : OffloadStore,
  current_turn_id : Int32,
  config : L1Config,
  aggressive~ : Bool = false,
) -> L1PlanResult {
  let checkpoint_turn = max_checkpoint_turn(existing_ops)
  let recent_cutoff = if current_turn_id > config.keep_recent_turns {
    current_turn_id - config.keep_recent_turns
  } else {
    0
  }
  let candidates : Array[L1Candidate] = []

  for turn in turns {
    if turn.id <= checkpoint_turn || turn.id > recent_cutoff {
      continue
    }
    if is_turn_folded(existing_ops, turn.id) {
      continue
    }
    let age = current_turn_id - turn.id
    for res in turn.tool_results {
      if has_l1_op_for(existing_ops, turn.id, res.call_id) {
        continue
      }
      let is_large = res.content.length() >= config.offload_char_threshold
      if is_large && (aggressive || age >= config.offload_min_age_turns) {
        candidates.push({ turn_id: turn.id, result: res, should_offload: true, })
      } else if aggressive || age >= config.mask_min_age_turns {
        candidates.push({
          turn_id: turn.id,
          result: res,
          should_offload: false,
        })
      }
    }
  }

  let batch_threshold = if config.mask_batch_size < 1 {
    1
  } else {
    config.mask_batch_size
  }
  if !aggressive && candidates.length() < batch_threshold {
    return { new_ops: [], store, pending_candidates: candidates.length(), }
  }

  let new_ops : Array[@model.CompactOp] = []
  let mut cur_store = store
  for cand in candidates {
    let res = cand.result
    let status = if res.is_error { "ERROR" } else { "OK" }
    if cand.should_offload {
      let (next_store, blob) = cur_store.put(
        cand.turn_id,
        res.call_id,
        res.tool_name,
        res.content,
        preview_chars=config.preview_chars,
      )
      cur_store = next_store
      let lines = count_lines(res.content)
      let placeholder = "[\{blob.ref_id} offloaded: \{blob.char_count} chars, \{lines} lines · tool=\{res.tool_name} · status=\{status} · preview: \"\{blob.preview}\" · call read_offloaded(\"\{blob.ref_id}\") for full output]"
      new_ops.push(
        OffloadOutput(
          turn_id=cand.turn_id,
          call_id=res.call_id,
          ref_id=blob.ref_id,
          placeholder~,
        ),
      )
    } else {
      let placeholder = "[observation masked: t\{cand.turn_id} \{res.call_id} · tool=\{res.tool_name} · status=\{status} · \{res.content.length()} chars]"
      new_ops.push(
        MaskObservation(turn_id=cand.turn_id, call_id=res.call_id, placeholder~),
      )
    }
  }
  { new_ops, store: cur_store, pending_candidates: 0, }
}
