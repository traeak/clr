#!/usr/bin/env bats

load test_helper

# Lists and slices whose memory was freed and whose length was then set to 0

CASES=allocator/emptied_list

@test "no false positive for a list that is cleared before deinit" {
    run compile_and_run "$TEST_CASES/$CASES/cleared.zig"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "no false positive for a list that is used again after it was cleared" {
    run compile_and_run "$TEST_CASES/$CASES/cleared_reused.zig"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "no false positive for a list that only a branch clears" {
    run compile_and_run "$TEST_CASES/$CASES/cleared_branch.zig"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "no false positive for toOwnedSlice with defer deinit" {
    run compile_and_run "$TEST_CASES/$CASES/owned.zig"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "no false positive for toOwnedSlice of a list that grew" {
    run compile_and_run "$TEST_CASES/$CASES/owned_two.zig"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "no false positive for toOwnedSlice with errdefer deinit" {
    run compile_and_run "$TEST_CASES/$CASES/owned_returned.zig"
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "detects a double free of an owned slice" {
    run compile_and_run "$TEST_CASES/$CASES/slice_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in slice_twice.main" ]]
    [[ "$output" =~ "slice_twice.zig:9:12)" ]]
    [[ "$output" =~ "previously freed in slice_twice.main" ]]
    [[ "$output" =~ "slice_twice.zig:8:12)" ]]
}

@test "detects a leak of an owned slice" {
    run compile_and_run "$TEST_CASES/$CASES/slice_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in slice_leak.main" ]]
    [[ "$output" =~ "slice_leak.zig:" ]]
    [[ "$output" =~ "toOwnedSlice" ]]
}

@test "detects use of an item from before toOwnedSlice" {
    run compile_and_run "$TEST_CASES/$CASES/old_item.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in old_item.main" ]]
    [[ "$output" =~ "old_item.zig:10:" ]]
    [[ "$output" =~ "toOwnedSlice" ]]
}

@test "detects a double free if the list wasn't emptied after the first one" {
    run compile_and_run "$TEST_CASES/$CASES/freed_by_hand.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in array_list.Aligned" ]]
    [[ "$output" =~ "called from freed_by_hand.main" ]]
    [[ "$output" =~ "freed_by_hand.zig:5:" ]]
    [[ "$output" =~ "previously freed in freed_by_hand.main" ]]
    [[ "$output" =~ "freed_by_hand.zig:7:" ]]
}

@test "detects a double free of a slice that was only made shorter" {
    run compile_and_run "$TEST_CASES/$CASES/only_shorter.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in only_shorter.main" ]]
    [[ "$output" =~ "only_shorter.zig:7:12)" ]]
    [[ "$output" =~ "previously freed in only_shorter.main" ]]
    [[ "$output" =~ "only_shorter.zig:5:12)" ]]
}

@test "detects a leak of memory whose slice was emptied without freeing it" {
    run compile_and_run "$TEST_CASES/$CASES/emptied_first.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in emptied_first.main" ]]
    [[ "$output" =~ "emptied_first.zig:6:4)" ]]
    [[ "$output" =~ "allocated in emptied_first.main" ]]
    [[ "$output" =~ "emptied_first.zig:4:" ]]
}
