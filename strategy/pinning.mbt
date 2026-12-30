///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct PinRegistry {
  constraints : Array[@model.Constraint]
}

///|
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct PinSelection {
  included : Array[@model.Constraint]
  overflowed : Array[@model.Constraint]
  inactive : Array[@model.Constraint]
  estimated_tokens : Int32
  rendered : String
}

///|
pub fn PinRegistry::new(
  initial~ : Array[@model.Constraint] = [],
) -> PinRegistry {
  let reg : PinRegistry = { constraints: [], }
  let mut acc = reg
  for c in initial {
    acc = acc.add(c)
  }
  acc
}

///|
/// Inserts a constraint or replaces an existing entry with the same id.
pub fn PinRegistry::add(
  self : PinRegistry,
  constraint : @model.Constraint,
) -> PinRegistry {
  let next : Array[@model.Constraint] = []
  let mut replaced = false
  for c in self.constraints {
    if c.id == constraint.id {
      next.push(constraint)
      replaced = true
    } else {
      next.push(c)
    }
  }
  if !replaced {
    next.push(constraint)
  }
  { constraints: next, }
}

///|
/// Marks `old_id` as Superseded by `replacement.id` and adds `replacement`.
/// Prevents stale constraints from conflicting with updated instructions.
pub fn PinRegistry::supersede(
  self : PinRegistry,
  old_id : String,
  replacement : @model.Constraint,
) -> PinRegistry {
  let next : Array[@model.Constraint] = []
  for c in self.constraints {
    if c.id == old_id {
      next.push(c.supersede(replacement.id))
    } else {
      next.push(c)
    }
  }
  ({ constraints: next, } : PinRegistry).add(replacement)
}

///|
/// Explicitly unpins a constraint so it is excluded from active context views.
pub fn PinRegistry::unpin(self : PinRegistry, id : String) -> PinRegistry {
  let next : Array[@model.Constraint] = []
  for c in self.constraints {
    if c.id == id {
      next.push(c.unpin())
    } else {
      next.push(c)
    }
  }
  { constraints: next, }
}

///|
fn constraint_order(a : @model.Constraint, b : @model.Constraint) -> Int32 {
  if a.priority != b.priority {
    // Higher priority first.
    if a.priority > b.priority {
      -1
    } else {
      1
    }
  } else if a.added_at_turn != b.added_at_turn {
    if a.added_at_turn < b.added_at_turn {
      -1
    } else {
      1
    }
  } else {
    a.id.compare(b.id)
  }
}

///|
/// Returns active constraints in deterministic priority order.
pub fn PinRegistry::active_constraints(
  self : PinRegistry,
) -> Array[@model.Constraint] {
  let active : Array[@model.Constraint] = []
  for c in self.constraints {
    if c.is_active() {
      active.push(c)
    }
  }
  active.sort_by(constraint_order)
  active
}

///|
fn kind_tag(kind : @model.ConstraintKind) -> String {
  match kind {
    Prohibition => "PROHIBITION"
    ProceduralRule => "PROCEDURAL"
    GoalRequirement => "GOAL"
  }
}

///|
fn format_constraint_line(c : @model.Constraint) -> String {
  "- [\{kind_tag(c.kind)}] (\{c.id}) \{c.text}\n"
}

///|
/// Selects active constraints within `max_pin_tokens` (<= 0 means unbounded)
/// and renders a deterministic pinned-constraints block.
pub fn[E : @token.TokenEstimator] PinRegistry::select_for_context(
  self : PinRegistry,
  estimator : E,
  max_pin_tokens : Int32,
) -> PinSelection {
  let active = self.active_constraints()
  let inactive : Array[@model.Constraint] = []
  for c in self.constraints {
    if !c.is_active() {
      inactive.push(c)
    }
  }
  let header = "[Pinned Constraints]\n"
  let header_tokens = estimator.estimate_text(header)
  let included : Array[@model.Constraint] = []
  let overflowed : Array[@model.Constraint] = []
  let buf = StringBuilder()
  let mut used = 0

  for c in active {
    let line = format_constraint_line(c)
    let line_tokens = estimator.estimate_text(line)
    let projected = if included.is_empty() {
      header_tokens + line_tokens
    } else {
      used + line_tokens
    }
    if max_pin_tokens <= 0 || projected <= max_pin_tokens {
      if included.is_empty() {
        buf.write_string(header)
        used = header_tokens
      }
      buf.write_string(line)
      used += line_tokens
      included.push(c)
    } else {
      overflowed.push(c)
    }
  }

  let rendered = buf.to_string()
  let estimated_tokens = if rendered.is_empty() {
    0
  } else {
    estimator.estimate_text(rendered)
  }
  { included, overflowed, inactive, estimated_tokens, rendered, }
}
