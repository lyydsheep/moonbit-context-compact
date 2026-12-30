///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) enum ConstraintKind {
  Prohibition
  ProceduralRule
  GoalRequirement
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) enum ConstraintStatus {
  Active
  Superseded(String)
  Unpinned
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct Constraint {
  id : String
  kind : ConstraintKind
  priority : Int32
  text : String
  added_at_turn : Int32
  status : ConstraintStatus
}

///|
pub fn Constraint::new(
  id : String,
  kind : ConstraintKind,
  text : String,
  priority~ : Int32 = 10,
  added_at_turn~ : Int32 = 0,
) -> Constraint {
  { id, kind, priority, text, added_at_turn, status: Active, }
}

///|
pub fn Constraint::is_active(self : Constraint) -> Bool {
  self.status is Active
}

///|
pub fn Constraint::supersede(self : Constraint, by_id : String) -> Constraint {
  { ..self, status: Superseded(by_id), }
}

///|
pub fn Constraint::unpin(self : Constraint) -> Constraint {
  { ..self, status: Unpinned, }
}
