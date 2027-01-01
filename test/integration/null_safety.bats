#!/usr/bin/env bats

load test_helper

@test "detects unwrap of null-initialized optional" {
    run compile_and_run "$TEST_CASES/null_safety/unchecked_unwrap.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "optional unwrap of known null" ]]
    [[ "$output" =~ "unchecked_unwrap.main" ]]
    [[ "$output" =~ "unchecked_unwrap.zig:4:" ]]
}

@test "no error when optional is null-checked before unwrap" {
    run compile_and_run "$TEST_CASES/null_safety/checked_unwrap.zig"
    [ "$status" -eq 0 ]
}

@test "no error when optional is comptime known non-null" {
    run compile_and_run "$TEST_CASES/null_safety/comptime_optional.zig"
    [ "$status" -eq 0 ]
}

@test "no error when using is_null check in else branch" {
    run compile_and_run "$TEST_CASES/null_safety/checked_with_is_null.zig"
    [ "$status" -eq 0 ]
}

@test "no error when optional is assigned non-null value" {
    run compile_and_run "$TEST_CASES/null_safety/assigned_non_null.zig"
    [ "$status" -eq 0 ]
}

@test "detects unwrap of known null value" {
    run compile_and_run "$TEST_CASES/null_safety/assigned_null.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "optional unwrap of known null" ]]
    [[ "$output" =~ "assigned_null.main" ]]
    [[ "$output" =~ "assigned_null.zig:4:" ]]
}

@test "detects unwrap of ambiguous optional" {
    run compile_and_run "$TEST_CASES/null_safety/ambiguous_unwrap.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "unchecked optional unwrap" ]]
    [[ "$output" =~ "ambiguous_unwrap.main" ]]
    [[ "$output" =~ "ambiguous_unwrap.zig:8:" ]]
}

# =============================================================================
# Global optional tests
# =============================================================================

@test "detects unwrap of null-initialized global optional" {
    run compile_and_run "$TEST_CASES/null_safety/globals/globals_unchecked_unwrap.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "optional unwrap of known null" ]]
    [[ "$output" =~ "unchecked_unwrap.unwrap_global" ]]
}

@test "no error when global optional is null-checked before unwrap" {
    run compile_and_run "$TEST_CASES/null_safety/globals/globals_checked_unwrap.zig"
    [ "$status" -eq 0 ]
}

@test "no error when global optional is assigned non-null before unwrap" {
    run compile_and_run "$TEST_CASES/null_safety/globals/globals_assigned_non_null.zig"
    [ "$status" -eq 0 ]
}

# =============================================================================
# Cleanup issue tests
# =============================================================================

@test "optional_payload_ptr tracks through pointer modification" {
    run compile_and_run "$TEST_CASES/null_safety/optional_payload_ptr.zig"
    [ "$status" -eq 0 ]
}

@test "no false positive for unwrapping a global that every branch sets" {
    run compile_and_run "$TEST_CASES/null_safety/globals/global_branch_store.zig"
    [ "$status" -eq 0 ]
}

# =============================================================================
# Known null: branches that can't run
# =============================================================================

@test "no error in a branch that needs a value from a function returning null" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/returned_null.zig"
    [ "$status" -eq 0 ]
}

@test "no error in a branch that needs a value from a null variable" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/null_variable.zig"
    [ "$status" -eq 0 ]
}

@test "no error in a loop over a variable set from a null variable" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/stored_null.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a known null leaves the function" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/orelse_leaves.zig"
    [ "$status" -eq 0 ]
}

@test "null in one array element does not make the others null" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/array_other_element_null.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a known null skips the code after the check" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/orelse_continue.zig"
    [ "$status" -eq 0 ]
}

@test "detects a known null reaching unreachable" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/orelse_unreachable.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "optional unwrap of known null in orelse_unreachable.main" ]]
    [[ "$output" =~ "orelse_unreachable.zig:8:" ]]
    [[ "$output" =~ "optional set to null in orelse_unreachable.f" ]]
    [[ "$output" =~ "orelse_unreachable.zig:4:" ]]
}

@test "detects double free through an array with a null element" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/array_double_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in array_double_free.main" ]]
    [[ "$output" =~ "array_double_free.zig:12:" ]]
    [[ "$output" =~ "previously freed in array_double_free.main" ]]
    [[ "$output" =~ "array_double_free.zig:11:" ]]
}

@test "no error for a null in an array literal" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/array_literal_null.zig"
    [ "$status" -eq 0 ]
}

@test "no error for a null in a struct literal" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/struct_literal_null.zig"
    [ "$status" -eq 0 ]
}

@test "no error if all fields of a constant are null" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/struct_all_null.zig"
    [ "$status" -eq 0 ]
}

@test "detects unwrapping a later field of a constant whose fields are all null" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/struct_all_null_unwrapped.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "optional unwrap of known null" ]]
    [[ "$output" =~ "in struct_all_null_unwrapped.main" ]]
    [[ "$output" =~ "struct_all_null_unwrapped.zig:6:" ]]
}

@test "detects double free of an element next to a null in an array literal" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/array_literal_double_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in array_literal_double_free.main" ]]
    [[ "$output" =~ "array_literal_double_free.zig:12:" ]]
    [[ "$output" =~ "previously freed in array_literal_double_free.main" ]]
    [[ "$output" =~ "array_literal_double_free.zig:10:" ]]
    [[ "$output" =~ "originally allocated in array_literal_double_free.main" ]]
    [[ "$output" =~ "array_literal_double_free.zig:6:" ]]
}

@test "detects double free through a field that was null in the literal" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/struct_literal_set_later.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in struct_literal_set_later.main" ]]
    [[ "$output" =~ "struct_literal_set_later.zig:19:" ]]
    [[ "$output" =~ "previously freed in struct_literal_set_later.main" ]]
    [[ "$output" =~ "struct_literal_set_later.zig:18:" ]]
    [[ "$output" =~ "originally allocated in struct_literal_set_later.main" ]]
    [[ "$output" =~ "struct_literal_set_later.zig:15:" ]]
}

