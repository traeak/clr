#!/usr/bin/env bats

load test_helper

# Allocations that only an optional holds

@test "detects a leak of an allocation in an optional that is never freed" {
    run compile_and_run "$TEST_CASES/optional_leaks/always.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in always.main" ]]
    [[ "$output" =~ "allocated in always.main" ]]
    [[ "$output" =~ "always.zig:10:" ]]
}

@test "detects a leak of an allocation that one branch puts into an optional" {
    run compile_and_run "$TEST_CASES/optional_leaks/branch.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in branch.main" ]]
    [[ "$output" =~ "allocated in branch.main" ]]
    [[ "$output" =~ "branch.zig:10:" ]]
}

@test "detects a leak of an allocation in an optional from an if expression" {
    run compile_and_run "$TEST_CASES/optional_leaks/if_else.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in if_else.main" ]]
    [[ "$output" =~ "allocated in if_else.main" ]]
    [[ "$output" =~ "if_else.zig:9:" ]]
}

@test "detects a leak of an allocation in an optional field" {
    run compile_and_run "$TEST_CASES/optional_leaks/field.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in field.main" ]]
    [[ "$output" =~ "allocated in field.main" ]]
    [[ "$output" =~ "field.zig:11:" ]]
}

@test "detects a leak of an allocation in an optional that is only used" {
    run compile_and_run "$TEST_CASES/optional_leaks/used.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in used.main" ]]
    [[ "$output" =~ "allocated in used.main" ]]
    [[ "$output" =~ "used.zig:10:" ]]
}

@test "detects a leak of a slice in an optional" {
    run compile_and_run "$TEST_CASES/optional_leaks/slice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in slice.main" ]]
    [[ "$output" =~ "allocated in slice.main" ]]
    [[ "$output" =~ "slice.zig:10:" ]]
}

@test "detects a leak of an allocation in an optional of another function" {
    run compile_and_run "$TEST_CASES/optional_leaks/callee.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in callee.work" ]]
    [[ "$output" =~ "allocated in callee.work" ]]
    [[ "$output" =~ "callee.zig:9:" ]]
}

@test "detects a leak of an allocation in an optional at an early return" {
    run compile_and_run "$TEST_CASES/optional_leaks/early_return.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in early_return.main" ]]
    [[ "$output" =~ "allocated in early_return.main" ]]
    [[ "$output" =~ "early_return.zig:10:" ]]
}

@test "detects a leak of an allocation that is only freed if an optional refers to it" {
    run compile_and_run "$TEST_CASES/optional_leaks/borrowed.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in borrowed.main" ]]
    [[ "$output" =~ "allocated in borrowed.main" ]]
    [[ "$output" =~ "borrowed.zig:9:" ]]
}

@test "detects a leak of an allocation if the branch that has it returns" {
    run compile_and_run "$TEST_CASES/optional_leaks/present.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in present.main" ]]
    [[ "$output" =~ "allocated in present.main" ]]
    [[ "$output" =~ "present.zig:10:" ]]
}

@test "detects a leak of another allocation next to an optional that is freed" {
    run compile_and_run "$TEST_CASES/optional_leaks/other.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in other.main" ]]
    [[ "$output" =~ "allocated in other.main" ]]
    [[ "$output" =~ "other.zig:11:" ]]
}

@test "detects a leak of an allocation that the branch for the value may not free" {
    run compile_and_run "$TEST_CASES/optional_leaks/nested.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in nested.main" ]]
    [[ "$output" =~ "allocated in nested.main" ]]
    [[ "$output" =~ "nested.zig:10:" ]]
}

@test "detects a leak of an allocation in an optional field on the heap" {
    run compile_and_run "$TEST_CASES/optional_leaks/heap_struct.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in heap_struct.main" ]]
    [[ "$output" =~ "allocated in heap_struct.main" ]]
    [[ "$output" =~ "heap_struct.zig:13:" ]]
}

@test "detects a leak of an allocation if a loop only sets the optional to null" {
    run compile_and_run "$TEST_CASES/optional_leaks/set_null.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in set_null.main" ]]
    [[ "$output" =~ "allocated in set_null.main" ]]
    [[ "$output" =~ "set_null.zig:10:" ]]
}

@test "detects freeing the value of an optional twice" {
    run compile_and_run "$TEST_CASES/optional_leaks/freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in freed_twice.main" ]]
    [[ "$output" =~ "freed_twice.zig:12:" ]]
    [[ "$output" =~ "freed_twice.zig:11:" ]]
    [[ "$output" =~ "freed_twice.zig:10:" ]]
}

@test "no leak if a branch frees it and sets the optional to null" {
    run compile_and_run "$TEST_CASES/optional_leaks/accepts_set_null.zig"
    [ "$status" -eq 0 ]
}

