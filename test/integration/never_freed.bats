#!/usr/bin/env bats

load test_helper

# Memory that only a variable holds when the function ends, like that of a list

CASES=allocator/never_freed

@test "detects a list that is never freed" {
    run compile_and_run "$TEST_CASES/$CASES/leak_one.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in leak_one.main" ]]
    [[ "$output" =~ "leak_one.zig:8:4)" ]]
    [[ "$output" =~ "allocated in array_list.Aligned" ]]
    [[ "$output" =~ "called from leak_one.main" ]]
    [[ "$output" =~ "leak_one.zig:7:" ]]
}

@test "detects a list that grows in a loop and is never freed" {
    run compile_and_run "$TEST_CASES/$CASES/leak_loop.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in leak_loop.main" ]]
    [[ "$output" =~ "leak_loop.zig:8:4)" ]]
    [[ "$output" =~ "allocated in array_list.Aligned" ]]
    [[ "$output" =~ "called from leak_loop.main" ]]
    [[ "$output" =~ "leak_loop.zig:7:" ]]
}

@test "detects a list of a called function that is never freed" {
    run compile_and_run "$TEST_CASES/$CASES/leak_called.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in leak_called.count" ]]
    [[ "$output" =~ "leak_called.zig:6:4)" ]]
    [[ "$output" =~ "allocated in array_list.Aligned" ]]
    [[ "$output" =~ "called from leak_called.count" ]]
    [[ "$output" =~ "leak_called.zig:5:" ]]
}

@test "detects a list that is made with a capacity and never freed" {
    run compile_and_run "$TEST_CASES/$CASES/leak_capacity.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in leak_capacity.main" ]]
    [[ "$output" =~ "leak_capacity.zig:8:4)" ]]
    [[ "$output" =~ "allocated in array_list.Aligned" ]]
    [[ "$output" =~ "called from leak_capacity.main" ]]
    [[ "$output" =~ "leak_capacity.zig:6:" ]]
}

@test "detects that only one of two lists is freed" {
    run compile_and_run "$TEST_CASES/$CASES/leak_second.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in leak_second.main" ]]
    [[ "$output" =~ "leak_second.zig:11:4)" ]]
    [[ "$output" =~ "allocated in array_list.Aligned" ]]
    [[ "$output" =~ "called from leak_second.main" ]]
    [[ "$output" =~ "leak_second.zig:10:" ]]
}

@test "detects a list of an exported function that is never freed" {
    run compile_library_and_run "$TEST_CASES/$CASES/leak_exported.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in leak_exported.load" ]]
    [[ "$output" =~ "leak_exported.zig:6:4)" ]]
    [[ "$output" =~ "allocated in array_list.Aligned" ]]
    [[ "$output" =~ "called from leak_exported.load" ]]
    [[ "$output" =~ "leak_exported.zig:5:" ]]
}

@test "detects memory that a branch puts in a field and is never freed" {
    run compile_and_run "$TEST_CASES/$CASES/leak_field.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in leak_field.main" ]]
    [[ "$output" =~ "leak_field.zig:9:4)" ]]
    [[ "$output" =~ "'s.p' allocated in leak_field.main" ]]
    [[ "$output" =~ "leak_field.zig:8:" ]]
}

@test "detects a list in an arena that is never freed" {
    run compile_and_run "$TEST_CASES/$CASES/leak_arena.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "arena leak in leak_arena.main" ]]
    [[ "$output" =~ "leak_arena.zig:9:4)" ]]
    [[ "$output" =~ "allocated in array_list.Aligned" ]]
    [[ "$output" =~ "called from leak_arena.main" ]]
    [[ "$output" =~ "leak_arena.zig:8:" ]]
}

@test "no false positive for a list that is freed, unless growing it failed" {
    run compile_and_run "$TEST_CASES/$CASES/ok_deinit.zig"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "no false positive for memory that is only freed if there is some" {
    run compile_and_run "$TEST_CASES/$CASES/ok_empty_or.zig"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "no false positive for a list in a struct that is returned" {
    run compile_and_run "$TEST_CASES/$CASES/ok_struct.zig"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "no false positive for memory that is taken out of a struct" {
    run compile_and_run "$TEST_CASES/$CASES/ok_taken.zig"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "no false positive for a list that is moved to the caller" {
    run compile_and_run "$TEST_CASES/$CASES/ok_moved.zig"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "no false positive for a list in an arena of the caller" {
    run compile_and_run "$TEST_CASES/$CASES/ok_arena_callee.zig"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "no false positive for a list in an arena of a struct of the caller" {
    run compile_and_run "$TEST_CASES/$CASES/ok_arena_self.zig"
    echo "$output"
    [ "$status" -eq 0 ]
}
