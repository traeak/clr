#!/usr/bin/env bats

load test_helper

# =============================================================================
# Clobber leak detection tests
# =============================================================================

@test "detects leak when variable is clobbered" {
    run compile_and_run "$TEST_CASES/allocator_safety/clobber/variable_clobber.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak" ]]
    [[ "$output" =~ "variable_clobber" ]]
}

@test "detects leak when struct field is clobbered" {
    run compile_and_run "$TEST_CASES/allocator_safety/clobber/struct_field_clobber.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak" ]]
    [[ "$output" =~ "struct_field_clobber" ]]
}

@test "detects leak when union variant changes" {
    run compile_and_run "$TEST_CASES/allocator_safety/clobber/union_variant_change.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak" ]]
    [[ "$output" =~ "union_variant_change" ]]
}

@test "detects leak when union field is clobbered" {
    run compile_and_run "$TEST_CASES/allocator_safety/clobber/union_field_clobber.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak" ]]
    [[ "$output" =~ "union_field_clobber" ]]
}

@test "detects leak when variable is clobbered in branch" {
    run compile_and_run "$TEST_CASES/allocator_safety/clobber/branch_clobber.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak" ]]
    [[ "$output" =~ "branch_clobber" ]]
}

# =============================================================================
# If/branch memory safety tests
# =============================================================================

@test "detects leak when only one if branch frees" {
    run compile_and_run "$TEST_CASES/allocator_safety/if/free_one_branch.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak" ]]
    [[ "$output" =~ "free_one_branch" ]]
}

@test "no error when both if branches free" {
    run compile_and_run "$TEST_CASES/allocator_safety/if/free_both_branches.zig"
    [ "$status" -eq 0 ]
}

@test "detects double free when both if branches free same allocation" {
    run compile_and_run "$TEST_CASES/allocator_safety/if/double_free_branches.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free" ]]
    [[ "$output" =~ "double_free_branches" ]]
}

@test "detects leak when variable is clobbered in if branch" {
    run compile_and_run "$TEST_CASES/allocator_safety/if/clobber_in_branch.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak" ]]
    [[ "$output" =~ "clobber_in_branch" ]]
}

@test "no false positive when if branch frees and returns" {
    run compile_and_run "$TEST_CASES/allocator_safety/if/if_free_and_return.zig"
    [ "$status" -eq 0 ]
}

@test "allows load through stack-or-heap multipointer" {
    run compile_and_run "$TEST_CASES/allocator_safety/if/multipointer_load_ok.zig"
    [ "$status" -eq 0 ]
}

@test "rejects destroy through stack-or-heap multipointer" {
    run compile_and_run "$TEST_CASES/allocator_safety/if/multipointer_destroy_rejected.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "free of stack memory" ]]
}

@test "allows destroy of outer allocation with divergent nested pointer" {
    run compile_and_run "$TEST_CASES/allocator_safety/if/multipointer_nested_divergence_destroy_ok.zig"
    [ "$status" -eq 0 ]
}

@test "preserves candidates through nested multipointer load" {
    run compile_and_run "$TEST_CASES/allocator_safety/if/multipointer_nested_load_ok.zig"
    [ "$status" -eq 0 ]
}

@test "rejects multipointer read with freed candidate" {
    run compile_and_run "$TEST_CASES/allocator_safety/if/multipointer_read_freed_rejected.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free" ]]
}

@test "rejects multipointer read with undefined candidate" {
    run compile_and_run "$TEST_CASES/allocator_safety/if/multipointer_read_undefined_rejected.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use of undefined value" ]]
}

@test "allows aggregate field read through multipointer" {
    run compile_and_run "$TEST_CASES/allocator_safety/if/multipointer_aggregate_read_ok.zig"
    [ "$status" -eq 0 ]
}

@test "preserves candidates through multipointer ptr_add read" {
    run compile_and_run "$TEST_CASES/allocator_safety/if/multipointer_ptr_add_read_ok.zig"
    [ "$status" -eq 0 ]
}

@test "preserves candidates through multipointer memcpy read" {
    run compile_and_run "$TEST_CASES/allocator_safety/if/multipointer_memcpy_read_ok.zig"
    [ "$status" -eq 0 ]
}

@test "preserves candidates when converting a multipointer array to a slice" {
    run compile_and_run "$TEST_CASES/allocator_safety/if/multipointer_array_to_slice_ok.zig"
    [ "$status" -eq 0 ]
}

# =============================================================================
# Switch memory safety tests
# =============================================================================

@test "detects leak when only one switch case frees" {
    run compile_and_run "$TEST_CASES/allocator_safety/switch/free_one_case.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak" ]]
    [[ "$output" =~ "free_one_case" ]]
}

@test "no error when all switch cases free" {
    run compile_and_run "$TEST_CASES/allocator_safety/switch/free_all_cases.zig"
    [ "$status" -eq 0 ]
}

@test "detects double free when multiple switch cases free same allocation" {
    run compile_and_run "$TEST_CASES/allocator_safety/switch/double_free_cases.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free" ]]
    [[ "$output" =~ "double_free_cases" ]]
}

@test "detects leak when variable is clobbered in switch case" {
    run compile_and_run "$TEST_CASES/allocator_safety/switch/clobber_in_case.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak" ]]
    [[ "$output" =~ "clobber_in_case" ]]
}

