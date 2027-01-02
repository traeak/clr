# CLR Fixes Log

This document records bugs found and fixed during vendor wrapper testing, including root cause analysis and fixes applied.

---

## Fix: Freeing the items of a list was reported as a double free

**Date:** 2027-01-01

- **A loop that frees what each item of a list owns was reported as a double free**, e.g. `for (lists.items) |*list|
  list.deinit(gpa);`. CLR can't tell the items apart, so the second run freed the same memory again. What belongs to an item
  now counts as allocated again when another run of a `for` over a slice starts, because that run uses another item. It is
  freed after the loop. Memory that the items don't lead to isn't changed. (`slice_cond_br`, `next_element`)
- **An element of a slice was taken from the first value that the slice can have.** For a list that started empty, that was the
  constant `&.{}`, so freeing an item was reported as a free of constant memory, and errors with the other values were
  missed. An element can now come from every value of the slice that isn't empty. (`ArrayElemVal`)
- Tests: `test/integration/nested_lists.bats`, "the next run of a loop over a slice uses another element", "an element of a
  slice that can be empty comes from the other slices it can be"

---

## Fix: Programs with many globals couldn't be checked

**Date:** 2027-01-01

- **The analyzer of a program with more than about 1000 globals didn't compile**, with "evaluation exceeded 1000 backwards
  branches". The globals are created in a loop at compile time, and each one that refers to others looks them up in all of
  them. Both loops now get a limit that fits the number of globals. (`initWithGlobals`, `createGlobalEntity`)
- Tests: `test/integration/many_globals.bats`, "a program can have more globals than a loop at compile time may have runs
  by default"

---

## Fix: False double free after `toOwnedSlice` and `clearAndFree`

**Date:** 2027-01-01

- **`ArrayList.clearAndFree` frees the memory and sets the length to 0, but keeps the pointer.** `toOwnedSlice` uses it. A
  `deinit` afterwards frees an empty slice, which was reported as a double free, and using the list again as a use after
  free. If the memory of a slice was freed and its length is then set to 0, the slice is now taken for an empty one.
  (`releaseEmptiedSlice`)
- Other pointers to the memory are still reported, and so are errors that the false report hid before, like a leak of
  the owned slice.
- Tests: `test/integration/emptied_list.bats`, "a slice doesn't hold freed memory anymore after its length is set to 0"

---

## Fix: A free that was ignored because of a value that can't occur

**Date:** 2027-01-01

- A slice can be one of several values, and one of them can be impossible: the result of a `remap` that always fails,
  because the slice was empty. Freeing such a slice did nothing, so a double free was missed. Impossible values are now
  skipped if there also is an allocation. (`isImpossibleMember`)
- Tests: `test/integration/growing_list.bats`, "a value that can't occur doesn't keep the others from being freed"

---

## Fix: Missed leaks of memory that only a variable holds

**Date:** 2027-01-01

- **A `std.ArrayList` without `deinit` wasn't reported.** The check at the end of a function only looked at pointers that
  are the result of an instruction. What a branch, a loop or a called function put in a variable is only in the variable,
  often as one of several possible pointers. These are checked now too. (`appendVariablePointers`)
- After a failed call, the state of the variable is the same as after one that succeeded. So memory that a called function
  allocated is only checked at the normal end of the function, like that in optionals.
- Lists in an arena that comes from the caller or a global aren't reported, as they are freed with the arena.
- Tests: `test/integration/never_freed.bats`, "a list that is never freed is found in its variable"

---

## Fix: False leak for a list that grows in a branch or loop

**Date:** 2027-01-01

- **`std.ArrayList` and similar code grow memory with `remap`, or with a new allocation if that fails.** Afterwards the
  pointer can be either. The result of the `remap` exists on both paths, but is only an allocation on one. The merge of
  the pointer asked the merged state, which didn't have that result yet, and took it for one that nothing was assigned to.
  The next branch or loop merge then reported the allocation as leaked. Now each path is asked about its own pointer.
  (`mergeCandidates`)
- Because of the lost allocation, later errors with such memory could be missed or reported as a leak.
- Tests: `test/integration/growing_list.bats`, "pointer merge keeps a target that only one path assigned"

---

## Fix: Code after the first error that CLR couldn't check

**Date:** 2027-01-01

Now that the check goes on after a possible error, it reaches code that it stopped at or reported wrongly:

- **A function can end with a `switch` where no case returns.** Looking at what follows it read past the end of the
  results. (`Inst.localsAreStale`)
- **One value can be cast to a pointer to several**, e.g. a struct to `[*]const i32`. Such a pointer is now marked like
  the one of `std.mem.asBytes` (`raw_bytes`), and keeps the mark when it is returned or stored in a struct. Reading after
  a single number or struct, and freeing a struct as a slice, are still reported.
- **A struct can be made with a pointer to one of several values.** The field had no memory state.
- **`@memcpy` from a constant that only an exported function uses.** It also marks the destination as set now.
- **The address of a field can be returned if the struct is the caller's.** It was reported as a stack pointer escape,
  because taking the address made the field look like one of the function that did it. Ordinary programs had this too.
- Tests: `test/integration/views.bats`, `exported.bats`, `stack_pointer.bats`

---

## Fix: Possible errors for arrays that a loop fills in part

**Date:** 2027-01-01

- **If it is only unclear how much of a number array a loop has set, a use is reported as a "possible error"**, because
  such code often knows it from a counter or the length of a slice. The check goes on as if the value was set, so it finds
  later errors too. It still fails at the end, because CLR can't tell such code from code that reads too much. The
  summary of exported functions counts functions with only possible errors on their own.
- **Everything else is reported as before:** other types than number arrays, arrays that a branch outside of a loop
  leaves undefined, arrays that are made in the loop, arrays that were set before the loop made them undefined again,
  and arrays that a function only sets completely on some paths.
- Each reason is only printed once, however often the array is used.
- Tests: `test/integration/possible_errors.bats`

---

## Fix: Buffers that a function only fills if it succeeds

**Date:** 2027-01-01

- **After `if (!read(&buffer)) return;` the buffer counts as set**, if `read` set it on every path that can return
  true. A merge of the returning paths now notes for which result a number array is set (`set_if` in
  `undefined_safety.zig`), and the branch that checks the result uses it. This also works for blocks, so for
  `if (!read(&buffer) or buffer[0] != 1) return;`.
- **`if (buffer.len == 0) return true;` in `read` is no path that leaves something unset**, because there is nothing to
  set. This only counts for slices that certainly are a whole variable or allocation (`PointerInfo.whole`).
- **A pointer to either a filled buffer or other data can be read.** For a function that returns one of two slices, each
  candidate notes whether it was set where the paths came together (`PointerInfo.filled`). Storing something undefined
  forgets this again.
- Tests: `test/integration/filled_buffers.bats`

---

## Fix: False leak of the caller's memory

**Date:** 2027-01-01

- **A `return` in a loop or `switch` could report memory of the caller as leaked**, if it was passed as the first
  argument. Loops and cases of a `switch` didn't pass on `base_gid`, which says what belongs to the caller. Real leaks
  were reported with the caller's variable then. Ordinary programs were affected too.
- Tests: `test/integration/allocator_control_flow.bats`

---

## Fix: More loops that fill an array are recognized

**Date:** 2027-01-01

- **A loop can use `try`.** Only if an error returns from the function and the array is its own variable, because a
  caller can go on with an array that is partly set.
- A loop can call a method of a struct that only holds numbers and pointers to constants, like a reader of bytes.
- A loop can pass the result of a division to a function. Codegen didn't know the type of such a value.
- **Loops in a `switch` are looked at like those in an `if`** (`bodiesOf` in `counted_loops.zig`). This also applies
  to short loops that are run exactly. A `switch` with a labeled `continue` is still left out.
- Tests: `test/integration/filled_arrays.bats`

---

## Fix: Values that refer to each other

**Date:** 2027-01-01

- **A ring of pointers, like a doubly linked list with `next` and `prev`, could stop the analyzer, also in ordinary
  programs.** `setNameOnUndefined`, `setDefinedRecursive` and seven others followed the pointers without an end. They
  now remember where they have been (`Refinements.Followed`). `std.DoublyLinkedList` works too.
- Copying a ring to another table didn't end either. `copyTo` now shares its code with
  `copyValuePreservingPointerTargets`, and the copy of a ring is a ring.
- **Merging branches copied a list again for each pointer to it**, so it grew with every merge until the stack was used
  up. A merge now copies what a branch made only once (`Merged` in `tag.zig`), and an optional keeps pointing to what
  the function already had. So two pointers to the same new value still lead to the same one afterwards.
  A list whose nodes are moved in nested loops can still take longer than the time limit.
- **Memory from C code that holds structs of several types stopped the analyzer.** The first cast decided what it holds.
  A pointer that is cast to a struct with other fields now gets a target of its own (`exported.describeOtherStruct`).
- Tests: `test/integration/rings.bats`, `test/cases/exported/accepts_{ring,linked_items,block_of_structs}.zig`

---

## Feature: A limit for recursion

**Date:** 2027-01-01

- **A function that calls itself kept the analyzer running until its time or memory was used up, unless it knew
  when the recursion ends.** Both branches of an unknown condition run, so the one with the recursive call was
  always taken again. Now such a function is followed three levels deep, and the path that would go deeper ends
  there, like one that exits the program. (`Inst.recursesTooDeep`, `test/cases/recursion/`)
- Where something is known at each level, e.g. that a list goes on, the recursion is followed further: without a
  limit if nothing else is unknown, and for 200 calls otherwise.
- If no path returns, the code after the call is skipped. CLR prints a warning then.
- What is missed is described in LIMITATIONS.md.

---

## Fix: Constants whose fields are all null

**Date:** 2027-01-01

- **After `var pair: Pair = .{};` with two optional fields that are null by default, CLR only knew that about the
  first one.** The compiler keeps a constant whose fields are all the same as one repeated value, and codegen took
  that for the value of the first field. So `pair.second.?` wasn't reported, and
  `if (pair.second) |second| allocator.destroy(second)` was reported as a free of global memory. Freeing a tree
  recursively stopped the analyzer.
  (`test/cases/null_safety/known_null/struct_all_null*.zig`, `test/cases/recursion/accepts_tree.zig`)

---

## Fix: Exported functions that took longer than 120 seconds

**Date:** 2027-01-01

- **Libraries with large globals were too slow to check.** CLR describes what every global can lead to, and then went
  through all of it for each value in each branch. None of the changes affects what is reported.
