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

# =============================================================================
# Loops over tracked arrays
# =============================================================================

@test "no error when a for loop frees every element of an array literal" {
    run compile_and_run "$TEST_CASES/array_elements/loops/free_literal.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a for loop frees every stored element" {
    run compile_and_run "$TEST_CASES/array_elements/loops/free_stored.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a for loop frees every element through a pointer to it" {
    run compile_and_run "$TEST_CASES/array_elements/loops/free_by_pointer.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a while loop frees every element" {
    run compile_and_run "$TEST_CASES/array_elements/loops/free_in_while.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a for loop frees the elements of two arrays" {
    run compile_and_run "$TEST_CASES/array_elements/loops/free_two_arrays.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a for loop frees a field of every element" {
    run compile_and_run "$TEST_CASES/array_elements/loops/free_struct_elements.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a for loop frees the elements that are not null" {
    run compile_and_run "$TEST_CASES/array_elements/loops/free_optionals.zig"
    [ "$status" -eq 0 ]
}

@test "no error when nested loops free the elements of nested arrays" {
    run compile_and_run "$TEST_CASES/array_elements/loops/free_nested.zig"
    [ "$status" -eq 0 ]
}

@test "no error when one loop fills an array and another one frees it" {
    run compile_and_run "$TEST_CASES/array_elements/loops/fill_and_free.zig"
    [ "$status" -eq 0 ]
}

@test "no error when an element is read after a loop filled the array" {
    run compile_and_run "$TEST_CASES/array_elements/loops/fill_and_read.zig"
    [ "$status" -eq 0 ]
}

@test "no error when every path through a run frees the element" {
    run compile_and_run "$TEST_CASES/array_elements/loops/continue_and_read.zig"
    [ "$status" -eq 0 ]
}

@test "no error when the elements are freed one by one after a loop" {
    run compile_and_run "$TEST_CASES/array_elements/loops/free_after_loop.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a loop fills an array of optionals and another one frees it" {
    run compile_and_run "$TEST_CASES/array_elements/loops/fill_and_free_optionals.zig"
    [ "$status" -eq 0 ]
}

@test "no error when elements stored in branches are freed" {
    run compile_and_run "$TEST_CASES/array_elements/loops/fill_and_free_in_branch.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a loop fills an array that is returned and freed" {
    run compile_and_run "$TEST_CASES/array_elements/loops/fill_and_return.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a function fills an array that its caller frees" {
    run compile_and_run "$TEST_CASES/array_elements/loops/fill_argument.zig"
    [ "$status" -eq 0 ]
}

@test "no error when an inner loop continues the outer one" {
    run compile_and_run "$TEST_CASES/array_elements/loops/continue_outer.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a loop with an else value is left with an element" {
    run compile_and_run "$TEST_CASES/array_elements/loops/break_with_value.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a function called in a loop frees the elements of a row" {
    run compile_and_run "$TEST_CASES/array_elements/loops/function_in_loop.zig"
    [ "$status" -eq 0 ]
}

@test "detects double free by two loops over the same array" {
    run compile_and_run "$TEST_CASES/array_elements/loops/loop_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in loop_twice.main" ]]
    [[ "$output" =~ "loop_twice.zig:13:40)" ]]
    [[ "$output" =~ "'item' previously freed in loop_twice.main" ]]
    [[ "$output" =~ "loop_twice.zig:12:40)" ]]
    [[ "$output" =~ "originally allocated in loop_twice.create" ]]
    [[ "$output" =~ "loop_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from loop_twice.main" ]]
    [[ "$output" =~ "loop_twice.zig:11:32)" ]]
}

@test "detects double free in one run of a loop over an array" {
    run compile_and_run "$TEST_CASES/array_elements/loops/free_twice_per_run.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in free_twice_per_run.main" ]]
    [[ "$output" =~ "free_twice_per_run.zig:14:25)" ]]
    [[ "$output" =~ "'item' previously freed in free_twice_per_run.main" ]]
    [[ "$output" =~ "free_twice_per_run.zig:13:25)" ]]
    [[ "$output" =~ "originally allocated in free_twice_per_run.create" ]]
    [[ "$output" =~ "free_twice_per_run.zig:5:36)" ]]
    [[ "$output" =~ "called from free_twice_per_run.main" ]]
    [[ "$output" =~ "free_twice_per_run.zig:11:32)" ]]
}

@test "detects double free when two elements hold the same pointer" {
    run compile_and_run "$TEST_CASES/array_elements/loops/same_pointer_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in same_pointer_twice.main" ]]
    [[ "$output" =~ "same_pointer_twice.zig:13:40)" ]]
    [[ "$output" =~ "'item' previously freed in same_pointer_twice.main" ]]
    [[ "$output" =~ "same_pointer_twice.zig:13:40)" ]]
    [[ "$output" =~ "originally allocated in same_pointer_twice.create" ]]
    [[ "$output" =~ "same_pointer_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from same_pointer_twice.main" ]]
    [[ "$output" =~ "same_pointer_twice.zig:11:26)" ]]
}

@test "detects double free when an inner loop frees all elements twice" {
    run compile_and_run "$TEST_CASES/array_elements/loops/inner_loop_frees_all.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in inner_loop_frees_all.main" ]]
    [[ "$output" =~ "inner_loop_frees_all.zig:13:44)" ]]
    [[ "$output" =~ "'item' previously freed in inner_loop_frees_all.main" ]]
    [[ "$output" =~ "inner_loop_frees_all.zig:13:44)" ]]
    [[ "$output" =~ "originally allocated in inner_loop_frees_all.create" ]]
    [[ "$output" =~ "inner_loop_frees_all.zig:5:36)" ]]
    [[ "$output" =~ "called from inner_loop_frees_all.main" ]]
    [[ "$output" =~ "inner_loop_frees_all.zig:11:32)" ]]
}

@test "detects use of an element after a loop freed it" {
    run compile_and_run "$TEST_CASES/array_elements/loops/use_after_loop.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in use_after_loop.main" ]]
    [[ "$output" =~ "use_after_loop.zig:13:16)" ]]
    [[ "$output" =~ "'item' freed in use_after_loop.main" ]]
    [[ "$output" =~ "use_after_loop.zig:12:40)" ]]
    [[ "$output" =~ "allocated in use_after_loop.create" ]]
    [[ "$output" =~ "use_after_loop.zig:5:36)" ]]
    [[ "$output" =~ "called from use_after_loop.main" ]]
    [[ "$output" =~ "use_after_loop.zig:11:54)" ]]
}

@test "detects use of an element that an earlier run freed" {
    run compile_and_run "$TEST_CASES/array_elements/loops/use_later_element.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in use_later_element.main" ]]
    [[ "$output" =~ "use_later_element.zig:18:59)" ]]
    [[ "$output" =~ "'item' freed in use_later_element.main" ]]
    [[ "$output" =~ "use_later_element.zig:18:42)" ]]
    [[ "$output" =~ "allocated in use_later_element.create" ]]
    [[ "$output" =~ "use_later_element.zig:5:36)" ]]
    [[ "$output" =~ "called from use_later_element.main" ]]
    [[ "$output" =~ "use_later_element.zig:17:32)" ]]
}

@test "detects use of an element that a loop did not set" {
    run compile_and_run "$TEST_CASES/array_elements/loops/unset_element.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use of undefined value found in unset_element.main" ]]
    [[ "$output" =~ "unset_element.zig:20:16)" ]]
    [[ "$output" =~ "undefined value assigned to 'items' in unset_element.main" ]]
    [[ "$output" =~ "unset_element.zig:17:4)" ]]
}

@test "detects leak when a loop frees one element and breaks" {
    run compile_and_run "$TEST_CASES/array_elements/loops/break_after_first.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in break_after_first.main" ]]
    [[ "$output" =~ "break_after_first.zig:16:4)" ]]
    [[ "$output" =~ "allocated in break_after_first.create" ]]
    [[ "$output" =~ "break_after_first.zig:5:36)" ]]
    [[ "$output" =~ "called from break_after_first.main" ]]
    [[ "$output" =~ "break_after_first.zig:11:32)" ]]
}

@test "detects leak when a loop returns before it freed every element" {
    run compile_and_run "$TEST_CASES/array_elements/loops/return_in_loop.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in return_in_loop.main" ]]
    [[ "$output" =~ "return_in_loop.zig:19:25)" ]]
    [[ "$output" =~ "allocated in return_in_loop.create" ]]
    [[ "$output" =~ "return_in_loop.zig:5:36)" ]]
    [[ "$output" =~ "called from return_in_loop.main" ]]
    [[ "$output" =~ "return_in_loop.zig:17:32)" ]]
}

@test "detects leak when a loop frees elements only in a branch" {
    run compile_and_run "$TEST_CASES/array_elements/loops/free_some.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in free_some.main" ]]
    [[ "$output" =~ "free_some.zig:21:4)" ]]
    [[ "$output" =~ "allocated in free_some.create" ]]
    [[ "$output" =~ "free_some.zig:5:36)" ]]
    [[ "$output" =~ "called from free_some.main" ]]
    [[ "$output" =~ "free_some.zig:17:32)" ]]
}

@test "detects leak when continue skips freeing an element" {
    run compile_and_run "$TEST_CASES/array_elements/loops/continue_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in continue_leak.main" ]]
    [[ "$output" =~ "continue_leak.zig:19:4)" ]]
    [[ "$output" =~ "allocated in continue_leak.create" ]]
    [[ "$output" =~ "continue_leak.zig:5:36)" ]]
    [[ "$output" =~ "called from continue_leak.main" ]]
    [[ "$output" =~ "continue_leak.zig:17:32)" ]]
}