@test "detects double free through a field of an array with a null element" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/array_field_double_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in array_field_double_free.main" ]]
    [[ "$output" =~ "array_field_double_free.zig:14:" ]]
    [[ "$output" =~ "previously freed in array_field_double_free.main" ]]
    [[ "$output" =~ "array_field_double_free.zig:13:" ]]
}

@test "detects double free after a pointer moves to a null optional" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/retargeted_pointer_double_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in retargeted_pointer_double_free.main" ]]
    [[ "$output" =~ "retargeted_pointer_double_free.zig:15:" ]]
    [[ "$output" =~ "previously freed in retargeted_pointer_double_free.main" ]]
    [[ "$output" =~ "retargeted_pointer_double_free.zig:14:" ]]
}

@test "detects double free through a pointer to one of two optionals" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/ambiguous_load_double_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in ambiguous_load_double_free.main" ]]
    [[ "$output" =~ "ambiguous_load_double_free.zig:15:" ]]
    [[ "$output" =~ "previously freed in ambiguous_load_double_free.main" ]]
    [[ "$output" =~ "ambiguous_load_double_free.zig:14:" ]]
}

@test "detects double free after a store to one of two null optionals" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/ambiguous_store.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in ambiguous_store.main" ]]
    [[ "$output" =~ "ambiguous_store.zig:16:" ]]
    [[ "$output" =~ "previously freed in ambiguous_store.main" ]]
    [[ "$output" =~ "ambiguous_store.zig:15:" ]]
}

@test "detects double free after an atomic store to a null optional" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/atomic_store.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in atomic_store.main" ]]
    [[ "$output" =~ "atomic_store.zig:12:" ]]
    [[ "$output" =~ "previously freed in atomic_store.main" ]]
    [[ "$output" =~ "atomic_store.zig:11:" ]]
}

@test "detects double free after a compare-exchange on a null optional" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/atomic_exchange.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in atomic_exchange.main" ]]
    [[ "$output" =~ "atomic_exchange.zig:12:" ]]
    [[ "$output" =~ "previously freed in atomic_exchange.main" ]]
    [[ "$output" =~ "atomic_exchange.zig:11:" ]]
}

@test "detects double free after memcpy over null optionals" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/memcpy_array.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in memcpy_array.main" ]]
    [[ "$output" =~ "memcpy_array.zig:14:" ]]
    [[ "$output" =~ "previously freed in memcpy_array.main" ]]
    [[ "$output" =~ "memcpy_array.zig:13:" ]]
}

@test "detects double free after an extern function may set a null optional" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/extern_call.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in extern_call.main" ]]
    [[ "$output" =~ "extern_call.zig:14:" ]]
    [[ "$output" =~ "previously freed in extern_call.main" ]]
    [[ "$output" =~ "extern_call.zig:13:" ]]
}

@test "detects double free when a function returns null or a function pointer" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/returned_function.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in returned_function.main" ]]
    [[ "$output" =~ "returned_function.zig:18:" ]]
    [[ "$output" =~ "previously freed in returned_function.main" ]]
    [[ "$output" =~ "returned_function.zig:17:" ]]
}

@test "detects unchecked unwrap of an optional that one branch sets" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/ambiguous_at_runtime.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "unchecked optional unwrap in ambiguous_at_runtime.main" ]]
    [[ "$output" =~ "ambiguous_at_runtime.zig:7:" ]]
}

# =============================================================================
# Optionals that can't be null
# =============================================================================

@test "no error when memory is freed through an optional copy of its pointer" {
    run compile_and_run "$TEST_CASES/null_safety/known_non_null/optional_from_pointer.zig"
    [ "$status" -eq 0 ]
}

@test "no error when memory is freed through an optional variable" {
    run compile_and_run "$TEST_CASES/null_safety/known_non_null/optional_variable.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a slice is freed through an optional" {
    run compile_and_run "$TEST_CASES/null_safety/known_non_null/optional_slice.zig"
    [ "$status" -eq 0 ]
}

@test "no error when memory is freed through an optional field" {
    run compile_and_run "$TEST_CASES/null_safety/known_non_null/optional_field.zig"
    [ "$status" -eq 0 ]
}

@test "no error when memory is freed through an optional parameter" {
    run compile_and_run "$TEST_CASES/null_safety/known_non_null/optional_argument.zig"
    [ "$status" -eq 0 ]
}

@test "no error when memory is freed through optional array elements" {
    run compile_and_run "$TEST_CASES/null_safety/known_non_null/array_element.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a while loop frees an optional and sets it to null" {
    run compile_and_run "$TEST_CASES/null_safety/known_non_null/while_until_null.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a while loop over a non-null optional breaks" {
    run compile_and_run "$TEST_CASES/null_safety/known_non_null/while_with_break.zig"
    [ "$status" -eq 0 ]
}

@test "no error when the body of a while loop over an optional returns" {
    run compile_and_run "$TEST_CASES/null_safety/known_non_null/while_body_returns.zig"
    [ "$status" -eq 0 ]
}

@test "no error when the branch for a non-null optional returns" {
    run compile_and_run "$TEST_CASES/null_safety/known_non_null/value_branch_returns.zig"
    [ "$status" -eq 0 ]
}

@test "detects leak of memory that an optional refers to" {
    run compile_and_run "$TEST_CASES/null_safety/known_non_null/leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in leak.main" ]]
    [[ "$output" =~ "leak.zig:14:4)" ]]
    [[ "$output" =~ "allocated in leak.create" ]]
    [[ "$output" =~ "leak.zig:5:36)" ]]
    [[ "$output" =~ "called from leak.main" ]]
    [[ "$output" =~ "leak.zig:11:26)" ]]
}

@test "detects double free on the null path of a C pointer" {
    run compile_and_run "$TEST_CASES/null_safety/known_non_null/c_pointer.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in c_pointer.read" ]]
    [[ "$output" =~ "c_pointer.zig:15:21)" ]]
    [[ "$output" =~ "called from c_pointer.main" ]]
    [[ "$output" =~ "c_pointer.zig:20:15)" ]]
    [[ "$output" =~ "'other' previously freed in c_pointer.read" ]]
    [[ "$output" =~ "c_pointer.zig:14:21)" ]]
    [[ "$output" =~ "originally allocated in c_pointer.create" ]]
    [[ "$output" =~ "c_pointer.zig:5:36)" ]]
}

