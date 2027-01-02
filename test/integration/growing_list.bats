#!/usr/bin/env bats

load test_helper

CASES=allocator/growing_list

@test "no false positive for a list that grows in a branch" {
    run compile_and_run "$TEST_CASES/$CASES/branch.zig"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "no false positive for a list that grows in a loop" {
    run compile_and_run "$TEST_CASES/$CASES/loop.zig"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "no false positive for memory that grows with remap or a new allocation" {
    run compile_and_run "$TEST_CASES/$CASES/own_remap.zig"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "no false positive for a list that grows in a loop of an exported function" {
    run compile_library_and_run "$TEST_CASES/$CASES/exported_loop.zig"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "1 exported function: 1 without errors" ]]
}

@test "no false positive for a list in an arena that grows in a loop of an exported function" {
    run compile_library_and_run "$TEST_CASES/$CASES/exported_arena.zig"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "1 exported function: 1 without errors" ]]
}

@test "detects use of an item from before a list may have grown" {
    run compile_and_run "$TEST_CASES/$CASES/old_item.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in old_item.main" ]]
    [[ "$output" =~ "old_item.zig:11:4)" ]]
    [[ "$output" =~ "ensureTotalCapacityPrecise" ]]
    [[ "$output" =~ "called from old_item.main" ]]
    [[ "$output" =~ "old_item.zig:10:" ]]
}

@test "detects a double free of the memory of a list that may have grown" {
    run compile_and_run "$TEST_CASES/$CASES/freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in freed_twice.main" ]]
    [[ "$output" =~ "freed_twice.zig:11:12)" ]]
    [[ "$output" =~ "'memory' previously freed in freed_twice.main" ]]
    [[ "$output" =~ "freed_twice.zig:10:12)" ]]
}

@test "detects a double free of memory that grows with remap or a new allocation" {
    run compile_and_run "$TEST_CASES/$CASES/own_remap_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in own_remap_twice.main" ]]
    [[ "$output" =~ "own_remap_twice.zig:24:" ]]
    [[ "$output" =~ "previously freed in own_remap_twice.main" ]]
    [[ "$output" =~ "own_remap_twice.zig:23:" ]]
}