@test "detects leak when a loop frees only some elements" {
    run compile_and_run "$TEST_CASES/array_elements/loops/free_part_of_range.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in free_part_of_range.main" ]]
    [[ "$output" =~ "free_part_of_range.zig:19:4)" ]]
    [[ "$output" =~ "allocated in free_part_of_range.create" ]]
    [[ "$output" =~ "free_part_of_range.zig:5:36)" ]]
    [[ "$output" =~ "called from free_part_of_range.main" ]]
    [[ "$output" =~ "free_part_of_range.zig:17:54)" ]]
}

@test "detects leak of elements that a loop replaced" {
    run compile_and_run "$TEST_CASES/array_elements/loops/replaced_in_loop.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in replaced_in_loop.main" ]]
    [[ "$output" =~ "replaced_in_loop.zig:16:4)" ]]
    [[ "$output" =~ "'item' allocated in replaced_in_loop.create" ]]
    [[ "$output" =~ "replaced_in_loop.zig:5:36)" ]]
    [[ "$output" =~ "called from replaced_in_loop.main" ]]
    [[ "$output" =~ "replaced_in_loop.zig:14:23)" ]]
}

@test "detects leak of elements stored in a loop" {
    run compile_and_run "$TEST_CASES/array_elements/loops/fill_never_freed.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in fill_never_freed.main" ]]
    [[ "$output" =~ "fill_never_freed.zig:13:4)" ]]
    [[ "$output" =~ "'item' allocated in fill_never_freed.create" ]]
    [[ "$output" =~ "fill_never_freed.zig:5:36)" ]]
    [[ "$output" =~ "called from fill_never_freed.main" ]]
    [[ "$output" =~ "fill_never_freed.zig:12:40)" ]]
}

@test "detects leak when only one element stored in a loop is freed" {
    run compile_and_run "$TEST_CASES/array_elements/loops/fill_and_free_one.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in fill_and_free_one.main" ]]
    [[ "$output" =~ "fill_and_free_one.zig:14:4)" ]]
    [[ "$output" =~ "allocated in fill_and_free_one.create" ]]
    [[ "$output" =~ "fill_and_free_one.zig:5:36)" ]]
    [[ "$output" =~ "called from fill_and_free_one.main" ]]
    [[ "$output" =~ "fill_and_free_one.zig:12:40)" ]]
}

@test "detects leak of elements stored in nested loops" {
    run compile_and_run "$TEST_CASES/array_elements/loops/fill_nested_never_freed.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in fill_nested_never_freed.main" ]]
    [[ "$output" =~ "fill_nested_never_freed.zig:15:4)" ]]
    [[ "$output" =~ "'item' allocated in fill_nested_never_freed.create" ]]
    [[ "$output" =~ "fill_nested_never_freed.zig:5:36)" ]]
    [[ "$output" =~ "called from fill_nested_never_freed.main" ]]
    [[ "$output" =~ "fill_nested_never_freed.zig:13:41)" ]]
}

@test "detects leak of elements stored in a loop at an early return" {
    run compile_and_run "$TEST_CASES/array_elements/loops/fill_and_return_early.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in fill_and_return_early.main" ]]
    [[ "$output" =~ "fill_and_return_early.zig:19:21)" ]]
    [[ "$output" =~ "'item' allocated in fill_and_return_early.create" ]]
    [[ "$output" =~ "fill_and_return_early.zig:5:36)" ]]
    [[ "$output" =~ "called from fill_and_return_early.main" ]]
    [[ "$output" =~ "fill_and_return_early.zig:18:40)" ]]
}

@test "detects leak of elements stored in branches" {
    run compile_and_run "$TEST_CASES/array_elements/loops/fill_in_branch_never_freed.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in fill_in_branch_never_freed.main" ]]
    [[ "$output" =~ "fill_in_branch_never_freed.zig:19:4)" ]]
    [[ "$output" =~ "allocated in fill_in_branch_never_freed.create" ]]
    [[ "$output" =~ "fill_in_branch_never_freed.zig:5:36)" ]]
    [[ "$output" =~ "called from fill_in_branch_never_freed.main" ]]
    [[ "$output" =~ "fill_in_branch_never_freed.zig:18:36)" ]]
}

@test "detects leak of elements stored by a function" {
    run compile_and_run "$TEST_CASES/array_elements/loops/fill_argument_never_freed.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in fill_argument_never_freed.main" ]]
    [[ "$output" =~ "fill_argument_never_freed.zig:17:4)" ]]
    [[ "$output" =~ "'item' allocated in fill_argument_never_freed.create" ]]
    [[ "$output" =~ "fill_argument_never_freed.zig:5:36)" ]]
    [[ "$output" =~ "called from fill_argument_never_freed.fill" ]]
    [[ "$output" =~ "fill_argument_never_freed.zig:11:39)" ]]
    [[ "$output" =~ "called from fill_argument_never_freed.main" ]]
    [[ "$output" =~ "fill_argument_never_freed.zig:16:8)" ]]
}

@test "detects a leak when a function frees a part of an array through a slice" {
    run compile_and_run "$TEST_CASES/array_elements/loops/slice_of_first_in_function.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in slice_of_first_in_function.main" ]]
    [[ "$output" =~ "slice_of_first_in_function.zig:17:4)" ]]
    [[ "$output" =~ "allocated in slice_of_first_in_function.create" ]]
    [[ "$output" =~ "slice_of_first_in_function.zig:5:36)" ]]
    [[ "$output" =~ "called from slice_of_first_in_function.main" ]]
    [[ "$output" =~ "slice_of_first_in_function.zig:15:43)" ]]
}

# These programs leak. The loops aren't proven to use each element once, so an index stands for
# every element, and CLR reports the second run as a double free instead.

@test "reports an error when a loop frees a part of an array through a slice" {
    run compile_and_run "$TEST_CASES/array_elements/loops/slice_of_first.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in slice_of_first.main" ]]
    [[ "$output" =~ "slice_of_first.zig:14:48)" ]]
    [[ "$output" =~ "'item' previously freed in slice_of_first.main" ]]
    [[ "$output" =~ "slice_of_first.zig:14:48)" ]]
    [[ "$output" =~ "originally allocated in slice_of_first.create" ]]
    [[ "$output" =~ "slice_of_first.zig:5:36)" ]]
    [[ "$output" =~ "called from slice_of_first.main" ]]
    [[ "$output" =~ "slice_of_first.zig:11:32)" ]]
}

@test "reports an error when a loop frees the elements of a shortened slice" {
    run compile_and_run "$TEST_CASES/array_elements/loops/shortened_slice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in shortened_slice.main" ]]
    [[ "$output" =~ "shortened_slice.zig:14:40)" ]]
    [[ "$output" =~ "'item' previously freed in shortened_slice.main" ]]
    [[ "$output" =~ "shortened_slice.zig:14:40)" ]]
    [[ "$output" =~ "originally allocated in shortened_slice.create" ]]
    [[ "$output" =~ "shortened_slice.zig:5:36)" ]]
    [[ "$output" =~ "called from shortened_slice.main" ]]
    [[ "$output" =~ "shortened_slice.zig:11:30)" ]]
}

@test "reports an error when a while loop frees every second element" {
    run compile_and_run "$TEST_CASES/array_elements/loops/while_step_of_two.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in while_step_of_two.main" ]]
    [[ "$output" =~ "while_step_of_two.zig:13:54)" ]]
    [[ "$output" =~ "previously freed in while_step_of_two.main" ]]
    [[ "$output" =~ "while_step_of_two.zig:13:54)" ]]
    [[ "$output" =~ "originally allocated in while_step_of_two.create" ]]
    [[ "$output" =~ "while_step_of_two.zig:5:36)" ]]
    [[ "$output" =~ "called from while_step_of_two.main" ]]
    [[ "$output" =~ "while_step_of_two.zig:11:32)" ]]
}

@test "reports an error when a while loop skips the first element" {
    run compile_and_run "$TEST_CASES/array_elements/loops/while_from_one.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in while_from_one.main" ]]
    [[ "$output" =~ "while_from_one.zig:13:54)" ]]
    [[ "$output" =~ "previously freed in while_from_one.main" ]]
    [[ "$output" =~ "while_from_one.zig:13:54)" ]]
    [[ "$output" =~ "originally allocated in while_from_one.create" ]]
    [[ "$output" =~ "while_from_one.zig:5:36)" ]]
    [[ "$output" =~ "called from while_from_one.main" ]]
    [[ "$output" =~ "while_from_one.zig:11:32)" ]]
}

@test "reports an error when a while loop can skip elements" {
    run compile_and_run "$TEST_CASES/array_elements/loops/while_step_in_branch.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in while_step_in_branch.main" ]]
    [[ "$output" =~ "while_step_in_branch.zig:20:25)" ]]
    [[ "$output" =~ "previously freed in while_step_in_branch.main" ]]
    [[ "$output" =~ "while_step_in_branch.zig:20:25)" ]]
    [[ "$output" =~ "originally allocated in while_step_in_branch.create" ]]
    [[ "$output" =~ "while_step_in_branch.zig:5:36)" ]]
    [[ "$output" =~ "called from while_step_in_branch.main" ]]
    [[ "$output" =~ "while_step_in_branch.zig:17:32)" ]]
}

@test "reports an error when a function changes the counter of a while loop" {
    run compile_and_run "$TEST_CASES/array_elements/loops/counter_changed_by_function.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in counter_changed_by_function.main" ]]
    [[ "$output" =~ "counter_changed_by_function.zig:18:25)" ]]
    [[ "$output" =~ "previously freed in counter_changed_by_function.main" ]]
    [[ "$output" =~ "counter_changed_by_function.zig:18:25)" ]]
    [[ "$output" =~ "originally allocated in counter_changed_by_function.create" ]]
    [[ "$output" =~ "counter_changed_by_function.zig:5:36)" ]]
    [[ "$output" =~ "called from counter_changed_by_function.main" ]]
    [[ "$output" =~ "counter_changed_by_function.zig:15:32)" ]]
}