@test "no false positive when switch case frees and returns" {
    run compile_and_run "$TEST_CASES/allocator_safety/switch/switch_free_and_return.zig"
    [ "$status" -eq 0 ]
}

# =============================================================================
# Functions that always fail
# =============================================================================

@test "no error when a function that always fails is caught" {
    run compile_and_run "$TEST_CASES/allocator_safety/known_error/caught.zig"
    [ "$status" -eq 0 ]
}

@test "no error in a branch that needs a value from a function that always fails" {
    run compile_and_run "$TEST_CASES/allocator_safety/known_error/checked.zig"
    [ "$status" -eq 0 ]
}

@test "detects leak when a function that always fails makes the caller return" {
    run compile_and_run "$TEST_CASES/allocator_safety/known_error/leak_on_return.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in leak_on_return.main" ]]
    [[ "$output" =~ "leak_on_return.zig:16:27)" ]]
    [[ "$output" =~ "allocated in leak_on_return.create" ]]
    [[ "$output" =~ "leak_on_return.zig:5:36)" ]]
    [[ "$output" =~ "called from leak_on_return.main" ]]
    [[ "$output" =~ "leak_on_return.zig:15:26)" ]]
}

@test "detects double free after a function that always fails is caught" {
    run compile_and_run "$TEST_CASES/allocator_safety/known_error/freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in freed_twice.main" ]]
    [[ "$output" =~ "freed_twice.zig:18:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in freed_twice.main" ]]
    [[ "$output" =~ "freed_twice.zig:17:21)" ]]
    [[ "$output" =~ "originally allocated in freed_twice.create" ]]
    [[ "$output" =~ "freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from freed_twice.main" ]]
    [[ "$output" =~ "freed_twice.zig:15:26)" ]]
}

@test "detects double free after a loop that a function that always fails ends" {
    run compile_and_run "$TEST_CASES/allocator_safety/known_error/catch_break.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in catch_break.main" ]]
    [[ "$output" =~ "catch_break.zig:22:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in catch_break.main" ]]
    [[ "$output" =~ "catch_break.zig:21:21)" ]]
    [[ "$output" =~ "originally allocated in catch_break.create" ]]
    [[ "$output" =~ "catch_break.zig:5:36)" ]]
    [[ "$output" =~ "called from catch_break.main" ]]
    [[ "$output" =~ "catch_break.zig:15:26)" ]]
}

@test "detects a function that always fails in catch unreachable" {
    run compile_and_run "$TEST_CASES/allocator_safety/known_error/catch_unreachable.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "error union unwrap of error path in catch_unreachable.main" ]]
    [[ "$output" =~ "catch_unreachable.zig:15:18)" ]]
}

@test "no error when a function returns early or exits the program" {
    run compile_and_run "$TEST_CASES/allocator_safety/early_return/returns_or_exits.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a function returns early or panics" {
    run compile_and_run "$TEST_CASES/allocator_safety/early_return/returns_or_panics.zig"
    [ "$status" -eq 0 ]
}

@test "detects double free after a function returns early or exits the program" {
    run compile_and_run "$TEST_CASES/allocator_safety/early_return/returns_or_exits_double.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in returns_or_exits_double.main" ]]
    [[ "$output" =~ "returns_or_exits_double.zig:27:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in returns_or_exits_double.main" ]]
    [[ "$output" =~ "returns_or_exits_double.zig:26:21)" ]]
    [[ "$output" =~ "originally allocated in returns_or_exits_double.create" ]]
    [[ "$output" =~ "returns_or_exits_double.zig:7:36)" ]]
    [[ "$output" =~ "called from returns_or_exits_double.main" ]]
    [[ "$output" =~ "returns_or_exits_double.zig:23:26)" ]]
}

@test "no error when catch exits the program for a function that always fails" {
    run compile_and_run "$TEST_CASES/allocator_safety/known_error/catch_exit.zig"
    [ "$status" -eq 0 ]
}

@test "no leak of the caller's memory in a function that returns from a loop" {
    run compile_and_run "$TEST_CASES/allocator_safety/caller_memory/return_in_loop.zig"
    [ "$status" -eq 0 ]
}

@test "no leak of the caller's memory in a function that returns from a switch" {
    run compile_and_run "$TEST_CASES/allocator_safety/caller_memory/return_in_switch.zig"
    [ "$status" -eq 0 ]
}

@test "detects leak of a function's own memory if it returns from a loop" {
    run compile_and_run "$TEST_CASES/allocator_safety/caller_memory/leak_in_loop.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in leak_in_loop.find" ]]
    [[ "$output" =~ "leak_in_loop.zig:15:" ]]
    [[ "$output" =~ "allocated in leak_in_loop.find" ]]
    [[ "$output" =~ "leak_in_loop.zig:11:" ]]
}

@test "detects leak of a function's own memory if it returns from a switch" {
    run compile_and_run "$TEST_CASES/allocator_safety/caller_memory/leak_in_switch.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in leak_in_switch.find" ]]
    [[ "$output" =~ "leak_in_switch.zig:14:" ]]
    [[ "$output" =~ "allocated in leak_in_switch.find" ]]
    [[ "$output" =~ "leak_in_switch.zig:11:" ]]
}
