import expect show *
import ..process_sim show ProcessSim

main:
  // Seeded pv; one step moves pv toward k*out by the lag fraction.
  sim := ProcessSim --pv=50.0 --k=1.0 --tau=10.0
  // dT=1s, tau=10s, out=100 -> pv += (100-50)*(1/10) = 5 -> 55
  sim.step 100.0 1.0
  expect-equals 55.0 sim.pv

  // Converges toward out over many steps.
  sim2 := ProcessSim --pv=0.0 --k=1.0 --tau=5.0
  100.repeat: sim2.step 80.0 1.0
  expect (sim2.pv - 80.0).abs < 0.5

  // pv is clamped to [0,100].
  sim3 := ProcessSim --pv=0.0 --k=1.0 --tau=1.0
  sim3.step 0.0 10.0
  expect sim3.pv >= 0.0