# Slices of tracked arrays

@test "no error when a function frees the elements of an array through a slice" {
    run compile_and_run "$TEST_CASES/array_elements/loops/slice_argument.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a loop frees the elements of a local slice" {
    run compile_and_run "$TEST_CASES/array_elements/loops/slice_local.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a function checks the length of a slice before freeing the elements" {
    run compile_and_run "$TEST_CASES/array_elements/loops/slice_length_checked.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a method frees the elements of a slice in a struct" {
    run compile_and_run "$TEST_CASES/array_elements/loops/slice_in_struct.zig"
    [ "$status" -eq 0 ]
}

@test "no error when functions fill and free an array through slices" {
    run compile_and_run "$TEST_CASES/array_elements/loops/slice_filled_by_function.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a function frees a part of an array and the rest is freed after it" {
    run compile_and_run "$TEST_CASES/array_elements/loops/slice_rest_freed.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a loop reads a slice of one of two arrays" {
    run compile_and_run "$TEST_CASES/array_elements/loops/slice_either_array.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a function gets an empty part of an array" {
    run compile_and_run "$TEST_CASES/array_elements/loops/slice_empty.zig"
    [ "$status" -eq 0 ]
}

@test "no error when two slices of different lengths are swapped" {
    run compile_and_run "$TEST_CASES/array_elements/loops/slice_swapped.zig"
    [ "$status" -eq 0 ]
}

@test "no error when the first element of an array is loaded as an array" {
    run compile_and_run "$TEST_CASES/array_elements/loops/part_loaded.zig"
    [ "$status" -eq 0 ]
}

@test "detects double free when a function frees the elements of a slice twice" {
    run compile_and_run "$TEST_CASES/array_elements/loops/slice_freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in slice_freed_twice.destroyAll" ]]
    [[ "$output" =~ "slice_freed_twice.zig:11:40)" ]]
    [[ "$output" =~ "called from slice_freed_twice.main" ]]
    [[ "$output" =~ "slice_freed_twice.zig:17:14)" ]]
    [[ "$output" =~ "'item' previously freed in slice_freed_twice.destroyAll" ]]
    [[ "$output" =~ "slice_freed_twice.zig:11:40)" ]]
    [[ "$output" =~ "called from slice_freed_twice.main" ]]
    [[ "$output" =~ "slice_freed_twice.zig:16:14)" ]]
    [[ "$output" =~ "originally allocated in slice_freed_twice.create" ]]
    [[ "$output" =~ "slice_freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from slice_freed_twice.main" ]]
    [[ "$output" =~ "slice_freed_twice.zig:15:32)" ]]
}

@test "detects double free when two elements of a slice are the same pointer" {
    run compile_and_run "$TEST_CASES/array_elements/loops/slice_same_pointer.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in slice_same_pointer.destroyAll" ]]
    [[ "$output" =~ "slice_same_pointer.zig:11:40)" ]]
    [[ "$output" =~ "called from slice_same_pointer.main" ]]
    [[ "$output" =~ "slice_same_pointer.zig:17:14)" ]]
    [[ "$output" =~ "'item' previously freed in slice_same_pointer.destroyAll" ]]
    [[ "$output" =~ "slice_same_pointer.zig:11:40)" ]]
    [[ "$output" =~ "called from slice_same_pointer.main" ]]
    [[ "$output" =~ "slice_same_pointer.zig:17:14)" ]]
    [[ "$output" =~ "originally allocated in slice_same_pointer.create" ]]
    [[ "$output" =~ "slice_same_pointer.zig:5:36)" ]]
    [[ "$output" =~ "called from slice_same_pointer.main" ]]
    [[ "$output" =~ "slice_same_pointer.zig:15:26)" ]]
}

@test "detects use after free when a function freed the elements of a slice" {
    run compile_and_run "$TEST_CASES/array_elements/loops/slice_use_after_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in slice_use_after_free.main" ]]
    [[ "$output" =~ "slice_use_after_free.zig:17:16)" ]]
    [[ "$output" =~ "'item' freed in slice_use_after_free.destroyAll" ]]
    [[ "$output" =~ "slice_use_after_free.zig:11:40)" ]]
    [[ "$output" =~ "called from slice_use_after_free.main" ]]
    [[ "$output" =~ "slice_use_after_free.zig:16:14)" ]]
    [[ "$output" =~ "allocated in slice_use_after_free.create" ]]
    [[ "$output" =~ "slice_use_after_free.zig:5:36)" ]]
    [[ "$output" =~ "called from slice_use_after_free.main" ]]
    [[ "$output" =~ "slice_use_after_free.zig:15:43)" ]]
}

@test "detects a leak when a function frees only the first elements of an array" {
    run compile_and_run "$TEST_CASES/array_elements/loops/slice_part_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in slice_part_leak.main" ]]
    [[ "$output" =~ "slice_part_leak.zig:17:4)" ]]
    [[ "$output" =~ "allocated in slice_part_leak.create" ]]
    [[ "$output" =~ "slice_part_leak.zig:5:36)" ]]
    [[ "$output" =~ "called from slice_part_leak.main" ]]
    [[ "$output" =~ "slice_part_leak.zig:15:54)" ]]
}

@test "detects a leak when a loop frees only the first elements of an array" {
    run compile_and_run "$TEST_CASES/array_elements/loops/slice_part_leak_in_place.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in slice_part_leak_in_place.main" ]]
    [[ "$output" =~ "slice_part_leak_in_place.zig:13:4)" ]]
    [[ "$output" =~ "allocated in slice_part_leak_in_place.create" ]]
    [[ "$output" =~ "slice_part_leak_in_place.zig:5:36)" ]]
    [[ "$output" =~ "called from slice_part_leak_in_place.main" ]]
    [[ "$output" =~ "slice_part_leak_in_place.zig:11:54)" ]]
}

@test "detects a leak when a function stops freeing the elements of a slice" {
    run compile_and_run "$TEST_CASES/array_elements/loops/slice_break_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in slice_break_leak.main" ]]
    [[ "$output" =~ "slice_break_leak.zig:26:4)" ]]
    [[ "$output" =~ "allocated in slice_break_leak.create" ]]
    [[ "$output" =~ "slice_break_leak.zig:5:36)" ]]
    [[ "$output" =~ "called from slice_break_leak.main" ]]
    [[ "$output" =~ "slice_break_leak.zig:24:32)" ]]
}

@test "detects a leak when a function shortens the slice in a struct" {
    run compile_and_run "$TEST_CASES/array_elements/loops/slice_shortened_by_function.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in slice_shortened_by_function.main" ]]
    [[ "$output" =~ "slice_shortened_by_function.zig:17:4)" ]]
    [[ "$output" =~ "allocated in slice_shortened_by_function.create" ]]
    [[ "$output" =~ "slice_shortened_by_function.zig:5:36)" ]]
    [[ "$output" =~ "called from slice_shortened_by_function.main" ]]
    [[ "$output" =~ "slice_shortened_by_function.zig:13:41)" ]]
}

@test "detects a leak when only the loaded part of an array is freed" {
    run compile_and_run "$TEST_CASES/array_elements/loops/part_loaded_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in part_loaded_leak.main" ]]
    [[ "$output" =~ "part_loaded_leak.zig:14:4)" ]]
    [[ "$output" =~ "allocated in part_loaded_leak.create" ]]
    [[ "$output" =~ "part_loaded_leak.zig:5:36)" ]]
    [[ "$output" =~ "called from part_loaded_leak.main" ]]
    [[ "$output" =~ "part_loaded_leak.zig:11:54)" ]]
}

@test "detects double free of an element that was loaded as part of an array" {
    run compile_and_run "$TEST_CASES/array_elements/loops/part_loaded_freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in part_loaded_freed_twice.main" ]]
    [[ "$output" =~ "part_loaded_freed_twice.zig:14:40)" ]]
    [[ "$output" =~ "previously freed in part_loaded_freed_twice.main" ]]
    [[ "$output" =~ "part_loaded_freed_twice.zig:13:21)" ]]
    [[ "$output" =~ "originally allocated in part_loaded_freed_twice.create" ]]
    [[ "$output" =~ "part_loaded_freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from part_loaded_freed_twice.main" ]]
    [[ "$output" =~ "part_loaded_freed_twice.zig:11:32)" ]]
}

@test "detects a leak when a store to a part of an array overwrites an element" {
    run compile_and_run "$TEST_CASES/array_elements/loops/part_stored_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in part_stored_leak.main" ]]
    [[ "$output" =~ "part_stored_leak.zig:12:28)" ]]
    [[ "$output" =~ "allocated in part_stored_leak.create" ]]
    [[ "$output" =~ "part_stored_leak.zig:5:36)" ]]
    [[ "$output" =~ "called from part_stored_leak.main" ]]
    [[ "$output" =~ "part_stored_leak.zig:11:30)" ]]
}

# These programs leak, but the elements to free aren't known, so CLR reports a double free.

@test "reports an error when the length of a slice depends on a branch" {
    run compile_and_run "$TEST_CASES/array_elements/loops/slice_length_from_branch.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in slice_length_from_branch.main" ]]
    [[ "$output" =~ "slice_length_from_branch.zig:20:40)" ]]
    [[ "$output" =~ "'item' previously freed in slice_length_from_branch.main" ]]
    [[ "$output" =~ "slice_length_from_branch.zig:20:40)" ]]
    [[ "$output" =~ "originally allocated in slice_length_from_branch.create" ]]
    [[ "$output" =~ "slice_length_from_branch.zig:5:36)" ]]
    [[ "$output" =~ "called from slice_length_from_branch.main" ]]
    [[ "$output" =~ "slice_length_from_branch.zig:17:30)" ]]
}

