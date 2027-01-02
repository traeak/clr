#!/usr/bin/env bats

load test_helper

# Loops that set every element of an array, and loops that only seem to

@test "no error after a loop that fills an array" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/fill_plain.zig"
    [ "$status" -eq 0 ]
}

@test "no error after a loop that fills an array with its index" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/fill_all.zig"
    [ "$status" -eq 0 ]
}

@test "no error after a loop that fills a large array" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/fill_large.zig"
    [ "$status" -eq 0 ]
}

@test "no error after a loop over a range that fills an array" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/fill_index.zig"
    [ "$status" -eq 0 ]
}

@test "no error after a function that fills an array" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/fill_by_function.zig"
    [ "$status" -eq 0 ]
}

@test "no error after nested loops that fill an array of arrays" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/fill_nested.zig"
    [ "$status" -eq 0 ]
}

@test "no error after a loop that fills an array from bytes" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/fill_from_bytes.zig"
    [ "$status" -eq 0 ]
}

@test "no error after a method that fills an array in a struct" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/fill_field.zig"
    [ "$status" -eq 0 ]
}

@test "detects use of undefined memory after a loop that skips some elements" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/skip_some.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in skip_some.main" ]]
    [[ "$output" =~ "skip_some.zig:12:" ]]
    [[ "$output" =~ "'x' was set to undefined in skip_some.main" ]] || [[ "$output" =~ "undefined value assigned to 'x' in skip_some.main" ]]
    [[ "$output" =~ "skip_some.zig:7:4)" ]]
}

@test "detects use of undefined memory after a loop that can end early" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/break_early.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in break_early.main" ]]
    [[ "$output" =~ "break_early.zig:12:" ]]
    [[ "$output" =~ "was set to undefined in break_early.main" ]]
    [[ "$output" =~ "break_early.zig:7:4)" ]]
}

@test "detects use of undefined memory after a loop over a part of an array" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/part_only.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in part_only.main" ]]
    [[ "$output" =~ "part_only.zig:4:" ]]
    [[ "$output" =~ "'x' was set to undefined in part_only.main" ]] || [[ "$output" =~ "undefined value assigned to 'x' in part_only.main" ]]
    [[ "$output" =~ "part_only.zig:2:4)" ]]
}

@test "detects use of undefined memory after a loop over a part with a runtime length" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/runtime_len.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in runtime_len.main" ]]
    [[ "$output" =~ "runtime_len.zig:6:" ]]
    [[ "$output" =~ "'x' was set to undefined in runtime_len.main" ]] || [[ "$output" =~ "undefined value assigned to 'x' in runtime_len.main" ]]
    [[ "$output" =~ "runtime_len.zig:4:4)" ]]
}

@test "detects use of undefined memory after a loop that only sets the first element" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/same_element.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in same_element.main" ]]
    [[ "$output" =~ "same_element.zig:4:" ]]
    [[ "$output" =~ "'x' was set to undefined in same_element.main" ]] || [[ "$output" =~ "undefined value assigned to 'x' in same_element.main" ]]
    [[ "$output" =~ "same_element.zig:2:4)" ]]
}

@test "detects use of undefined memory after a loop that sets half of the elements" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/other_index.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in other_index.main" ]]
    [[ "$output" =~ "other_index.zig:4:" ]]
    [[ "$output" =~ "'x' was set to undefined in other_index.main" ]] || [[ "$output" =~ "undefined value assigned to 'x' in other_index.main" ]]
    [[ "$output" =~ "other_index.zig:2:4)" ]]
}

@test "detects use of undefined memory after a loop that sets one element through a pointer" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/pointer_to_element.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in pointer_to_element.main" ]]
    [[ "$output" =~ "pointer_to_element.zig:5:" ]]
    [[ "$output" =~ "was set to undefined in pointer_to_element.main" ]]
    [[ "$output" =~ "pointer_to_element.zig:2:4)" ]]
}

@test "detects use of undefined memory after a loop that ends before the array does" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/larger_array.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in larger_array.main" ]]
    [[ "$output" =~ "larger_array.zig:4:" ]]
    [[ "$output" =~ "'x' was set to undefined in larger_array.main" ]] || [[ "$output" =~ "undefined value assigned to 'x' in larger_array.main" ]]
    [[ "$output" =~ "larger_array.zig:2:4)" ]]
}

@test "detects use of undefined memory after a loop that calls a function that sets one element" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/partly_by_function.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in partly_by_function.main" ]]
    [[ "$output" =~ "partly_by_function.zig:8:" ]]
    [[ "$output" =~ "'x' was set to undefined in partly_by_function.main" ]] || [[ "$output" =~ "undefined value assigned to 'x' in partly_by_function.main" ]]
    [[ "$output" =~ "partly_by_function.zig:6:4)" ]]
}

