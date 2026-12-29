#!/usr/bin/env bats

load test_helper

# =============================================================================
# Aggregates with more than five elements
# =============================================================================

@test "no error when every element of a six-element tuple is freed" {
    run compile_and_run "$TEST_CASES/array_elements/tuple_of_six.zig"
    [ "$status" -eq 0 ]
}

@test "detects leak of the sixth field of a struct literal" {
    run compile_and_run "$TEST_CASES/array_elements/struct_of_six_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in struct_of_six_leak.main" ]]
    [[ "$output" =~ "allocated in struct_of_six_leak.create" ]]
    [[ "$output" =~ "struct_of_six_leak.zig:5:" ]]
    [[ "$output" =~ "called from struct_of_six_leak.main" ]]
    [[ "$output" =~ "struct_of_six_leak.zig:19:" ]]
}

@test "detects double free of the sixth element of a tuple" {
    run compile_and_run "$TEST_CASES/array_elements/tuple_of_six_double_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in tuple_of_six_double_free.main" ]]
    [[ "$output" =~ "tuple_of_six_double_free.zig:13:" ]]
    [[ "$output" =~ "previously freed in tuple_of_six_double_free.main" ]]
    [[ "$output" =~ "tuple_of_six_double_free.zig:12:" ]]
}

# =============================================================================
# Constant indices
# =============================================================================

@test "no error when each element of an array literal is freed by index" {
    run compile_and_run "$TEST_CASES/array_elements/literal_free_each.zig"
    [ "$status" -eq 0 ]
}

@test "no error when each stored element is freed by index" {
    run compile_and_run "$TEST_CASES/array_elements/store_free_each.zig"
    [ "$status" -eq 0 ]
}

@test "no error when elements are freed partly through a copy of the array" {
    run compile_and_run "$TEST_CASES/array_elements/copy_keeps_elements.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a function frees each element of a slice" {
    run compile_and_run "$TEST_CASES/array_elements/slice_argument.zig"
    [ "$status" -eq 0 ]
}

@test "no error when each element of a nested array is freed" {
    run compile_and_run "$TEST_CASES/array_elements/nested.zig"
    [ "$status" -eq 0 ]
}

@test "no error when the pointer in each struct element is freed" {
    run compile_and_run "$TEST_CASES/array_elements/struct_elements.zig"
    [ "$status" -eq 0 ]
}

@test "detects leak of an array element that is not freed" {
    run compile_and_run "$TEST_CASES/array_elements/literal_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in literal_leak.main" ]]
    [[ "$output" =~ "literal_leak.zig:13:4)" ]]
    [[ "$output" =~ "allocated in literal_leak.create" ]]
    [[ "$output" =~ "literal_leak.zig:5:36)" ]]
    [[ "$output" =~ "called from literal_leak.main" ]]
    [[ "$output" =~ "literal_leak.zig:11:43)" ]]
}

@test "detects leak of the first element when only the second is freed" {
    run compile_and_run "$TEST_CASES/array_elements/store_leak_first.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in store_leak_first.main" ]]
    [[ "$output" =~ "store_leak_first.zig:15:4)" ]]
    [[ "$output" =~ "allocated in store_leak_first.create" ]]
    [[ "$output" =~ "store_leak_first.zig:5:36)" ]]
    [[ "$output" =~ "called from store_leak_first.main" ]]
    [[ "$output" =~ "store_leak_first.zig:12:21)" ]]
}

@test "detects double free of the same element" {
    run compile_and_run "$TEST_CASES/array_elements/double_free_same_index.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in double_free_same_index.main" ]]
    [[ "$output" =~ "double_free_same_index.zig:13:21)" ]]
    [[ "$output" =~ "previously freed in double_free_same_index.main" ]]
    [[ "$output" =~ "double_free_same_index.zig:12:21)" ]]
    [[ "$output" =~ "originally allocated in double_free_same_index.create" ]]
    [[ "$output" =~ "double_free_same_index.zig:5:36)" ]]
    [[ "$output" =~ "called from double_free_same_index.main" ]]
    [[ "$output" =~ "double_free_same_index.zig:11:32)" ]]
}