@test "reports an error when a function frees only the middle element of an array" {
    run compile_and_run "$TEST_CASES/array_elements/loops/slice_middle.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in slice_middle.destroyAll" ]]
    [[ "$output" =~ "slice_middle.zig:11:40)" ]]
    [[ "$output" =~ "called from slice_middle.main" ]]
    [[ "$output" =~ "slice_middle.zig:16:14)" ]]
    [[ "$output" =~ "'item' previously freed in slice_middle.destroyAll" ]]
    [[ "$output" =~ "slice_middle.zig:11:40)" ]]
    [[ "$output" =~ "called from slice_middle.main" ]]
    [[ "$output" =~ "slice_middle.zig:16:14)" ]]
    [[ "$output" =~ "originally allocated in slice_middle.create" ]]
    [[ "$output" =~ "slice_middle.zig:5:36)" ]]
    [[ "$output" =~ "called from slice_middle.main" ]]
    [[ "$output" =~ "slice_middle.zig:15:32)" ]]
}

@test "reports an error when a loop frees only the middle element of an array" {
    run compile_and_run "$TEST_CASES/array_elements/loops/middle_in_place.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in middle_in_place.main" ]]
    [[ "$output" =~ "middle_in_place.zig:12:46)" ]]
    [[ "$output" =~ "'item' previously freed in middle_in_place.main" ]]
    [[ "$output" =~ "middle_in_place.zig:12:46)" ]]
    [[ "$output" =~ "originally allocated in middle_in_place.create" ]]
    [[ "$output" =~ "middle_in_place.zig:5:36)" ]]
    [[ "$output" =~ "called from middle_in_place.main" ]]
    [[ "$output" =~ "middle_in_place.zig:11:32)" ]]
}

# Pointers on the heap, and heap slices of pointers with a constant length

@test "no error when an allocated pointer is stored on the heap" {
    run compile_and_run "$TEST_CASES/array_elements/heap/pointer_in_heap_slot.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a heap slice holds one allocated pointer" {
    run compile_and_run "$TEST_CASES/array_elements/heap/one_pointer.zig"
    [ "$status" -eq 0 ]
}

@test "no error when loops fill a heap slice and free its elements" {
    run compile_and_run "$TEST_CASES/array_elements/heap/filled_and_freed.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a heap slice holds allocated slices" {
    run compile_and_run "$TEST_CASES/array_elements/heap/slices_in_slice.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a function frees the elements of a heap slice" {
    run compile_and_run "$TEST_CASES/array_elements/heap/freed_by_function.zig"
    [ "$status" -eq 0 ]
}

@test "detects a leak when only the heap slice is freed" {
    run compile_and_run "$TEST_CASES/array_elements/heap/elements_never_freed.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in elements_never_freed.main" ]]
    [[ "$output" =~ "elements_never_freed.zig:14:4)" ]]
    [[ "$output" =~ "'item' allocated in elements_never_freed.create" ]]
    [[ "$output" =~ "elements_never_freed.zig:5:36)" ]]
    [[ "$output" =~ "called from elements_never_freed.main" ]]
    [[ "$output" =~ "elements_never_freed.zig:12:39)" ]]
}

@test "detects a leak when only the elements of a heap slice are freed" {
    run compile_and_run "$TEST_CASES/array_elements/heap/slice_never_freed.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in slice_never_freed.main" ]]
    [[ "$output" =~ "slice_never_freed.zig:14:4)" ]]
    [[ "$output" =~ "allocated in slice_never_freed.main" ]]
    [[ "$output" =~ "slice_never_freed.zig:11:33)" ]]
}

@test "detects a leak when a loop stops freeing the elements of a heap slice" {
    run compile_and_run "$TEST_CASES/array_elements/heap/break_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in break_leak.main" ]]
    [[ "$output" =~ "break_leak.zig:21:4)" ]]
    [[ "$output" =~ "'item' allocated in break_leak.create" ]]
    [[ "$output" =~ "break_leak.zig:5:36)" ]]
    [[ "$output" =~ "called from break_leak.main" ]]
    [[ "$output" =~ "break_leak.zig:18:39)" ]]
}

@test "detects a leak when a loop skips an element of a heap slice" {
    run compile_and_run "$TEST_CASES/array_elements/heap/continue_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in continue_leak.main" ]]
    [[ "$output" =~ "continue_leak.zig:21:4)" ]]
    [[ "$output" =~ "'item' allocated in continue_leak.create" ]]
    [[ "$output" =~ "continue_leak.zig:5:36)" ]]
    [[ "$output" =~ "called from continue_leak.main" ]]
    [[ "$output" =~ "continue_leak.zig:18:39)" ]]
}

@test "detects double free of the elements of a heap slice" {
    run compile_and_run "$TEST_CASES/array_elements/heap/freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in freed_twice.main" ]]
    [[ "$output" =~ "freed_twice.zig:14:40)" ]]
    [[ "$output" =~ "'item' previously freed in freed_twice.main" ]]
    [[ "$output" =~ "freed_twice.zig:13:40)" ]]
    [[ "$output" =~ "'item' originally allocated in freed_twice.create" ]]
    [[ "$output" =~ "freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from freed_twice.main" ]]
    [[ "$output" =~ "freed_twice.zig:12:39)" ]]
}

@test "detects use after free of an element of a heap slice" {
    run compile_and_run "$TEST_CASES/array_elements/heap/use_after_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in use_after_free.main" ]]
    [[ "$output" =~ "use_after_free.zig:14:23)" ]]
    [[ "$output" =~ "'item' freed in use_after_free.main" ]]
    [[ "$output" =~ "use_after_free.zig:13:40)" ]]
    [[ "$output" =~ "'item' allocated in use_after_free.create" ]]
    [[ "$output" =~ "use_after_free.zig:5:36)" ]]
    [[ "$output" =~ "called from use_after_free.main" ]]
    [[ "$output" =~ "use_after_free.zig:12:39)" ]]
}

@test "detects a leak when only one element of a heap slice is freed" {
    run compile_and_run "$TEST_CASES/array_elements/heap/one_freed.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in one_freed.main" ]]
    [[ "$output" =~ "one_freed.zig:15:4)" ]]
    [[ "$output" =~ "'item' allocated in one_freed.create" ]]
    [[ "$output" =~ "one_freed.zig:5:36)" ]]
    [[ "$output" =~ "called from one_freed.main" ]]
    [[ "$output" =~ "one_freed.zig:12:39)" ]]
}

@test "detects double free when all elements of a heap slice are the same pointer" {
    run compile_and_run "$TEST_CASES/array_elements/heap/same_pointer.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in same_pointer.main" ]]
    [[ "$output" =~ "same_pointer.zig:14:40)" ]]
    [[ "$output" =~ "'item' previously freed in same_pointer.main" ]]
    [[ "$output" =~ "same_pointer.zig:14:40)" ]]
    [[ "$output" =~ "originally allocated in same_pointer.create" ]]
    [[ "$output" =~ "same_pointer.zig:5:36)" ]]
    [[ "$output" =~ "called from same_pointer.main" ]]
    [[ "$output" =~ "same_pointer.zig:12:20)" ]]
}

@test "detects use of the elements after a heap slice is freed" {
    run compile_and_run "$TEST_CASES/array_elements/heap/slice_freed_first.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in slice_freed_first.main" ]]
    [[ "$output" =~ "slice_freed_first.zig:14:9)" ]]
    [[ "$output" =~ "'items' freed in slice_freed_first.main" ]]
    [[ "$output" =~ "slice_freed_first.zig:13:18)" ]]
    [[ "$output" =~ "allocated in slice_freed_first.main" ]]
    [[ "$output" =~ "slice_freed_first.zig:11:33)" ]]
}

@test "no error when a function returns a filled heap slice" {
    run compile_and_run "$TEST_CASES/array_elements/heap/returned.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a struct owns a heap slice of pointers" {
    run compile_and_run "$TEST_CASES/array_elements/heap/in_struct.zig"
    [ "$status" -eq 0 ]
}

@test "detects a leak when a struct frees only its heap slice" {
    run compile_and_run "$TEST_CASES/array_elements/heap/in_struct_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in in_struct_leak.main" ]]
    [[ "$output" =~ "in_struct_leak.zig:27:4)" ]]
    [[ "$output" =~ "'item' allocated in in_struct_leak.create" ]]
    [[ "$output" =~ "in_struct_leak.zig:5:36)" ]]
    [[ "$output" =~ "called from in_struct_leak.List.init" ]]
    [[ "$output" =~ "in_struct_leak.zig:15:43)" ]]
    [[ "$output" =~ "called from in_struct_leak.main" ]]
    [[ "$output" =~ "in_struct_leak.zig:25:24)" ]]
}

@test "no error when a global holds a heap slice of pointers" {
    run compile_and_run "$TEST_CASES/array_elements/heap/in_global.zig"
    [ "$status" -eq 0 ]
}

@test "no error when pointers are moved out of a heap slice" {
    run compile_and_run "$TEST_CASES/array_elements/heap/moved_out.zig"
    [ "$status" -eq 0 ]
}

@test "no error when errdefer cleans up a heap slice" {
    run compile_and_run "$TEST_CASES/array_elements/heap/filled_with_errdefer.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a heap slice holds structs with pointers" {
    run compile_and_run "$TEST_CASES/array_elements/heap/of_structs.zig"
    [ "$status" -eq 0 ]
}

@test "detects a leak when a loop overwrites the elements of a heap slice" {
    run compile_and_run "$TEST_CASES/array_elements/heap/overwritten.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in overwritten.main" ]]
    [[ "$output" =~ "overwritten.zig:13:39)" ]]
    [[ "$output" =~ "'item' allocated in overwritten.create" ]]
    [[ "$output" =~ "overwritten.zig:5:36)" ]]
    [[ "$output" =~ "called from overwritten.main" ]]
    [[ "$output" =~ "overwritten.zig:12:39)" ]]
}

