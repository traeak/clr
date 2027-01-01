#!/usr/bin/env bats

load test_helper

@test "detects an undefined vector in a comparison" {
    run compile_and_run "$TEST_CASES/vectors/compare_undefined.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use of undefined value found in compare_undefined.main" ]]
    [[ "$output" =~ "compare_undefined.zig:8:4)" ]]
    [[ "$output" =~ "undefined value assigned to 'unset' in compare_undefined.main" ]]
    [[ "$output" =~ "compare_undefined.zig:6:4)" ]]
}

@test "no error if compared vectors are set" {
    run compile_and_run "$TEST_CASES/vectors/accepts_compare.zig"
    [ "$status" -eq 0 ]
}
