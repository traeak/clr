#!/usr/bin/env bats

load test_helper

# More globals than Zig allows for a loop at compile time by default

@test "a program with more than 1000 globals can be checked" {
    run compile_and_run "$TEST_CASES/many_globals/accepts.zig"
    [ "$status" -eq 0 ]
}

@test "detects an undefined field in a program with more than 1000 globals" {
    run compile_and_run "$TEST_CASES/many_globals/undefined_field.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use of undefined value found in undefined_field.get" ]]
    [[ "$output" =~ "undefined_field.zig:14:" ]]
    [[ "$output" =~ "undefined value assigned" ]]
    [[ "$output" =~ "undefined_field.zig:7:" ]]
}
