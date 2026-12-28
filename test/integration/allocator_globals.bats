#!/usr/bin/env bats

load test_helper

# =============================================================================
# Global pointer tests
# =============================================================================

@test "detects use-after-free through global pointer" {
    run compile_and_run "$TEST_CASES/allocator_safety/globals/globals_use_after_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free" ]]
    [[ "$output" =~ "use_after_free.use_global" ]]
}

@test "detects double-free through global pointer" {
    run compile_and_run "$TEST_CASES/allocator_safety/globals/globals_double_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free" ]]
    [[ "$output" =~ "double_free.free_global" ]]
}

@test "detects memory leak through global pointer" {
    run compile_and_run "$TEST_CASES/allocator_safety/globals/globals_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak" ]]
}

@test "no false positive for correct global pointer usage" {
    run compile_and_run "$TEST_CASES/allocator_safety/globals/globals_correct_usage.zig"
    [ "$status" -eq 0 ]
}

@test "detects free of global memory (direct)" {
    run compile_and_run "$TEST_CASES/allocator_safety/basic/free_global_ptr.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "free of global/comptime memory" ]]
    [[ "$output" =~ "free_global_ptr.main" ]]
}

@test "detects free of global memory (laundered through function)" {
    run compile_and_run "$TEST_CASES/allocator_safety/basic/free_global_ptr_laundered.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "free of global/comptime memory" ]]
    [[ "$output" =~ "free_global_ptr_laundered.do_free" ]]
}

@test "detects free of global memory (indirect through function)" {
    run compile_and_run "$TEST_CASES/allocator_safety/basic/free_global_ptr_indirect.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "free of global/comptime memory" ]]
    [[ "$output" =~ "free_global_ptr_indirect.do_free" ]]
}

@test "detects free of global slice" {
    run compile_and_run "$TEST_CASES/allocator_safety/basic/free_global_slice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "free of global/comptime memory" ]]
    [[ "$output" =~ "free_global_slice.main" ]]
}

@test "detects free of a literal that a branch stored in a global" {
    run compile_and_run "$TEST_CASES/allocator_safety/globals/global_branch_literal.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "free of global/comptime memory in global_branch_literal.main" ]]
    [[ "$output" =~ "global_branch_literal.zig:8:32)" ]]
}

@test "detects free of a literal that a branch stored in a global struct" {
    run compile_and_run "$TEST_CASES/allocator_safety/globals/global_branch_field_literal.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "free of global/comptime memory in global_branch_field_literal.main" ]]
    [[ "$output" =~ "global_branch_field_literal.zig:10:32)" ]]
}

@test "no false positive for freeing an allocation that a branch stored in a global" {
    run compile_and_run "$TEST_CASES/allocator_safety/globals/global_branch_alloc_valid.zig"
    [ "$status" -eq 0 ]
}

@test "detects double free of an allocation that a branch stored in a global" {
    run compile_and_run "$TEST_CASES/allocator_safety/globals/global_branch_double_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in global_branch_double_free.main" ]]
    [[ "$output" =~ "global_branch_double_free.zig:10:18)" ]]
    [[ "$output" =~ "previously freed in global_branch_double_free.main" ]]
    [[ "$output" =~ "global_branch_double_free.zig:9:18)" ]]
    [[ "$output" =~ "originally allocated in global_branch_double_free.main" ]]
    [[ "$output" =~ "global_branch_double_free.zig:8:49)" ]]
}

@test "no false positive for freeing a slice that was stored in a global" {
    run compile_and_run "$TEST_CASES/allocator_safety/globals/global_slice_free_valid.zig"
    [ "$status" -eq 0 ]
}

@test "no false positive for freeing through a global that starts undefined" {
    run compile_and_run "$TEST_CASES/allocator_safety/globals/global_undefined_free_valid.zig"
    [ "$status" -eq 0 ]
}

@test "detects double free of a global that only one returning path allocated" {
    run compile_and_run "$TEST_CASES/allocator_safety/globals/global_early_return_store.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in global_early_return_store.main" ]]
    [[ "$output" =~ "global_early_return_store.zig:18:18)" ]]
    [[ "$output" =~ "previously freed in global_early_return_store.main" ]]
    [[ "$output" =~ "global_early_return_store.zig:17:18)" ]]
    [[ "$output" =~ "originally allocated in global_early_return_store.set" ]]
    [[ "$output" =~ "global_early_return_store.zig:10:32)" ]]
}
