// examples/door/debounce.toit — pure switch debounce. Mechanical/reed contacts bounce; after
// an edge we resample until the level holds steady (DigiKey debounce note + tsk_pwr_sw). The
// Pin.get / sleep are injected by door.toit on device, so the logic is hardware-free + tested.

/**
Returns the debounced settled level from a sequence of raw $samples (each 0/1), accepting the
  first level that repeats $required-stable times in a row, or null if the sequence never
  settles. Models "wait the bounce window, then resample until the reading holds steady".
*/
debounced-level samples/List --required-stable/int=3 -> int?:
  if required-stable < 1: throw "INVALID_ARGUMENT"
  run := 0
  last/int? := null
  samples.do: | s/int |
    if s == last: run++
    else: run = 1
    last = s
    if run >= required-stable: return s
  return null