@test "detects leak when an optional may have been set to null by a function" {
    run compile_and_run "$TEST_CASES/null_safety/known_non_null/reassigned.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in reassigned.main" ]]
    [[ "$output" =~ "reassigned.zig:25:4)" ]]
    [[ "$output" =~ "allocated in reassigned.create" ]]
    [[ "$output" =~ "reassigned.zig:5:36)" ]]
    [[ "$output" =~ "called from reassigned.main" ]]
    [[ "$output" =~ "reassigned.zig:21:26)" ]]
}

@test "detects leak when one branch sets an optional to null" {
    run compile_and_run "$TEST_CASES/null_safety/known_non_null/null_in_one_branch.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in null_in_one_branch.main" ]]
    [[ "$output" =~ "null_in_one_branch.zig:21:4)" ]]
    [[ "$output" =~ "allocated in null_in_one_branch.create" ]]
    [[ "$output" =~ "null_in_one_branch.zig:5:36)" ]]
    [[ "$output" =~ "called from null_in_one_branch.main" ]]
    [[ "$output" =~ "null_in_one_branch.zig:17:26)" ]]
}

@test "detects leak when an optional may have been set to null through a pointer" {
    run compile_and_run "$TEST_CASES/null_safety/known_non_null/null_through_either_pointer.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in null_through_either_pointer.main" ]]
    [[ "$output" =~ "null_through_either_pointer.zig:23:4)" ]]
    [[ "$output" =~ "allocated in null_through_either_pointer.create" ]]
    [[ "$output" =~ "null_through_either_pointer.zig:5:36)" ]]
    [[ "$output" =~ "called from null_through_either_pointer.main" ]]
    [[ "$output" =~ "null_through_either_pointer.zig:17:26)" ]]
}

@test "detects leak when any element may have been set to null" {
    run compile_and_run "$TEST_CASES/null_safety/known_non_null/null_element_at_runtime_index.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in null_element_at_runtime_index.main" ]]
    [[ "$output" =~ "null_element_at_runtime_index.zig:17:4)" ]]
    [[ "$output" =~ "allocated in null_element_at_runtime_index.create" ]]
    [[ "$output" =~ "null_element_at_runtime_index.zig:5:36)" ]]
    [[ "$output" =~ "called from null_element_at_runtime_index.main" ]]
    [[ "$output" =~ "null_element_at_runtime_index.zig:11:26)" ]]
}

@test "detects leak after memset with null" {
    run compile_and_run "$TEST_CASES/null_safety/known_non_null/memset_null.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in memset_null.main" ]]
    [[ "$output" =~ "memset_null.zig:15:4)" ]]
    [[ "$output" =~ "allocated in memset_null.create" ]]
    [[ "$output" =~ "memset_null.zig:5:36)" ]]
    [[ "$output" =~ "called from memset_null.main" ]]
    [[ "$output" =~ "memset_null.zig:11:26)" ]]
}

@test "detects leak after memcpy of nulls" {
    run compile_and_run "$TEST_CASES/null_safety/known_non_null/memcpy_null.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in memcpy_null.main" ]]
    [[ "$output" =~ "memcpy_null.zig:17:4)" ]]
    [[ "$output" =~ "allocated in memcpy_null.create" ]]
    [[ "$output" =~ "memcpy_null.zig:5:36)" ]]
    [[ "$output" =~ "called from memcpy_null.main" ]]
    [[ "$output" =~ "memcpy_null.zig:11:26)" ]]
}

@test "detects leak after an atomic store of null" {
    run compile_and_run "$TEST_CASES/null_safety/known_non_null/atomic_null.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in atomic_null.main" ]]
    [[ "$output" =~ "atomic_null.zig:15:4)" ]]
    [[ "$output" =~ "allocated in atomic_null.create" ]]
    [[ "$output" =~ "atomic_null.zig:5:36)" ]]
    [[ "$output" =~ "called from atomic_null.main" ]]
    [[ "$output" =~ "atomic_null.zig:11:26)" ]]
}

@test "detects leak when an extern function may set an optional to null" {
    run compile_and_run "$TEST_CASES/null_safety/known_non_null/extern_call.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in extern_call.main" ]]
    [[ "$output" =~ "extern_call.zig:17:4)" ]]
    [[ "$output" =~ "allocated in extern_call.create" ]]
    [[ "$output" =~ "extern_call.zig:7:36)" ]]
    [[ "$output" =~ "called from extern_call.main" ]]
    [[ "$output" =~ "extern_call.zig:13:26)" ]]
}

# =============================================================================
# Known null: checks that leave
# =============================================================================

@test "no error in a loop over a list that ends with orelse break" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/orelse_break.zig"
    [ "$status" -eq 0 ]
}

@test "no error in a loop over a global list that ends with orelse break" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/global_orelse_break.zig"
    [ "$status" -eq 0 ]
}

@test "no error in a loop over a list that ends with orelse return" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/orelse_return.zig"
    [ "$status" -eq 0 ]
}

@test "no error in a recursive function that ends with orelse return at the end of a list" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/recursive_sum.zig"
    [ "$status" -eq 0 ]
}

@test "no error in a recursive function over a global list" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/global_recursive_sum.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a loop with orelse break frees what a list holds" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/free_each.zig"
    [ "$status" -eq 0 ]
}