- `merge` in `memory_safety.zig` looked for the optionals that hold an allocation in every branch that didn't free it. This
  took up to 98% of the time, but only matters if another branch freed it (`anyBranchKeeps`).
- `checkEarlyReturnLeaks` and `onFinish` only collect what arguments and globals lead to if something can leak at all
  (`anyCanLeak`), and visit each value once for all globals together.
- The allocator of the analyzer no longer records a stack trace for each allocation (`core.DebugAllocator`), and
  `Refinements.clone` copies the table at once.
- In urtz, 16 of the 27 exported functions in `server/main.zig` took longer than 120 seconds. Now all of them finish.
- Test: `exported.bats`, "checks exported functions of a library with large globals in time".

---

## Feature: Exported functions

**Date:** 2027-01-01

- **CLR checks each function that a program exports**, such as `export fn`, with a caller that it doesn't know. A library
  for C has no `main`, so nothing was checked before.
- `src/clr.zig` keeps exported functions as additional roots and lists them at the end of the generated program.
  `lib/exported.zig` runs them one after the other, each in its own process with a limit of 120 seconds, and makes the
  values that C code can pass, return or store in globals. `ctx.exported` tells the analyses that this is the case.
- Memory of C code (`from_caller`) isn't a leak, and any of its variants and optionals have to be checked first.
- `.?` on a global, or on a field or element of one, is accepted there, because another function usually sets it first.
- `if (p) |x|` with a `[*c]` pointer, and casting an optional pointer to one that can't be null, no longer stop the
  analyzer. This also helps ordinary programs.
- What CLR assumes about callers is in LIMITATIONS.md ("Exported Functions").
- Tests: `lib/exported_test.zig`, `src/codegen_test.zig`, `test/integration/exported.bats`.

---

## Fix: Values made in a branch that returns them

**Date:** 2027-01-01

- **Errors were missed, or the analyzer stopped, if a branch made a value and returned a pointer to it** while the function
  went on without that branch. Both gave the same numbers (GIDs) to different entities, and merging the returns took
  them for the same ones.
- Each early return now knows how many entities it shares with the function (`State.shared_len`, set by
  `Inst.addEarlyReturns`). The merge copies what comes after that.