# Arrays and heap slices of pointers of which CLR keeps a sample: more than 16 elements, or a runtime length

@test "no error when loops fill and free a heap slice with a runtime length" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/filled_and_freed.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a loop goes over two heap slices of the same length" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/two_slices.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a function returns a heap slice with a runtime length" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/returned.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a struct owns a heap slice with a runtime length" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/in_struct.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a heap slice with a runtime length holds optional pointers" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/optionals.zig"
    [ "$status" -eq 0 ]
}

@test "no error when loops fill and free a heap slice of 20 pointers" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/long_constant.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a part of a heap slice is read as an array" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/part_loaded.zig"
    [ "$status" -eq 0 ]
}

@test "detects a leak when only a heap slice with a runtime length is freed" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/never_freed.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in never_freed.main" ]]
    [[ "$output" =~ "never_freed.zig:20:4)" ]]
    [[ "$output" =~ "'item' allocated in never_freed.create" ]]
    [[ "$output" =~ "never_freed.zig:5:36)" ]]
    [[ "$output" =~ "called from never_freed.main" ]]
    [[ "$output" =~ "never_freed.zig:18:39)" ]]
}

@test "detects a leak when only the first of many elements is freed" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/first_freed.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in first_freed.main" ]]
    [[ "$output" =~ "first_freed.zig:21:4)" ]]
    [[ "$output" =~ "'item' allocated in first_freed.create" ]]
    [[ "$output" =~ "first_freed.zig:5:36)" ]]
    [[ "$output" =~ "called from first_freed.main" ]]
    [[ "$output" =~ "first_freed.zig:18:39)" ]]
}

@test "detects a leak when only the first two of many elements are freed" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/two_freed.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in two_freed.main" ]]
    [[ "$output" =~ "two_freed.zig:22:4)" ]]
    [[ "$output" =~ "'item' allocated in two_freed.create" ]]
    [[ "$output" =~ "two_freed.zig:5:36)" ]]
    [[ "$output" =~ "called from two_freed.main" ]]
    [[ "$output" =~ "two_freed.zig:18:39)" ]]
}

@test "detects a leak when a loop stops freeing many elements" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/break_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in break_leak.main" ]]
    [[ "$output" =~ "break_leak.zig:27:4)" ]]
    [[ "$output" =~ "'item' allocated in break_leak.create" ]]
    [[ "$output" =~ "break_leak.zig:5:36)" ]]
    [[ "$output" =~ "called from break_leak.main" ]]
    [[ "$output" =~ "break_leak.zig:24:39)" ]]
}

@test "detects a leak when a loop skips one of many elements" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/continue_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in continue_leak.main" ]]
    [[ "$output" =~ "continue_leak.zig:27:4)" ]]
    [[ "$output" =~ "'item' allocated in continue_leak.create" ]]
    [[ "$output" =~ "continue_leak.zig:5:36)" ]]
    [[ "$output" =~ "called from continue_leak.main" ]]
    [[ "$output" =~ "continue_leak.zig:24:39)" ]]
}

@test "detects double free of the elements of a heap slice with a runtime length" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in freed_twice.main" ]]
    [[ "$output" =~ "freed_twice.zig:20:40)" ]]
    [[ "$output" =~ "'item' previously freed in freed_twice.main" ]]
    [[ "$output" =~ "freed_twice.zig:19:40)" ]]
    [[ "$output" =~ "'item' originally allocated in freed_twice.create" ]]
    [[ "$output" =~ "freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from freed_twice.main" ]]
    [[ "$output" =~ "freed_twice.zig:18:39)" ]]
}

@test "detects use after free of one of many elements" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/use_after_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in use_after_free.main" ]]
    [[ "$output" =~ "use_after_free.zig:20:19)" ]]
    [[ "$output" =~ "'item' freed in use_after_free.main" ]]
    [[ "$output" =~ "use_after_free.zig:19:40)" ]]
    [[ "$output" =~ "'item' allocated in use_after_free.create" ]]
    [[ "$output" =~ "use_after_free.zig:5:36)" ]]
    [[ "$output" =~ "called from use_after_free.main" ]]
    [[ "$output" =~ "use_after_free.zig:18:39)" ]]
}

@test "detects double free when many elements are the same pointer" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/same_pointer.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in same_pointer.main" ]]
    [[ "$output" =~ "same_pointer.zig:20:40)" ]]
    [[ "$output" =~ "'item' previously freed in same_pointer.main" ]]
    [[ "$output" =~ "same_pointer.zig:20:40)" ]]
    [[ "$output" =~ "originally allocated in same_pointer.create" ]]
    [[ "$output" =~ "same_pointer.zig:5:36)" ]]
    [[ "$output" =~ "called from same_pointer.main" ]]
    [[ "$output" =~ "same_pointer.zig:18:20)" ]]
}

@test "detects a leak when a function frees the first two of many elements" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/part_of_two.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in part_of_two.main" ]]
    [[ "$output" =~ "part_of_two.zig:25:4)" ]]
    [[ "$output" =~ "'item' allocated in part_of_two.create" ]]
    [[ "$output" =~ "part_of_two.zig:5:36)" ]]
    [[ "$output" =~ "called from part_of_two.main" ]]
    [[ "$output" =~ "part_of_two.zig:22:39)" ]]
}

@test "reports an error when only the first three of many elements are freed" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/three_freed.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in three_freed.main" ]]
    [[ "$output" =~ "three_freed.zig:21:21)" ]]
    [[ "$output" =~ "previously freed in three_freed.main" ]]
    [[ "$output" =~ "three_freed.zig:19:21)" ]]
    [[ "$output" =~ "'item' originally allocated in three_freed.create" ]]
    [[ "$output" =~ "three_freed.zig:5:36)" ]]
    [[ "$output" =~ "called from three_freed.main" ]]
    [[ "$output" =~ "three_freed.zig:18:39)" ]]
}

@test "reports an error when a loop frees only the first three of many elements" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/range_of_three.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in range_of_three.main" ]]
    [[ "$output" =~ "range_of_three.zig:19:36)" ]]
    [[ "$output" =~ "previously freed in range_of_three.main" ]]
    [[ "$output" =~ "range_of_three.zig:19:36)" ]]
    [[ "$output" =~ "'item' originally allocated in range_of_three.create" ]]
    [[ "$output" =~ "range_of_three.zig:5:36)" ]]
    [[ "$output" =~ "called from range_of_three.main" ]]
    [[ "$output" =~ "range_of_three.zig:18:39)" ]]
}

@test "reports an error when a function frees only the first three of many elements" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/range_in_function.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in range_in_function.freeThree" ]]
    [[ "$output" =~ "range_in_function.zig:17:36)" ]]
    [[ "$output" =~ "called from range_in_function.main" ]]
    [[ "$output" =~ "range_in_function.zig:23:13)" ]]
    [[ "$output" =~ "previously freed in range_in_function.freeThree" ]]
    [[ "$output" =~ "range_in_function.zig:17:36)" ]]
    [[ "$output" =~ "called from range_in_function.main" ]]
    [[ "$output" =~ "range_in_function.zig:23:13)" ]]
    [[ "$output" =~ "'item' originally allocated in range_in_function.create" ]]
    [[ "$output" =~ "range_in_function.zig:5:36)" ]]
    [[ "$output" =~ "called from range_in_function.main" ]]
    [[ "$output" =~ "range_in_function.zig:22:39)" ]]
}

@test "reports an error when a function frees a slice of the first three elements" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/part_of_three.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in part_of_three.freeAll" ]]
    [[ "$output" =~ "part_of_three.zig:17:40)" ]]
    [[ "$output" =~ "called from part_of_three.main" ]]
    [[ "$output" =~ "part_of_three.zig:23:11)" ]]
    [[ "$output" =~ "'item' previously freed in part_of_three.freeAll" ]]
    [[ "$output" =~ "part_of_three.zig:17:40)" ]]
    [[ "$output" =~ "called from part_of_three.main" ]]
    [[ "$output" =~ "part_of_three.zig:23:11)" ]]
    [[ "$output" =~ "'item' originally allocated in part_of_three.create" ]]
    [[ "$output" =~ "part_of_three.zig:5:36)" ]]
    [[ "$output" =~ "called from part_of_three.main" ]]
    [[ "$output" =~ "part_of_three.zig:22:39)" ]]
}

@test "reports an error when a returned slice of three elements is freed" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/part_returned.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in part_returned.main" ]]
    [[ "$output" =~ "part_returned.zig:23:47)" ]]
    [[ "$output" =~ "'item' previously freed in part_returned.main" ]]
    [[ "$output" =~ "part_returned.zig:23:47)" ]]
    [[ "$output" =~ "'item' originally allocated in part_returned.create" ]]
    [[ "$output" =~ "part_returned.zig:5:36)" ]]
    [[ "$output" =~ "called from part_returned.main" ]]
    [[ "$output" =~ "part_returned.zig:22:39)" ]]
}

@test "reports an error when an array of the first five elements is freed" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/part_as_array.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in part_as_array.main" ]]
    [[ "$output" =~ "part_as_array.zig:20:39)" ]]
    [[ "$output" =~ "'item' previously freed in part_as_array.main" ]]
    [[ "$output" =~ "part_as_array.zig:20:39)" ]]
    [[ "$output" =~ "'item' originally allocated in part_as_array.create" ]]
    [[ "$output" =~ "part_as_array.zig:5:36)" ]]
    [[ "$output" =~ "called from part_as_array.main" ]]
    [[ "$output" =~ "part_as_array.zig:18:39)" ]]
}

