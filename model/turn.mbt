///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) enum Role {
  System
  User
  Assistant
  Tool
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct ToolCall {
  id : String
  name : String
  arguments : String
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct ToolResult {
  call_id : String
  tool_name : String
  content : String
  is_error : Bool
  file_path : String?
  artifact_action : ArtifactAction?
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct Turn {
  id : Int32
  role : Role
  content : String
  tool_calls : Array[ToolCall]
  tool_results : Array[ToolResult]
}

///|
pub fn Turn::user(id : Int32, content : String) -> Turn {
  { id, role: User, content, tool_calls: [], tool_results: [], }
}

///|
pub fn Turn::assistant(
  id : Int32,
  content : String,
  tool_calls~ : Array[ToolCall] = [],
) -> Turn {
  { id, role: Assistant, content, tool_calls, tool_results: [], }
}

///|
pub fn Turn::tool(id : Int32, tool_results : Array[ToolResult]) -> Turn {
  { id, role: Tool, content: "", tool_calls: [], tool_results, }
}
