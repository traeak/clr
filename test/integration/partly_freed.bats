#!/usr/bin/env bats

load test_helper

# Memory that only some paths free. A pointer that gets another value on those paths can still be used.

@test "detects a use after a branch that frees" {
    run compile_and_run "$TEST_CASES/partly_freed/use.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in use.main" ]]
    [[ "$output" =~ "use.zig:12:" ]]
    [[ "$output" =~ "use.zig:9:" ]]
    [[ "$output" =~ "use.zig:11:" ]]
}

@test "detects a free after a branch that frees" {
    run compile_and_run "$TEST_CASES/partly_freed/double.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in double.main" ]]
    [[ "$output" =~ "double.zig:12:" ]]
    [[ "$output" =~ "double.zig:9:" ]]
    [[ "$output" =~ "double.zig:11:" ]]
}

@test "detects a use and a free after a branch that frees" {
    run compile_and_run "$TEST_CASES/partly_freed/use_then_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in use_then_free.main" ]]
    [[ "$output" =~ "use_then_free.zig:13:" ]]
    [[ "$output" =~ "use_then_free.zig:9:" ]]
    [[ "$output" =~ "use_then_free.zig:11:" ]]
}

@test "detects a free after a function that frees in a branch" {
    run compile_and_run "$TEST_CASES/partly_freed/in_callee.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in in_callee.main" ]]
    [[ "$output" =~ "in_callee.zig:16:" ]]
    [[ "$output" =~ "in_callee.zig:12:" ]]
    [[ "$output" =~ "in_callee.zig:8:" ]]
}

@test "detects a free of a struct after a branch that frees it" {
    run compile_and_run "$TEST_CASES/partly_freed/field.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in field.main" ]]
    [[ "$output" =~ "field.zig:14:" ]]
    [[ "$output" =~ "field.zig:10:" ]]
    [[ "$output" =~ "field.zig:12:" ]]
}

@test "detects a write to an element after a branch that frees the slice" {
    run compile_and_run "$TEST_CASES/partly_freed/slice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in slice.main" ]]
    [[ "$output" =~ "slice.zig:12:" ]]
    [[ "$output" =~ "slice.zig:9:" ]]
    [[ "$output" =~ "slice.zig:11:" ]]
}

@test "detects a read of a field after a branch that frees the struct" {
    run compile_and_run "$TEST_CASES/partly_freed/field_read.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in field_read.main" ]]
    [[ "$output" =~ "field_read.zig:13:" ]]
    [[ "$output" =~ "field_read.zig:10:" ]]
    [[ "$output" =~ "field_read.zig:12:" ]]
}

@test "detects a read of an element after a branch that frees the slice" {
    run compile_and_run "$TEST_CASES/partly_freed/slice_read.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in slice_read.main" ]]
    [[ "$output" =~ "slice_read.zig:12:" ]]
    [[ "$output" =~ "slice_read.zig:9:" ]]
    [[ "$output" =~ "slice_read.zig:11:" ]]
}

@test "detects a leak if only one branch frees" {
    run compile_and_run "$TEST_CASES/partly_freed/leak_only.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in leak_only.main" ]]
    [[ "$output" =~ "leak_only.zig:12:" ]]
    [[ "$output" =~ "leak_only.zig:9:" ]]
}

@test "no error if the branch that frees also replaces the pointer" {
    run compile_and_run "$TEST_CASES/partly_freed/accepts_replace.zig"
    [ "$status" -eq 0 ]
}

@test "no error for a loop that sometimes replaces an allocation" {
    run compile_and_run "$TEST_CASES/partly_freed/accepts_loop.zig"
    [ "$status" -eq 0 ]
}

@test "no error if the branch that frees returns" {
    run compile_and_run "$TEST_CASES/partly_freed/accepts_return.zig"
    [ "$status" -eq 0 ]
}

@test "no error if the branch that frees sets the pointer to null" {
    run compile_and_run "$TEST_CASES/partly_freed/accepts_null.zig"
    [ "$status" -eq 0 ]
}

@test "no error if a loop ends after it frees" {
    run compile_and_run "$TEST_CASES/partly_freed/accepts_break.zig"
    [ "$status" -eq 0 ]
}

@test "no error if a loop frees some elements and sets them to null" {
    run compile_and_run "$TEST_CASES/partly_freed/accepts_elements.zig"
    [ "$status" -eq 0 ]
}

@test "no error for a loop that frees every element of a slice" {
    run compile_and_run "$TEST_CASES/partly_freed/accepts_slice_elements.zig"
    [ "$status" -eq 0 ]
}
