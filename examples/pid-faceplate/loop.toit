// examples/pid-faceplate/loop.toit — the in-process shared object (replaces pubsub).
// A monitor wrapping one PI-Controller + ProcessSim; all tasks touch it via these
// methods, which serializes access. Last-write-wins falls out of the setters.
import pid2.pi-controller show PI-Controller
import .process_sim show ProcessSim

// Immutable view read by the ui/telemetry tasks.
class Snapshot:
  pv         /float
  sp         /float   // active setpoint (post velocity-limit)
  sp-manual  /float   // operator/gateway target
  out        /float
  out-manual /float
  auto       /bool
  kp         /float
  ti         /float
  constructor --.pv --.sp --.sp-manual --.out --.out-manual --.auto --.kp --.ti:

monitor Loop:
  ctrl_ /PI-Controller
  sim_  /ProcessSim
  ti_   /float := ?     // controller exposes kp publicly but not ti; track it here
  out_  /float := 50.0  // last computed output

  constructor --kp/float --ti/float --ks/int --pv/float --k/float --tau/float:
    ctrl_ = PI-Controller --kp=kp --ti=ti --ks=ks
    sim_  = ProcessSim --pv=pv --k=k --tau=tau
    ti_   = ti

  // One control step: PID computes output from current pv, process advances dT seconds.
  tick dT/float -> none:
    out_ = ctrl_.update sim_.pv
    sim_.step out_ dT

  nudge-sp delta/float -> none:
    set-sp_ ctrl_.sp-manual + delta

  set-sp sp/float -> none:
    set-sp_ sp

  // Private (unlocked) clamp+assign helper. Toit only locks public monitor
  // methods, so nudge-sp/set-sp can share this without self-deadlocking.
  set-sp_ sp/float -> none:
    v := sp
    if v < 0.0:   v = 0.0
    if v > 100.0: v = 100.0
    ctrl_.sp-manual = v

  nudge-out delta/float -> none:
    v := ctrl_.out-manual + delta
    if v < 0.0:   v = 0.0
    if v > 100.0: v = 100.0
    ctrl_.out-manual = v

  toggle-auto -> none:
    ctrl_.auto = not ctrl_.auto

  set-tuning kp/float ti/float -> none:
    ctrl_.tune --kp=kp --ti=ti --ks=ctrl_.ks
    ti_ = ti

  snapshot -> Snapshot:
    return Snapshot
        --pv=(sim_.pv)
        --sp=(ctrl_.sp)
        --sp-manual=(ctrl_.sp-manual)
        --out=out_
        --out-manual=(ctrl_.out-manual)
        --auto=(ctrl_.auto)
        --kp=(ctrl_.kp)
        --ti=ti_
