module collections_laws {
  import collections.* from "./collections"

  val removalOrder = ordered_head == { ret: 5, fault: "" }
  val fullMapUpdate = full_update == { ret: 8, fault: "" }

  run removalOrderTest = assert(removalOrder)
  run fullMapUpdateTest = assert(fullMapUpdate)

  var reached: bool
  action init = reached' = false
  action step = reached' = true
  val orderedSafe = not(reached) or removalOrder
  val updateSafe = not(reached) or fullMapUpdate
}
