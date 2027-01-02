#!/usr/bin/env bats

load test_helper

# One value that is seen as several, e.g. a struct as a `[*]const i32`, and pointers to one of several values

@test "no error for a constant struct seen as an array" {
    run compile_and_run "$TEST_CASES/undefined/views/constant_struct.zig"
    [ "$status" -eq 0 ]
}

@test "no error for a struct that is written as an array" {
    run compile_and_run "$TEST_CASES/undefined/views/written.zig"
    [ "$status" -eq 0 ]
}

@test "no error for a struct seen as an array by a pointer in a struct" {
    run compile_and_run "$TEST_CASES/undefined/views/in_struct.zig"
    [ "$status" -eq 0 ]
}

@test "no error for one of two structs seen as an array" {
    run compile_and_run "$TEST_CASES/undefined/views/one_of_two.zig"
    [ "$status" -eq 0 ]
}

@test "no error for a struct from the caller seen as an array" {
    run compile_library_and_run "$TEST_CASES/undefined/views/from_caller.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "1 exported function: 1 without errors" ]]
}

@test "detects use of a freed struct that is seen as an array" {
    run compile_and_run "$TEST_CASES/undefined/views/freed.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in freed.main" ]]
    [[ "$output" =~ "freed.zig:11:20)" ]]
    [[ "$output" =~ "'state' freed in freed.main" ]]
    [[ "$output" =~ "freed.zig:10:35)" ]]
    [[ "$output" =~ "'state' allocated in freed.main" ]]
    [[ "$output" =~ "freed.zig:7:48)" ]]
}

@test "no error for an array of structs with slices of one of two values" {
    run compile_library_and_run "$TEST_CASES/undefined/views/slices_in_array.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "1 exported function: 1 without errors" ]]
}

@test "detects use after free of one of two values through a field" {
    run compile_and_run "$TEST_CASES/undefined/views/field_freed.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in field_freed.main" ]]
    [[ "$output" =~ "field_freed.zig:13:15)" ]]
    [[ "$output" =~ "'heap' freed in field_freed.main" ]]
    [[ "$output" =~ "field_freed.zig:12:35)" ]]
}

@test "no error for a buffer that every branch copies a constant to" {
    run compile_library_and_run "$TEST_CASES/undefined/constant_copies/both_branches.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "1 exported function: 1 without errors" ]]
}

@test "no error for a program where every branch copies a constant to a buffer" {
    run compile_and_run "$TEST_CASES/undefined/constant_copies/both_branches_main.zig"
    [ "$status" -eq 0 ]
}

@test "detects a buffer that only one branch copies a constant to" {
    run compile_library_and_run "$TEST_CASES/undefined/constant_copies/one_branch.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use of value that may be undefined in one_branch.copy" ]]
    [[ "$output" =~ "one_branch.zig:5:17)" ]]
    [[ "$output" =~ "variable 'buffer' was set to undefined in one_branch.copy" ]]
    [[ "$output" =~ "one_branch.zig:2:4)" ]]
}

@test "detects a constant that is copied to freed memory" {
    run compile_library_and_run "$TEST_CASES/undefined/constant_copies/into_freed.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in into_freed.copy" ]]
    [[ "$output" =~ "into_freed.zig:6:18)" ]]
    [[ "$output" =~ "'buffer' freed in into_freed.copy" ]]
    [[ "$output" =~ "into_freed.zig:5:32)" ]]
}

@test "detects a struct that is freed as a slice of numbers" {
    run compile_and_run "$TEST_CASES/undefined/views/freed_as_slice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "allocation method mismatch in freed_as_slice.main" ]]
    [[ "$output" =~ "freed_as_slice.zig:8:18)" ]]
    [[ "$output" =~ "allocated with freed_as_slice.main" ]]
    [[ "$output" =~ "freed_as_slice.zig:5:30)" ]]
}

@test "detects use of what comes after a single struct" {
    run compile_and_run "$TEST_CASES/undefined/views/after_struct.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "pointer arithmetic on non-region pointer in after_struct.main" ]]
    [[ "$output" =~ "after_struct.zig:6:" ]]
}

@test "detects use of what comes after a single number" {
    run compile_and_run "$TEST_CASES/undefined/views/after_number.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "pointer arithmetic on non-region pointer in after_number.main" ]]
    [[ "$output" =~ "after_number.zig:5:" ]]
}
