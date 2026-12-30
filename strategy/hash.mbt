///|
/// Deterministic FNV-1a 64-bit hash rendered as 16 lowercase hex chars.
/// Used to track prompt-prefix stability (Prompt Cache invalidation count).
pub fn prefix_hash(parts : Array[String]) -> String {
  let mut h : UInt64 = 0xcbf29ce484222325UL
  let prime : UInt64 = 0x100000001b3UL
  for part in parts {
    for ch in part {
      let code = ch.to_int().to_uint64()
      h = (h ^ (code & 0xffUL)) * prime
      if code > 0xffUL {
        h = (h ^ ((code >> 8) & 0xffUL)) * prime
        h = (h ^ ((code >> 16) & 0xffUL)) * prime
      }
    }
    // Null separator between distinct sections/messages.
    h = (h ^ 0x1fUL) * prime
  }
  uint64_to_hex(h)
}

///|
fn hex_nibble(n : UInt64) -> Char {
  let v = (n & 0xfUL).to_int()
  if v < 10 {
    Int32::unsafe_to_char('0'.to_int() + v)
  } else {
    Int32::unsafe_to_char('a'.to_int() + (v - 10))
  }
}

///|
fn uint64_to_hex(val : UInt64) -> String {
  let buf = StringBuilder()
  let mut shift = 60
  while shift >= 0 {
    buf.write_char(hex_nibble(val >> shift))
    shift -= 4
  }
  buf.to_string()
}