@test "reports an error when everything but the first element is freed" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/after_first.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in after_first.main" ]]
    [[ "$output" =~ "after_first.zig:19:45)" ]]
    [[ "$output" =~ "'item' previously freed in after_first.main" ]]
    [[ "$output" =~ "after_first.zig:19:45)" ]]
    [[ "$output" =~ "'item' originally allocated in after_first.create" ]]
    [[ "$output" =~ "after_first.zig:5:36)" ]]
    [[ "$output" =~ "called from after_first.main" ]]
    [[ "$output" =~ "after_first.zig:18:39)" ]]
}

@test "reports an error when a loop frees only a part of a longer slice" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/other_longer.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in other_longer.main" ]]
    [[ "$output" =~ "other_longer.zig:22:25)" ]]
    [[ "$output" =~ "'item' previously freed in other_longer.main" ]]
    [[ "$output" =~ "other_longer.zig:22:25)" ]]
    [[ "$output" =~ "'item' originally allocated in other_longer.create" ]]
    [[ "$output" =~ "other_longer.zig:5:36)" ]]
    [[ "$output" =~ "called from other_longer.main" ]]
    [[ "$output" =~ "other_longer.zig:18:39)" ]]
}

@test "reports an error when a loop over two slices frees only a part of one" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/part_of_other.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in part_of_other.main" ]]
    [[ "$output" =~ "part_of_other.zig:22:25)" ]]
    [[ "$output" =~ "'a' previously freed in part_of_other.main" ]]
    [[ "$output" =~ "part_of_other.zig:22:25)" ]]
    [[ "$output" =~ "'item' originally allocated in part_of_other.create" ]]
    [[ "$output" =~ "part_of_other.zig:5:36)" ]]
    [[ "$output" =~ "called from part_of_other.main" ]]
    [[ "$output" =~ "part_of_other.zig:18:39)" ]]
}

@test "reports an error when a comparison of the lengths proves nothing" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/length_not_checked.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in length_not_checked.main" ]]
    [[ "$output" =~ "length_not_checked.zig:23:25)" ]]
    [[ "$output" =~ "'item' previously freed in length_not_checked.main" ]]
    [[ "$output" =~ "length_not_checked.zig:23:25)" ]]
    [[ "$output" =~ "'item' originally allocated in length_not_checked.create" ]]
    [[ "$output" =~ "length_not_checked.zig:5:36)" ]]
    [[ "$output" =~ "called from length_not_checked.main" ]]
    [[ "$output" =~ "length_not_checked.zig:18:39)" ]]
}

@test "reports an error when a slice can be a short or a long one" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/one_of_two.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in one_of_two.main" ]]
    [[ "$output" =~ "one_of_two.zig:29:41)" ]]
    [[ "$output" =~ "'item' previously freed in one_of_two.main" ]]
    [[ "$output" =~ "one_of_two.zig:29:41)" ]]
    [[ "$output" =~ "'item' originally allocated in one_of_two.create" ]]
    [[ "$output" =~ "one_of_two.zig:5:36)" ]]
    [[ "$output" =~ "called from one_of_two.main" ]]
    [[ "$output" =~ "one_of_two.zig:25:38)" ]]
}

@test "misses a leak when an element after the second is freed by its index" {
    # Known limitation, see "Per-Element Region Tracking" in LIMITATIONS.md
    run compile_and_run "$TEST_CASES/array_elements/sampled/constant_index.zig"
    [ "$status" -eq 0 ]
}

@test "no error when loops fill and free an array of 30 pointers" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/array_filled_and_freed.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a function frees an array of 30 pointers" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/array_in_function.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a function frees a slice of a whole long array" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/array_as_slice.zig"
    [ "$status" -eq 0 ]
}

@test "no error when loops over a range fill and free a long array" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/array_by_index.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a loop goes over two long arrays" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/two_arrays.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a loop frees the elements of a long literal" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/literal.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a struct holds a long array of pointers" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/array_in_struct.zig"
    [ "$status" -eq 0 ]
}

@test "no error when loops fill and free a long array of optional pointers" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/array_of_optionals.zig"
    [ "$status" -eq 0 ]
}

@test "detects a leak when a long array of pointers isn't freed" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/array_never_freed.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in array_never_freed.main" ]]
    [[ "$output" =~ "array_never_freed.zig:13:4)" ]]
    [[ "$output" =~ "'item' allocated in array_never_freed.create" ]]
    [[ "$output" =~ "array_never_freed.zig:5:36)" ]]
    [[ "$output" =~ "called from array_never_freed.main" ]]
    [[ "$output" =~ "array_never_freed.zig:12:40)" ]]
}

@test "detects a leak when the elements of a long literal aren't freed" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/literal_never_freed.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in literal_never_freed.main" ]]
    [[ "$output" =~ "literal_never_freed.zig:14:4)" ]]
    [[ "$output" =~ "allocated in literal_never_freed.create" ]]
    [[ "$output" =~ "literal_never_freed.zig:5:36)" ]]
    [[ "$output" =~ "called from literal_never_freed.main" ]]
    [[ "$output" =~ "literal_never_freed.zig:11:20)" ]]
}

@test "detects double free of the elements of a long array" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/array_freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in array_freed_twice.main" ]]
    [[ "$output" =~ "array_freed_twice.zig:14:40)" ]]
    [[ "$output" =~ "'item' previously freed in array_freed_twice.main" ]]
    [[ "$output" =~ "array_freed_twice.zig:13:40)" ]]
    [[ "$output" =~ "'item' originally allocated in array_freed_twice.create" ]]
    [[ "$output" =~ "array_freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from array_freed_twice.main" ]]
    [[ "$output" =~ "array_freed_twice.zig:12:40)" ]]
}

@test "reports an error when a loop leaves out the last element of a long array" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/range_too_short.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in range_too_short.main" ]]
    [[ "$output" =~ "range_too_short.zig:13:37)" ]]
    [[ "$output" =~ "previously freed in range_too_short.main" ]]
    [[ "$output" =~ "range_too_short.zig:13:37)" ]]
    [[ "$output" =~ "'item' originally allocated in range_too_short.create" ]]
    [[ "$output" =~ "range_too_short.zig:5:36)" ]]
    [[ "$output" =~ "called from range_too_short.main" ]]
    [[ "$output" =~ "range_too_short.zig:12:40)" ]]
}

@test "reports an error when only 20 of 30 elements are freed" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/part_of_array.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in part_of_array.freeAll" ]]
    [[ "$output" =~ "part_of_array.zig:11:40)" ]]
    [[ "$output" =~ "called from part_of_array.main" ]]
    [[ "$output" =~ "part_of_array.zig:17:11)" ]]
    [[ "$output" =~ "'item' previously freed in part_of_array.freeAll" ]]
    [[ "$output" =~ "part_of_array.zig:11:40)" ]]
    [[ "$output" =~ "called from part_of_array.main" ]]
    [[ "$output" =~ "part_of_array.zig:17:11)" ]]
    [[ "$output" =~ "'item' originally allocated in part_of_array.create" ]]
    [[ "$output" =~ "part_of_array.zig:5:36)" ]]
    [[ "$output" =~ "called from part_of_array.main" ]]
    [[ "$output" =~ "part_of_array.zig:16:40)" ]]
}

@test "reports an error when a loop frees only a part of a longer array" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/longer_array.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in longer_array.main" ]]
    [[ "$output" =~ "longer_array.zig:16:25)" ]]
    [[ "$output" =~ "'item' previously freed in longer_array.main" ]]
    [[ "$output" =~ "longer_array.zig:16:25)" ]]
    [[ "$output" =~ "'item' originally allocated in longer_array.create" ]]
    [[ "$output" =~ "longer_array.zig:5:36)" ]]
    [[ "$output" =~ "called from longer_array.main" ]]
    [[ "$output" =~ "longer_array.zig:12:40)" ]]
}

@test "detects a leak when only the first two elements of a long literal are freed" {
    run compile_and_run "$TEST_CASES/array_elements/sampled/literal_two_freed.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in literal_two_freed.main" ]]
    [[ "$output" =~ "literal_two_freed.zig:17:4)" ]]
    [[ "$output" =~ "allocated in literal_two_freed.create" ]]
    [[ "$output" =~ "literal_two_freed.zig:5:36)" ]]
    [[ "$output" =~ "called from literal_two_freed.main" ]]
    [[ "$output" =~ "literal_two_freed.zig:13:38)" ]]
}

@test "no error when loops fill and free a global array of pointers" {
    run compile_and_run "$TEST_CASES/array_elements/globals/filled_and_freed.zig"
    [ "$status" -eq 0 ]
}

@test "no error when loops fill and free a long global array of pointers" {
    run compile_and_run "$TEST_CASES/array_elements/globals/long_filled_and_freed.zig"
    [ "$status" -eq 0 ]
}

@test "detects a double free when a global array is freed in two loops" {
    run compile_and_run "$TEST_CASES/array_elements/globals/freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in freed_twice.main" ]]
    [[ "$output" =~ "freed_twice.zig:15:41)" ]]
    [[ "$output" =~ "'slot' previously freed in freed_twice.main" ]]
    [[ "$output" =~ "freed_twice.zig:14:41)" ]]
    [[ "$output" =~ "'slot' originally allocated in freed_twice.create" ]]
    [[ "$output" =~ "freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from freed_twice.main" ]]
    [[ "$output" =~ "freed_twice.zig:13:40)" ]]
}

@test "detects a leak when a loop overwrites the pointers in a global array" {
    run compile_and_run "$TEST_CASES/array_elements/globals/overwritten.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in overwritten.main" ]]
    [[ "$output" =~ "overwritten.zig:14:40)" ]]
    [[ "$output" =~ "'slot' allocated in overwritten.create" ]]
    [[ "$output" =~ "overwritten.zig:5:36)" ]]
    [[ "$output" =~ "called from overwritten.main" ]]
    [[ "$output" =~ "overwritten.zig:13:40)" ]]
}