@test "detects double free after a block that a known null breaks from" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/break_label.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in break_label.main" ]]
    [[ "$output" =~ "break_label.zig:24:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in break_label.main" ]]
    [[ "$output" =~ "break_label.zig:23:21)" ]]
    [[ "$output" =~ "originally allocated in break_label.create" ]]
    [[ "$output" =~ "break_label.zig:7:36)" ]]
    [[ "$output" =~ "called from break_label.main" ]]
    [[ "$output" =~ "break_label.zig:17:26)" ]]
}

@test "detects double free after a block with an earlier break than that of a known null" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/earlier_break.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in earlier_break.main" ]]
    [[ "$output" =~ "earlier_break.zig:29:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in earlier_break.main" ]]
    [[ "$output" =~ "earlier_break.zig:28:21)" ]]
    [[ "$output" =~ "originally allocated in earlier_break.create" ]]
    [[ "$output" =~ "earlier_break.zig:7:36)" ]]
    [[ "$output" =~ "called from earlier_break.main" ]]
    [[ "$output" =~ "earlier_break.zig:17:26)" ]]
}

@test "detects double free after a loop that a known null continues" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/orelse_continue.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in orelse_continue.main" ]]
    [[ "$output" =~ "orelse_continue.zig:25:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in orelse_continue.main" ]]
    [[ "$output" =~ "orelse_continue.zig:24:21)" ]]
    [[ "$output" =~ "originally allocated in orelse_continue.create" ]]
    [[ "$output" =~ "orelse_continue.zig:7:36)" ]]
    [[ "$output" =~ "called from orelse_continue.main" ]]
    [[ "$output" =~ "orelse_continue.zig:17:26)" ]]
}

@test "detects double free if only one branch returns for a known null" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/in_branch.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in in_branch.main" ]]
    [[ "$output" =~ "in_branch.zig:29:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in in_branch.main" ]]
    [[ "$output" =~ "in_branch.zig:28:21)" ]]
    [[ "$output" =~ "originally allocated in in_branch.create" ]]
    [[ "$output" =~ "in_branch.zig:7:36)" ]]
    [[ "$output" =~ "called from in_branch.main" ]]
    [[ "$output" =~ "in_branch.zig:17:26)" ]]
}

@test "detects leak in a list after a loop with orelse break" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in leak.main" ]]
    [[ "$output" =~ "leak.zig:24:4)" ]]
    [[ "$output" =~ "allocated in leak.create" ]]
    [[ "$output" =~ "leak.zig:7:36)" ]]
    [[ "$output" =~ "called from leak.main" ]]
    [[ "$output" =~ "leak.zig:16:23)" ]]
}

@test "detects leak when a known null returns" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/leak_on_return.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in leak_on_return.main" ]]
    [[ "$output" =~ "leak_on_return.zig:17:34)" ]]
    [[ "$output" =~ "allocated in leak_on_return.create" ]]
    [[ "$output" =~ "leak_on_return.zig:7:36)" ]]
    [[ "$output" =~ "called from leak_on_return.main" ]]
    [[ "$output" =~ "leak_on_return.zig:16:26)" ]]
}

@test "detects double free of an allocation that two nodes of a list hold" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in freed_twice.main" ]]
    [[ "$output" =~ "freed_twice.zig:22:50)" ]]
    [[ "$output" =~ "'item' previously freed in freed_twice.main" ]]
    [[ "$output" =~ "freed_twice.zig:22:50)" ]]
    [[ "$output" =~ "originally allocated in freed_twice.create" ]]
    [[ "$output" =~ "freed_twice.zig:7:36)" ]]
    [[ "$output" =~ "called from freed_twice.main" ]]
    [[ "$output" =~ "freed_twice.zig:16:26)" ]]
}

@test "no error when a known null returns null instead of a struct" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/returned_struct.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a known null returns another large struct" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/returned_large.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a value is searched in a list" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/found.zig"
    [ "$status" -eq 0 ]
}

@test "detects double free after a search that returns from an earlier iteration" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/found_freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in found_freed_twice.main" ]]
    [[ "$output" =~ "found_freed_twice.zig:31:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in found_freed_twice.main" ]]
    [[ "$output" =~ "found_freed_twice.zig:30:21)" ]]
    [[ "$output" =~ "originally allocated in found_freed_twice.create" ]]
    [[ "$output" =~ "found_freed_twice.zig:7:36)" ]]
    [[ "$output" =~ "called from found_freed_twice.main" ]]
    [[ "$output" =~ "found_freed_twice.zig:25:26)" ]]
}

@test "detects double free after a known null returns an error that is caught" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/returned_error.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in returned_error.main" ]]
    [[ "$output" =~ "returned_error.zig:24:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in returned_error.main" ]]
    [[ "$output" =~ "returned_error.zig:23:21)" ]]
    [[ "$output" =~ "originally allocated in returned_error.create" ]]
    [[ "$output" =~ "returned_error.zig:7:36)" ]]
    [[ "$output" =~ "called from returned_error.main" ]]
    [[ "$output" =~ "returned_error.zig:21:26)" ]]
}

@test "detects double free after a known null leaves the outer loop" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/outer_break.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in outer_break.main" ]]
    [[ "$output" =~ "outer_break.zig:26:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in outer_break.main" ]]
    [[ "$output" =~ "outer_break.zig:25:21)" ]]
    [[ "$output" =~ "originally allocated in outer_break.create" ]]
    [[ "$output" =~ "outer_break.zig:7:36)" ]]
    [[ "$output" =~ "called from outer_break.main" ]]
    [[ "$output" =~ "outer_break.zig:16:26)" ]]
}

@test "detects double free after a branch jumps out of a block for a known null" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/jump_from_branch.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in jump_from_branch.main" ]]
    [[ "$output" =~ "jump_from_branch.zig:28:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in jump_from_branch.main" ]]
    [[ "$output" =~ "jump_from_branch.zig:27:21)" ]]
    [[ "$output" =~ "originally allocated in jump_from_branch.create" ]]
    [[ "$output" =~ "jump_from_branch.zig:7:36)" ]]
    [[ "$output" =~ "called from jump_from_branch.main" ]]
    [[ "$output" =~ "jump_from_branch.zig:16:26)" ]]
}

