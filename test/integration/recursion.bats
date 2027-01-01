#!/usr/bin/env bats

load test_helper

# Functions that call themselves, directly or not. Where CLR doesn't know when that ends, it follows a few levels.

@test "no error if it isn't known how deep a recursion goes" {
    run compile_and_run "$TEST_CASES/recursion/accepts_unknown_depth.zig"
    [ "$status" -eq 0 ]
}

@test "detects a leak in a recursive function" {
    run compile_and_run "$TEST_CASES/recursion/leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in leak.lose" ]]
    [[ "$output" =~ "leak.zig:6:" ]]
    [[ "$output" =~ "allocated in leak.lose" ]]
    [[ "$output" =~ "leak.zig:4:" ]]
}

@test "detects a double free by two levels of a recursion" {
    run compile_and_run "$TEST_CASES/recursion/double_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in double_free.free" ]]
    [[ "$output" =~ "double_free.zig:4:35)" ]]
    [[ "$output" =~ "called from double_free.free" ]]
    [[ "$output" =~ "double_free.zig:6:8)" ]]
    [[ "$output" =~ "'byte' previously freed in double_free.free" ]]
    [[ "$output" =~ "originally allocated in double_free.main" ]]
    [[ "$output" =~ "double_free.zig:11:" ]]
}

@test "detects an undefined value that a recursion returns" {
    run compile_and_run "$TEST_CASES/recursion/undefined_result.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use of undefined value found in undefined_result.last" ]]
    [[ "$output" =~ "undefined_result.zig:3:16)" ]]
    [[ "$output" =~ "undefined value assigned to 'result' in undefined_result.last" ]]
    [[ "$output" =~ "undefined_result.zig:2:4)" ]]
}

@test "detects an undefined value at the end of a known list" {
    run compile_and_run "$TEST_CASES/recursion/known_list.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use of undefined value found in known_list.last" ]]
    [[ "$output" =~ "known_list.zig:7:" ]]
    [[ "$output" =~ "known_list.zig:12:" ]]
}

@test "no error for freeing a tree recursively" {
    run compile_and_run "$TEST_CASES/recursion/accepts_tree.zig"
    [ "$status" -eq 0 ]
}

@test "detects a part of a tree that a recursion doesn't free" {
    run compile_and_run "$TEST_CASES/recursion/tree_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in tree_leak.main" ]]
    [[ "$output" =~ "tree_leak.zig:18:4)" ]]
    [[ "$output" =~ "allocated in tree_leak.main" ]]
    [[ "$output" =~ "tree_leak.zig:10:" ]]
}

@test "warns if it doesn't find where a recursion ends" {
    run compile_and_run "$TEST_CASES/recursion/no_end_found.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "WARNING: no end found for the recursion of no_end_found.down" ]]
    [[ "$output" =~ "no_end_found.zig:8" ]]
}