@test "detects use of an element after it was freed" {
    run compile_and_run "$TEST_CASES/array_elements/use_after_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in use_after_free.main" ]]
    [[ "$output" =~ "use_after_free.zig:13:23)" ]]
    [[ "$output" =~ "freed in use_after_free.main" ]]
    [[ "$output" =~ "use_after_free.zig:12:21)" ]]
    [[ "$output" =~ "allocated in use_after_free.create" ]]
    [[ "$output" =~ "use_after_free.zig:5:36)" ]]
    [[ "$output" =~ "called from use_after_free.main" ]]
    [[ "$output" =~ "use_after_free.zig:11:32)" ]]
}

@test "detects leak of an element that is overwritten" {
    run compile_and_run "$TEST_CASES/array_elements/overwrite_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in overwrite_leak.main" ]]
    [[ "$output" =~ "overwrite_leak.zig:13:21)" ]]
    [[ "$output" =~ "allocated in overwrite_leak.create" ]]
    [[ "$output" =~ "overwrite_leak.zig:5:36)" ]]
    [[ "$output" =~ "called from overwrite_leak.main" ]]
    [[ "$output" =~ "overwrite_leak.zig:12:21)" ]]
}

@test "detects double free of one element in every loop run" {
    run compile_and_run "$TEST_CASES/array_elements/double_free_in_loop.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in double_free_in_loop.main" ]]
    [[ "$output" =~ "double_free_in_loop.zig:13:46)" ]]
    [[ "$output" =~ "previously freed in double_free_in_loop.main" ]]
    [[ "$output" =~ "double_free_in_loop.zig:13:46)" ]]
    [[ "$output" =~ "originally allocated in double_free_in_loop.create" ]]
    [[ "$output" =~ "double_free_in_loop.zig:5:36)" ]]
    [[ "$output" =~ "called from double_free_in_loop.main" ]]
    [[ "$output" =~ "double_free_in_loop.zig:11:32)" ]]
}

@test "detects use of an element that was not assigned" {
    run compile_and_run "$TEST_CASES/array_elements/undefined_element.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use of undefined value found in undefined_element.main" ]]
    [[ "$output" =~ "undefined_element.zig:14:16)" ]]
    [[ "$output" =~ "undefined value assigned to 'items' in undefined_element.main" ]]
    [[ "$output" =~ "undefined_element.zig:11:4)" ]]
}

@test "detects unwrap of the null element" {
    run compile_and_run "$TEST_CASES/array_elements/null_element.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "optional unwrap of known null in null_element.main" ]]
    [[ "$output" =~ "null_element.zig:15:30)" ]]
    [[ "$output" =~ "optional set to null in null_element.main" ]]
    [[ "$output" =~ "null_element.zig:13:9)" ]]
}

# =============================================================================
# Indices and slices that CLR can't match to one element
# =============================================================================

@test "no error when elements are freed after a read through a runtime index" {
    run compile_and_run "$TEST_CASES/array_elements/runtime_index_read.zig"
    [ "$status" -eq 0 ]
}

@test "no error when one branch stores through a runtime index" {
    run compile_and_run "$TEST_CASES/array_elements/branch_runtime_store.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a file is read into a list of two buffers" {
    run compile_and_run "$TEST_CASES/array_elements/read_into_buffer_list.zig"
    [ "$status" -eq 0 ]
}

@test "detects double free through the same runtime index" {
    run compile_and_run "$TEST_CASES/array_elements/runtime_index_double_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in runtime_index_double_free.main" ]]
    [[ "$output" =~ "runtime_index_double_free.zig:15:21)" ]]
    [[ "$output" =~ "previously freed in runtime_index_double_free.main" ]]
    [[ "$output" =~ "runtime_index_double_free.zig:14:21)" ]]
    [[ "$output" =~ "originally allocated in runtime_index_double_free.create" ]]
    [[ "$output" =~ "runtime_index_double_free.zig:5:36)" ]]
    [[ "$output" =~ "called from runtime_index_double_free.main" ]]
    [[ "$output" =~ "runtime_index_double_free.zig:11:32)" ]]
}