- Tests: `lib/Inst.zig`, `lib/Refinements.zig` ("copyToSlotSharing ..."), `test/integration/undefined.bats` ("made in a
  branch that returns it").

---

## Fix: Checks of values that refer to each other

**Date:** 2027-01-01

- **Some checks followed pointers without an end** if values refer to each other, like the nodes of a ring. The checks for
  stack escapes, leaks and open files when a function returns, and the one that prepares what a pointer refers to, now
  visit each value once.
- Other functions still don't, so such a program can still stop the analyzer. See "`.recursive` type placeholder" in LIMITATIONS.md.
- Tests: `lib/analysis/memory_safety_test.zig` ("ret_safe checks values that refer to each other").

---

## Fix: Structs returned in an optional

**Date:** 2027-01-01

- **The analyzer stopped for functions that return a struct literal in an optional**, like
  `fn next() ?Pair { return .{ ... }; }`. Zig fills in the struct through `optional_payload_ptr_set`, which was handled
  like an ordinary cast.
- The new tag `OptionalPayloadPtrSet` returns a pointer to the payload and marks the optional as having a value.
- Tests: `lib/tag.zig` ("optional_payload_ptr_set points to the payload"), `test/integration/returned_struct.bats`.

---

## Fix: Const pointers to fields of globals

**Date:** 2027-01-01

- **A field of a global with both a `*T` and a `*const T` address was described twice.** What one pointer wrote wasn't
  seen through the other, which led to false alarms and missed errors.
- `src/clr.zig` now keeps one entity for each field (`field_addresses`), and links all addresses to it.
- Tests: `test/integration/undefined.bats` ("a const pointer" to a field of a global).

---

## Fix: Globals in imported files

**Date:** 2027-01-01

- **The analyzer stopped if a function used a global of an imported file**, e.g. `settings.limit`. Only globals whose name
  starts with the name of the root file were registered.
- `isUserGlobal` in `src/codegen.zig` now decides by the module that the file belongs to, so all files of the program count.
- Tests: `test/integration/several_files.bats`.

---

## Fix: Operands of vector comparisons

**Date:** 2027-01-01

- **`cmp_vector` read the result type and the position of its extra data as if they were the operands.** That compared the
  wrong instructions and could crash the compiler. `payloadCmpVector` now reads the operands from the extra data.
- Tests: `src/codegen_test.zig` ("cmp_vector reads its operands from the extra data"), `test/integration/vectors.bats`.

---

## Fix: Crash when a function with early returns reads optionals

**Date:** 2027-01-01

- **The analyzer stopped with "index out of bounds"** for functions that return early from a check of an optional and have
  more local variables after it. Merging early returns asks `heldByNull` about each entity of the function, but a path
  that returned earlier doesn't have the later ones.
- `heldByNullInBranch` now treats entities that a path doesn't have as unknown there (`ctx.merge_base_len`).
- Tests: `test/integration/optional_leaks.bats` ("no error if a function that reads two optionals returns early").

---

## Fix: Leaks of allocations in optionals

**Date:** 2026-12-31

- **A leak was missed if only an optional held the allocation**, e.g. `var p: ?*u8 = try a.create(u8);` or an optional
  field. The leak check looked at pointers that are the result of an instruction, and here there is none.
  `collectLocalPointers` now also looks into optionals, and into structs with optional fields.
- Code like `if (p) |x| destroy(x);` must not be reported. The path for null doesn't free anything, but there the
  allocation doesn't exist (`heldByNull`), so a merge no longer counts that path as one that didn't free it.
- A null check only marks the value it loaded, not the variable. `Indirected.checked_null` remembers that a path found
  null where CLR had assumed a value.
- The optional that `remap` returns is left out (`Inst.is_remap_result`), because its branches free a copy.
- At an early return, allocations made by a called function are left out. See LIMITATIONS.md.
- Tests: `test/integration/optional_leaks.bats`.

---

## Fix: Writes to freed memory

**Date:** 2026-12-31

- **Writing through a pointer to freed memory was never reported**, e.g. `p.* = 2;` after `destroy(p)`. Only reads were
  checked. `store` in `memory_safety.zig` now makes the same check, also for memory that only one path freed.
- Three programs in `test/cases/partly_freed/` wrote to the memory before they freed it again. The write is now reported
  first, so it was removed there, and the tests still cover the double free.
- Tests: `test/integration/write_after_free.bats`.

---

## Fix: Memory that only some paths free

**Date:** 2026-12-31

- **A double free after `if (c) destroy(p);` was missed, and a use of `p` was reported as a leak**, because the merge takes
  memory for allocated if one path didn't free it.
- A pointer now remembers if a path freed what it refers to while it still did (`PointerInfo.dangling`), and the
  allocation remembers where (`Allocated.partly_freed`). It has to be the pointer: a path that frees often gives it a new
  value, like a list that grows, and using it then is correct.
- Not for entries of a HashMap: a loop over the map frees one entry per run, and the next run has another one.
- Early returns don't set it. A function that frees its argument and returns usually tells its caller, e.g. with an error.
- Tests: `test/integration/partly_freed.bats`.

---

## Fix: Jumps out of a block

**Date:** 2026-12-31

- **CLR forgot the state of a path that left a block early**, e.g. with `if (c) break :blk;` or `continue`. The code that
  the jump skips was analyzed as if every path ran it, so undefined variables and leaks after it were missed.
- `findOpenBlocks` in codegen finds the blocks that a jump can leave while there is code left in them.
  `Inst.open_block` saves the state before such a block, every path to its end is collected (`Inst.collectJump`), and
  `Inst.close_block` merges them into the saved state. Loops already did the same for the paths that leave them.
- A path that jumps to the end of such a block now counts as ended for the branches around it, in codegen
  (`NullChecks.isReached`, `NullChecks.jumpsOut`) and in lib/. If no path reaches the end, what follows is skipped.
- This also removes a false double free: a block that frees something and returns, unless a path breaks out of it first.
- The message for an undefined array now names the array. In a loop like `for (&x) |*w|` it could say `w`, because
  the name of a pointer replaced the name of what it points to.
- Tests: `test/integration/block_jumps.bats`.

---

## Fix: Arrays filled by a loop

**Date:** 2026-12-31

- **Reading an array that a loop had filled was reported as a use of undefined memory**, because the state of
  the loop that never ran was merged into it. Codegen now looks for loops that run at least once and set
  whole arrays (`FillingLoops`), and `Inst.filling_loop` leaves out the exit before the first run.
- **The elements of an array share one state, so one write makes all of them defined.** The exit before the first run
  was what kept errors like a loop over half of an array visible. The proof therefore has to
  cover every write, and rejects loops that end early, skip code, or can be skipped themselves.
- **A function can't see whether an argument points to a whole variable** or to a part of one, like `fill(x[0..8])`.
  Calls now say so (`Inst.passWhole`), also for `x[0..]`, and the loop uses the old merge if an argument it fills isn't whole.
- **A function called in the loop can set one element of a global array.** The old merge is used if a run set
  something global that was undefined (`undefined_safety.defines_globals`).
- Tests: `test/integration/filled_arrays.bats`, with 10 correct programs and 29 that have to be reported.

---

## Fix: Pointers from `orelse continue` with several targets

**Date:** 2026-12-31

- **`error.InvalidReallocInput` stopped the analyzer** when a pointer from `maybe_pointer orelse continue` was freed and
  could point to several allocations, e.g. in a loop over a slice whose length isn't known. The path that continues
  leaves the block without a value, and the merge took the block's unset target for one more candidate.
  `mergeCandidates` now leaves out targets that nothing was assigned to, like `addPointerCandidates` does.
  (`test/cases/array_elements/continue_double_free.zig`)
- "splitScalar traversal cleans nullable pointer groups" still fails: it now gets the false double free that
  `LIMITATIONS.md` describes for slices with a runtime length.

---

## Fix: Iterators that keep their position in a field

**Date:** 2026-12-31

- **Freeing what an iterator yields was reported as a double free**, because CLR didn't know that
  `if (self.yielded) return null;` is taken the second time. Integers and booleans in fields of struct
  variables now have a value if it is known (`lib/analysis/known_value.zig`). Codegen writes the value of constants, and
  for a branch or `switch` that can depend on a known value also what to skip after each case
  (`skipAfterKnown`). `Inst.known_cond_br` and `Inst.known_switch_br` then only run the one that is taken.
- **A value that is out of date would hide errors**, so every tag has to be listed in `known_value.after_apply`.
  Whatever can write memory that CLR doesn't follow makes values unknown, see "Known Values" in
  `LIMITATIONS.md`. (`test/cases/known_values/stale_*.zig`)
- **A double free after a branch that breaks out of a block or returns was missed**, if the other branch ended. A
  `return` counted as the end of the whole branch, also for the paths that had left it before. `branchEnd` in codegen
  now says that such a branch goes on. (`test/cases/null_safety/branches_end/breaks_or_returns_in_branch.zig`)
- **A struct literal with a slice of optionals stopped the analyzer** with "null_safety must be set on optionals", if
  the slice referred to a short array. The stand-in for the elements was left without a state.
  (`test/cases/null_safety/known_null/struct_literal_slice_of_optionals.zig`)

---

## Fix: Nulls in array and struct literals

**Date:** 2026-12-31

- **Freeing the elements of a literal like `[_]?*u8{ first, null, second }` was reported as a free of global
  memory.** Codegen left out that an element is null if the others are only known at runtime, so the analyzer
  took it for a pointer to a constant. The same went for a field like `.second = null`. Codegen now tells the type of
  such an element (`nullTypeString`), and `null_safety.aggregate_init` records the null.
  (`test/cases/null_safety/known_null/{array,struct}_literal_*.zig`)

---

## Fix: Loops that were only recognized some of the time

**Date:** 2026-12-30

- **The same program could get a different result from one compilation to the next**, e.g.
  `error.InconsistentBranches` instead of a double free. To prove that a loop counter isn't changed
  anywhere else, codegen looks for other uses of it. It also searched memory that the compiler never
  sets: the rest of the last word of a variable's name, and the unused part of short instructions.
  If that happened to look like the counter, the loop wasn't counted. The check whether a pointer to
  the length of a slice is only loaded had the same problem. Both now leave that memory out
  (`isUsedInExtra` and `isUsedInData` in `src/counted_loops.zig`).

---

## Fix: Branches that all end

**Date:** 2026-12-30

- **Code after an `if` or `switch` was analyzed even if no branch reached it**, e.g. because each one exits the
  program or calls a function that does. Its result was then never set, and using a pointer to a struct
  stopped the analyzer with a panic. The same happened if the other branches leave with `return` or `break`,
  and for `orelse` with a function that exits. Codegen now tells which branches can end
  (`Inst.BranchEnd`), and the code that isn't reached is skipped. A branch only counts as ended if
  no other path in it goes on. (`test/cases/null_safety/branches_end/`)

---

## Fix: Functions that exit the program

**Date:** 2026-12-30

- **Code after a call was analyzed even if the called function never returned.** Its result was then never set. If
  that was a pointer to a struct, using it stopped the analyzer with a panic, e.g. for a helper with
  `return node.next orelse std.process.exit(1);` at the end of a list. A function now tells its caller whether a
  return was reached (`Inst.returnedGid`), and codegen skips the code that only this path reaches, like
  after null checks. (`test/cases/null_safety/helper_exits/`)

---

## Fix: Checks that exit the program

**Date:** 2026-12-30

- **Code after `orelse std.process.exit(1)` was analyzed even if the optional is always null**, with the same
  panic for lists as below. Codegen now also skips it. A path that ends like this isn't checked
  for leaks. `orelse unreachable` and `orelse @panic` are still reported.
  (`test/cases/null_safety/program_exits/`)
- **A function that returns early and otherwise exits or panics stopped the analyzer with a panic.** This was a
  mistake in the previous fix: with a single returning path, the locals of the rest of the function
  referred to a table that was replaced. (`test/cases/allocator_safety/early_return/`)

---

## Fix: Checks that always leave

**Date:** 2026-12-30

- **Code after `orelse break` or `orelse return` was analyzed even if the optional is always null.** In a
  loop over a list or a recursive function, that stopped the analyzer with a panic at the last node.
  Codegen now emits `Inst.null_check_br` for null checks whose other branch goes elsewhere, and
  finds out which code only the branch for a value reaches. If the null is known, the generated
  code skips exactly that. (`test/cases/null_safety/list_exits/`)
- **Returns in a loop were lost unless they were in the last iteration.** A search in a list counted as
  always returning null. Returns are now kept from every iteration.
- **A function that always fails was reported wherever its value would be used**, even with `catch`. The
  branch for the value is now skipped like that for a known null. `catch unreachable` is still
  reported. (`test/cases/allocator_safety/known_error/`)
- **An allocation both stored in a global and returned was split in two** if the function's only
  path to the end was a return in a branch. The state of that path is now used as it is, without a merge.
  (`test/cases/allocator_safety/global_nulls/freed_by_caller.zig`)

---

## Fix: Nulls inside of globals

**Date:** 2026-12-30

- **An optional inside of a global wasn't known to be null or to have a value.** A loop over a list of
  global nodes went on after the last one and caused a panic, `slots[1].?` was an error even if the
  element had a value, and unwrapping a null field could be missed. Codegen now records the optionals
  while it walks the initial values, and `Refinements.setNestedOptionals` sets their state. If array
  elements that share an entity differ, it stays unknown.
  (`test/cases/allocator_safety/global_nulls/`)
- **The value of an optional global counts as proven**, like that of a local set to `&node`. So a loop
  from `head` or `first.next` that frees a list isn't taken to end before the first node.
- **An optional behind an optional global, like `var head: ?*Node = &first;`, had no state.** The
  analyzer panicked at the end of programs without errors.

---

## Fix: Pointers inside of globals

**Date:** 2026-12-29

- **A pointer in a struct, array, optional or error union of a global had a target of its own.** An
  allocation stored through it was reported as undefined memory, and errors through it were missed.
  Codegen now walks the initial values, and the analyzer links these pointers with
  `Refinements.setNestedTargets`. Elements that share an entity get the targets of all of them.
  (`test/cases/allocator_safety/global_pointers/`)
- **Global nodes of a linked list crashed the analyzer.** A type that contains itself is cut off with
  a `.recursive` entity without a target, which is written as target 0. Some code followed it to
  entity 0, which could be that same entity. Now it stops there, as the other code did already.
- **Constant addresses of tuple fields caused a panic.** They are registered like those of structs.

---

## Fix: Globals that start as a pointer to another global

**Date:** 2026-12-29

- **`var cursor: *u8 = &bytes[2];` broke the build of the analyzer.** So did pointers to constants
  and functions, and to a global that no function refers to. The target had to be a `GlobalDef`
  of its own. Codegen now collects the initial values of global pointers when all functions are
  generated, and `main` of the analyzer links them with `Refinements.setGlobalTarget`.
  (`test/cases/allocator_safety/global_pointers/`)
- **A const pointer in a global had a value of its own**, so what was stored in the global later
  counted as undefined.
- **`@fieldParentPtr` on a global pointer to a field was an error.** Constant addresses in globals
  now record which field they come from.
- **A global slice wasn't linked to its array.** Storing allocations through it was reported as a
  leak.

---

## Fix: Constant addresses in global arrays

**Date:** 2026-12-29

- **`slots[3]` on a global array caused a panic**, for loads and stores and any element type. The
  compiler turns it into a constant address that nothing registered. Codegen now works out which
  part of the global such an address refers to, and `main` of the analyzer links it with
  `Refinements.addGlobalPart`. This covers fields of structs in arrays, arrays in structs, nested
  structs and nested arrays. (`test/cases/array_elements/global_parts/`)
- **`fill(&slots)` was reported as a leak** if `fill` takes a slice. Constant slices are linked with
  `Refinements.addGlobalSlice`.
- **Different pointers to one global had values of their own**, e.g. `&slots` as a const pointer.
- **Elements of an array in a global struct were taken for the array.**
- **A global slot counted as stack memory** after a pointer was stored through its address. That
  caused false stack escapes. (`tag.zig`: "a slot in a global stays there ...")
- **A loop over a part of a long global array ran as if it covered all of it.** `Inst.globalsFitLoop`
  checks that.
- **`std.fmt.bufPrint` to a global buffer caused a panic.**

---

## Fix: Panics on constants and global arrays

**Date:** 2026-12-29

- **Storing `.{}` to a node of a list caused a panic.** The type of a constant has one more
  level than that of the memory it is stored to, where the type refers to itself. The store
  reused the target of the old pointer, which had no fields. It now makes a new target if the
  structure differs. (`test/cases/allocator_safety/recursive/constant_node.zig`)
- **A null in a constant struct counted as a value.** Codegen typed it like any other optional.
  Unwrapping it wasn't reported, and the code for the non-null case ran. If a branch set such a
  field, freeing it later was an error, and a leak of it was missed.
  (`constant_null_field_unwrapped.zig`, `constant_null_filled_in_branch.zig`)
- **Elements of global arrays and constant tables caused a panic.** `ptr_elem_ptr`, `ptr_add`,
  `ptr_sub` and `array_to_slice` only accepted instructions, and `array_elem_val` expected every
  constant to be a tracked global. (`test/cases/array_elements/globals/`, `constants/`)
- **A global array that starts undefined wasn't an array.** The wrapper for undefined
  replaced its multiplicity. Optionals inside a global had no null state.
- **The length of one of several strings caused a panic**, also for a local array:
  `names[i].len` with an index that is only known at runtime. So did unwrapping such an
  optional. (`constants/local_string_at_index.zig`)

---

## Fix: Known nulls

**Date:** 2026-12-28

- **Branches that needed the value of a known null were analyzed.** `if (f()) |x|`, where
  `f` returns null, and `while (list) |node|` over an empty list reported errors in code
  that never runs. `Inst.cond_br` now leaves such a branch out, like one that returned.
  If the other branch reaches `unreachable`, the null is reported.
  (`allocator_safety/loops/optional_iterator_empty.zig`, `null_safety/known_null/`)
- **A returned or copied null wasn't recorded.** `return null` made the result unknown, and
  `a = b` made `a` non-null even if `b` was null.
- **Optionals counted as null when they weren't.** That was only a wrong error before, but
  would now hide errors. A null loaded from an array element, or through a pointer that can
  have several targets, is unknown. So are nulls that an atomic operation, `@memcpy`,
  `@memset`, `@memmove` or a C function may have replaced. Changing where a pointer points
  no longer changes the state of its old target.

---

## Fix: Union variants after branches

**Date:** 2026-12-28

- **A `switch` over a union made its variant ambiguous.** Each case marks its variant
  as active, and the merge took that for a store. `VariantSafety.tag_check` now records
  that a variant comes from a check. Cases for a variant that the union can't hold don't
  count in the merge unless they store to it.
  (`test/cases/variant_safety/switch/switch_keeps_variant.zig`)
- **A variant that every branch replaced still counted as active.** The merge only added
  variants. (`branch_replaces_variant.zig`)
- **What branches store in union globals is merged.** They were left out because of the
  first bug. (`globals/global_branch_changes_variant.zig`)

---

## Fix: Stores to globals in branches

**Date:** 2026-12-28

- **Merges lost what a branch or loop stored in a global.** Merging started from the
  instruction results, and none has to refer to a global. A global that every branch set
  still counted as undefined or null, and one that a branch made undefined counted as
  defined. `splatMerge` now also merges globals, except unions.
  (`test/cases/undefined_safety/globals/branch_store_valid.zig`)
- **The same for functions that return only from nested blocks.** Paths that return an
  error are left out if others succeed. Different targets with the same GID were also
  taken for one here, as in branches before. (`early_return_store_valid.zig`)
- **An allocated slice in a global could not be freed.** `free` reported global memory
  because the slice itself is stored in a global. It now looks at what the slice points to.
  (`test/cases/allocator_safety/globals/global_slice_free_valid.zig`)
- **A pointer global that starts undefined caused a panic** once something else was stored
  in it, because its first target had no undefined state.
  (`global_undefined_free_valid.zig`)

---

## Fix: Freeing empty constant slices

**Date:** 2026-12-28

- **`free` and `realloc` of an empty constant slice were reported.** `&.{}` was
  tracked like any other constant. Codegen now marks the type of a zero-length slice
  constant (`PointerType.empty`), and `PointerInfo.empty` carries the marker through
  stores, slicing, calls and merges. It only counts while the target is constant memory.
  (`test/cases/allocator_safety/slice/free_empty_constant.zig`)
- **Storing a constant changed what the slot pointed to before.** The old target was
  painted as constant memory in place, so freeing it through another pointer was
  reported and losing it was not. The slot now gets a new target.
  (`free_after_empty_store.zig`, `leak_by_empty_store.zig`)
- **`@memcpy` and `@memmove` moved the destination.** They copied where the source
  lives, so a buffer filled from a constant could not be freed and its leak was missed.
  (`memcpy_from_constant.zig`, `memcpy_from_constant_leak.zig`)
- **Branches that created different targets with the same GID were merged as one.**
  The merge now compares the state of such targets. (`lib/analysis/memory_safety_test.zig`:
  "a slice keeps the allocation of one branch...")
- **Constants keep more of their value.** The targets of a global's initial value count as
  constant memory, and so do those of an empty slice in an error union. Codegen also looks
  into nested struct, optional and error union constants, so fields that are undefined
  there are now tracked as undefined.

---

## Fix: Breaks, block order and buffers that hid state on Zig 0.17.1

**Date:** 2026-12-28

- **A break in a called function left a loop of its caller.** Blocks are numbered per
  function, but `br` looked for its block in the loops of all active functions. A
  match merged the callee's results into the caller, which could panic, and dropped the
  callee's path. `Inst.call` now hides the caller's loops.
  (`test/cases/misc/loop_calls_function_with_loop.zig`)
- **Blocks ran after the code that follows them.** The compiler expands safe casts into
  blocks and appends their instructions, and codegen ordered instructions by index. It
  now follows the bodies. (`src/codegen_test.zig`: "the body of a block runs before...")
- **A pointer copied from a branch could point to an unrelated entity.** The copy
  compared the target with the current table length instead of the length that both
  tables shared. (`lib/Refinements.zig`: "...doesn't take an unrelated entity...")
- **A `bitcast` of a constant had no value.** The next cast then panicked, for example
  in a store to a packed struct field. (`lib/tag.zig`: "bitcast of a constant...")
- **Reading didn't define an undefined buffer.** The helper keeps undefined states.
  (`test/cases/undefined_safety/posix/read_defines_buffer.zig`)

---

## Fix: Stale table pointers when storing optionals and creating value iterators

**Date:** 2026-12-27

**Symptom:**
Analyzers crashed on Zig 0.17.1 when storing an optional pointer into a global or a
struct field, and in `HashMap.valueIterator`. The same code could crash on 0.15.2 at
other table sizes.

**Root Cause:**
`Store.apply` and `handleHashMapValueIterator` kept a pointer into the refinement
table while copying values, which can move the table. Zig 0.17.1 grows lists at
different sizes, so existing test cases started to hit it.

**The Fix:**
Both look the entity up again by GID after copying.

**Unit Tests:**
- `lib/tag.zig`: "storing an optional or error union survives table growth at any point"
- `lib/analysis/memory_safety_test.zig`: "hashmap valueIterator survives table growth
  at any point"

---

## Fix: HashMap iterators yield each entry once

**Date:** 2026-12-27

**Symptom:**
Freeing every value in a `while (iterator.next())` loop was reported as a
`DoubleFree`.

**Root Cause:**
`next()` described the same entries on every pass of the fixed-point loop analysis,
so the second pass freed them again. The exit where the first `next()` returns null
also made the merge treat the entries as not freed on every path.

**The Fix:**
`Refinement.Struct` has a new field, `iteration`, that records how far a HashMap
iterator got. After the first `next()`, targets that were already freed are replaced
by unfreed copies standing for other entries. The loop body still runs on every pass,
so double frees of unrelated pointers are found. When merging loop exits, an exit
that visited no entry no longer counts as "not freed" for memory held by that map.

**Unit Tests:**
- `lib/analysis/memory_safety_test.zig`: iterator, loop merge and `cond_br` tests
- `lib/Refinements.zig`, `lib/tag.zig`: the field survives copies, stores and merges

**Integration Tests:**
- `test/cases/std/hashmap_entry_iterator_free.zig`
- `test/cases/std/hashmap_iterator_*.zig`
- existing `std/hashmap_pointerunion_delete`,
  `std/hashmap_optional_configuration_cleanup`

---

## Fix: Pointer unions across merges, loops and early returns

**Date:** 2026-12-27

**Symptom:**
After pointer unions were introduced, valid programs using `@memset`, `@memcpy`,
`std.ArrayList`, `remap` and optional file handles were rejected or crashed the
analyzer.

**Root Cause and Fix:**
- `memset`/`memcpy` required the destination to be defined already. They now
  define every destination candidate; `memcpy` propagates the source state.
- Merging kept only the first union it found and ignored assignments to a slot that
  already held one. Merges now collect the candidates of every branch.
- A known-null optional contributed its placeholder payload as a candidate, and
  `br` of a constant null did not record that it was null.
- Storing a union into a pointer slot, or a pointer into a union slot, kept the old
  target. `ptr_slice_ptr_ptr` on a union returned a detached copy of the field.
- `ptr_elem_ptr`, `array_to_slice`, `remap` and `@fieldParentPtr` did not handle
  unions.
- Early-return merges treated the GIDs of one path as valid in another. Only
  entities older than the call are now shared; the rest are copied.
- After a loop that is only left by `return`, the pre-loop state was checked for
  leaks. `ret_safe` already checks each returning path, so this state is skipped.
- HashMap `get`, `getPtr` and `Iterator.next` used pointers into the refinement
  table after growing it. Depending on table size this crashed the analyzer.

**Integration Tests:**
- `test/cases/allocator_safety/if/multipointer_array_to_slice_ok.zig`
- `test/cases/allocator_safety/loops/infinite_loop_return_{frees,leaks}.zig`
- existing `std/arraylist_basic`, `misc/slice_ptr_store_reachable`,
  `allocator_safety/remap/remap_orelse_fallback`, `fd_safety/optional_*`

---

## Fix: Analyze optional loops to a fixed point and converge on HashMap.put

**Date:** 2026-12-27

**Symptom:**
Loops of the form `while (next()) |item|` were analyzed for a single pass, which
missed double frees across iterations, values left undefined by zero iterations and
errors in `else` clauses. Loops calling `HashMap.put` never finished.

**Root Cause and Fix:**
The one-pass optional loop was removed; these loops use the general fixed-point
analysis again. HashMap entries and pointer union candidates were hashed by GID, and
each pass creates new GIDs, so the state never repeated. Both are now hashed as a
set of states.

**Integration Tests:**
- `test/cases/allocator_safety/loops/optional_loop_double_free.zig`
- `test/cases/undefined_safety/loops/optional_{loop_zero_iterations,loop_else_undefined,if_else_in_loop}.zig`
- `test/cases/std/hashmap_put_in_loop.zig`

---

## Fix: Preserve HashMap value storage identity

**Date:** 2026-07-02

**Symptom:**
Values stored in `std.HashMap` and later recovered through `getPtr` or
`valueIterator` lost nested pointer provenance. Painting transient accessor
views as HashMap backing storage could misclassify a value-owned pointer as a
field pointer into the map allocation.

**Root Cause:**
Each stdlib accessor produced a disconnected refinement view. CLR had no
persistent edge from a managed HashMap to its metadata, key, and value storage.

**The Fix:**
Added a privileged `.hashmap` type/refinement with fixed canonical storage GIDs
and identity-preserving copy/store semantics. Codegen recognizes managed
`std.HashMap` types, and focused boundaries model `init`, `put`, `get`,
`getPtr`, value iteration, and `deinit` without entering private stdlib layout.
Aggregate initialization also now shares pointer targets rather than duplicating
allocation roots.

**Integration Tests:**
- `test/cases/std/hashmap_owned_pointer_slice.zig`
- `test/cases/std/hashmap_value_iterator.zig`
- `test/cases/allocator_safety/struct_pointer_field/pointer_from_value_parameter_no_leak.zig`

---

## Fix: Treat HashMap valueIterator as a stdlib boundary

**Date:** 2026-07-02

**Symptom:**
`HashMap.valueIterator` produced `error.InconsistentBranches` because the
stdlib's empty-map branch intentionally returns an iterator containing
`undefined` pointer fields.

**The Fix:**
Added a narrow managed/unmanaged HashMap override that skips the
`valueIterator` implementation, marks the returned iterator defined, and
derives both iterator pointer views from the map's tracked storage. HashMap
deallocation now updates every refinement carrying equivalent allocation
metadata so iterator views do not retain stale unfreed state.

**Unit Tests:**
- HashMap iterator memory-safety provenance and deallocation propagation
- HashMap iterator undefined-safety initialization

**Integration Test:** `test/cases/std/hashmap_value_iterator.zig`

---

## Fix: Preserve allocator identity in returned aggregate fields

**Date:** 2026-07-01

**Symptom:** A fallible function returned a struct containing both an allocator
and memory allocated by it. Freeing through the returned allocator field
reported `allocated with PageAllocator, freed with unknown`.

**Root Cause:** Storing an allocator through `struct_field_ptr` redirected only
the temporary field pointer to the canonical allocator GID. The parent
aggregate still referenced its statically-created allocator placeholder, so
`ret_load` copied the placeholder across the call boundary.

**The Fix:** Allocator stores now retarget refinement edges from the destination
allocator slot to the canonical source allocator GID. Parent aggregates and
aliases therefore retain allocator identity without introducing another
allocator-reference representation.

**Unit Test:** `tag.test.store allocator through struct field pointer updates parent field identity`

**Integration Test:** `test/cases/allocator_safety/struct_pointer_field/returned_allocator_field_identity.zig`

---

## Fix: Expand repeated scalar-only struct types

**Date:** 2026-07-01

**Symptom:** `std.fs.File.stat` generated a `.recursive` refinement for the
later `linux.Statx` timestamp fields, causing `struct_field_val` to reject the
field shape.

**Root Cause:** Codegen treated every previously encountered aggregate type as
an active recursive back-edge. Expanding every repeated aggregate instead
caused large stdlib type graphs to grow excessively.

**The Fix:** Vendored a vtable-free `InternPool.Index` hash set for plugin
codegen and independently expand repeated scalar-only structs. Complex repeated
aggregates retain bounded placeholder behavior until CLR has reusable runtime
type references.

**Unit Test:** `InternPoolIndexSet_test.test.InternPoolIndexSet supports growth, membership, and removal`

**Integration Tests:** `test/cases/misc/repeated_sibling_struct_types.zig`,
`test/cases/std/file_stat.zig`

---

## Fix: std.mem.asBytes scalar views and std.HashMap basic usage

**Date:** 2026-06-04

**Symptom:**
`std.mem.asBytes(&scalar)` produced pointer-arithmetic failures because the
result was treated as ordinary indexing over a single-item pointee. After that
was fixed, `std.HashMap` basic usage exposed a sequence of stdlib-internal false
positives: unchecked optional unwraps, packed metadata undefined reads, leaks
from HashMap insertion helpers, pointer arithmetic in deallocate, and invalid
root-gid traversal during reachability collection.

**Root Cause:**
`asBytes` needs a pointer-level raw-byte view without changing the underlying
object's multiplicity. HashMap also relies on invariants that ordinary AIR does
not represent directly: metadata non-nullness, capacity-assumed insertion,
metadata predicate/mutator semantics, keys/values pointer views, and deallocate
recovering the base allocation internally.

**The Fix:**
- Added an `Inst.call` structural rewrite for `std.mem.asBytes` so the result is
  a `.raw_bytes` pointer to the original pointee.
- Preserved `.raw_bytes` through pointer stores/loads and slices, and taught
  undefined-safety that `array_to_slice` creates a defined pointer value.
- Added narrow HashMap stdlib gates for `getIndex`, metadata predicates and
  mutators, keys/values accessors, capacity-assumed insertion helpers, public
  `HashMap.put`, and `HashMapUnmanaged.deallocate`.
- Reused the HashMap metadata pointer to paint returned keys/values pointer views
  and to mark the backing allocation freed during deallocate.
- Guarded reachability collection against `INVALID_GID`/out-of-range roots.

**Tests:**
- `zig test lib/lib.zig` (`219` tests)
- `bats -f "no false positive for std.HashMap basic usage|no false positive for std.mem.asBytes over scalar" test/integration/misc.bats`
- `env ZIG_GLOBAL_CACHE_DIR=/tmp/clr-zig-cache ZIG_LOCAL_CACHE_DIR=/tmp/clr-zig-local ./run_integration.sh` (`367/367`)

---

## Fix: Undefined-safety SIMD scalar result initialization

**Date:** 2026-05-25

**Symptom:**
`std.mem.indexOfSentinel`'s SIMD path crashed in `testValid` because a scalar
result from `select` had no `undefined_safety` state. Focused SIMD unit tests
also showed `splat` accepted undefined input and left its result uninitialized.

**Root Cause:**
The undefined-safety `select` handler checked the mask and both selected values
for undefined input, but unlike other scalar-producing operations it did not
mark the result scalar as defined after a successful check. Vector `splat`
dispatches through generic `transfer_op`, which had no undefined-safety handler.

**The Fix:**
`select` now marks its result scalar defined after validating all three inputs.
`transfer_op` now uses the existing unary-operation handler, so `splat` and
other transfer-style scalar operations check their source and mark their result
defined.

**Key Files Changed:**
- `lib/analysis/undefined_safety.zig`
- `lib/analysis/undefined_safety_test.zig`

**Test Cases:**
- `test/cases/misc/nested_block_optional_simd.zig`
- `test/integration/misc.bats`

---

## Fix: Clobber leaks and copied-argument allocation reachability

**Date:** 2026-05-23

**Symptom:**
The branch clobber case did not report a leak when a pointer variable was
assigned a second allocation on one branch before the final value was freed.
Separately, functions that received a struct argument containing an allocated
pointer could report a false leak on early returns or branch orphan checks.

**Root Cause:**
Pointer-slot stores preserved pointer value metadata but did not report when the
slot already pointed at a different live allocation. For copied struct arguments,
allocation identity could be represented by a different local GID even though it
referred to the same allocation metadata. Branch helper functions can also
overwrite the original `.arg` instruction tag at result slot 0 with `cond_br`,
so early-return leak checks lost the argument root.

**The Fix:**
Pointer-slot stores now fail immediately when overwriting a live allocation with
a different pointer. Branch orphan and early-return leak checks now account for
equivalent allocation metadata reachable from copied arguments; early-return
checks also treat pre-function result GIDs as caller-owned roots when an arg tag
has been overwritten inside a branch helper.

**Key Files Changed:**
- `lib/analysis/memory_safety.zig`
- `lib/analysis/memory_safety_test.zig`

**Test Cases:**
- `test/cases/allocator_safety/clobber/branch_clobber.zig`
- `test/cases/allocator_safety/struct_pointer_field/struct_arg_allocated_field.zig`

---

## Fix: Memory-safety initialization and pointer-slot store provenance

**Date:** 2026-05-23

**Symptom:**
Several stdlib and aggregate cases failed `testValid` because scalar or
aggregate refinements had null `memory_safety`. Correct realloc usage also
reported leaks after assigning a reallocated slice back into a pointer slot.

**Root Cause:**
Some computed scalar AIR operations did not initialize their result
`memory_safety`. Interned struct stores initialized only the immediate
destination, leaving nested fields null. Pointer-slot stores copied the source
pointer target's allocation state into the old destination target before
`tag.Store` updated the structural pointer alias, which created orphan
allocations while also risking loss of pointer-value provenance.

**The Fix:**
Added memory-safety initialization for the missing scalar/vector result
operations, copied `memcpy`/`memmove` element memory state, initialized interned
stores recursively without overwriting existing destination state, and set
aggregate struct containers. Pointer-slot stores now preserve only the pointer
value's own memory-safety metadata while leaving pointee allocation state on the
already-existing target region.

**Key Files Changed:**
- `lib/analysis/memory_safety.zig`
- `lib/analysis/memory_safety_test.zig`

**Test Cases:**
- `test/cases/undefined_safety/memcpy_marks_dest_defined.zig`
- `test/cases/undefined_safety/structs/packed_struct_init.zig`
- `test/cases/undefined_safety/struct/struct_return_allocator.zig`
- `test/cases/stack_pointer_safety/struct_store_propagation.zig`
- `test/cases/std/std_mem_eql_strings.zig`
- `test/cases/allocator_safety/basic/realloc_basic.zig`
- `test/cases/allocator_safety/basic/allocator_interface.zig`

---

## Fix: Allocation provenance across call and return boundaries

**Date:** 2026-05-21

**Symptom:**
Allocator and slice no-leak cases still reported leaks when an allocation was
freed across a caller/callee boundary or returned to the caller and freed there.
Globals with undefined pointer fields could also trip `testValid` because pointer
targets did not have initialized memory-safety analytes.

**Root Cause:**
Reachability grouped live allocations by `allocator_gid`, which conflated
different allocations from the same allocator. Some return-slot and branch-merge
paths structurally copied pointer values across `Refinements` tables, creating
pointer `.to` targets that did not represent the same destination-table GID.
Early-return optional merges could keep the null payload shape instead of the
branch payload that actually carried the allocation. Global initialization
painted the spatial struct but did not initialize undefined pointer field
targets.

**The Fix:**
Allocation reachability now uses the allocation root GID as allocation identity,
while `allocator_gid` remains allocator-mismatch metadata. Return-slot and
early-return merge copies preserve pointer `.to` targets only when the target
already exists in the destination table. Optional/error-union early-return
merges prefer a branch payload that contains a reachable allocation when that
payload can be copied without cross-table pointer transfer. Global initialization
now initializes undefined pointer field targets as placeholders after painting
interned spatial memory.

Also renamed the slice pass-to-callee no-leak case so it no longer collides with
the basic allocator case basename when generated analyzers are run in parallel.

**Key Files Changed:**
- `lib/Refinements.zig`
- `lib/tag.zig`
- `lib/analysis/memory_safety.zig`
- `lib/analysis/memory_safety_test.zig`
- `test/integration/allocator_slice.bats`

**Test Cases:**
- `test/cases/allocator_safety/basic/basic_pass_to_callee_noleak.zig`
- `test/cases/allocator_safety/basic/free_from_callee_noleak.zig`
- `test/cases/allocator_safety/slice/pass_slice_to_callee_noleak.zig`
- `test/cases/allocator_safety/slice/free_returned_slice.zig`

---

## Fix: Union fieldParentPtr provenance through interned and global union fields

**Date:** 2026-05-21

**Symptom:**
Union `fieldParentPtr` cases still failed after core union-state bringup,
especially parent recovery through union fields, tagged union fields, and global
union fields.

**Root Cause:**
Comptime-known union literals did not carry active-field metadata into generated
analyzers, so stores from interned union values could create a union structure
without selecting the active variant. Whole-union `undefined` checks also fired
too early on tag checks, blocking valid field assignment patterns. Finally,
`field_parent_ptr` depended too heavily on the field pointer's direct memory
root, which was missing or stale for interned/global field pointers.

**The Fix:**
Generated `Interned.active_union_field` for known union literals, used it during
stores to initialize the destination union's active field, and moved
whole-union undefined reporting to actual field-value reads. `field_parent_ptr`
now paints the parent pointer's pointee shape and can recover the parent by
field-origin metadata when the immediate memory root is unavailable.

**Key Files Changed:**
- `src/codegen.zig`
- `lib/core.zig`
- `lib/tag.zig`
- `lib/analysis/variant_safety.zig`
- `lib/analysis/undefined_safety.zig`
- `lib/analysis/memory_safety.zig`

**Test Cases:**
- `test/cases/fieldparentptr_safety/valid_union_field.zig`
- `test/cases/fieldparentptr_safety/globals/globals_valid_union_field.zig`
- `test/cases/allocator_safety/field_ptr/free_via_fieldparentptr_union.zig`
- `test/cases/allocator_safety/field_ptr/free_via_fieldparentptr_tagged_union.zig`

---

## Fix: Core union state initialization and whole-union undefined reporting

**Date:** 2026-05-21

**Symptom:**
Union cases could panic in `testValid` with missing `variant_safety`, and whole
unions assigned `undefined` either passed silently or failed before producing the
intended undefined-value diagnostic.

**Root Cause:**
Union refinements were structurally created with nullable field slots but no
default variant-state analyte. That conflicted with the strict invariant that
all unions must carry `variant_safety`. Whole-union undefined stores also had no
place to preserve the source location because union containers intentionally do
not carry `undefined_safety`.

**The Fix:**
Initialized every union with an all-inactive `variant_safety` state, added
`union_init` handling to mark the initialized variant active, and recorded
whole-union undefined source metadata in `variant_safety`. Undefined safety now
reports `UseBeforeAssign` when a whole-undefined union reaches tag-check or
field-access paths, before variant narrowing can manufacture an active field.

Also initialized pointer-field targets created by union variant setup as memory
placeholders, so recursive union pointer fields satisfy memory-safety validation.

**Key Files Changed:**
- `lib/analysis/variant_safety.zig`
- `lib/analysis/undefined_safety.zig`
- `lib/analysis/memory_safety.zig`

**Test Cases:**
- `undefined_safety/unions/tagged_whole_undefined.zig`
- `undefined_safety/unions/untagged_whole_undefined.zig`
- `undefined_safety/globals/use_undefined_union.zig`
- `allocator_safety/recursive/expr_tree_correct.zig`
- `stack_pointer_safety/union/union_no_escape.zig`

---

## Fix: ptr_slice_ptr_ptr creates fresh pointer chain instead of pointing to original slice

**Date:** 2026-04-15

**Symptom:**
"memory leak detected at if/else merge" in `ArrayList.ensureTotalCapacityPrecise` when allocating new memory and storing it via `self.items.ptr = new_alloc.ptr`.

**Root Cause:**
The `SliceFieldPtr.apply` handler (used by `ptr_slice_ptr_ptr`) created a fresh pointer chain from the type description instead of creating a pointer that points to the original slice entity. When storing through this fresh pointer, the store updated the fresh chain, not the original struct field. At branch merge, the allocation was not seen as reachable from the original struct.

**When This Happens:**
- Container struct has a slice field (e.g., `items: []u8`)
- Code stores allocation to slice's ptr field: `container.items.ptr = new_alloc.ptr`
- This generates: `struct_field_ptr` → `ptr_slice_ptr_ptr` → `slice_ptr` → `store`
- The `ptr_slice_ptr_ptr` result was a fresh pointer, not connected to the original `items` field
- At branch merge, orphan detection doesn't find allocation reachable from container

**The Fix:**
Modified `SliceFieldPtr.apply` to:
1. Get the source pointer's refinement
2. Get the source pointer's `.to` (the slice GID)
3. If the slice is a pointer, create result pointer with `.to = slice_gid`
4. This ensures stores through the result update the original slice

Now when we store through `ptr_slice_ptr_ptr`, the store handler updates `slice.pointer.to = src.pointer.to`, connecting the original struct field to the new allocation.

**Additional Fixes:**
Added guards in `memory_safety.onFinish` and `memory_safety.cond_br` to skip refinements without analytes (void, noreturn, unimplemented, fnptr), which could cause panics when checking pointer pointees.

**Key Files Changed:**
- `lib/tag.zig` - Modified `SliceFieldPtr.apply` to point to original slice
- `lib/analysis/memory_safety.zig` - Added void/fnptr guards in `onFinish` and `cond_br`

**Test Case:** `test/cases/misc/slice_ptr_store_reachable.zig` (test "no false positive for allocation stored through slice ptr field")

---

## Fix: Create/free method mismatch not detected after bitcast

**Date:** 2026-03-31

**Symptom:**
When allocating with `create(u8)` and freeing with `free(slice)` after a bitcast from `*u8` to `*[1]u8`, the analyzer reported "memory leak" instead of "allocation method mismatch".

**Root Cause:**
The `is_slice` check in `handleAllocDestroy` and `handleAllocFree` derived the allocation method from the current refinement structure (`pointee.* == .region` = slice). When bitcast converted `*u8` (pointer → scalar) to `*[1]u8` (pointer → region → scalar), the structure changed, making the analyzer think a single-item `create` allocation was now a slice allocation.

**When This Happens:**
- Allocate with `allocator.create(u8)` → returns `*u8`
- Cast to `*[1]u8` via `@ptrCast` → bitcast wraps scalar in region
- Convert to slice via array coercion → `[]u8`
- Free with `allocator.free(slice)` → analyzer sees region, thinks it's slice allocation

**Key Insight:**
The allocation method is determined by the TYPE of allocation:
- `create` ALWAYS returns pointer → scalar/struct (single item)
- `alloc` ALWAYS returns pointer → region → element (slice)

Therefore, WHERE the `.allocated` metadata lives tells us the allocation method:
- `.allocated` on region → real `alloc` allocation
- `.allocated` on element (scalar/struct) with no `.allocated` on region → `create` allocation (possibly wrapped by bitcast)

**The Fix:**
1. When bitcast wraps a scalar in a region (converting `*T` to `[*]T`), the region is created WITHOUT allocation metadata
2. The original scalar keeps its `.allocated` metadata from `create`
3. In `handleAllocFree`, detect mismatch by checking structure:
   - If region has `.allocated` → it's a real `alloc` allocation → OK for `free`
   - If region has NO `.allocated` but element does → it's a `create` allocation wrapped by bitcast → MISMATCH
4. Same logic in `handleAllocDestroy` for the reverse case

This approach requires no additional fields - the refinement structure itself encodes the allocation method.

**Key Files Changed:**
- `lib/analysis/memory_safety.zig` - Updated `handleAllocFree` and `handleAllocDestroy` to detect mismatch via structure
- `lib/tag.zig` - Ensure bitcast does NOT copy allocation metadata to new region wrapper

**Test Case:** `test/cases/allocator_safety/basic/create_free_mismatch.zig` (test #25)

---

## Fix: clearAllocationMetadata must use .unset instead of null

**Date:** 2026-03-17

**Commit:** a517cf4

**Symptom:**
When running the vendor wrapper, panic occurred: `memory_safety must be set on scalars (gid=1370)` in `testValid`.

**Root Cause:**
The `clearAllocationMetadata` function in `lib/analysis/memory_safety.zig` was setting `memory_safety = null` on refinements when clearing phantom allocation metadata on error paths.

**When This Happens:**
When an error union's payload contains an allocation (like `allocator.create(u8)` returning `!*u8`), and the error path is taken, the analysis needs to clear the "phantom" allocation metadata from the payload - because on the error path, the allocation never actually happened.

**The Problem:**
The `testValid` invariant requires ALL scalars to have `memory_safety` set (not null). By setting `memory_safety = null`, `clearAllocationMetadata` violated this invariant. When the error path merged back and `testValid` was called, it found scalars with `memory_safety = null` and panicked.

**The Fix:**
Changed `clearAllocationMetadata` to set `memory_safety = .{ .unset = {} }` instead of `null`. The `.unset` variant means "no active allocation tracking" while still satisfying the invariant that memory_safety must be set.

For error unions specifically, we use `.error_stub` instead of `.unset` since that's the expected state for error union containers.

**Code Change (line 643 example):**
```zig
// Before (wrong):
.scalar => |*s| s.analyte.memory_safety = null,

// After (correct):
.scalar => |*s| s.analyte.memory_safety = .{ .unset = {} },
```

**Test Case:** `test/cases/allocator_safety/error_paths/error_path_clear_metadata.zig`

---

## Fix: ArrayElemVal must handle interned sources

**Date:** 2026-03-17

**Commit:** 53e4fc6

**Symptom:**
When running the GPA error path test, panic occurred: `interned source not implemented` in ArrayElemVal tag handler.

**Root Cause:**
The `ArrayElemVal` tag handler in `lib/tag.zig` only handled `.inst` sources (AIR instruction references) but not `.interned` sources (comptime-known values from the InternPool).

**When This Happens:**
When code iterates over comptime-known arrays. GPA's `detectLeaks` function iterates over bucket arrays that are comptime-known, generating `array_elem_val` instructions with interned sources.

**The Problem:**
The handler would panic on any `.interned` source because it was marked as unimplemented. For comptime arrays, we need to either find an existing global refinement for the interned value, or create a new refinement based on the element type.

**The Fix:**
Added handling for `.interned` sources in ArrayElemVal:
1. First try to look up an existing global refinement via `refinements.getGlobal(interned.ip_idx)`
2. If not found, extract the element type from the interned type info
3. Create a new refinement using `typeToRefinement` for the element type
4. Mark it as defined via `splatInitDefined` (comptime values are always defined)

**Code Change:**
```zig
.interned => |interned| blk: {
    // Try to find existing global first
    if (state.refinements.getGlobal(interned.ip_idx)) |gid| {
        break :blk gid;
    }
    // Create element from type for comptime arrays
    const element_type = switch (interned.ty) {
        .region => |elem| elem.*,
        .pointer => |inner| switch (inner.*) {
            .region => |elem| elem.*,
            else => @panic("ArrayElemVal: interned pointer must point to region"),
        },
        else => @panic("ArrayElemVal: interned type must be region or pointer to region"),
    };
    const element_ref = try typeToRefinement(element_type, state.refinements);
    const element_gid = try state.refinements.appendEntity(element_ref);
    splatInitDefined(state.refinements, element_gid, state.ctx);
    state.results[index].refinement = element_gid;
    try splat(.array_elem_val, state, index, self);
    return;
},
```

**Test Case:** `test/cases/allocator_safety/error_paths/gpa_error_path.zig`

---

## Fix: Store handler must call splat BEFORE structural updates

**Date:** 2026-03-18

**Commit:** 6f5650a

**Symptom:**
False positive "use of undefined value" errors when storing a struct value into a struct field, specifically when using `return .{ .inner = inner }` patterns. Observed with `std.fs.File.deprecatedReader()` which stores a File struct into a GenericReader.context field.

**Root Cause:**
The `Store.apply` handler in `lib/tag.zig` was modifying `ptr_ref.pointer.to` to point to the source struct BEFORE calling `splat(.store)`. When `undefined_safety.store` ran, it would read the already-modified pointer and copy undefined state from source to source (a no-op), instead of from source to destination.

**When This Happens:**
When storing a struct value into a struct field via ret_ptr/struct_field_ptr pattern:
1. `ret_ptr` creates a struct (e.g., GenericReader) with fields marked as undefined
2. `struct_field_ptr` gets pointer to a field (e.g., GenericReader.context, a File struct)
3. `store` should copy undefined state from arg (defined File) to the field (undefined File)

**The Problem:**
In `Store.apply`:
```zig
// Store tag handler modified ptr.to HERE (line 1262)
if (src.* == .@"struct") {
    ptr_ref.pointer.to = src_ref;  // Now points to SOURCE
}
// Then called splat (line 1275)
try splat(.store, state, index, self);  // undefined_safety reads modified ptr.to
```

When `undefined_safety.store` ran:
- It read `ptr_ref.pointer.to` which was now the source GID
- Called `copyUndefinedStateRecursive(dst=source, src=source)` - a no-op!
- The original destination (inside GenericReader) retained its undefined state

**The Fix:**
Call `splat(.store)` BEFORE the structural updates:
```zig
// Call splat FIRST (analyses see original destination)
if (!is_allocator) {
    try splat(.store, state, index, self);
}

// THEN update structural fields
if (src.* == .@"struct") {
    ptr_ref.pointer.to = src_ref;
}
```

Special case for allocator: the allocator path calls splat after because it uses a different update pattern (direct reference).

**Test Case:** `test/cases/undefined_safety/store_struct_field_preserves_state.zig`

---

## Fix: Allocator struct fields must emit .allocator type, not .@"struct"

**Date:** 2026-03-21

**Symptom:**
When running the ForestMQ vendor wrapper (or any code storing an allocator in a struct field), panic occurred: `access of union field 'struct' while field 'allocator' is active` in `copyUndefinedState`.

**Root Cause:**
In `src/codegen.zig`, the `typeToStringLookupNoNames` and `typeToStringLookup` functions generate type representations for struct fields. When a field's type is `std.mem.Allocator`, these functions were generating `.@"struct"` instead of `.allocator`.

**When This Happens:**
When a struct contains an `std.mem.Allocator` field (a very common Zig pattern):
```zig
const Container = struct {
    allocator: std.mem.Allocator,
    data: u32,
};
```

The codegen would emit:
```zig
.{ .@"struct" = &.{ .type_id = X, .fields = &.{ .{ .@"struct" = ... }, .{ .scalar = {} } } } }
//                                                   ^^^^^^^^^ WRONG
```

Instead of:
```zig
.{ .@"struct" = &.{ .type_id = X, .fields = &.{ .{ .allocator = Y }, .{ .scalar = {} } } } }
//                                                   ^^^^^^^^^ CORRECT
```

**The Problem:**
The `.struct_type` handling in both `typeToStringLookupNoNames` and `typeToStringLookup` immediately delegated to `structTypeToStringSimple` / `structTypeToString` without first checking if the struct type is the well-known `std.mem.Allocator` type.

The `isAllocatorType` function existed and correctly identified allocator types by checking if the struct name is `"mem.Allocator"`, but it wasn't being called in the struct type conversion path.

**The Fix:**
Added `isAllocatorType(ip, ty)` check at the beginning of both `.struct_type` cases:

```zig
.struct_type => blk: {
    // Check for well-known struct type: std.mem.Allocator
    if (isAllocatorType(ip, ty)) {
        break :blk formatAllocatorType(arena, @intFromEnum(ty));
    }
    // ... existing struct handling
}
```

Also added a testable helper `formatAllocatorType()` that generates the allocator type string.

**Files Changed:**
- `src/codegen.zig` - Added `formatAllocatorType()` helper, added `isAllocatorType` checks in both type conversion functions
- `src/codegen_test.zig` - Added test for `formatAllocatorType`, updated `dbg_var_val` test to expect noop
- `lib/tag.zig` - Removed obsolete `dbg_var_val` test, updated comments
- `lib/Inst.zig`, `lib/Context.zig` - Updated comments about dbg_var_val

**Test Case:** `test/cases/allocator_safety/basic/allocator_in_struct.zig`

---

## Fix: slice_ptr must produce pointer to region (multi-item pointer)

**Date:** 2026-03-30

**Symptom:**
When running code that does pointer arithmetic on `slice.ptr` (e.g., `slice.ptr + 1`), the analysis incorrectly reported an error about pointer arithmetic on a single-item pointer.

**Root Cause:**
The `slice_ptr` handler was creating a pointer to a scalar instead of a pointer to a region. In Zig's type system:
- `*T` (single-item pointer) → pointer to scalar
- `[*]T` (multi-item pointer) → pointer to region

A slice is `[]T` which is represented as `pointer → region → element`. When you access `slice.ptr`, you get a `[*]T` (multi-item pointer), which should be `pointer → region`.

**When This Happens:**
When code extracts the `.ptr` from a slice and performs pointer arithmetic:
```zig
const slice: []const u8 = &data;
const ptr = slice.ptr;     // Should be [*]const u8 (multi-item)
const second = ptr + 1;    // ptr_add - only valid on multi-item pointers
```

**The Fix:**
The `slice_ptr` handler correctly creates a new pointer that points to the same region as the slice, not to the element. This was verified to be working correctly, but was missing a unit test.

**Unit Test:** `tag.test.slice_ptr produces pointer to region (multi-item pointer)` in `lib/tag.zig`
**Integration Test:** `test/cases/memory/slice_ptr_add.zig`

---

## Fix: struct_field_val must handle region fields

**Date:** 2026-03-21

**Symptom:**
When running the ForestMQ vendor wrapper, panic occurred: `struct_field_val: unexpected field refinement type region` in `checkFieldUndefined`.

**Root Cause:**
The `checkFieldUndefined` function in `lib/analysis/undefined_safety.zig` handles undefined checking for struct field values. It handled `.scalar`, `.pointer`, `.optional`, `.@"struct"`, and `.@"union"` types, but not `.region` (array/slice) types.

**When This Happens:**
When a struct contains an array field (like `buf: [32]u8`), extracting that field generates a `struct_field_val` instruction with a `.region` type. The Wyhash struct in stdlib has such array fields.

**The Fix:**
Added `.region` to the list of container types that don't track undefined on themselves (their elements carry the undefined state):

```zig
// Before:
.optional, .@"struct", .@"union" => {},

// After:
.optional, .@"struct", .@"union", .region => {},
```

**Test Case:** `test/cases/undefined_safety/struct_with_array_field.zig`

---

## Fix: Bitcast from [*]u8 to [*]Struct must convert region element type

**Date:** 2026-03-30

**Symptom:**
When running the HashMap vendor wrapper, false positive "use of undefined value" error occurred in `Metadata.isUsed` function even though the metadata had been initialized via `@memset`.

**Root Cause:**
HashMap allocates memory using `alignedAlloc(u8, ...)` which returns `[*]u8`, then bitcasts to `[*]Metadata`. The Bitcast handler was sharing the existing refinement when bitcasting between region pointers, which meant the region element type stayed as scalar instead of being converted to struct.

When `@memset` was called on the region, it marked the scalar element as defined. But when code accessed `.used` field on a metadata element, the analysis looked for struct fields on what was still a scalar refinement, found nothing, and incorrectly reported an undefined value.

**When This Happens:**
When code allocates raw bytes and bitcasts to a structured type:
```zig
const slice = allocator.alignedAlloc(u8, @alignOf(Metadata), size);
const metadata: [*]Metadata = @ptrCast(slice.ptr);
@memset(metadata[0..count], .{ .fingerprint = 0, .used = false });
if (metadata[0].used) { ... }  // False positive: "use of undefined value"
```

**The Fix:**
Modified the `Bitcast.apply` handler in `lib/tag.zig` to detect when bitcasting a pointer to region of scalars to a pointer to region of structs. When this happens:
1. Create a new struct element refinement with the correct field structure
2. Copy the undefined state from the source scalar to all struct fields
3. Create a new region pointing to the new struct element
4. Create a new pointer pointing to the new region

Added helper function `copyUndefinedStateFromScalarToStruct` to propagate undefined state from scalar to struct fields recursively.

**Unit Test:** `tag.test.bitcast converts [*]u8 to [*]Struct region element type` in `lib/tag.zig`
**Integration Test:** `test/cases/misc/bitcast_scalar_to_struct.zig`, `test/integration/misc.bats`

---

## Fix: Isolate file-descriptor closure state across branches

**Date:** 2026-07-01

**Symptom:** A single `defer file.close()` was reported as a double-close when
both the error and success exits of a fallible operation lowered the defer.

**Root Cause:** `FdSafety` stored only an `FdRef`; mutable closure state lived in
the module-global tracked-FD list. Cloned branch refinements therefore shared
the same closure bit, so analyzing one mutually exclusive exit closed the FD
seen by the next branch.

**The Fix:** Closure state now lives in `FdSafety`, which is copied with branch
refinements. Closing an alias propagates by `FdRef` through the current
refinement table, preserving alias behavior inside a branch without crossing
branch boundaries. Final module leak checking now receives the final
refinements instead of reading global closure state.

**Unit Test:** `fd_safety_test.test.close in cloned branch does not close parent fd state`

**Integration Test:** `test/cases/fd_safety/defer_close_after_error_union_valid.zig`

**Vendor Test:** `vendor/validate/clr_wrapper.zig`

---

## Fix: Skip the null branch of optionals that can't be null

**Date:** 2026-12-28

**Symptom:** `const o: ?*u8 = p; if (o) |q| destroy(q);` was reported as a leak.

**Root Cause:** The branch for null was analyzed although it can't run. There, the
memory isn't freed, and `p` still refers to it. The state `non_null` can't be
used to skip that branch, because stores and HashMap iterators also set it for
values that may be null.

**The Fix:** A new state `proven_non_null`, set only by `wrap_optional`. `cond_br`
skips the null branch for it, the way it skips the other branch of a known null.
The state is forgotten in the same places as a known null: ambiguous pointers,
array elements, atomics, `@memcpy`, `@memset`, `@memmove` and C functions.
Codegen emits `wrap_optional` instead of `bitcast` if the type of the source
rules out null. C pointers and `allowzero` pointers stay a bitcast.

**Unit Tests:**
- `null_safety_test.test.only optionals proven on every path stay proven`
- `null_safety_test.test.the branch for null can't run if the optional is proven to hold a value`

**Integration Tests:** `test/cases/null_safety/known_non_null/`

---

## Fix: Track a sample of long arrays and slices of pointers

**Date:** 2026-12-29

**Symptom:** Filling an array of more than 16 pointers, or a heap slice of pointers with a
runtime length, was reported as a leak at the line that fills it.

**Root Cause:** All elements shared one entity, so each store seemed to overwrite the one
before.

**The Fix:** CLR keeps three elements for such an array: the first, the second and one for the
rest (`is_sample` on `Type.array` and `Refinement.Struct`). A loop that is proven to cover the
whole array has three runs, one for each. An index of 2 or more refers to all elements, so
that nothing else can free only the last entity, which would hide a leak of the others.

**Unit Tests:** `Inst.test.a loop over a sampled array has a third run for the rest`,
`Inst.test.a slice of three elements isn't a whole sampled array`,
`tag.test.an index into a sampled array is only one element if it has an entity of its own`,
`tag.test.the last element of a sampled literal can be any of the rest`,
`counted_loops_test.test.slices whose lengths are checked before the loop are as long as each other`

**Integration Tests:** `test/integration/array_elements.bats`, "of which CLR keeps a sample"

---

## Fix: Track the elements of short heap slices of pointers

**Date:** 2026-12-28

**Symptom:** Filling a slice from `allocator.alloc(*u8, 4)` was reported as a leak at the
line that fills it. Storing an allocated pointer in any heap slot, also one from
`allocator.create(*u8)`, and freeing the slot was reported as a free of stack memory.

**Root Cause:** All elements of a heap slice shared one entity, so each store seemed to
overwrite the one before. And a store copied the `memory_safety` of the stored pointer
value to the slot, so a slot on the heap became one on the stack.

**The Fix:** A slot on the heap keeps its `memory_safety`. If the length given to `alloc` is
a constant of at most 16 and the elements hold pointers, codegen gives the result the type
of a tracked array and records the length (`Inst.setAllocatedLength`). What such an array
holds is checked for leaks when the function returns, as for local arrays.

**Unit Test:** `memory_safety_test.test.a pointer slot on the heap stays there when a pointer is stored`

**Integration Tests:** `test/integration/array_elements.bats`, "Pointers on the heap, and heap slices"

---

## Fix: Don't run loops over merged elements exactly

**Date:** 2026-12-28

**Symptom:** `for (items[1..2]) |item| allocator.destroy(item);` passed, although the other
elements of `items` leak.

**Root Cause:** Taking a slice that starts at another element merges all elements into one
entity. The loop has a constant length, so it was run exactly, and its only run freed that
one entity.

**The Fix:** Codegen passes what a loop indexes with its counter to `Inst.counted_loop`. If
the elements of one of these arrays share an entity, the loop runs like `Inst.loop`. Loops
over slices already did that.

**Unit Test:** `Inst.test.a loop with a constant length isn't counted if the elements share an entity`

**Integration Test:** `test/integration/array_elements.bats`,
"reports an error when a loop frees only the middle element of an array"

---

## Fix: Know the length of slices of short pointer arrays

**Date:** 2026-12-28

**Symptom:** `for (items) |item| allocator.destroy(item);` was reported as a double free
if `items` is a slice, for example the parameter of a function. Loading or storing a part
of an array by value (`items[0..1].*`) crashed the analyzer.

**Root Cause:** The number of runs has to be known to run a loop exactly, and nothing
recorded the length of a slice. A pointer to a part of an array pointed to the whole
array, so both sides of a load or store had different numbers of elements.

**The Fix:** `PointerInfo.len` is the number of elements of a slice, or null if it is
unknown. Codegen sets it for a slice of a whole array (`Inst.setSliceLength`), and a cast
to a pointer to a shorter array sets it too. Everything that makes a slice of another
length resets it, and so do merges of paths with different lengths and anything that can
write to `slice.len` (`Inst.forgetSliceLength`). `Inst.slice_loop` counts the runs with it,
or works like `Inst.loop` if it is unknown or the elements share an entity. Loads and
stores of a part of an array only see its elements (`narrowTargets`).

**Unit Tests:** `Inst.test.a loop over a slice is counted if the length is known`,
`Inst.test.a loop over a slice isn't counted if the elements share an entity`,
`tag.test.candidates that differ only in length become one of unknown length`,
`tag.test.a pointer to the first elements of an array only covers these for a moment`,
`src/counted_loops_test.zig`

**Integration Tests:** `test/integration/array_elements.bats`, "Slices of tracked arrays"

---

## Fix: Run loops over short pointer arrays exactly

**Date:** 2026-12-28

**Symptom:** `for (items) |item| allocator.destroy(item);` was reported as a double
free. Filling an array in a loop and reading one element was reported as
InconsistentBranches.

**Root Cause:** The body of a loop runs until the state repeats, and the index of an
element that is only known at runtime stood for every element.

**The Fix:** Codegen (`src/counted_loops.zig`) finds loops whose counter takes the
values 0 to N-1, once each. `Inst.counted_loop` runs them N times, and
`Inst.counted_cond_br` takes the branch that really runs. The number of the current run
is kept in `Refinements.counted_runs`, because it has to be cloned with the table. The
paths that start the next run are merged at the end of the run, so nothing after a
`continue` applies to them. An index that is such a counter selects one element.

Two related changes:

- Pointers that a loop or a branch stores in a local array of pointers are now checked
  for leaks when the function returns. No instruction result holds them.
- What is known about the null state of an element is kept if the index selects one.

**Unit Tests:** `src/counted_loops_test.zig`,
`Inst.test.a counted loop uses one element per run and exits after the last`

**Integration Tests:** `test/integration/array_elements.bats`, "Loops over tracked arrays"

---

## Fix: Track the elements of short pointer arrays separately

**Date:** 2026-12-28

**Symptom:** Freeing the elements of `[_]*u8{ p, q }` by index failed with
`InvalidReallocInput`. After `a[0] = p; a[1] = q;`, `p` was reported as leaked.
Tuples and struct literals with more than five fields failed the same way.

**Root Cause:** All elements of an array shared one refinement, and codegen
dropped the index and the elements of array literals. For tuples and structs,
codegen emitted no elements at all above five.

**The Fix:** Arrays of 1 to 16 elements that hold pointers are now a `Struct`
refinement with `is_array` set and one field per element. `PtrElemPtr` and
`ArrayElemVal` get constant indices from codegen. Pointer arithmetic, `@memcpy`
and stores from or to arrays that aren't tracked this way turn the elements into
one entity that holds all their targets.

Three related changes also affect other code: loading through a pointer with
several targets returns the values of all of them, storing through one adds the
stored pointer to each, and a region slot stays a region when it holds a pointer
with several targets.

**Unit Tests:**
- `tag.test.a constant index selects one element of a tracked array`
- `tag.test.only a nonzero offset makes the elements of a tracked array one entity`
- `tag.test.a region slot with several targets is still a region`
- `Refinements.test.copies of an array are arrays`

**Integration Tests:** `test/integration/array_elements.bats`

---

## Fix: Clear source allocation tracking when bitcast creates new region

**Date:** 2026-03-30

**Symptom:**
False positive memory leak reported when using HashMap-style pointer arithmetic pattern. Allocating `[Header][Data]` as bytes, storing a derived pointer (`ptr + sizeof(Header)`) to an optional field, then freeing via reverse arithmetic (`ptr - sizeof(Header)`) incorrectly reported a memory leak.

**Root Cause:**
When bitcast converts `[*]u8` to `?[*]Metadata` (optional pointer to region of structs), it creates NEW refinement entities (pointer → region → struct) with memory_safety.allocated copied from the source. However, the SOURCE region still had memory_safety.allocated with freed=null.

The leak detector found two regions with allocated state:
1. Source region (from original slice_ptr/ptr_add) with allocated, freed=null
2. New region (from bitcast type conversion) with allocated, freed=null

Only the new region's pointer was stored to self.metadata. When the allocate function returned, the source region was detected as a leak because it had allocated state but wasn't stored anywhere.

**When This Happens:**
When code stores a bitcast'd pointer that required type conversion:
```zig
const slice = allocator.alloc(u8, total_size);
const ptr: [*]u8 = slice.ptr;
const data_ptr = ptr + @sizeOf(Header);  // Derived pointer
self.metadata = @ptrCast(@alignCast(data_ptr));  // Bitcast to ?[*]Struct
// Source region (data_ptr) still has allocated state → false positive leak
```

**The Fix:**
After creating the new region with copied memory_safety during bitcast type conversion, clear the SOURCE region's memory_safety (set to null). The new region now owns the allocation tracking, so the source should not be tracked. This uses connectivity tracking - the allocation is only tracked via the new region which is reachable through self.metadata.

Added helper function `clearAllocationTracking` in `lib/tag.zig` that sets memory_safety to null on a region.

Also fixed `copyAnalyteStateFromScalarToStruct` to only copy memory_safety (not undefined_safety) to struct containers, since structs cannot have undefined_safety at the container level.

**Unit Tests:** 
- `tag.test.ptr_sub on pointer to region returns pointer to same region`
- `tag.test.ptr_add on pointer to region returns pointer to same region`
- `tag.test.bitcast from [*]T to *T preserves region structure`

**Integration Tests:** 
- `test/cases/memory/optional_ptr_arithmetic_free.zig`
- `test/cases/memory/ptr_arithmetic_free.zig`
- `test/integration/allocator_slice.bats`

---
