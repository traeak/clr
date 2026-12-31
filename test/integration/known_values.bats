#!/usr/bin/env bats

load test_helper

# Integers and booleans in fields of a struct, whose value CLR knows

@test "an iterator with a flag yields its item once" {
    run compile_and_run "$TEST_CASES/known_values/bool_iterator.zig"
    [ "$status" -eq 0 ]
}

@test "an iterator with a flag that is set by a function yields its item once" {
    run compile_and_run "$TEST_CASES/known_values/negated_flag.zig"
    [ "$status" -eq 0 ]
}

@test "an iterator that compares its index yields every item once" {
    run compile_and_run "$TEST_CASES/known_values/compared_index.zig"
    [ "$status" -eq 0 ]
}

@test "a loop with more runs than are followed one by one ends" {
    run compile_and_run "$TEST_CASES/known_values/long_counter.zig"
    [ "$status" -eq 0 ]
}

@test "detects double free of an item that an iterator yields twice" {
    run compile_and_run "$TEST_CASES/known_values/yields_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in yields_twice.main" ]]
    [[ "$output" =~ "yields_twice.zig:19:" ]]
    [[ "$output" =~ "previously freed in yields_twice.main" ]]
    [[ "$output" =~ "yields_twice.zig:19:" ]]
    [[ "$output" =~ "originally allocated in yields_twice.main" ]]
    [[ "$output" =~ "yields_twice.zig:16:" ]]
}

@test "detects double free after a flag changes through a cast pointer" {
    run compile_and_run "$TEST_CASES/known_values/stale_cast.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in stale_cast.main" ]]
    [[ "$output" =~ "stale_cast.zig:16:" ]]
    [[ "$output" =~ "previously freed in stale_cast.main" ]]
    [[ "$output" =~ "stale_cast.zig:15:" ]]
    [[ "$output" =~ "originally allocated in stale_cast.main" ]]
    [[ "$output" =~ "stale_cast.zig:10:" ]]
}

@test "detects double free after memset changes a flag" {
    run compile_and_run "$TEST_CASES/known_values/stale_memset.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in stale_memset.main" ]]
    [[ "$output" =~ "stale_memset.zig:15:" ]]
    [[ "$output" =~ "previously freed in stale_memset.main" ]]
    [[ "$output" =~ "stale_memset.zig:14:" ]]
    [[ "$output" =~ "originally allocated in stale_memset.main" ]]
    [[ "$output" =~ "stale_memset.zig:10:" ]]
}

@test "detects double free after an atomic store changes a flag" {
    run compile_and_run "$TEST_CASES/known_values/stale_atomic.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in stale_atomic.main" ]]
    [[ "$output" =~ "stale_atomic.zig:15:" ]]
    [[ "$output" =~ "previously freed in stale_atomic.main" ]]
    [[ "$output" =~ "stale_atomic.zig:14:" ]]
    [[ "$output" =~ "originally allocated in stale_atomic.main" ]]
    [[ "$output" =~ "stale_atomic.zig:10:" ]]
}

@test "detects double free if only one branch changes a flag" {
    run compile_and_run "$TEST_CASES/known_values/stale_branch.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in stale_branch.main" ]]
    [[ "$output" =~ "stale_branch.zig:17:" ]]
    [[ "$output" =~ "previously freed in stale_branch.main" ]]
    [[ "$output" =~ "stale_branch.zig:16:" ]]
    [[ "$output" =~ "originally allocated in stale_branch.main" ]]
    [[ "$output" =~ "stale_branch.zig:10:" ]]
}

@test "detects double free after a C function may have changed a flag" {
    run compile_and_run "$TEST_CASES/known_values/stale_extern.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in stale_extern.main" ]]
    [[ "$output" =~ "stale_extern.zig:17:" ]]
    [[ "$output" =~ "previously freed in stale_extern.main" ]]
    [[ "$output" =~ "stale_extern.zig:16:" ]]
    [[ "$output" =~ "originally allocated in stale_extern.main" ]]
    [[ "$output" =~ "stale_extern.zig:12:" ]]
}

@test "detects double free after a store to one of two flags" {
    run compile_and_run "$TEST_CASES/known_values/stale_ambiguous.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in stale_ambiguous.main" ]]
    [[ "$output" =~ "stale_ambiguous.zig:19:" ]]
    [[ "$output" =~ "previously freed in stale_ambiguous.main" ]]
    [[ "$output" =~ "stale_ambiguous.zig:18:" ]]
    [[ "$output" =~ "originally allocated in stale_ambiguous.main" ]]
    [[ "$output" =~ "stale_ambiguous.zig:10:" ]]
}

