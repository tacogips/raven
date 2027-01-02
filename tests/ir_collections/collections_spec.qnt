module collections_spec {
  import collections.* from "./collections"

  val capacityFaults =
    append_fault({ mark: 4 }).fault == "Capacity_Exceeded" and
    map_fault({ mark: 4 }).fault == "Capacity_Exceeded"

  run capacityFaultsTest = assert(capacityFaults)
}