@test "detects the use of an undefined pointer in a global array" {
    run compile_and_run "$TEST_CASES/array_elements/globals/read_undefined.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use of undefined value found in read_undefined.main" ]]
    [[ "$output" =~ "read_undefined.zig:14:9)" ]]
    [[ "$output" =~ "undefined value assigned to 'slot' in" ]]
    [[ "$output" =~ "read_undefined.zig:10:1)" ]]
}

@test "no error when a global array is read at a runtime index" {
    run compile_and_run "$TEST_CASES/array_elements/globals/runtime_index.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a global array of optional pointers is filled and cleared" {
    run compile_and_run "$TEST_CASES/array_elements/globals/optional_slots.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a global array of null pointers is only read" {
    run compile_and_run "$TEST_CASES/array_elements/globals/optional_slots_read.zig"
    [ "$status" -eq 0 ]
}

@test "detects a double free of the pointers in a field of a global" {
    run compile_and_run "$TEST_CASES/array_elements/globals/array_field_freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in array_field_freed_twice.main" ]]
    [[ "$output" =~ "array_field_freed_twice.zig:16:47)" ]]
    [[ "$output" =~ "'slot' previously freed in array_field_freed_twice.main" ]]
    [[ "$output" =~ "array_field_freed_twice.zig:15:47)" ]]
    [[ "$output" =~ "'slot' originally allocated in array_field_freed_twice.create" ]]
    [[ "$output" =~ "array_field_freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from array_field_freed_twice.main" ]]
    [[ "$output" =~ "array_field_freed_twice.zig:14:46)" ]]
}

@test "no error when a part of a global array with a runtime start is read" {
    run compile_and_run "$TEST_CASES/array_elements/globals/tail.zig"
    [ "$status" -eq 0 ]
}

@test "detects a free of a global through a global array" {
    run compile_and_run "$TEST_CASES/array_elements/globals/free_global.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "free of global/comptime memory in free_global.main" ]]
    [[ "$output" =~ "free_global.zig:20:21)" ]]
}

@test "no error when a string table is read at a runtime index" {
    run compile_and_run "$TEST_CASES/array_elements/constants/string_at_index.zig"
    [ "$status" -eq 0 ]
}

@test "no error when looping over a string table" {
    run compile_and_run "$TEST_CASES/array_elements/constants/string_loop.zig"
    [ "$status" -eq 0 ]
}

@test "no error when looping over pointers to the entries of a string table" {
    run compile_and_run "$TEST_CASES/array_elements/constants/string_loop_by_pointer.zig"
    [ "$status" -eq 0 ]
}

@test "no error when reading a string table with 20 entries" {
    run compile_and_run "$TEST_CASES/array_elements/constants/long_string_table.zig"
    [ "$status" -eq 0 ]
}

@test "no error when reading a constant table of structs" {
    run compile_and_run "$TEST_CASES/array_elements/constants/struct_table.zig"
    [ "$status" -eq 0 ]
}

@test "no error when looping over parts of a string table" {
    run compile_and_run "$TEST_CASES/array_elements/constants/string_table_parts.zig"
    [ "$status" -eq 0 ]
}

@test "no error when reading a constant slice of strings" {
    run compile_and_run "$TEST_CASES/array_elements/constants/string_slice.zig"
    [ "$status" -eq 0 ]
}

@test "no error when reading a nested string table" {
    run compile_and_run "$TEST_CASES/array_elements/constants/nested_table.zig"
    [ "$status" -eq 0 ]
}

@test "no error when reading a table of optional strings" {
    run compile_and_run "$TEST_CASES/array_elements/constants/optional_strings.zig"
    [ "$status" -eq 0 ]
}

@test "no error when an optional string is unwrapped at a runtime index" {
    run compile_and_run "$TEST_CASES/array_elements/constants/optional_string_unwrapped.zig"
    [ "$status" -eq 0 ]
}

@test "no error when globals are written through a constant table" {
    run compile_and_run "$TEST_CASES/array_elements/constants/pointers_to_globals.zig"
    [ "$status" -eq 0 ]
}

@test "detects a free of an entry of a string table" {
    run compile_and_run "$TEST_CASES/array_elements/constants/free_entry.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "free of global/comptime memory in free_entry.main" ]]
    [[ "$output" =~ "free_entry.zig:19:18)" ]]
}

@test "no error when a local string array is read at a runtime index" {
    run compile_and_run "$TEST_CASES/array_elements/constants/local_string_at_index.zig"
    [ "$status" -eq 0 ]
}

@test "no error when an element of a global array is stored and freed" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/element_freed.zig"
    [ "$status" -eq 0 ]
}

@test "no error when the first element of a global array is stored and freed" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/first_element_freed.zig"
    [ "$status" -eq 0 ]
}

@test "detects a double free of an element of a global array" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/element_freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in element_freed_twice.main" ]]
    [[ "$output" =~ "element_freed_twice.zig:15:21)" ]]
    [[ "$output" =~ "previously freed in element_freed_twice.main" ]]
    [[ "$output" =~ "element_freed_twice.zig:14:21)" ]]
    [[ "$output" =~ "originally allocated in element_freed_twice.create" ]]
    [[ "$output" =~ "element_freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from element_freed_twice.main" ]]
    [[ "$output" =~ "element_freed_twice.zig:13:21)" ]]
}

@test "detects a leak when an element of a global array is overwritten" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/element_overwritten.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in element_overwritten.main" ]]
    [[ "$output" =~ "element_overwritten.zig:16:4)" ]]
    [[ "$output" =~ "allocated in element_overwritten.create" ]]
    [[ "$output" =~ "element_overwritten.zig:5:36)" ]]
    [[ "$output" =~ "called from element_overwritten.main" ]]
    [[ "$output" =~ "element_overwritten.zig:13:21)" ]]
}

@test "detects a read of an undefined element of a global array" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/element_undefined.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use of undefined value found in element_undefined.main" ]]
    [[ "$output" =~ "element_undefined.zig:15:16)" ]]
    [[ "$output" =~ "undefined value assigned in" ]]
    [[ "$output" =~ "element_undefined.zig:10:1)" ]]
}

@test "detects a use after free of an element that a loop stored" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/use_after_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in use_after_free.main" ]]
    [[ "$output" =~ "use_after_free.zig:15:16)" ]]
    [[ "$output" =~ "freed in use_after_free.main" ]]
    [[ "$output" =~ "use_after_free.zig:14:21)" ]]
    [[ "$output" =~ "'slot' allocated in use_after_free.create" ]]
    [[ "$output" =~ "use_after_free.zig:5:36)" ]]
    [[ "$output" =~ "called from use_after_free.main" ]]
    [[ "$output" =~ "use_after_free.zig:13:40)" ]]
}

@test "detects a double free when a loop frees an element again" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/freed_before_loop.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in freed_before_loop.main" ]]
    [[ "$output" =~ "freed_before_loop.zig:15:40)" ]]
    [[ "$output" =~ "previously freed in freed_before_loop.main" ]]
    [[ "$output" =~ "freed_before_loop.zig:14:21)" ]]
    [[ "$output" =~ "'slot' originally allocated in freed_before_loop.create" ]]
    [[ "$output" =~ "freed_before_loop.zig:5:36)" ]]
    [[ "$output" =~ "called from freed_before_loop.main" ]]
    [[ "$output" =~ "freed_before_loop.zig:13:40)" ]]
}

@test "no error when a freed element of a global array is replaced" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/element_replaced.zig"
    [ "$status" -eq 0 ]
}

@test "detects a double free of an element across functions" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/other_functions.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in other_functions.none" ]]
    [[ "$output" =~ "other_functions.zig:21:40)" ]]
    [[ "$output" =~ "called from other_functions.main" ]]
    [[ "$output" =~ "other_functions.zig:27:8)" ]]
    [[ "$output" =~ "previously freed in other_functions.unset" ]]
    [[ "$output" =~ "other_functions.zig:13:21)" ]]
    [[ "$output" =~ "called from other_functions.main" ]]
    [[ "$output" =~ "other_functions.zig:26:9)" ]]
    [[ "$output" =~ "'slot' originally allocated in other_functions.create" ]]
    [[ "$output" =~ "other_functions.zig:5:36)" ]]
    [[ "$output" =~ "called from other_functions.all" ]]
    [[ "$output" =~ "other_functions.zig:17:40)" ]]
    [[ "$output" =~ "called from other_functions.main" ]]
    [[ "$output" =~ "other_functions.zig:25:7)" ]]
}

@test "detects a use after free through a const pointer to an element" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/const_pointer.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in const_pointer.main" ]]
    [[ "$output" =~ "const_pointer.zig:16:4)" ]]
    [[ "$output" =~ "freed in const_pointer.main" ]]
    [[ "$output" =~ "const_pointer.zig:15:21)" ]]
    [[ "$output" =~ "allocated in const_pointer.create" ]]
    [[ "$output" =~ "const_pointer.zig:5:36)" ]]
    [[ "$output" =~ "called from const_pointer.main" ]]
    [[ "$output" =~ "const_pointer.zig:13:21)" ]]
}

@test "no error when a global array is freed through a const pointer" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/const_array_pointer.zig"
    [ "$status" -eq 0 ]
}

@test "detects a double free of an element of a long global array" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/long_freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in long_freed_twice.main" ]]
    [[ "$output" =~ "long_freed_twice.zig:15:40)" ]]
    [[ "$output" =~ "previously freed in long_freed_twice.main" ]]
    [[ "$output" =~ "long_freed_twice.zig:14:21)" ]]
    [[ "$output" =~ "'slot' originally allocated in long_freed_twice.create" ]]
    [[ "$output" =~ "long_freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from long_freed_twice.main" ]]
    [[ "$output" =~ "long_freed_twice.zig:13:40)" ]]
}

