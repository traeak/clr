#!/usr/bin/env bats

load test_helper

# Writes through a pointer to freed memory

@test "detects a write through a freed pointer" {
    run compile_and_run "$TEST_CASES/write_after_free/write.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in write.main" ]]
    [[ "$output" =~ "write.zig:11:" ]]
    [[ "$output" =~ "write.zig:10:" ]]
}

@test "detects a write to a field of a freed struct" {
    run compile_and_run "$TEST_CASES/write_after_free/field.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in field.main" ]]
    [[ "$output" =~ "field.zig:12:" ]]
    [[ "$output" =~ "field.zig:11:" ]]
}

@test "detects a write of a whole freed struct" {
    run compile_and_run "$TEST_CASES/write_after_free/whole_struct.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in whole_struct.main" ]]
    [[ "$output" =~ "whole_struct.zig:12:" ]]
    [[ "$output" =~ "whole_struct.zig:11:" ]]
}

@test "detects setting freed memory to undefined" {
    run compile_and_run "$TEST_CASES/write_after_free/undefined.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in undefined.main" ]]
    [[ "$output" =~ "undefined.zig:11:" ]]
    [[ "$output" =~ "undefined.zig:10:" ]]
}

@test "detects a write after a branch that frees" {
    run compile_and_run "$TEST_CASES/write_after_free/branch.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in branch.main" ]]
    [[ "$output" =~ "branch.zig:11:" ]]
    [[ "$output" =~ "branch.zig:10:" ]]
}

@test "detects a write to freed memory in a function" {
    run compile_and_run "$TEST_CASES/write_after_free/callee.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in callee.set" ]]
    [[ "$output" =~ "callee.zig:8:" ]]
    [[ "$output" =~ "callee.zig:13:" ]]
}

@test "detects a write after the arena is gone" {
    run compile_and_run "$TEST_CASES/write_after_free/arena.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in arena.main" ]]
    [[ "$output" =~ "arena.zig:11:" ]]
    [[ "$output" =~ "arena.zig:10:" ]]
}

@test "no error if a freed pointer gets a new allocation first" {
    run compile_and_run "$TEST_CASES/write_after_free/accepts_replace.zig"
    [ "$status" -eq 0 ]
}

@test "no error if every run of a loop frees its own allocation" {
    run compile_and_run "$TEST_CASES/write_after_free/accepts_loop.zig"
    [ "$status" -eq 0 ]
}

@test "no error if a field is set to null after a free" {
    run compile_and_run "$TEST_CASES/write_after_free/accepts_field_reset.zig"
    [ "$status" -eq 0 ]
}

@test "no error if deinit sets the struct to undefined" {
    run compile_and_run "$TEST_CASES/write_after_free/accepts_self_undefined.zig"
    [ "$status" -eq 0 ]
}

@test "no error if a list frees its nodes" {
    run compile_and_run "$TEST_CASES/write_after_free/accepts_node_list.zig"
    [ "$status" -eq 0 ]
}

@test "no error if a loop writes to elements and frees them" {
    run compile_and_run "$TEST_CASES/write_after_free/accepts_slice_elements.zig"
    [ "$status" -eq 0 ]
}
