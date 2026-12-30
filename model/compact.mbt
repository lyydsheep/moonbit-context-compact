///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct OffloadedBlob {
  ref_id : String
  turn_id : Int32
  call_id : String
  tool_name : String
  original_content : String
  char_count : Int32
  preview : String
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct StructuredSummary {
  goal : String
  active_constraints : Array[String]
  verified_facts : Array[String]
  open_hypotheses : Array[String]
  key_identifiers : Array[String]
  next_step : String
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) enum CompactOp {
  MaskObservation(turn_id~ : Int32, call_id~ : String, placeholder~ : String)
  OffloadOutput(
    turn_id~ : Int32,
    call_id~ : String,
    ref_id~ : String,
    placeholder~ : String,
  )
  FoldBranch(
    from_turn~ : Int32,
    to_turn~ : Int32,
    conclusion~ : String,
    keep_refs~ : Array[String],
  )
  Checkpoint(up_to_turn~ : Int32, summary~ : StructuredSummary)
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) enum BudgetZone {
  Green
  Yellow
  Red
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct ViewMessage {
  section : String
  turn_id : Int32?
  role : Role
  content : String
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct ContextView {
  messages : Array[ViewMessage]
  estimated_tokens : Int32
  prefix_hash : String
  zone : BudgetZone
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct CompactEvent {
  turn_id : Int32
  zone : BudgetZone
  action : String
  tokens_before : Int32
  tokens_after : Int32
  llm_call_used : Bool
  detail : String
}
