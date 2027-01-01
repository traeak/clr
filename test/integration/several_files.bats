#!/usr/bin/env bats

load test_helper

# Programs that import another file with variables

@test "no error if a program uses a variable of another file" {
    run compile_and_run "$TEST_CASES/several_files/accepts_global.zig"
    [ "$status" -eq 0 ]
}

@test "detects unwrapping a variable of another file that is null" {
    run compile_and_run "$TEST_CASES/several_files/null_global.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "null_global.main" ]]
    [[ "$output" =~ "null_global.zig:5:" ]]
    [[ "$output" =~ "counter.zig:4:" ]]
}

@test "detects reading an undefined variable of another file" {
    run compile_and_run "$TEST_CASES/several_files/undefined_global.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use of undefined value found in undefined_global.main" ]]
    [[ "$output" =~ "undefined_global.zig:4:" ]]
    [[ "$output" =~ "counter.zig:5:" ]]
}