@test "detects use of undefined memory after a loop that sets a part of an array with memset" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/partly_by_memset.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in partly_by_memset.main" ]]
    [[ "$output" =~ "partly_by_memset.zig:4:" ]]
    [[ "$output" =~ "'x' was set to undefined in partly_by_memset.main" ]] || [[ "$output" =~ "undefined value assigned to 'x' in partly_by_memset.main" ]]
    [[ "$output" =~ "partly_by_memset.zig:2:4)" ]]
}

@test "detects use of undefined memory of a field that a loop over structs does not set" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/one_field.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in one_field.main" ]]
    [[ "$output" =~ "one_field.zig:6:" ]]
    [[ "$output" =~ "'points' was set to undefined in one_field.main" ]] || [[ "$output" =~ "undefined value assigned to 'points' in one_field.main" ]]
    [[ "$output" =~ "one_field.zig:4:4)" ]]
}

@test "detects use of undefined memory after nested loops that leave out some rows" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/outer_not_whole.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in outer_not_whole.main" ]]
    [[ "$output" =~ "outer_not_whole.zig:6:" ]]
    [[ "$output" =~ "'rows' was set to undefined in outer_not_whole.main" ]] || [[ "$output" =~ "undefined value assigned to 'rows' in outer_not_whole.main" ]]
    [[ "$output" =~ "outer_not_whole.zig:2:4)" ]]
}

@test "detects use of undefined memory after a loop that sets the diagonal" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/diagonal.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in diagonal.main" ]]
    [[ "$output" =~ "diagonal.zig:4:" ]]
    [[ "$output" =~ "was set to undefined in diagonal.main" ]] || [[ "$output" =~ "undefined value assigned to 'rows' in diagonal.main" ]]
    [[ "$output" =~ "diagonal.zig:2:4)" ]]
}

@test "detects use of undefined memory after a function that sets one element in a loop" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/element_argument.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in element_argument.main" ]]
    [[ "$output" =~ "element_argument.zig:8:" ]]
    [[ "$output" =~ "was set to undefined in element_argument.main" ]] || [[ "$output" =~ "undefined value assigned to 'x' in element_argument.main" ]]
    [[ "$output" =~ "element_argument.zig:6:4)" ]]
}

@test "no error after a loop that fills an array with one of two values" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/fill_choice.zig"
    [ "$status" -eq 0 ]
}

@test "detects use of undefined memory after nested loops that skip the rest of a row" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/skip_rows.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in skip_rows.main" ]]
    [[ "$output" =~ "skip_rows.zig:15:" ]]
    [[ "$output" =~ "was set to undefined in skip_rows.main" ]] || [[ "$output" =~ "undefined value assigned to 'rows' in skip_rows.main" ]]
    [[ "$output" =~ "skip_rows.zig:8:4)" ]]
}

@test "detects use of undefined memory after a loop that sets rows through a changing pointer" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/changed_pointer.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in changed_pointer.main" ]]
    [[ "$output" =~ "changed_pointer.zig:10:" ]]
    [[ "$output" =~ "was set to undefined in changed_pointer.main" ]] || [[ "$output" =~ "undefined value assigned to 'rows' in changed_pointer.main" ]]
    [[ "$output" =~ "changed_pointer.zig:4:4)" ]]
}

@test "detects use of undefined memory after a loop that can end after setting an element" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/break_after.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in break_after.main" ]]
    [[ "$output" =~ "break_after.zig:12:" ]]
    [[ "$output" =~ "break_after.zig:7:4)" ]]
}

@test "detects use of undefined memory after a function that can return while it fills an array" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/return_after.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in return_after.main" ]]
    [[ "$output" =~ "return_after.zig:15:" ]]
    [[ "$output" =~ "return_after.zig:13:4)" ]]
}

@test "detects use of undefined memory after nested loops that can end after setting an element" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/break_outer.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in break_outer.main" ]]
    [[ "$output" =~ "break_outer.zig:14:" ]]
    [[ "$output" =~ "break_outer.zig:7:4)" ]]
}

@test "detects use of undefined memory after a function that fills a part of an array" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/part_argument.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in part_argument.main" ]]
    [[ "$output" =~ "part_argument.zig:7:" ]]
    [[ "$output" =~ "part_argument.zig:5:4)" ]]
}

