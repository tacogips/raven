module fault_spec {
  import stdlib_fault.* from "./stdlib_fault"

  run zeroDivisorTest = assert(fault_div.fault == "Div_By_Zero")
  run zeroRemainderTest = assert(fault_rem.fault == "Div_By_Zero")
  run shortCircuitTest = assert(skipped_fault == { ret: false, fault: "" })
  run rollbackTest = {
    val start = { n: 7 }
    val result = fault_update(start)
    assert(result.fault == "Div_By_Zero" and result.st == start)
  }
}
