#!/usr/bin/env bats

load test_helper

# Functions that return a struct in an optional, like the next() of an iterator

@test "no error if an iterator returns structs" {
    run compile_and_run "$TEST_CASES/null_safety/returned_struct/accepts_iterator.zig"
    [ "$status" -eq 0 ]
}

@test "detects an undefined field of a struct returned in an optional" {
    run compile_and_run "$TEST_CASES/null_safety/returned_struct/undefined_field.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use of undefined value found in undefined_field.main" ]]
    [[ "$output" =~ "undefined_field.zig:10:" ]]
    [[ "$output" =~ "undefined_field.zig:5:" ]]
}

@test "detects freeing memory twice that a struct in an optional holds" {
    run compile_and_run "$TEST_CASES/null_safety/returned_struct/freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in freed_twice.main" ]]
    [[ "$output" =~ "freed_twice.zig:13:" ]]
    [[ "$output" =~ "previously freed in freed_twice.main" ]]
    [[ "$output" =~ "freed_twice.zig:12:" ]]
}