@test "detects double free through a slice that starts at the second element" {
    run compile_and_run "$TEST_CASES/array_elements/offset_slice_double_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in offset_slice_double_free.main" ]]
    [[ "$output" =~ "offset_slice_double_free.zig:14:21)" ]]
    [[ "$output" =~ "previously freed in offset_slice_double_free.main" ]]
    [[ "$output" =~ "offset_slice_double_free.zig:13:21)" ]]
    [[ "$output" =~ "originally allocated in offset_slice_double_free.create" ]]
    [[ "$output" =~ "offset_slice_double_free.zig:5:36)" ]]
    [[ "$output" =~ "called from offset_slice_double_free.main" ]]
    [[ "$output" =~ "offset_slice_double_free.zig:11:32)" ]]
}

@test "detects leak of an element that only one branch frees" {
    run compile_and_run "$TEST_CASES/array_elements/branch_free_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in branch_free_leak.main" ]]
    [[ "$output" =~ "branch_free_leak.zig:20:4)" ]]
    [[ "$output" =~ "allocated in branch_free_leak.create" ]]
    [[ "$output" =~ "branch_free_leak.zig:5:36)" ]]
    [[ "$output" =~ "called from branch_free_leak.main" ]]
    [[ "$output" =~ "branch_free_leak.zig:17:43)" ]]
}

@test "no error when a short array is stored in a longer one" {
    run compile_and_run "$TEST_CASES/array_elements/store_row_in_large_array.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a row is read through a runtime index" {
    run compile_and_run "$TEST_CASES/array_elements/row_from_slice.zig"
    [ "$status" -eq 0 ]
}

@test "detects use after free in a row that is read through a runtime index" {
    run compile_and_run "$TEST_CASES/array_elements/row_from_slice_use_after_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in row_from_slice_use_after_free.readRow" ]]
    [[ "$output" =~ "row_from_slice_use_after_free.zig:13:14)" ]]
    [[ "$output" =~ "called from row_from_slice_use_after_free.main" ]]
    [[ "$output" =~ "row_from_slice_use_after_free.zig:20:18)" ]]
    [[ "$output" =~ "'pointer' freed in row_from_slice_use_after_free.main" ]]
    [[ "$output" =~ "row_from_slice_use_after_free.zig:19:21)" ]]
    [[ "$output" =~ "allocated in row_from_slice_use_after_free.create" ]]
    [[ "$output" =~ "row_from_slice_use_after_free.zig:5:36)" ]]
    [[ "$output" =~ "called from row_from_slice_use_after_free.main" ]]
    [[ "$output" =~ "row_from_slice_use_after_free.zig:17:26)" ]]
}

@test "detects use after free through a slice of one of two arrays" {
    run compile_and_run "$TEST_CASES/array_elements/slice_of_either_array.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in slice_of_either_array.main" ]]
    [[ "$output" =~ "slice_of_either_array.zig:25:4)" ]]
    [[ "$output" =~ "freed in slice_of_either_array.main" ]]
    [[ "$output" =~ "slice_of_either_array.zig:22:21)" ]]
    [[ "$output" =~ "allocated in slice_of_either_array.create" ]]
    [[ "$output" =~ "slice_of_either_array.zig:5:36)" ]]
    [[ "$output" =~ "called from slice_of_either_array.main" ]]
    [[ "$output" =~ "slice_of_either_array.zig:17:43)" ]]
}
