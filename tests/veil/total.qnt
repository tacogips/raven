module total {
  type M = Nil | One(int)
  var n: int
  action init = n' = 0
  action step = n' = if (n < 60) n + 1 else n
  pure val S = Set(1, 2, 3)
  pure val L = [3, 1, 2]
  pure val K = Map(1 -> 5, 2 -> 6)
  pure val nil: Set[int] = Set()
  pure val none: List[int] = []
  pure def t(i: int): bool = and {
    i == 0 implies 5.to(2) == nil,
    i == 1 implies range(5, 2) == none,
    i == 2 implies range(-1, 2) == [-1, 0, 1],
    i == 3 implies K.put(1, 9).put(7, 1) == Map(1 -> 9, 2 -> 6, 7 -> 1),
    i == 4 implies S.mapBy(x => x * x) == Map(1 -> 1, 2 -> 4, 3 -> 9),
    i == 5 implies Set((1, 2), (3, 4)).setToMap() == Map(1 -> 2, 3 -> 4),
    i == 6 implies Set(1, 2).setOfMaps(Set(3, 4)).size() == 4,
    i == 7 implies nil.setOfMaps(Set(3)).size() == 1,
    i == 8 implies tuples(Set(1, 2), Set(3)).size() == 2,
    i == 9 implies Set(Set(1), Set(2, 1)).flatten() == Set(1, 2),
    i == 10 implies Set(1, 2).powerset().size() == 4,
    i == 11 implies S.exclude(Set(2, 9)) == Set(1, 3),
    i == 12 implies S.intersect(Set(2, 9)) == Set(2),
    i == 13 implies S.union(Set(2, 9)).size() == 4,
    i == 14 implies nil.subseteq(S) and not(S.subseteq(nil)),
    i == 15 implies L.append(4).concat([5]) == [3, 1, 2, 4, 5],
    i == 16 implies L.indices() == Set(0, 1, 2) and none.indices() == nil,
    i == 17 implies L.length() == 3 and none.length() == 0,
    i == 18 implies Set(0, 1).allListsUpTo(2).size() == 7,
    i == 19 implies Set(1).allListsUpTo(0) == Set([]),
    i == 20 implies { a: 1, b: 2 }.with("a", 3) == { a: 3, b: 2 },
    i == 21 implies (1, 2)._2 == 2,
    i == 22 implies One(3) != One(4) and Nil != One(1),
    i == 23 implies -(5) - 3 * 2 == -11,
    i == 24 implies (true iff false) == false,
    i == 25 implies S.contains(2) and 2.in(S) and not(5.in(S)),
    i == 26 implies K.keys() == Set(1, 2),
    i == 27 implies Nat.contains(3) and not(Nat.contains(-1)) and Int.contains(-1),
    i == 28 implies S.fold(0, (a, x) => a + x) == 6,
    i == 29 implies L.foldl(0, (a, x) => a * 10 + x) == 312,
    i == 30 implies L.foldr(0, (x, a) => a * 10 + x) == 213,
    i == 31 implies L.select(x => x > 1) == [3, 2],
    i == 32 implies nil.forall(x => false) and not(nil.exists(x => true)),
    i == 33 implies S.filter(x => x > 1).map(x => x * 2) == Set(4, 6),
    i == 34 implies Set(1, 2) == Set(2, 1, 1),
    i == 35 implies Map(1 -> 2, 3 -> 4) == Map(3 -> 4, 1 -> 2),
    i == 36 implies 1.to(3).size() == 3 and (-2).to(0).size() == 3,
    i == 37 implies K.set(1, 7) == Map(1 -> 7, 2 -> 6) and K.setBy(2, v => v + 1).get(2) == 7,
    i == 38 implies L.slice(1, 3) == [1, 2] and L.slice(1, 1) == none and L.slice(3, 3) == none,
    i == 39 implies L.replaceAt(2, 9) == [3, 1, 9] and L.head() == 3 and L.tail() == [1, 2] and L[1] == 1,
    i == 40 implies 0 ^ 3 == 0 and (-2) ^ 3 == -8 and 5 ^ 0 == 1,
    i == 41 implies Set(1).allListsUpTo(-1) == Set([]),
    i == 42 implies "a" != "b" and Set("a", "b").size() == 2,
    i == 43 implies (match One(4) { | One(x) => x | _ => 0 }) == 4,
    i == 44 implies Set((1, 2), (2, 3)).setToMap().get(1) == 2,
    i == 45 implies Bool.size() == 2,
    i == 46 implies (if (i > 3) 1 else 2) == 1,
    i == 47 implies Set(L, none).map(x => x.length()) == Set(0, 3)
  }
  pure def u(i: int): bool = and {
    i == 48 implies -7 / 2 == -3, i == 49 implies 7 / -2 == -3, i == 50 implies -7 / -2 == 3,
    i == 51 implies -7 % 2 == -1, i == 52 implies 7 % -2 == 1, i == 53 implies -7 % -2 == -1,
    i == 54 implies Set((1, 2), (2, 3)).setToMap().get(2) == 3
  }
  val safe = t(n) and u(n)
}