@test "detects double free after a switch on a known value changes it" {
    run compile_and_run "$TEST_CASES/known_values/stale_switch.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in stale_switch.main" ]]
    [[ "$output" =~ "stale_switch.zig:22:" ]]
    [[ "$output" =~ "previously freed in stale_switch.main" ]]
    [[ "$output" =~ "stale_switch.zig:21:" ]]
    [[ "$output" =~ "originally allocated in stale_switch.main" ]]
    [[ "$output" =~ "stale_switch.zig:17:" ]]
}

@test "detects double free if a flag belongs to an array element" {
    run compile_and_run "$TEST_CASES/known_values/stale_element.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in stale_element.main" ]]
    [[ "$output" =~ "stale_element.zig:16:" ]]
    [[ "$output" =~ "previously freed in stale_element.main" ]]
    [[ "$output" =~ "stale_element.zig:15:" ]]
    [[ "$output" =~ "originally allocated in stale_element.main" ]]
    [[ "$output" =~ "stale_element.zig:9:" ]]
}

@test "detects double free after a function changes a flag through a global pointer" {
    run compile_and_run "$TEST_CASES/known_values/stale_global.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in stale_global.main" ]]
    [[ "$output" =~ "stale_global.zig:29:" ]]
    [[ "$output" =~ "previously freed in stale_global.main" ]]
    [[ "$output" =~ "stale_global.zig:28:" ]]
    [[ "$output" =~ "originally allocated in stale_global.main" ]]
    [[ "$output" =~ "stale_global.zig:23:" ]]
}

@test "detects double free if a function pointer changes a flag" {
    run compile_and_run "$TEST_CASES/known_values/stale_function_pointer.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in stale_function_pointer.main" ]]
    [[ "$output" =~ "stale_function_pointer.zig:26:" ]]
    [[ "$output" =~ "previously freed in stale_function_pointer.main" ]]
    [[ "$output" =~ "stale_function_pointer.zig:25:" ]]
    [[ "$output" =~ "originally allocated in stale_function_pointer.main" ]]
    [[ "$output" =~ "stale_function_pointer.zig:18:" ]]
}

@test "detects double free after an index wraps around" {
    run compile_and_run "$TEST_CASES/known_values/stale_wrapped.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in stale_wrapped.main" ]]
    [[ "$output" =~ "stale_wrapped.zig:15:" ]]
    [[ "$output" =~ "previously freed in stale_wrapped.main" ]]
    [[ "$output" =~ "stale_wrapped.zig:14:" ]]
    [[ "$output" =~ "originally allocated in stale_wrapped.main" ]]
    [[ "$output" =~ "stale_wrapped.zig:10:" ]]
}

@test "detects double free after assembly changes a flag" {
    run compile_and_run "$TEST_CASES/known_values/stale_assembly.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in stale_assembly.main" ]]
    [[ "$output" =~ "stale_assembly.zig:22:" ]]
    [[ "$output" =~ "previously freed in stale_assembly.main" ]]
    [[ "$output" =~ "stale_assembly.zig:21:" ]]
    [[ "$output" =~ "originally allocated in stale_assembly.main" ]]
    [[ "$output" =~ "stale_assembly.zig:17:" ]]
}

@test "detects double free after more runs of a loop than are followed one by one" {
    run compile_and_run "$TEST_CASES/known_values/stale_many_runs.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in stale_many_runs.main" ]]
    [[ "$output" =~ "stale_many_runs.zig:15:" ]]
    [[ "$output" =~ "previously freed in stale_many_runs.main" ]]
    [[ "$output" =~ "stale_many_runs.zig:14:" ]]
    [[ "$output" =~ "originally allocated in stale_many_runs.main" ]]
    [[ "$output" =~ "stale_many_runs.zig:10:" ]]
}

@test "detects double free after a known branch that breaks out of a block or exits the program" {
    run compile_and_run "$TEST_CASES/known_values/breaks_or_exits.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in breaks_or_exits.main" ]]
    [[ "$output" =~ "breaks_or_exits.zig:23:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in breaks_or_exits.main" ]]
    [[ "$output" =~ "breaks_or_exits.zig:22:21)" ]]
    [[ "$output" =~ "originally allocated in breaks_or_exits.main" ]]
    [[ "$output" =~ "breaks_or_exits.zig:15:36)" ]]
}

@test "detects double free after a known branch that breaks out of a block or returns" {
    run compile_and_run "$TEST_CASES/known_values/breaks_or_returns.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in breaks_or_returns.main" ]]
    [[ "$output" =~ "breaks_or_returns.zig:24:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in breaks_or_returns.main" ]]
    [[ "$output" =~ "breaks_or_returns.zig:23:21)" ]]
    [[ "$output" =~ "originally allocated in breaks_or_returns.main" ]]
    [[ "$output" =~ "breaks_or_returns.zig:15:36)" ]]
}
