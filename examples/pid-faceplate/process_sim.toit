// examples/pid-faceplate/process_sim.toit — first-order lag process model.
// pv' = pv + (k*out - pv) * (dT/tau). Pure; no I/O. Output/pv on a 0-100 scale.
class ProcessSim:
  pv  /float := ?
  k   /float
  tau /float

  constructor --pv/float=50.0 --k/float=1.0 --tau/float=10.0:
    this.pv = pv
    this.k = k
    this.tau = tau

  // Advance one step of dT seconds given controller output (0-100). Updates pv.
  step out/float dT/float -> none:
    pv = pv + (k * out - pv) * (dT / tau)
    if pv < 0.0:   pv = 0.0
    if pv > 100.0: pv = 100.0