@test "detects double free through the last node of a list" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/last_node.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in last_node.main" ]]
    [[ "$output" =~ "last_node.zig:21:21)" ]]
    [[ "$output" =~ "'node.item.?' previously freed in last_node.main" ]]
    [[ "$output" =~ "last_node.zig:20:21)" ]]
    [[ "$output" =~ "originally allocated in last_node.create" ]]
    [[ "$output" =~ "last_node.zig:7:36)" ]]
    [[ "$output" =~ "called from last_node.main" ]]
    [[ "$output" =~ "last_node.zig:16:26)" ]]
}

@test "no error when a loop with orelse break fills a list" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/fill_each.zig"
    [ "$status" -eq 0 ]
}

@test "detects double free after an inline function returns for a known null" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/inline_function.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in inline_function.main" ]]
    [[ "$output" =~ "inline_function.zig:24:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in inline_function.main" ]]
    [[ "$output" =~ "inline_function.zig:23:21)" ]]
    [[ "$output" =~ "originally allocated in inline_function.create" ]]
    [[ "$output" =~ "inline_function.zig:7:36)" ]]
    [[ "$output" =~ "called from inline_function.main" ]]
    [[ "$output" =~ "inline_function.zig:21:26)" ]]
}

@test "detects double free after a break out of a branch with a known null" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/earlier_break_in_branch.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in earlier_break_in_branch.main" ]]
    [[ "$output" =~ "earlier_break_in_branch.zig:33:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in earlier_break_in_branch.main" ]]
    [[ "$output" =~ "earlier_break_in_branch.zig:32:21)" ]]
    [[ "$output" =~ "originally allocated in earlier_break_in_branch.create" ]]
    [[ "$output" =~ "earlier_break_in_branch.zig:7:36)" ]]
    [[ "$output" =~ "called from earlier_break_in_branch.main" ]]
    [[ "$output" =~ "earlier_break_in_branch.zig:17:26)" ]]
}

@test "no error when try is used on a function that fails for a known null" {
    run compile_and_run "$TEST_CASES/null_safety/list_exits/try_error.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a known null at the end of a list exits the program" {
    run compile_and_run "$TEST_CASES/null_safety/program_exits/list.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a known null exits the program" {
    run compile_and_run "$TEST_CASES/null_safety/program_exits/plain.zig"
    [ "$status" -eq 0 ]
}

@test "no leak when a known null exits the program before a free" {
    run compile_and_run "$TEST_CASES/null_safety/program_exits/live_alloc.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a loop over a list exits the program at its end" {
    run compile_and_run "$TEST_CASES/null_safety/program_exits/loop.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a known null calls a function that doesn't return" {
    run compile_and_run "$TEST_CASES/null_safety/program_exits/own_noreturn.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a called function exits the program for a known null" {
    run compile_and_run "$TEST_CASES/null_safety/program_exits/helper_value.zig"
    [ "$status" -eq 0 ]
}

@test "detects double free after a loop over a list that can exit the program" {
    run compile_and_run "$TEST_CASES/null_safety/program_exits/loop_break.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in loop_break.main" ]]
    [[ "$output" =~ "loop_break.zig:26:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in loop_break.main" ]]
    [[ "$output" =~ "loop_break.zig:25:21)" ]]
    [[ "$output" =~ "originally allocated in loop_break.create" ]]
    [[ "$output" =~ "loop_break.zig:7:36)" ]]
    [[ "$output" =~ "called from loop_break.main" ]]
    [[ "$output" =~ "loop_break.zig:16:26)" ]]
}

@test "detects double free after a branch that exits the program for a known null" {
    run compile_and_run "$TEST_CASES/null_safety/program_exits/branch.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in branch.main" ]]
    [[ "$output" =~ "branch.zig:25:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in branch.main" ]]
    [[ "$output" =~ "branch.zig:24:21)" ]]
    [[ "$output" =~ "originally allocated in branch.create" ]]
    [[ "$output" =~ "branch.zig:7:36)" ]]
    [[ "$output" =~ "called from branch.main" ]]
    [[ "$output" =~ "branch.zig:16:26)" ]]
}

@test "detects double free after a branch calls a function that exits the program" {
    run compile_and_run "$TEST_CASES/null_safety/program_exits/helper_branch.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in helper_branch.main" ]]
    [[ "$output" =~ "helper_branch.zig:27:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in helper_branch.main" ]]
    [[ "$output" =~ "helper_branch.zig:26:21)" ]]
    [[ "$output" =~ "originally allocated in helper_branch.create" ]]
    [[ "$output" =~ "helper_branch.zig:7:36)" ]]
    [[ "$output" =~ "called from helper_branch.main" ]]
    [[ "$output" =~ "helper_branch.zig:21:26)" ]]
}

@test "detects leak on a path that returns before a known null exits the program" {
    run compile_and_run "$TEST_CASES/null_safety/program_exits/leak_other_path.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in leak_other_path.main" ]]
    [[ "$output" =~ "leak_other_path.zig:19:19)" ]]
    [[ "$output" =~ "allocated in leak_other_path.create" ]]
    [[ "$output" =~ "leak_other_path.zig:7:36)" ]]
    [[ "$output" =~ "called from leak_other_path.main" ]]
    [[ "$output" =~ "leak_other_path.zig:16:26)" ]]
}

@test "detects double free after a loop that breaks or exits the program" {
    run compile_and_run "$TEST_CASES/null_safety/program_exits/maybe_break.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in maybe_break.main" ]]
    [[ "$output" =~ "maybe_break.zig:28:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in maybe_break.main" ]]
    [[ "$output" =~ "maybe_break.zig:27:21)" ]]
    [[ "$output" =~ "originally allocated in maybe_break.create" ]]
    [[ "$output" =~ "maybe_break.zig:7:36)" ]]
    [[ "$output" =~ "called from maybe_break.main" ]]
    [[ "$output" =~ "maybe_break.zig:16:26)" ]]
}

