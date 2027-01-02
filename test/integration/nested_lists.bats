#!/usr/bin/env bats

load test_helper

# Every run of a loop over a list frees what another item owns

@test "accepts lists that are items of a list and freed in a loop" {
    run compile_and_run "$TEST_CASES/nested_lists/accepts.zig"
    [ "$status" -eq 0 ]
}

@test "accepts slices that are items of a list and freed in a loop" {
    run compile_and_run "$TEST_CASES/nested_lists/accepts_strings.zig"
    [ "$status" -eq 0 ]
}

@test "detects that every run of a loop frees the same item" {
    run compile_and_run "$TEST_CASES/nested_lists/same_item.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in same_item.main" ]]
    [[ "$output" =~ "same_item.zig:18:32)" ]]
    [[ "$output" =~ "previously freed in same_item.main" ]]
    [[ "$output" =~ "same_item.zig:18:32)" ]]
    [[ "$output" =~ "originally allocated in array_list.Aligned(u8,null).ensureTotalCapacityPrecise" ]]
    [[ "$output" =~ "array_list.zig:1375:55)" ]]
}

@test "detects that two loops free the items of a list" {
    run compile_and_run "$TEST_CASES/nested_lists/two_loops.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in two_loops.main" ]]
    [[ "$output" =~ "two_loops.zig:19:34)" ]]
    [[ "$output" =~ "previously freed in two_loops.main" ]]
    [[ "$output" =~ "two_loops.zig:18:34)" ]]
    [[ "$output" =~ "originally allocated in array_list.Aligned(u8,null).ensureTotalCapacityPrecise" ]]
    [[ "$output" =~ "array_list.zig:1375:55)" ]]
}

@test "detects that a run of a loop frees an item twice" {
    run compile_and_run "$TEST_CASES/nested_lists/twice_in_a_run.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in twice_in_a_run.main" ]]
    [[ "$output" =~ "twice_in_a_run.zig:20:16)" ]]
    [[ "$output" =~ "previously freed in twice_in_a_run.main" ]]
    [[ "$output" =~ "twice_in_a_run.zig:19:16)" ]]
    [[ "$output" =~ "originally allocated in array_list.Aligned(u8,null).ensureTotalCapacityPrecise" ]]
    [[ "$output" =~ "array_list.zig:1375:55)" ]]
}

@test "detects that every run of a loop frees memory that is not in the list" {
    run compile_and_run "$TEST_CASES/nested_lists/outside.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in outside.main" ]]
    [[ "$output" =~ "outside.zig:20:32)" ]]
    [[ "$output" =~ "previously freed in outside.main" ]]
    [[ "$output" =~ "outside.zig:20:32)" ]]
    [[ "$output" =~ "originally allocated in array_list.Aligned(u8,null).ensureTotalCapacityPrecise" ]]
    [[ "$output" =~ "array_list.zig:1375:55)" ]]
}

@test "detects that every run of a loop frees the list itself" {
    run compile_and_run "$TEST_CASES/nested_lists/list_freed_in_loop.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in list_freed_in_loop.main" ]]
    [[ "$output" =~ "list_freed_in_loop.zig:18:32)" ]]
    [[ "$output" =~ "previously freed in list_freed_in_loop.main" ]]
    [[ "$output" =~ "list_freed_in_loop.zig:18:32)" ]]
    [[ "$output" =~ "originally allocated in array_list.Aligned(array_list.Aligned(u8,null),null).ensureTotalCapacityPrecise" ]]
    [[ "$output" =~ "array_list.zig:1375:55)" ]]
}

@test "detects the use of an item after a loop freed it" {
    run compile_and_run "$TEST_CASES/nested_lists/used_after.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in used_after.main" ]]
    [[ "$output" =~ "used_after.zig:19:22)" ]]
    [[ "$output" =~ "freed in used_after.main" ]]
    [[ "$output" =~ "used_after.zig:18:34)" ]]
    [[ "$output" =~ "allocated in array_list.Aligned(u8,null).ensureTotalCapacityPrecise" ]]
    [[ "$output" =~ "array_list.zig:1375:55)" ]]
}
