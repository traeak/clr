#!/usr/bin/env bats

load test_helper

# Branches that leave a block early. The code after the block runs on their paths too.

@test "detects an undefined variable after a jump out of a block" {
    run compile_and_run "$TEST_CASES/block_jumps/undefined.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in undefined.main" ]]
    [[ "$output" =~ "undefined.zig:13:" ]]
    [[ "$output" =~ "undefined.zig:8:" ]]
}

@test "detects an undefined variable after a block with a value" {
    run compile_and_run "$TEST_CASES/block_jumps/value.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in value.main" ]]
    [[ "$output" =~ "value.zig:14:" ]]
    [[ "$output" =~ "value.zig:8:" ]]
}

@test "detects an undefined variable after a jump out of two blocks" {
    run compile_and_run "$TEST_CASES/block_jumps/outer.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in outer.main" ]]
    [[ "$output" =~ "outer.zig:16:" ]]
    [[ "$output" =~ "outer.zig:8:" ]]
}

@test "detects an undefined variable after a loop with continue" {
    run compile_and_run "$TEST_CASES/block_jumps/continue.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in continue.main" ]]
    [[ "$output" =~ "continue.zig:13:" ]]
    [[ "$output" =~ "continue.zig:8:" ]]
}

@test "detects an undefined variable after a jump out of a switch" {
    run compile_and_run "$TEST_CASES/block_jumps/switch.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in switch.main" ]]
    [[ "$output" =~ "switch.zig:19:" ]]
    [[ "$output" =~ "switch.zig:8:" ]]
}

@test "detects an undefined variable after a jump from a loop out of a block" {
    run compile_and_run "$TEST_CASES/block_jumps/out_of_loop.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in out_of_loop.main" ]]
    [[ "$output" =~ "out_of_loop.zig:15:" ]]
    [[ "$output" =~ "out_of_loop.zig:8:" ]]
}

@test "detects an undefined variable after a jump from a nested branch" {
    run compile_and_run "$TEST_CASES/block_jumps/nested_if.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in nested_if.main" ]]
    [[ "$output" =~ "nested_if.zig:15:" ]]
    [[ "$output" =~ "nested_if.zig:8:" ]]
}

@test "detects a leak after a jump past the free" {
    run compile_and_run "$TEST_CASES/block_jumps/leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak" ]]
    [[ "$output" =~ "in leak.main" ]]
    [[ "$output" =~ "leak.zig:9:" ]]
}

@test "detects a leak after continue past the free" {
    run compile_and_run "$TEST_CASES/block_jumps/leak_continue.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak" ]]
    [[ "$output" =~ "in leak_continue.main" ]]
    [[ "$output" =~ "leak_continue.zig:10:" ]]
}

@test "detects a leak of what is allocated after a jump" {
    run compile_and_run "$TEST_CASES/block_jumps/allocates_after.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak" ]]
    [[ "$output" =~ "in allocates_after.main" ]]
    [[ "$output" =~ "allocates_after.zig:15:" ]]
}

@test "detects a pointer that only the path that jumps frees" {
    run compile_and_run "$TEST_CASES/block_jumps/freed_by_jump.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in freed_by_jump.main" ]]
    [[ "$output" =~ "freed_by_jump.zig:18:" ]]
    [[ "$output" =~ "freed in freed_by_jump.main" ]]
    [[ "$output" =~ "freed_by_jump.zig:13:" ]]
    [[ "$output" =~ "allocated in freed_by_jump.main" ]]
    [[ "$output" =~ "freed_by_jump.zig:9:" ]]
}

@test "no error when both paths set a variable" {
    run compile_and_run "$TEST_CASES/block_jumps/accepts_both.zig"
    [ "$status" -eq 0 ]
}

@test "no error when both paths free" {
    run compile_and_run "$TEST_CASES/block_jumps/accepts_free_both.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a path returns" {
    run compile_and_run "$TEST_CASES/block_jumps/accepts_return.zig"
    [ "$status" -eq 0 ]
}

@test "no error for orelse continue" {
    run compile_and_run "$TEST_CASES/block_jumps/accepts_orelse.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a loop frees before continue" {
    run compile_and_run "$TEST_CASES/block_jumps/accepts_free_continue.zig"
    [ "$status" -eq 0 ]
}

@test "no error for a block with two values" {
    run compile_and_run "$TEST_CASES/block_jumps/accepts_value.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a path frees and jumps before a use" {
    run compile_and_run "$TEST_CASES/block_jumps/accepts_free_then_use.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a path can exit before it jumps" {
    run compile_and_run "$TEST_CASES/block_jumps/accepts_exit_before_jump.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a block frees and returns unless a path jumps out of it" {
    run compile_and_run "$TEST_CASES/block_jumps/accepts_free_and_return.zig"
    [ "$status" -eq 0 ]
}