@test "detects unwrap of a known null that panics" {
    run compile_and_run "$TEST_CASES/null_safety/program_exits/panic.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "optional unwrap of known null in panic.main" ]]
    [[ "$output" =~ "panic.zig:16:21)" ]]
    [[ "$output" =~ "optional set to null in panic.main" ]]
    [[ "$output" =~ "panic.zig:13:4)" ]]
}

@test "detects double free after a function returns before a known null exits the program" {
    run compile_and_run "$TEST_CASES/null_safety/program_exits/helper_returned.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in helper_returned.main" ]]
    [[ "$output" =~ "helper_returned.zig:25:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in helper_returned.main" ]]
    [[ "$output" =~ "helper_returned.zig:24:21)" ]]
    [[ "$output" =~ "originally allocated in helper_returned.create" ]]
    [[ "$output" =~ "helper_returned.zig:7:36)" ]]
    [[ "$output" =~ "called from helper_returned.main" ]]
    [[ "$output" =~ "helper_returned.zig:22:26)" ]]
}

@test "no error when a called function exits the program at the end of a list" {
    run compile_and_run "$TEST_CASES/null_safety/helper_exits/list.zig"
    [ "$status" -eq 0 ]
}

@test "no leak when a called function exits the program before a free" {
    run compile_and_run "$TEST_CASES/null_safety/helper_exits/live_alloc.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a loop ends because a called function exits the program" {
    run compile_and_run "$TEST_CASES/null_safety/helper_exits/loop.zig"
    [ "$status" -eq 0 ]
}

@test "detects double free after a branch in which a called function exits" {
    run compile_and_run "$TEST_CASES/null_safety/helper_exits/branch.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in branch.main" ]]
    [[ "$output" =~ "branch.zig:33:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in branch.main" ]]
    [[ "$output" =~ "branch.zig:32:21)" ]]
    [[ "$output" =~ "originally allocated in branch.create" ]]
    [[ "$output" =~ "branch.zig:8:36)" ]]
    [[ "$output" =~ "called from branch.main" ]]
    [[ "$output" =~ "branch.zig:27:26)" ]]
}

@test "no error after a function that always exits the program" {
    run compile_and_run "$TEST_CASES/null_safety/helper_exits/always.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a function calls one that exits the program" {
    run compile_and_run "$TEST_CASES/null_safety/helper_exits/nested.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a function with a large result exits the program" {
    run compile_and_run "$TEST_CASES/null_safety/helper_exits/large_result.zig"
    [ "$status" -eq 0 ]
}

@test "detects double free after a block that is left before a called function exits" {
    run compile_and_run "$TEST_CASES/null_safety/helper_exits/block_break.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in block_break.main" ]]
    [[ "$output" =~ "block_break.zig:34:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in block_break.main" ]]
    [[ "$output" =~ "block_break.zig:33:21)" ]]
    [[ "$output" =~ "originally allocated in block_break.create" ]]
    [[ "$output" =~ "block_break.zig:8:36)" ]]
    [[ "$output" =~ "called from block_break.main" ]]
    [[ "$output" =~ "block_break.zig:27:26)" ]]
}

@test "detects double free after such a block inside of a branch" {
    run compile_and_run "$TEST_CASES/null_safety/helper_exits/block_break_in_branch.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in block_break_in_branch.main" ]]
    [[ "$output" =~ "block_break_in_branch.zig:35:25)" ]]
    [[ "$output" =~ "'pointer' previously freed in block_break_in_branch.main" ]]
    [[ "$output" =~ "block_break_in_branch.zig:34:25)" ]]
    [[ "$output" =~ "originally allocated in block_break_in_branch.create" ]]
    [[ "$output" =~ "block_break_in_branch.zig:8:36)" ]]
    [[ "$output" =~ "called from block_break_in_branch.main" ]]
    [[ "$output" =~ "block_break_in_branch.zig:28:30)" ]]
}

@test "detects double free after a branch that leaves a block before a called function exits" {
    run compile_and_run "$TEST_CASES/null_safety/helper_exits/outer_break.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in outer_break.main" ]]
    [[ "$output" =~ "outer_break.zig:39:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in outer_break.main" ]]
    [[ "$output" =~ "outer_break.zig:37:25)" ]]
    [[ "$output" =~ "originally allocated in outer_break.create" ]]
    [[ "$output" =~ "outer_break.zig:8:36)" ]]
    [[ "$output" =~ "called from outer_break.main" ]]
    [[ "$output" =~ "outer_break.zig:27:26)" ]]
}

@test "detects double free after a function that can exit but returns" {
    run compile_and_run "$TEST_CASES/null_safety/helper_exits/returns.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in returns.main" ]]
    [[ "$output" =~ "returns.zig:25:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in returns.main" ]]
    [[ "$output" =~ "returns.zig:24:21)" ]]
    [[ "$output" =~ "originally allocated in returns.create" ]]
    [[ "$output" =~ "returns.zig:8:36)" ]]
    [[ "$output" =~ "called from returns.main" ]]
    [[ "$output" =~ "returns.zig:23:26)" ]]
}

@test "detects double free after a function that exits or returns early" {
    run compile_and_run "$TEST_CASES/null_safety/helper_exits/returns_early.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in returns_early.main" ]]
    [[ "$output" =~ "returns_early.zig:35:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in returns_early.main" ]]
    [[ "$output" =~ "returns_early.zig:34:21)" ]]
    [[ "$output" =~ "originally allocated in returns_early.create" ]]
    [[ "$output" =~ "returns_early.zig:8:36)" ]]
    [[ "$output" =~ "called from returns_early.main" ]]
    [[ "$output" =~ "returns_early.zig:33:26)" ]]
}

