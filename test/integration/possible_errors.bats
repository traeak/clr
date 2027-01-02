#!/usr/bin/env bats

load test_helper

# Only how much of a number array a loop has set is unclear. That is an error too, but it is reported as a
# possible one, and the check goes on.

CASES="undefined/possible_errors"

@test "only a possible error for the filled end of a buffer" {
    run compile_and_run "$TEST_CASES/$CASES/program.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "possible error: use of value that may be undefined in program.main" ]]
    [[ "$output" =~ "program.zig:16:14)" ]]
    [[ "$output" =~ "conditional branch has conflicting status at program.digits" ]]
    [[ "$output" =~ "program.zig:4:11)" ]]
    [[ "$output" =~ "variable 'buffer' was set to undefined in program.main" ]]
    [[ "$output" =~ "program.zig:14:4)" ]]
}

@test "only a possible error for a buffer that some cases of a switch fill" {
    run compile_and_run "$TEST_CASES/$CASES/switch_in_loop.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "possible error: use of value that may be undefined in switch_in_loop.main" ]]
    [[ "$output" =~ "switch_in_loop.zig:15:17)" ]]
    [[ "$output" =~ "variable 'buffer' was set to undefined in switch_in_loop.main" ]]
    [[ "$output" =~ "switch_in_loop.zig:8:4)" ]]
}

@test "an exported function with a possible error is counted on its own" {
    run compile_library_and_run "$TEST_CASES/$CASES/end_filled.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "possible error: use of value that may be undefined in end_filled.sum" ]]
    [[ "$output" =~ "end_filled.zig:14:42)" ]]
    [[ "$output" =~ "variable 'buffer' was set to undefined in end_filled.sum" ]]
    [[ "$output" =~ "end_filled.zig:12:4)" ]]
    [[ "$output" =~ "1 exported function: 0 without errors, 1 with only possible errors" ]]
}

@test "only a possible error for a buffer that is filled up to a counter" {
    run compile_library_and_run "$TEST_CASES/$CASES/counter.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "possible error: use of value that may be undefined in counter.count" ]]
    [[ "$output" =~ "counter.zig:10:29)" ]]
    [[ "$output" =~ "variable 'found' was set to undefined in counter.count" ]]
    [[ "$output" =~ "counter.zig:2:4)" ]]
    [[ "$output" =~ "1 exported function: 0 without errors, 1 with only possible errors" ]]
}

@test "detects an undefined variable after a possible error" {
    run compile_library_and_run "$TEST_CASES/$CASES/goes_on.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "possible error: use of value that may be undefined in goes_on.first" ]]
    [[ "$output" =~ "goes_on.zig:14:21)" ]]
    [[ "$output" =~ "use of undefined value found in goes_on.first" ]]
    [[ "$output" =~ "goes_on.zig:17:4)" ]]
    [[ "$output" =~ "undefined value assigned to 'other' in goes_on.first" ]]
    [[ "$output" =~ "goes_on.zig:15:4)" ]]
    [[ "$output" =~ "1 exported function: 0 without errors, 1 with an error" ]]
}

@test "detects a leak after a possible error" {
    run compile_and_run "$TEST_CASES/$CASES/leak_after.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "possible error: use of value that may be undefined in leak_after.main" ]]
    [[ "$output" =~ "leak_after.zig:13:16)" ]]
    [[ "$output" =~ "memory leak in leak_after.main" ]]
    [[ "$output" =~ "leak_after.zig:14:4)" ]]
    [[ "$output" =~ "allocated in leak_after.main" ]]
    [[ "$output" =~ "leak_after.zig:12:44)" ]]
}

@test "detects a buffer that no loop fills" {
    run compile_library_and_run "$TEST_CASES/$CASES/never_filled.zig"
    [ "$status" -ne 0 ]
    [[ ! "$output" =~ "possible error" ]]
    [[ "$output" =~ "use of undefined value found in never_filled.load" ]]
    [[ "$output" =~ "never_filled.zig:6:17)" ]]
    [[ "$output" =~ "undefined value assigned to 'buffer' in never_filled.load" ]]
    [[ "$output" =~ "never_filled.zig:2:4)" ]]
}

# The name of a case, the line:column of the use, of the branch and of the undefined value, and the function with the branch
expect_error() {
    run compile_and_run "$TEST_CASES/$CASES/$1.zig"
    [ "$status" -ne 0 ]
    [[ ! "$output" =~ "possible error" ]]
    [[ "$output" =~ "use of value that may be undefined in $1.main" ]]
    [[ "$output" =~ "$1.zig:$2)" ]]
    [[ "$output" =~ "conditional branch has conflicting status at $1.$5" ]]
    [[ "$output" =~ "$1.zig:$3)" ]]
    [[ "$output" =~ "variable 'buffer' was set to undefined in $1.main" ]]
    [[ "$output" =~ "$1.zig:$4)" ]]
}

@test "detects a buffer that only one branch sets in a run of a loop" {
    expect_error made_in_loop 13:23 12:21 11:8 main
}

@test "detects a buffer that a function returns without filling" {
    expect_error only_if 16:17 10:11 14:4 fill
}

@test "detects a buffer that only one branch sets before a loop" {
    expect_error if_then_loop 12:17 9:17 8:4 main
}

@test "detects a buffer that a loop makes undefined again" {
    expect_error undefined_in_loop 14:17 12:21 12:25 main
}

@test "detects a buffer that an inner loop makes undefined again" {
    expect_error nested_reset 16:18 14:25 14:29 main
}

@test "only a possible error for a value of such a buffer that is used again after a branch" {
    run compile_library_and_run "$TEST_CASES/$CASES/value_kept.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "possible error: use of value that may be undefined in value_kept.count" ]]
    [[ "$output" =~ "value_kept.zig:12:" ]]
    [[ "$output" =~ "variable 'found' was set to undefined in value_kept.count" ]]
    [[ "$output" =~ "value_kept.zig:2:4)" ]]
    [[ "$output" =~ "1 exported function: 0 without errors, 1 with only possible errors" ]]
}

@test "detects a variable that only one branch sets to a value of such a buffer" {
    run compile_library_and_run "$TEST_CASES/$CASES/value_replaced.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "value_replaced.zig:7:4)" ]]
    [[ "$output" =~ "variable 'value' was set to undefined in value_replaced.first" ]]
    [[ "$output" =~ "value_replaced.zig:5:4)" ]]
    [[ "$output" =~ "1 exported function: 0 without errors, 1 with an error" ]]
}