@test "detects use of undefined memory after a function that fills one row" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/row_argument.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in row_argument.main" ]]
    [[ "$output" =~ "row_argument.zig:7:" ]]
    [[ "$output" =~ "row_argument.zig:5:4)" ]]
}

@test "detects use of undefined memory after a method that fills the array of one element" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/struct_argument.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in struct_argument.main" ]]
    [[ "$output" =~ "struct_argument.zig:10:" ]]
    [[ "$output" =~ "struct_argument.zig:8:4)" ]]
}

@test "detects use of undefined memory of a global after a loop that calls a function that sets one element" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/global_call.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in global_call.main" ]]
    [[ "$output" =~ "global_call.zig:7:" ]]
}

@test "detects use of undefined memory after a block that can end before the loop that fills an array" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/after_skip.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in after_skip.main" ]]
    [[ "$output" =~ "after_skip.zig:12:" ]]
    [[ "$output" =~ "after_skip.zig:7:4)" ]]
}

@test "detects use of undefined memory after a loop that only sets the first half" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/cond_counter.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in cond_counter.main" ]]
    [[ "$output" =~ "cond_counter.zig:6:" ]]
    [[ "$output" =~ "cond_counter.zig:2:4)" ]]
}

@test "detects use of undefined memory after a loop that ends in the middle" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/break_counter.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in break_counter.main" ]]
    [[ "$output" =~ "break_counter.zig:7:" ]]
    [[ "$output" =~ "break_counter.zig:2:4)" ]]
}

@test "detects use of undefined memory after a loop that passes a struct with a pointer to the array" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/held_pointer.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in held_pointer.main" ]]
    [[ "$output" =~ "held_pointer.zig:11:" ]]
    [[ "$output" =~ "held_pointer.zig:8:4)" ]]
}

@test "no error after a function that fills an array passed as a full slice" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/fill_full_slice.zig"
    [ "$status" -eq 0 ]
}

@test "detects use of undefined memory after a function that fills the last part of an array" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/last_part_argument.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in last_part_argument.main" ]]
    [[ "$output" =~ "last_part_argument.zig:7:" ]]
    [[ "$output" =~ "last_part_argument.zig:5:4)" ]]
}

@test "detects use of undefined memory after a function that fills one row passed as a slice" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/row_slice_argument.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in row_slice_argument.main" ]]
    [[ "$output" =~ "row_slice_argument.zig:7:" ]]
    [[ "$output" =~ "row_slice_argument.zig:5:4)" ]]
}

@test "no error after a loop that fills an array with clamped quotients" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/fill_clamped.zig"
    [ "$status" -eq 0 ]
}

@test "no error after a loop that fills a local array with values from try" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/fill_with_try.zig"
    [ "$status" -eq 0 ]
}

@test "detects use of undefined memory after a function that fails while it fills an array" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/try_argument.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in try_argument.main" ]]
    [[ "$output" =~ "try_argument.zig:11:" ]]
    [[ "$output" =~ "try_argument.zig:9:4)" ]]
}

@test "detects use of undefined memory after an inline function that fails while it fills an array" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/try_inline.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in try_inline.main" ]]
    [[ "$output" =~ "try_inline.zig:11:" ]]
    [[ "$output" =~ "try_inline.zig:9:4)" ]]
}

@test "detects use of undefined memory of a struct after a loop that calls a method that fills a part of it" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/struct_with_array_argument.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in struct_with_array_argument.main" ]]
    [[ "$output" =~ "struct_with_array_argument.zig:15:" ]]
    [[ "$output" =~ "struct_with_array_argument.zig:11:4)" ]]
}

@test "no error after a loop in a switch that fills an array" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/fill_in_switch.zig"
    [ "$status" -eq 0 ]
}

@test "detects use of undefined memory after a loop with a switch that skips some elements" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/switch_skips.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in switch_skips.fill" ]]
    [[ "$output" =~ "switch_skips.zig:10:" ]]
    [[ "$output" =~ "switch_skips.zig:2:4)" ]]
}

@test "detects use of undefined memory after a loop in a switch that fills a part of an array" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/part_in_switch.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in part_in_switch.read" ]]
    [[ "$output" =~ "part_in_switch.zig:9:" ]]
    [[ "$output" =~ "part_in_switch.zig:2:4)" ]]
}

@test "detects use of undefined memory after a switch that only fills an array in one case" {
    run compile_and_run "$TEST_CASES/undefined/filled_arrays/only_one_case.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in only_one_case.read" ]]
    [[ "$output" =~ "only_one_case.zig:9:" ]]
    [[ "$output" =~ "only_one_case.zig:2:4)" ]]
}