@test "no leak if a defer frees it" {
    run compile_and_run "$TEST_CASES/optional_leaks/accepts_defer.zig"
    [ "$status" -eq 0 ]
}

@test "no leak if it is freed after a null check" {
    run compile_and_run "$TEST_CASES/optional_leaks/accepts_freed.zig"
    [ "$status" -eq 0 ]
}

@test "no leak if it is returned" {
    run compile_and_run "$TEST_CASES/optional_leaks/accepts_returned.zig"
    [ "$status" -eq 0 ]
}

@test "no leak if it belongs to an arena" {
    run compile_and_run "$TEST_CASES/optional_leaks/accepts_arena.zig"
    [ "$status" -eq 0 ]
}

@test "no leak if the optional only refers to something that is freed later" {
    run compile_and_run "$TEST_CASES/optional_leaks/accepts_borrow.zig"
    [ "$status" -eq 0 ]
}

@test "no leak if a method frees an optional field" {
    run compile_and_run "$TEST_CASES/optional_leaks/accepts_deinit.zig"
    [ "$status" -eq 0 ]
}

@test "no leak if an optional field on the heap is freed" {
    run compile_and_run "$TEST_CASES/optional_leaks/accepts_heap_struct.zig"
    [ "$status" -eq 0 ]
}

@test "no leak if it is freed after a comparison with null" {
    run compile_and_run "$TEST_CASES/optional_leaks/accepts_not_null.zig"
    [ "$status" -eq 0 ]
}

@test "no leak if orelse returns" {
    run compile_and_run "$TEST_CASES/optional_leaks/accepts_orelse.zig"
    [ "$status" -eq 0 ]
}

@test "no leak if a function sets the optional" {
    run compile_and_run "$TEST_CASES/optional_leaks/accepts_out_param.zig"
    [ "$status" -eq 0 ]
}

@test "no leak if it is freed and replaced" {
    run compile_and_run "$TEST_CASES/optional_leaks/accepts_replace.zig"
    [ "$status" -eq 0 ]
}

@test "no leak if a function returns it in a struct" {
    run compile_and_run "$TEST_CASES/optional_leaks/accepts_return_struct.zig"
    [ "$status" -eq 0 ]
}

@test "no leak if an optional slice is freed" {
    run compile_and_run "$TEST_CASES/optional_leaks/accepts_slice.zig"
    [ "$status" -eq 0 ]
}

@test "no leak if two optionals are freed" {
    run compile_and_run "$TEST_CASES/optional_leaks/accepts_two.zig"
    [ "$status" -eq 0 ]
}

@test "no leak if it is unwrapped and freed" {
    run compile_and_run "$TEST_CASES/optional_leaks/accepts_unwrap.zig"
    [ "$status" -eq 0 ]
}

@test "no leak if the path for null returns" {
    run compile_and_run "$TEST_CASES/optional_leaks/accepts_else_if.zig"
    [ "$status" -eq 0 ]
}

@test "no leak if a while loop over the optional frees it" {
    run compile_and_run "$TEST_CASES/optional_leaks/accepts_while.zig"
    [ "$status" -eq 0 ]
}

@test "detects a leak of an allocation that a method puts into an optional field" {
    run compile_and_run "$TEST_CASES/optional_leaks/init.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in init.main" ]]
    [[ "$output" =~ "init.zig:10:" ]]
}

@test "detects a leak of an allocation in an optional that a function returns" {
    run compile_and_run "$TEST_CASES/optional_leaks/call.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in call.main" ]]
    [[ "$output" =~ "call.zig:8:" ]]
}

@test "detects a leak of a slice that remap returned" {
    run compile_and_run "$TEST_CASES/optional_leaks/remap.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in remap.main" ]]
    [[ "$output" =~ "remap.zig:10:" ]]
}

@test "no leak if a method that can fail sets an optional field" {
    run compile_and_run "$TEST_CASES/optional_leaks/accepts_init.zig"
    [ "$status" -eq 0 ]
}

@test "no leak if try calls a method that sets an optional field" {
    run compile_and_run "$TEST_CASES/optional_leaks/accepts_init_try.zig"
    [ "$status" -eq 0 ]
}

@test "no leak if a function returns an optional that is freed" {
    run compile_and_run "$TEST_CASES/optional_leaks/accepts_call.zig"
    [ "$status" -eq 0 ]
}

@test "no leak if the result of remap or the old slice is freed" {
    run compile_and_run "$TEST_CASES/optional_leaks/accepts_remap.zig"
    [ "$status" -eq 0 ]
}

@test "no error if a function that reads two optionals returns early" {
    run compile_and_run "$TEST_CASES/optional_leaks/accepts_early_returns.zig"
    [ "$status" -eq 0 ]
}