@test "detects double free after a function that exits or returns the error of a try" {
    run compile_and_run "$TEST_CASES/null_safety/helper_exits/try_error.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in try_error.main" ]]
    [[ "$output" =~ "try_error.zig:34:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in try_error.main" ]]
    [[ "$output" =~ "try_error.zig:33:21)" ]]
    [[ "$output" =~ "originally allocated in try_error.create" ]]
    [[ "$output" =~ "try_error.zig:8:36)" ]]
    [[ "$output" =~ "called from try_error.main" ]]
    [[ "$output" =~ "try_error.zig:32:26)" ]]
}

@test "detects double free after a function without runtime safety that can exit" {
    run compile_and_run "$TEST_CASES/null_safety/helper_exits/no_runtime_safety.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in no_runtime_safety.main" ]]
    [[ "$output" =~ "no_runtime_safety.zig:30:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in no_runtime_safety.main" ]]
    [[ "$output" =~ "no_runtime_safety.zig:29:21)" ]]
    [[ "$output" =~ "originally allocated in no_runtime_safety.create" ]]
    [[ "$output" =~ "no_runtime_safety.zig:8:36)" ]]
    [[ "$output" =~ "called from no_runtime_safety.main" ]]
    [[ "$output" =~ "no_runtime_safety.zig:28:26)" ]]
}

@test "detects double free after a recursive function that can exit" {
    run compile_and_run "$TEST_CASES/null_safety/helper_exits/recursive.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in recursive.main" ]]
    [[ "$output" =~ "recursive.zig:30:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in recursive.main" ]]
    [[ "$output" =~ "recursive.zig:29:21)" ]]
    [[ "$output" =~ "originally allocated in recursive.create" ]]
    [[ "$output" =~ "recursive.zig:8:36)" ]]
    [[ "$output" =~ "called from recursive.main" ]]
    [[ "$output" =~ "recursive.zig:28:26)" ]]
}

@test "detects double free before a called function exits the program" {
    run compile_and_run "$TEST_CASES/null_safety/helper_exits/freed_before.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in freed_before.main" ]]
    [[ "$output" =~ "freed_before.zig:23:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in freed_before.main" ]]
    [[ "$output" =~ "freed_before.zig:22:21)" ]]
    [[ "$output" =~ "originally allocated in freed_before.create" ]]
    [[ "$output" =~ "freed_before.zig:8:36)" ]]
    [[ "$output" =~ "called from freed_before.main" ]]
    [[ "$output" =~ "freed_before.zig:21:26)" ]]
}

@test "no error when both branches call a function that exits the program" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/if_helpers.zig"
    [ "$status" -eq 0 ]
}

@test "no error when both branches exit the program for a known null" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/if_checks.zig"
    [ "$status" -eq 0 ]
}

@test "no error when one branch exits the program and the other calls a function that does" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/if_mixed_exit.zig"
    [ "$status" -eq 0 ]
}

@test "no error when one branch returns and the other calls a function that exits" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/if_mixed_return.zig"
    [ "$status" -eq 0 ]
}

@test "detects double free after one branch exits and the other leaves the block" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/if_break.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in if_break.main" ]]
    [[ "$output" =~ "if_break.zig:33:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in if_break.main" ]]
    [[ "$output" =~ "if_break.zig:32:21)" ]]
    [[ "$output" =~ "originally allocated in if_break.create" ]]
    [[ "$output" =~ "if_break.zig:8:36)" ]]
    [[ "$output" =~ "called from if_break.main" ]]
    [[ "$output" =~ "if_break.zig:27:26)" ]]
}

@test "no error when every case of a switch exits the program" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/switch_helpers.zig"
    [ "$status" -eq 0 ]
}

@test "no error when all nested branches exit the program" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/nested_if.zig"
    [ "$status" -eq 0 ]
}

@test "no error when the function that replaces a known null exits the program" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/orelse_helper.zig"
    [ "$status" -eq 0 ]
}

@test "no error when such a function exits the program inside of a branch" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/orelse_helper_unknown.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a function exits the program with and without the value of an optional" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/capture.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a loop ends because both branches exit the program" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/in_loop.zig"
    [ "$status" -eq 0 ]
}

@test "no leak when both branches exit the program before a free" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/live_alloc.zig"
    [ "$status" -eq 0 ]
}

@test "detects double free after only one branch exits the program" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/one_returns.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in one_returns.main" ]]
    [[ "$output" =~ "one_returns.zig:31:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in one_returns.main" ]]
    [[ "$output" =~ "one_returns.zig:30:21)" ]]
    [[ "$output" =~ "originally allocated in one_returns.create" ]]
    [[ "$output" =~ "one_returns.zig:8:36)" ]]
    [[ "$output" =~ "called from one_returns.main" ]]
    [[ "$output" =~ "one_returns.zig:29:26)" ]]
}

@test "detects double free after branches that exit the program on some paths" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/inner_breaks.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in inner_breaks.main" ]]
    [[ "$output" =~ "inner_breaks.zig:40:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in inner_breaks.main" ]]
    [[ "$output" =~ "inner_breaks.zig:39:21)" ]]
    [[ "$output" =~ "originally allocated in inner_breaks.create" ]]
    [[ "$output" =~ "inner_breaks.zig:8:36)" ]]
    [[ "$output" =~ "called from inner_breaks.main" ]]
    [[ "$output" =~ "inner_breaks.zig:38:26)" ]]
}

@test "detects double free after switch cases that exit the program on some paths" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/switch_inner_breaks.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in switch_inner_breaks.main" ]]
    [[ "$output" =~ "switch_inner_breaks.zig:39:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in switch_inner_breaks.main" ]]
    [[ "$output" =~ "switch_inner_breaks.zig:38:21)" ]]
    [[ "$output" =~ "originally allocated in switch_inner_breaks.create" ]]
    [[ "$output" =~ "switch_inner_breaks.zig:8:36)" ]]
    [[ "$output" =~ "called from switch_inner_breaks.main" ]]
    [[ "$output" =~ "switch_inner_breaks.zig:37:26)" ]]
}