@test "no error when a global byte array is written at a constant index" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/bytes.zig"
    [ "$status" -eq 0 ]
}

@test "detects a double free of a field of a struct in a global array" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/struct_element_freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in struct_element_freed_twice.main" ]]
    [[ "$output" =~ "struct_element_freed_twice.zig:16:46)" ]]
    [[ "$output" =~ "previously freed in struct_element_freed_twice.main" ]]
    [[ "$output" =~ "struct_element_freed_twice.zig:15:21)" ]]
    [[ "$output" =~ "'holder.item' originally allocated in struct_element_freed_twice.create" ]]
    [[ "$output" =~ "struct_element_freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from struct_element_freed_twice.main" ]]
    [[ "$output" =~ "struct_element_freed_twice.zig:14:49)" ]]
}

@test "detects a double free of an element of an array in a global struct" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/array_in_struct_freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in array_in_struct_freed_twice.main" ]]
    [[ "$output" =~ "array_in_struct_freed_twice.zig:16:47)" ]]
    [[ "$output" =~ "previously freed in array_in_struct_freed_twice.main" ]]
    [[ "$output" =~ "array_in_struct_freed_twice.zig:15:21)" ]]
    [[ "$output" =~ "'item' originally allocated in array_in_struct_freed_twice.create" ]]
    [[ "$output" =~ "array_in_struct_freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from array_in_struct_freed_twice.main" ]]
    [[ "$output" =~ "array_in_struct_freed_twice.zig:14:47)" ]]
}

@test "detects a double free of a nested field of a global struct" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/nested_field_freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in nested_field_freed_twice.main" ]]
    [[ "$output" =~ "nested_field_freed_twice.zig:17:21)" ]]
    [[ "$output" =~ "previously freed in nested_field_freed_twice.main" ]]
    [[ "$output" =~ "nested_field_freed_twice.zig:16:21)" ]]
    [[ "$output" =~ "originally allocated in nested_field_freed_twice.create" ]]
    [[ "$output" =~ "nested_field_freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from nested_field_freed_twice.main" ]]
    [[ "$output" =~ "nested_field_freed_twice.zig:15:29)" ]]
}

@test "detects a double free of an element of a nested global array" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/grid_freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in grid_freed_twice.main" ]]
    [[ "$output" =~ "grid_freed_twice.zig:17:21)" ]]
    [[ "$output" =~ "previously freed in grid_freed_twice.main" ]]
    [[ "$output" =~ "grid_freed_twice.zig:16:21)" ]]
    [[ "$output" =~ "'slot' originally allocated in grid_freed_twice.create" ]]
    [[ "$output" =~ "grid_freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from grid_freed_twice.main" ]]
    [[ "$output" =~ "grid_freed_twice.zig:14:23)" ]]
}

@test "no error when elements of a nested global array are freed" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/grid.zig"
    [ "$status" -eq 0 ]
}

@test "detects a pointer to stack memory in an element of a global array" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/stack_escape.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "stack pointer escape in stack_escape.set" ]]
    [[ "$output" =~ "stack_escape.zig:14:9)" ]]
    [[ "$output" =~ "called from stack_escape.main" ]]
    [[ "$output" =~ "stack_escape.zig:18:7)" ]]
    [[ "$output" =~ "pointer was for local variable 'value' in stack_escape.set" ]]
    [[ "$output" =~ "stack_escape.zig:13:4)" ]]
    [[ "$output" =~ "called from stack_escape.main" ]]
    [[ "$output" =~ "stack_escape.zig:18:7)" ]]
}

@test "no error when a global array is passed as a slice" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/slice_argument.zig"
    [ "$status" -eq 0 ]
}

@test "detects a double free through a slice of a global array" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/slice_argument_freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in slice_argument_freed_twice.clear" ]]
    [[ "$output" =~ "slice_argument_freed_twice.zig:17:40)" ]]
    [[ "$output" =~ "called from slice_argument_freed_twice.main" ]]
    [[ "$output" =~ "slice_argument_freed_twice.zig:23:9)" ]]
    [[ "$output" =~ "'item' previously freed in slice_argument_freed_twice.clear" ]]
    [[ "$output" =~ "slice_argument_freed_twice.zig:17:40)" ]]
    [[ "$output" =~ "called from slice_argument_freed_twice.main" ]]
    [[ "$output" =~ "slice_argument_freed_twice.zig:22:9)" ]]
    [[ "$output" =~ "'item' originally allocated in slice_argument_freed_twice.create" ]]
    [[ "$output" =~ "slice_argument_freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from slice_argument_freed_twice.fill" ]]
    [[ "$output" =~ "slice_argument_freed_twice.zig:13:39)" ]]
    [[ "$output" =~ "called from slice_argument_freed_twice.main" ]]
    [[ "$output" =~ "slice_argument_freed_twice.zig:21:8)" ]]
}

@test "detects a leak when a slice of a global array is filled again" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/slice_argument_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in slice_argument_leak.fill" ]]
    [[ "$output" =~ "slice_argument_leak.zig:13:39)" ]]
    [[ "$output" =~ "called from slice_argument_leak.main" ]]
    [[ "$output" =~ "slice_argument_leak.zig:22:8)" ]]
    [[ "$output" =~ "'item' allocated in slice_argument_leak.create" ]]
    [[ "$output" =~ "slice_argument_leak.zig:5:36)" ]]
    [[ "$output" =~ "called from slice_argument_leak.fill" ]]
    [[ "$output" =~ "slice_argument_leak.zig:13:39)" ]]
    [[ "$output" =~ "called from slice_argument_leak.main" ]]
    [[ "$output" =~ "slice_argument_leak.zig:21:8)" ]]
}

@test "detects a double free through a constant slice of a global array" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/constant_slice_freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in constant_slice_freed_twice.main" ]]
    [[ "$output" =~ "constant_slice_freed_twice.zig:16:21)" ]]
    [[ "$output" =~ "'slot' previously freed in constant_slice_freed_twice.main" ]]
    [[ "$output" =~ "constant_slice_freed_twice.zig:15:40)" ]]
    [[ "$output" =~ "'slot' originally allocated in constant_slice_freed_twice.create" ]]
    [[ "$output" =~ "constant_slice_freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from constant_slice_freed_twice.main" ]]
    [[ "$output" =~ "constant_slice_freed_twice.zig:14:37)" ]]
}

@test "detects a use after free of an element freed through a slice of the first ones" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/slice_of_first_elements.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in slice_of_first_elements.main" ]]
    [[ "$output" =~ "slice_of_first_elements.zig:23:23)" ]]
    [[ "$output" =~ "'item' freed in slice_of_first_elements.clear" ]]
    [[ "$output" =~ "slice_of_first_elements.zig:17:40)" ]]
    [[ "$output" =~ "called from slice_of_first_elements.main" ]]
    [[ "$output" =~ "slice_of_first_elements.zig:22:9)" ]]
    [[ "$output" =~ "'item' allocated in slice_of_first_elements.create" ]]
    [[ "$output" =~ "slice_of_first_elements.zig:5:36)" ]]
    [[ "$output" =~ "called from slice_of_first_elements.fill" ]]
    [[ "$output" =~ "slice_of_first_elements.zig:13:39)" ]]
    [[ "$output" =~ "called from slice_of_first_elements.main" ]]
    [[ "$output" =~ "slice_of_first_elements.zig:21:8)" ]]
}

@test "detects a leak after reading a slice from the middle of a global array" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/slice_from_the_middle.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in slice_from_the_middle.main" ]]
    [[ "$output" =~ "slice_from_the_middle.zig:17:4)" ]]
    [[ "$output" =~ "'slot' allocated in slice_from_the_middle.create" ]]
    [[ "$output" =~ "slice_from_the_middle.zig:5:36)" ]]
    [[ "$output" =~ "called from slice_from_the_middle.main" ]]
    [[ "$output" =~ "slice_from_the_middle.zig:13:40)" ]]
}

@test "no error when a long global array is passed as a slice" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/long_slice_argument.zig"
    [ "$status" -eq 0 ]
}

@test "no error when an array in a global struct is passed as a slice" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/array_in_struct_as_slice.zig"
    [ "$status" -eq 0 ]
}

@test "detects a double free of an element in a global extern struct" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/extern_struct.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in extern_struct.main" ]]
    [[ "$output" =~ "extern_struct.zig:16:21)" ]]
    [[ "$output" =~ "previously freed in extern_struct.main" ]]
    [[ "$output" =~ "extern_struct.zig:15:21)" ]]
    [[ "$output" =~ "originally allocated in extern_struct.create" ]]
    [[ "$output" =~ "extern_struct.zig:5:36)" ]]
    [[ "$output" =~ "called from extern_struct.main" ]]
    [[ "$output" =~ "extern_struct.zig:14:26)" ]]
}

@test "no error when printing to a global buffer" {
    run compile_and_run "$TEST_CASES/array_elements/global_parts/print_to_buffer.zig"
    [ "$status" -eq 0 ]
}

@test "detects double free after skipping null elements of a slice with a runtime length" {
    run compile_and_run "$TEST_CASES/array_elements/continue_double_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in continue_double_free.main" ]]
    [[ "$output" =~ "continue_double_free.zig:16:25)" ]]
    [[ "$output" =~ "'pointer' previously freed in continue_double_free.main" ]]
    [[ "$output" =~ "continue_double_free.zig:15:25)" ]]
    [[ "$output" =~ "originally allocated in continue_double_free.main" ]]
    [[ "$output" =~ "continue_double_free.zig:5:34)" ]]
}
