// device/reset_category.toit — maps an esp32 platform reset code onto the neutral,
// hardware-agnostic reset-category vocabulary the gateway records. Kept separate from
// the esp32 read so the mapping is pure and host-testable; the supervisor reads
// `esp32.reset-reason` and calls this.
import esp32

/**
Maps a raw esp32 `RESET-*` reset $code onto the neutral reset-category vocabulary
  defined canonically in porta `docs/PROTOCOL.md` §3.1: `power-on`, `deep-sleep`,
  `software`, `external`, `watchdog`, `panic`, `brownout`, `unknown`.

Reset codes fold into the coarse fault *family*; the raw $code (carried separately on
  the wire as `reset_code`) preserves the precise cause. All three watchdog variants
  (interrupt / task / other-RTC) and a HW-caught CPU lockup fold to `watchdog`; a
  power-glitch folds to `brownout` (same supply-voltage family). This keeps a real HW
  fault inside porta's fault set ({watchdog, panic, brownout}) so it still triggers a
  northbound event — mapping it to `unknown` would silence it. Genuinely unmapped /
  debug-only codes (SDIO, USB, JTAG, eFuse, …) fall back to `unknown`. The gateway stays
  implementation-agnostic and never sees an esp32 enum; a future non-esp32 node maps its
  own platform codes onto the same vocabulary.
*/
reset-category code/int -> string:
  if code == esp32.RESET-POWER-ON: return "power-on"
  if code == esp32.RESET-DEEPSLEEP: return "deep-sleep"
  if code == esp32.RESET-SOFTWARE: return "software"
  if code == esp32.RESET-EXTERNAL: return "external"
  if code == esp32.RESET-PANIC: return "panic"
  if code == esp32.RESET-INTERRUPT-WATCHDOG: return "watchdog"
  if code == esp32.RESET-TASK-WATCHDOG: return "watchdog"
  if code == esp32.RESET-OTHER-WATCHDOG: return "watchdog"
  if code == esp32.RESET-CPU-LOCKUP: return "watchdog"     // HW-caught hang → watchdog family
  if code == esp32.RESET-BROWNOUT: return "brownout"
  if code == esp32.RESET-POWER-GLITCH: return "brownout"   // supply-voltage fault → brownout family
  return "unknown"
