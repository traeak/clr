#!/usr/bin/env bats

load test_helper

@test "detects unwrap of null-initialized optional" {
    run compile_and_run "$TEST_CASES/null_safety/unchecked_unwrap.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "optional unwrap of known null" ]]
    [[ "$output" =~ "unchecked_unwrap.main" ]]
    [[ "$output" =~ "unchecked_unwrap.zig:4:" ]]
}

@test "no error when optional is null-checked before unwrap" {
    run compile_and_run "$TEST_CASES/null_safety/checked_unwrap.zig"
    [ "$status" -eq 0 ]
}

@test "no error when optional is comptime known non-null" {
    run compile_and_run "$TEST_CASES/null_safety/comptime_optional.zig"
    [ "$status" -eq 0 ]
}

@test "no error when using is_null check in else branch" {
    run compile_and_run "$TEST_CASES/null_safety/checked_with_is_null.zig"
    [ "$status" -eq 0 ]
}

@test "no error when optional is assigned non-null value" {
    run compile_and_run "$TEST_CASES/null_safety/assigned_non_null.zig"
    [ "$status" -eq 0 ]
}

@test "detects unwrap of known null value" {
    run compile_and_run "$TEST_CASES/null_safety/assigned_null.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "optional unwrap of known null" ]]
    [[ "$output" =~ "assigned_null.main" ]]
    [[ "$output" =~ "assigned_null.zig:4:" ]]
}

@test "detects unwrap of ambiguous optional" {
    run compile_and_run "$TEST_CASES/null_safety/ambiguous_unwrap.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "unchecked optional unwrap" ]]
    [[ "$output" =~ "ambiguous_unwrap.main" ]]
    [[ "$output" =~ "ambiguous_unwrap.zig:8:" ]]
}

# =============================================================================
# Global optional tests
# =============================================================================

@test "detects unwrap of null-initialized global optional" {
    run compile_and_run "$TEST_CASES/null_safety/globals/globals_unchecked_unwrap.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "optional unwrap of known null" ]]
    [[ "$output" =~ "unchecked_unwrap.unwrap_global" ]]
}

@test "no error when global optional is null-checked before unwrap" {
    run compile_and_run "$TEST_CASES/null_safety/globals/globals_checked_unwrap.zig"
    [ "$status" -eq 0 ]
}

@test "no error when global optional is assigned non-null before unwrap" {
    run compile_and_run "$TEST_CASES/null_safety/globals/globals_assigned_non_null.zig"
    [ "$status" -eq 0 ]
}

# =============================================================================
# Cleanup issue tests
# =============================================================================

@test "optional_payload_ptr tracks through pointer modification" {
    run compile_and_run "$TEST_CASES/null_safety/optional_payload_ptr.zig"
    [ "$status" -eq 0 ]
}

@test "no false positive for unwrapping a global that every branch sets" {
    run compile_and_run "$TEST_CASES/null_safety/globals/global_branch_store.zig"
    [ "$status" -eq 0 ]
}

# =============================================================================
# Known null: branches that can't run
# =============================================================================

@test "no error in a branch that needs a value from a function returning null" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/returned_null.zig"
    [ "$status" -eq 0 ]
}

@test "no error in a branch that needs a value from a null variable" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/null_variable.zig"
    [ "$status" -eq 0 ]
}

@test "no error in a loop over a variable set from a null variable" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/stored_null.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a known null leaves the function" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/orelse_leaves.zig"
    [ "$status" -eq 0 ]
}

@test "null in one array element does not make the others null" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/array_other_element_null.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a known null skips the code after the check" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/orelse_continue.zig"
    [ "$status" -eq 0 ]
}

@test "detects a known null reaching unreachable" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/orelse_unreachable.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "optional unwrap of known null in orelse_unreachable.main" ]]
    [[ "$output" =~ "orelse_unreachable.zig:8:" ]]
    [[ "$output" =~ "optional set to null in orelse_unreachable.f" ]]
    [[ "$output" =~ "orelse_unreachable.zig:4:" ]]
}

@test "detects double free through an array with a null element" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/array_double_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in array_double_free.main" ]]
    [[ "$output" =~ "array_double_free.zig:12:" ]]
    [[ "$output" =~ "previously freed in array_double_free.main" ]]
    [[ "$output" =~ "array_double_free.zig:11:" ]]
}

@test "detects double free through a field of an array with a null element" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/array_field_double_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in array_field_double_free.main" ]]
    [[ "$output" =~ "array_field_double_free.zig:14:" ]]
    [[ "$output" =~ "previously freed in array_field_double_free.main" ]]
    [[ "$output" =~ "array_field_double_free.zig:13:" ]]
}

@test "detects double free after a pointer moves to a null optional" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/retargeted_pointer_double_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in retargeted_pointer_double_free.main" ]]
    [[ "$output" =~ "retargeted_pointer_double_free.zig:15:" ]]
    [[ "$output" =~ "previously freed in retargeted_pointer_double_free.main" ]]
    [[ "$output" =~ "retargeted_pointer_double_free.zig:14:" ]]
}

@test "detects double free through a pointer to one of two optionals" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/ambiguous_load_double_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in ambiguous_load_double_free.main" ]]
    [[ "$output" =~ "ambiguous_load_double_free.zig:15:" ]]
    [[ "$output" =~ "previously freed in ambiguous_load_double_free.main" ]]
    [[ "$output" =~ "ambiguous_load_double_free.zig:14:" ]]
}

@test "detects double free after a store to one of two null optionals" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/ambiguous_store.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in ambiguous_store.main" ]]
    [[ "$output" =~ "ambiguous_store.zig:16:" ]]
    [[ "$output" =~ "previously freed in ambiguous_store.main" ]]
    [[ "$output" =~ "ambiguous_store.zig:15:" ]]
}

@test "detects double free after an atomic store to a null optional" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/atomic_store.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in atomic_store.main" ]]
    [[ "$output" =~ "atomic_store.zig:12:" ]]
    [[ "$output" =~ "previously freed in atomic_store.main" ]]
    [[ "$output" =~ "atomic_store.zig:11:" ]]
}

@test "detects double free after a compare-exchange on a null optional" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/atomic_exchange.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in atomic_exchange.main" ]]
    [[ "$output" =~ "atomic_exchange.zig:12:" ]]
    [[ "$output" =~ "previously freed in atomic_exchange.main" ]]
    [[ "$output" =~ "atomic_exchange.zig:11:" ]]
}

@test "detects double free after memcpy over null optionals" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/memcpy_array.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in memcpy_array.main" ]]
    [[ "$output" =~ "memcpy_array.zig:14:" ]]
    [[ "$output" =~ "previously freed in memcpy_array.main" ]]
    [[ "$output" =~ "memcpy_array.zig:13:" ]]
}

@test "detects double free after an extern function may set a null optional" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/extern_call.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in extern_call.main" ]]
    [[ "$output" =~ "extern_call.zig:14:" ]]
    [[ "$output" =~ "previously freed in extern_call.main" ]]
    [[ "$output" =~ "extern_call.zig:13:" ]]
}

@test "detects double free when a function returns null or a function pointer" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/returned_function.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in returned_function.main" ]]
    [[ "$output" =~ "returned_function.zig:18:" ]]
    [[ "$output" =~ "previously freed in returned_function.main" ]]
    [[ "$output" =~ "returned_function.zig:17:" ]]
}

@test "detects unchecked unwrap of an optional that one branch sets" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/ambiguous_at_runtime.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "unchecked optional unwrap in ambiguous_at_runtime.main" ]]
    [[ "$output" =~ "ambiguous_at_runtime.zig:7:" ]]
}
