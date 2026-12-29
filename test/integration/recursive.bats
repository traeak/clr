#!/usr/bin/env bats

load test_helper

# Undefined safety tests for recursive types

@test "detects undefined field in recursive struct" {
    run compile_and_run "$TEST_CASES/undefined_safety/recursive/undefined_next_field.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use of undefined value" ]]
    [[ "$output" =~ "undefined_next_field.main" ]]
}

@test "detects undefined value via traversal in linked list" {
    run compile_and_run "$TEST_CASES/undefined_safety/recursive/undefined_via_traversal.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use of undefined value" ]]
    [[ "$output" =~ "undefined_via_traversal.main" ]]
}

# Memory safety tests for recursive types

@test "detects memory leak in linked list" {
    run compile_and_run "$TEST_CASES/allocator_safety/recursive/leak_linked_list.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak" ]]
}

@test "detects double free in linked list" {
    run compile_and_run "$TEST_CASES/allocator_safety/recursive/double_free_list.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free" ]]
}

@test "no false positive for correct linked list cleanup" {
    run compile_and_run "$TEST_CASES/allocator_safety/recursive/correct_list_cleanup.zig"
    [ "$status" -eq 0 ]
}

@test "no error when populating and depopulating linked list" {
    run compile_and_run "$TEST_CASES/allocator_safety/recursive/populate_depopulate_list.zig"
    [ "$status" -eq 0 ]
}

@test "detects memory leak when losing root of linked list" {
    run compile_and_run "$TEST_CASES/allocator_safety/recursive/lose_root_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak" ]]
}

# Recursive union tests

@test "no error when recursive union field is defined" {
    run compile_and_run "$TEST_CASES/undefined_safety/recursive/undefined_union_field.zig"
    [ "$status" -eq 0 ]
}

@test "detects undefined value via recursive union pointer" {
    run compile_and_run "$TEST_CASES/undefined_safety/recursive/undefined_union_recursive_field.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use of undefined value" ]]
}

@test "no false positive for correct expression tree cleanup" {
    run compile_and_run "$TEST_CASES/allocator_safety/recursive/expr_tree_correct.zig"
    [ "$status" -eq 0 ]
}

@test "detects memory leak in expression tree" {
    run compile_and_run "$TEST_CASES/allocator_safety/recursive/expr_tree_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak" ]]
}

@test "detects double free in expression tree" {
    run compile_and_run "$TEST_CASES/allocator_safety/recursive/expr_tree_double_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free" ]]
}

# Constants stored to types that refer to themselves

@test "no error when a constant is stored to a list node" {
    run compile_and_run "$TEST_CASES/allocator_safety/recursive/constant_node.zig"
    [ "$status" -eq 0 ]
}

@test "detects a leak of a node that a constant was stored to" {
    run compile_and_run "$TEST_CASES/allocator_safety/recursive/constant_node_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in constant_node_leak.main" ]]
    [[ "$output" =~ "constant_node_leak.zig:23:4)" ]]
    [[ "$output" =~ "allocated in constant_node_leak.createNode" ]]
    [[ "$output" =~ "constant_node_leak.zig:16:33)" ]]
    [[ "$output" =~ "called from constant_node_leak.main" ]]
    [[ "$output" =~ "constant_node_leak.zig:22:27)" ]]
}

@test "detects a leak of the next node when only the first is freed" {
    run compile_and_run "$TEST_CASES/allocator_safety/recursive/constant_node_next_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in constant_node_next_leak.main" ]]
    [[ "$output" =~ "constant_node_next_leak.zig:25:4)" ]]
    [[ "$output" =~ "allocated in constant_node_next_leak.createNode" ]]
    [[ "$output" =~ "constant_node_next_leak.zig:16:33)" ]]
    [[ "$output" =~ "called from constant_node_next_leak.main" ]]
    [[ "$output" =~ "constant_node_next_leak.zig:23:27)" ]]
}

@test "detects a leak when a constant replaces the only pointer to the next node" {
    run compile_and_run "$TEST_CASES/allocator_safety/recursive/constant_node_reset_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in constant_node_reset_leak.main" ]]
    [[ "$output" =~ "constant_node_reset_leak.zig:26:4)" ]]
    [[ "$output" =~ "allocated in constant_node_reset_leak.createNode" ]]
    [[ "$output" =~ "constant_node_reset_leak.zig:16:33)" ]]
    [[ "$output" =~ "called from constant_node_reset_leak.main" ]]
    [[ "$output" =~ "constant_node_reset_leak.zig:23:27)" ]]
}

@test "no error when walking a list that ends in a constant node" {
    run compile_and_run "$TEST_CASES/allocator_safety/recursive/constant_node_walk.zig"
    [ "$status" -eq 0 ]
}

@test "no error when the next node of a constant node is checked" {
    run compile_and_run "$TEST_CASES/allocator_safety/recursive/constant_node_null_next.zig"
    [ "$status" -eq 0 ]
}

@test "no error when constants are stored to structs that point to each other" {
    run compile_and_run "$TEST_CASES/allocator_safety/recursive/constant_mutual.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a node points to a constant node" {
    run compile_and_run "$TEST_CASES/allocator_safety/recursive/constant_global_next.zig"
    [ "$status" -eq 0 ]
}

@test "detects an unwrap of a field that a constant set to null" {
    run compile_and_run "$TEST_CASES/allocator_safety/recursive/constant_null_field_unwrapped.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "optional unwrap of known null 'item' in constant_null_field_unwrapped.main" ]]
    [[ "$output" =~ "constant_null_field_unwrapped.zig:20:15)" ]]
    [[ "$output" =~ "optional set to null in constant_null_field_unwrapped.main" ]]
    [[ "$output" =~ "constant_null_field_unwrapped.zig:18:4)" ]]
}

@test "no error when a branch fills a field that a constant set to null" {
    run compile_and_run "$TEST_CASES/allocator_safety/recursive/constant_null_filled_in_branch.zig"
    [ "$status" -eq 0 ]
}

@test "detects a leak of a field that a constant set to null and a branch filled" {
    run compile_and_run "$TEST_CASES/allocator_safety/recursive/constant_null_filled_in_branch_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in constant_null_filled_in_branch_leak.main" ]]
    [[ "$output" =~ "constant_null_filled_in_branch_leak.zig:34:28)" ]]
    [[ "$output" =~ "allocated in constant_null_filled_in_branch_leak.create" ]]
    [[ "$output" =~ "constant_null_filled_in_branch_leak.zig:5:36)" ]]
    [[ "$output" =~ "called from constant_null_filled_in_branch_leak.main" ]]
    [[ "$output" =~ "constant_null_filled_in_branch_leak.zig:33:45)" ]]
}