@test "detects double free after a block that is left before both branches exit" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/earlier_break.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in earlier_break.main" ]]
    [[ "$output" =~ "earlier_break.zig:34:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in earlier_break.main" ]]
    [[ "$output" =~ "earlier_break.zig:33:21)" ]]
    [[ "$output" =~ "originally allocated in earlier_break.create" ]]
    [[ "$output" =~ "earlier_break.zig:8:36)" ]]
    [[ "$output" =~ "called from earlier_break.main" ]]
    [[ "$output" =~ "earlier_break.zig:27:26)" ]]
}

@test "detects double free after a branch in which both branches exit" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/in_branch.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in in_branch.main" ]]
    [[ "$output" =~ "in_branch.zig:33:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in in_branch.main" ]]
    [[ "$output" =~ "in_branch.zig:32:21)" ]]
    [[ "$output" =~ "originally allocated in in_branch.create" ]]
    [[ "$output" =~ "in_branch.zig:8:36)" ]]
    [[ "$output" =~ "called from in_branch.main" ]]
    [[ "$output" =~ "in_branch.zig:27:26)" ]]
}

@test "detects double free before both branches exit the program" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/freed_before.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in freed_before.main" ]]
    [[ "$output" =~ "freed_before.zig:29:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in freed_before.main" ]]
    [[ "$output" =~ "freed_before.zig:28:21)" ]]
    [[ "$output" =~ "originally allocated in freed_before.create" ]]
    [[ "$output" =~ "freed_before.zig:8:36)" ]]
    [[ "$output" =~ "called from freed_before.main" ]]
    [[ "$output" =~ "freed_before.zig:27:26)" ]]
}

@test "detects double free after one branch exits and the other leaves the loop" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/loop_break.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in loop_break.main" ]]
    [[ "$output" =~ "loop_break.zig:33:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in loop_break.main" ]]
    [[ "$output" =~ "loop_break.zig:32:21)" ]]
    [[ "$output" =~ "originally allocated in loop_break.create" ]]
    [[ "$output" =~ "loop_break.zig:8:36)" ]]
    [[ "$output" =~ "called from loop_break.main" ]]
    [[ "$output" =~ "loop_break.zig:27:26)" ]]
}

@test "detects double free after one branch exits and the other continues the loop" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/loop_continue.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in loop_continue.main" ]]
    [[ "$output" =~ "loop_continue.zig:34:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in loop_continue.main" ]]
    [[ "$output" =~ "loop_continue.zig:33:21)" ]]
    [[ "$output" =~ "originally allocated in loop_continue.create" ]]
    [[ "$output" =~ "loop_continue.zig:8:36)" ]]
    [[ "$output" =~ "called from loop_continue.main" ]]
    [[ "$output" =~ "loop_continue.zig:27:26)" ]]
}

@test "detects double free after a function in which both branches can exit" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/in_function.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in in_function.main" ]]
    [[ "$output" =~ "in_function.zig:39:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in in_function.main" ]]
    [[ "$output" =~ "in_function.zig:38:21)" ]]
    [[ "$output" =~ "originally allocated in in_function.create" ]]
    [[ "$output" =~ "in_function.zig:8:36)" ]]
    [[ "$output" =~ "called from in_function.main" ]]
    [[ "$output" =~ "in_function.zig:37:26)" ]]
}

@test "detects unwrap of a known null when the other branch exits the program" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/unreachable_other.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "optional unwrap of known null in unreachable_other.main" ]]
    [[ "$output" =~ "unreachable_other.zig:27:61)" ]]
}

@test "detects double free after one branch exits and the other leaves an outer block" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/outer_break.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in outer_break.main" ]]
    [[ "$output" =~ "outer_break.zig:36:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in outer_break.main" ]]
    [[ "$output" =~ "outer_break.zig:35:21)" ]]
    [[ "$output" =~ "originally allocated in outer_break.create" ]]
    [[ "$output" =~ "outer_break.zig:8:36)" ]]
    [[ "$output" =~ "called from outer_break.main" ]]
    [[ "$output" =~ "outer_break.zig:27:26)" ]]
}

@test "detects double free after one case exits and the other leaves the block" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/switch_break.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in switch_break.main" ]]
    [[ "$output" =~ "switch_break.zig:36:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in switch_break.main" ]]
    [[ "$output" =~ "switch_break.zig:35:21)" ]]
    [[ "$output" =~ "originally allocated in switch_break.create" ]]
    [[ "$output" =~ "switch_break.zig:8:36)" ]]
    [[ "$output" =~ "called from switch_break.main" ]]
    [[ "$output" =~ "switch_break.zig:27:26)" ]]
}

@test "no error when a function exits the program for every variant of a union" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/union_switch.zig"
    [ "$status" -eq 0 ]
}

@test "a struct literal can have a slice of optionals" {
    run compile_and_run "$TEST_CASES/null_safety/known_null/struct_literal_slice_of_optionals.zig"
    [ "$status" -eq 0 ]
}

@test "detects double free after a branch that breaks out of a block or returns" {
    run compile_and_run "$TEST_CASES/null_safety/branches_end/breaks_or_returns_in_branch.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in breaks_or_returns_in_branch.main" ]]
    [[ "$output" =~ "breaks_or_returns_in_branch.zig:23:21)" ]]
    [[ "$output" =~ "'pointer' previously freed in breaks_or_returns_in_branch.main" ]]
    [[ "$output" =~ "breaks_or_returns_in_branch.zig:22:21)" ]]
    [[ "$output" =~ "originally allocated in breaks_or_returns_in_branch.main" ]]
    [[ "$output" =~ "breaks_or_returns_in_branch.zig:11:36)" ]]
}
