#!/usr/bin/env bats

load test_helper

# =============================================================================
# Global pointer tests
# =============================================================================

@test "detects use-after-free through global pointer" {
    run compile_and_run "$TEST_CASES/allocator_safety/globals/globals_use_after_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free" ]]
    [[ "$output" =~ "use_after_free.use_global" ]]
}

@test "detects double-free through global pointer" {
    run compile_and_run "$TEST_CASES/allocator_safety/globals/globals_double_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free" ]]
    [[ "$output" =~ "double_free.free_global" ]]
}

@test "detects memory leak through global pointer" {
    run compile_and_run "$TEST_CASES/allocator_safety/globals/globals_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak" ]]
}

@test "no false positive for correct global pointer usage" {
    run compile_and_run "$TEST_CASES/allocator_safety/globals/globals_correct_usage.zig"
    [ "$status" -eq 0 ]
}

@test "detects free of global memory (direct)" {
    run compile_and_run "$TEST_CASES/allocator_safety/basic/free_global_ptr.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "free of global/comptime memory" ]]
    [[ "$output" =~ "free_global_ptr.main" ]]
}

@test "detects free of global memory (laundered through function)" {
    run compile_and_run "$TEST_CASES/allocator_safety/basic/free_global_ptr_laundered.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "free of global/comptime memory" ]]
    [[ "$output" =~ "free_global_ptr_laundered.do_free" ]]
}

@test "detects free of global memory (indirect through function)" {
    run compile_and_run "$TEST_CASES/allocator_safety/basic/free_global_ptr_indirect.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "free of global/comptime memory" ]]
    [[ "$output" =~ "free_global_ptr_indirect.do_free" ]]
}

@test "detects free of global slice" {
    run compile_and_run "$TEST_CASES/allocator_safety/basic/free_global_slice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "free of global/comptime memory" ]]
    [[ "$output" =~ "free_global_slice.main" ]]
}

@test "detects free of a literal that a branch stored in a global" {
    run compile_and_run "$TEST_CASES/allocator_safety/globals/global_branch_literal.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "free of global/comptime memory in global_branch_literal.main" ]]
    [[ "$output" =~ "global_branch_literal.zig:8:32)" ]]
}

@test "detects free of a literal that a branch stored in a global struct" {
    run compile_and_run "$TEST_CASES/allocator_safety/globals/global_branch_field_literal.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "free of global/comptime memory in global_branch_field_literal.main" ]]
    [[ "$output" =~ "global_branch_field_literal.zig:10:32)" ]]
}

@test "no false positive for freeing an allocation that a branch stored in a global" {
    run compile_and_run "$TEST_CASES/allocator_safety/globals/global_branch_alloc_valid.zig"
    [ "$status" -eq 0 ]
}

@test "detects double free of an allocation that a branch stored in a global" {
    run compile_and_run "$TEST_CASES/allocator_safety/globals/global_branch_double_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in global_branch_double_free.main" ]]
    [[ "$output" =~ "global_branch_double_free.zig:10:18)" ]]
    [[ "$output" =~ "previously freed in global_branch_double_free.main" ]]
    [[ "$output" =~ "global_branch_double_free.zig:9:18)" ]]
    [[ "$output" =~ "originally allocated in global_branch_double_free.main" ]]
    [[ "$output" =~ "global_branch_double_free.zig:8:49)" ]]
}

@test "no false positive for freeing a slice that was stored in a global" {
    run compile_and_run "$TEST_CASES/allocator_safety/globals/global_slice_free_valid.zig"
    [ "$status" -eq 0 ]
}

@test "no false positive for freeing through a global that starts undefined" {
    run compile_and_run "$TEST_CASES/allocator_safety/globals/global_undefined_free_valid.zig"
    [ "$status" -eq 0 ]
}

@test "detects double free of a global that only one returning path allocated" {
    run compile_and_run "$TEST_CASES/allocator_safety/globals/global_early_return_store.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in global_early_return_store.main" ]]
    [[ "$output" =~ "global_early_return_store.zig:18:18)" ]]
    [[ "$output" =~ "previously freed in global_early_return_store.main" ]]
    [[ "$output" =~ "global_early_return_store.zig:17:18)" ]]
    [[ "$output" =~ "originally allocated in global_early_return_store.set" ]]
    [[ "$output" =~ "global_early_return_store.zig:10:32)" ]]
}

@test "no error when a global starts as a pointer to an element of another one" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/pointer_to_element.zig"
    [ "$status" -eq 0 ]
}

@test "detects a double free through a global pointer to an array element" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/pointer_to_element_freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in pointer_to_element_freed_twice.main" ]]
    [[ "$output" =~ "pointer_to_element_freed_twice.zig:16:21)" ]]
    [[ "$output" =~ "previously freed in pointer_to_element_freed_twice.main" ]]
    [[ "$output" =~ "pointer_to_element_freed_twice.zig:15:21)" ]]
    [[ "$output" =~ "originally allocated in pointer_to_element_freed_twice.create" ]]
    [[ "$output" =~ "pointer_to_element_freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from pointer_to_element_freed_twice.main" ]]
    [[ "$output" =~ "pointer_to_element_freed_twice.zig:14:21)" ]]
}

@test "detects a leak when an element is overwritten that a global points to" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/pointer_to_element_overwritten.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in pointer_to_element_overwritten.main" ]]
    [[ "$output" =~ "pointer_to_element_overwritten.zig:17:4)" ]]
    [[ "$output" =~ "allocated in pointer_to_element_overwritten.create" ]]
    [[ "$output" =~ "pointer_to_element_overwritten.zig:5:36)" ]]
    [[ "$output" =~ "called from pointer_to_element_overwritten.main" ]]
    [[ "$output" =~ "pointer_to_element_overwritten.zig:14:21)" ]]
}

@test "detects a stack pointer stored through a global pointer" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/pointer_to_element_stack_escape.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "stack pointer escape in pointer_to_element_stack_escape.set" ]]
    [[ "$output" =~ "pointer_to_element_stack_escape.zig:15:4)" ]]
    [[ "$output" =~ "called from pointer_to_element_stack_escape.main" ]]
    [[ "$output" =~ "pointer_to_element_stack_escape.zig:19:7)" ]]
    [[ "$output" =~ "pointer was for local variable 'local' in pointer_to_element_stack_escape.set" ]]
    [[ "$output" =~ "pointer_to_element_stack_escape.zig:14:4)" ]]
    [[ "$output" =~ "called from pointer_to_element_stack_escape.main" ]]
    [[ "$output" =~ "pointer_to_element_stack_escape.zig:19:7)" ]]
}

@test "no error when only a global pointer refers to another global" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/pointer_to_unused.zig"
    [ "$status" -eq 0 ]
}

@test "detects a read of an undefined global through a global pointer" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/pointer_to_undefined.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use of undefined value found in pointer_to_undefined.main" ]]
    [[ "$output" =~ "pointer_to_undefined.zig:14:4)" ]]
    [[ "$output" =~ "undefined value assigned in" ]]
    [[ "$output" =~ "pointer_to_undefined.zig:10:1)" ]]
}

@test "no error when a global starts as a pointer into a constant table" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/pointer_to_constant.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a global starts as a pointer to a function" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/pointer_to_function.zig"
    [ "$status" -eq 0 ]
}

@test "detects a free of a global through a global pointer" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/pointer_freed.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "free of global/comptime memory in pointer_freed.main" ]]
    [[ "$output" =~ "pointer_freed.zig:14:21)" ]]
}

@test "no error when a global points to another global pointer" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/pointer_to_pointer.zig"
    [ "$status" -eq 0 ]
}

@test "no error when two globals point to each other" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/pointers_in_a_circle.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a global pointer is set to another element" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/pointer_replaced.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a const pointer in a global reads what was stored later" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/const_pointer.zig"
    [ "$status" -eq 0 ]
}

@test "detects a use after free through a const pointer in a global" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/const_pointer_after_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in const_pointer_after_free.main" ]]
    [[ "$output" =~ "const_pointer_after_free.zig:21:17)" ]]
    [[ "$output" =~ "'target.item' freed in const_pointer_after_free.free" ]]
    [[ "$output" =~ "const_pointer_after_free.zig:15:21)" ]]
    [[ "$output" =~ "called from const_pointer_after_free.main" ]]
    [[ "$output" =~ "const_pointer_after_free.zig:20:8)" ]]
    [[ "$output" =~ "allocated in const_pointer_after_free.create" ]]
    [[ "$output" =~ "const_pointer_after_free.zig:5:36)" ]]
    [[ "$output" =~ "called from const_pointer_after_free.main" ]]
    [[ "$output" =~ "const_pointer_after_free.zig:19:24)" ]]
}

@test "no error when a global slice fills another global array" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/slice_of_array.zig"
    [ "$status" -eq 0 ]
}

@test "detects a double free through a global slice" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/slice_freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in slice_freed_twice.main" ]]
    [[ "$output" =~ "slice_freed_twice.zig:16:38)" ]]
    [[ "$output" =~ "previously freed in slice_freed_twice.main" ]]
    [[ "$output" =~ "slice_freed_twice.zig:15:21)" ]]
    [[ "$output" =~ "'slot' originally allocated in slice_freed_twice.create" ]]
    [[ "$output" =~ "slice_freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from slice_freed_twice.main" ]]
    [[ "$output" =~ "slice_freed_twice.zig:14:37)" ]]
}

@test "detects a read of undefined memory through a global slice" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/slice_undefined.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use of undefined value found in slice_undefined.main" ]]
    [[ "$output" =~ "slice_undefined.zig:14:15)" ]]
    [[ "$output" =~ "undefined value assigned in" ]]
    [[ "$output" =~ "slice_undefined.zig:10:1)" ]]
}

@test "no error for @fieldParentPtr on a field that a global also points to" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/parent_of_linked_field.zig"
    [ "$status" -eq 0 ]
}

@test "no error for @fieldParentPtr on a global pointer to a field" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/parent_of_global_pointer.zig"
    [ "$status" -eq 0 ]
}

@test "no error for @fieldParentPtr on a field of a struct in a global array" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/parent_of_field_in_array.zig"
    [ "$status" -eq 0 ]
}

@test "detects @fieldParentPtr on a global pointer to an array element" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/parent_of_element.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "fieldParentPtr on non-field pointer in parent_of_element.parent" ]]
    [[ "$output" =~ "parent_of_element.zig:6:4)" ]]
}

@test "detects a double free through a global pointer to a field" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/pointer_to_field_freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in pointer_to_field_freed_twice.main" ]]
    [[ "$output" =~ "pointer_to_field_freed_twice.zig:17:21)" ]]
    [[ "$output" =~ "previously freed in pointer_to_field_freed_twice.main" ]]
    [[ "$output" =~ "pointer_to_field_freed_twice.zig:16:21)" ]]
    [[ "$output" =~ "originally allocated in pointer_to_field_freed_twice.create" ]]
    [[ "$output" =~ "pointer_to_field_freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from pointer_to_field_freed_twice.main" ]]
    [[ "$output" =~ "pointer_to_field_freed_twice.zig:15:21)" ]]
}

@test "no error when a pointer in a global struct leads to another global" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/field_to_pointer.zig"
    [ "$status" -eq 0 ]
}

@test "detects a read of an undefined global through a field of a global" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/field_to_undefined.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use of undefined value found in field_to_undefined.main" ]]
    [[ "$output" =~ "field_to_undefined.zig:15:17)" ]]
    [[ "$output" =~ "undefined value assigned in" ]]
    [[ "$output" =~ "field_to_undefined.zig:11:1)" ]]
}

@test "detects a double free through a pointer in a global struct" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/field_freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in field_freed_twice.main" ]]
    [[ "$output" =~ "field_freed_twice.zig:17:21)" ]]
    [[ "$output" =~ "previously freed in field_freed_twice.main" ]]
    [[ "$output" =~ "field_freed_twice.zig:16:21)" ]]
    [[ "$output" =~ "originally allocated in field_freed_twice.create" ]]
    [[ "$output" =~ "field_freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from field_freed_twice.main" ]]
    [[ "$output" =~ "field_freed_twice.zig:15:24)" ]]
}

@test "detects a stack pointer stored through a pointer in a global struct" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/field_stack_escape.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "stack pointer escape in field_stack_escape.set" ]]
    [[ "$output" =~ "field_stack_escape.zig:16:10)" ]]
    [[ "$output" =~ "called from field_stack_escape.main" ]]
    [[ "$output" =~ "field_stack_escape.zig:20:7)" ]]
    [[ "$output" =~ "pointer was for local variable 'local' in field_stack_escape.set" ]]
    [[ "$output" =~ "field_stack_escape.zig:15:4)" ]]
    [[ "$output" =~ "called from field_stack_escape.main" ]]
    [[ "$output" =~ "field_stack_escape.zig:20:7)" ]]
}

@test "no error when a slice in a global struct fills a global array" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/field_slice.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a slice in a global struct is a part of a global array" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/field_part_of_array.zig"
    [ "$status" -eq 0 ]
}

@test "no error for @fieldParentPtr on a pointer in a global struct" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/field_parent.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a global optional pointer leads to another global" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/optional_pointer.zig"
    [ "$status" -eq 0 ]
}

@test "detects a double free through a global optional pointer" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/optional_freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in optional_freed_twice.main" ]]
    [[ "$output" =~ "optional_freed_twice.zig:16:38)" ]]
    [[ "$output" =~ "previously freed in optional_freed_twice.main" ]]
    [[ "$output" =~ "optional_freed_twice.zig:15:21)" ]]
    [[ "$output" =~ "originally allocated in optional_freed_twice.create" ]]
    [[ "$output" =~ "optional_freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from optional_freed_twice.main" ]]
    [[ "$output" =~ "optional_freed_twice.zig:14:17)" ]]
}

@test "no error when a global optional slice fills a global array" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/optional_slice.zig"
    [ "$status" -eq 0 ]
}

@test "detects a read of an undefined global through a global error union" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/error_union_to_undefined.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use of undefined value found in error_union_to_undefined.main" ]]
    [[ "$output" =~ "error_union_to_undefined.zig:15:4)" ]]
    [[ "$output" =~ "undefined value assigned to 'at' in" ]]
    [[ "$output" =~ "error_union_to_undefined.zig:10:1)" ]]
}

@test "no error when a global array holds pointers to other globals" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/array_of_pointers.zig"
    [ "$status" -eq 0 ]
}

@test "detects a double free through a global array of pointers" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/array_freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in array_freed_twice.main" ]]
    [[ "$output" =~ "array_freed_twice.zig:17:21)" ]]
    [[ "$output" =~ "previously freed in array_freed_twice.main" ]]
    [[ "$output" =~ "array_freed_twice.zig:16:21)" ]]
    [[ "$output" =~ "originally allocated in array_freed_twice.create" ]]
    [[ "$output" =~ "array_freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from array_freed_twice.main" ]]
    [[ "$output" =~ "array_freed_twice.zig:15:19)" ]]
}

@test "no error when a long global array holds pointers to two globals" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/long_array_of_pointers.zig"
    [ "$status" -eq 0 ]
}

@test "detects a use after free through a long global array of pointers" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/long_array_after_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in long_array_after_free.main" ]]
    [[ "$output" =~ "long_array_after_free.zig:19:14)" ]]
    [[ "$output" =~ "freed in long_array_after_free.main" ]]
    [[ "$output" =~ "long_array_after_free.zig:17:21)" ]]
    [[ "$output" =~ "allocated in long_array_after_free.create" ]]
    [[ "$output" =~ "long_array_after_free.zig:5:36)" ]]
    [[ "$output" =~ "called from long_array_after_free.main" ]]
    [[ "$output" =~ "long_array_after_free.zig:15:14)" ]]
}

@test "detects a read of an undefined global through a global tuple" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/tuple_to_undefined.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use of undefined value found in tuple_to_undefined.main" ]]
    [[ "$output" =~ "tuple_to_undefined.zig:14:15)" ]]
    [[ "$output" =~ "undefined value assigned in" ]]
    [[ "$output" =~ "tuple_to_undefined.zig:10:1)" ]]
}

@test "no error when a global struct holds the same struct type twice" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/struct_type_twice.zig"
    [ "$status" -eq 0 ]
}

@test "no error for a pointer beside an allocator in a global struct" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/beside_allocator.zig"
    [ "$status" -eq 0 ]
}

@test "detects a double free through a pointer deep inside of a global" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/deeply_nested_freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in deeply_nested_freed_twice.main" ]]
    [[ "$output" =~ "deeply_nested_freed_twice.zig:18:49)" ]]
    [[ "$output" =~ "previously freed in deeply_nested_freed_twice.main" ]]
    [[ "$output" =~ "deeply_nested_freed_twice.zig:17:21)" ]]
    [[ "$output" =~ "originally allocated in deeply_nested_freed_twice.create" ]]
    [[ "$output" =~ "deeply_nested_freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from deeply_nested_freed_twice.main" ]]
    [[ "$output" =~ "deeply_nested_freed_twice.zig:16:17)" ]]
}

@test "no error when a global node points to the next one" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/list_of_nodes.zig"
    [ "$status" -eq 0 ]
}

@test "detects a double free through a global list" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/list_freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in list_freed_twice.main" ]]
    [[ "$output" =~ "list_freed_twice.zig:17:44)" ]]
    [[ "$output" =~ "previously freed in list_freed_twice.main" ]]
    [[ "$output" =~ "list_freed_twice.zig:16:21)" ]]
    [[ "$output" =~ "originally allocated in list_freed_twice.create" ]]
    [[ "$output" =~ "list_freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from list_freed_twice.main" ]]
    [[ "$output" =~ "list_freed_twice.zig:15:24)" ]]
}

@test "no error when two global nodes point to each other" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/nodes_in_a_circle.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a global node points to itself" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/node_to_itself.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a loop visits doubly linked global nodes" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_pointers/doubly_linked_nodes.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a loop visits a list of global nodes" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_nulls/list_loop.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a loop frees the items of a global list" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_nulls/list_free_each.zig"
    [ "$status" -eq 0 ]
}

@test "detects a leak after a loop over a global list" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_nulls/list_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in list_leak.main" ]]
    [[ "$output" =~ "list_leak.zig:24:4)" ]]
    [[ "$output" =~ "allocated in list_leak.create" ]]
    [[ "$output" =~ "list_leak.zig:5:36)" ]]
    [[ "$output" =~ "called from list_leak.main" ]]
    [[ "$output" =~ "list_leak.zig:16:24)" ]]
}

@test "detects a double free by two loops over a global list" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_nulls/list_freed_twice.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in list_freed_twice.main" ]]
    [[ "$output" =~ "list_freed_twice.zig:20:54)" ]]
    [[ "$output" =~ "'item' previously freed in list_freed_twice.main" ]]
    [[ "$output" =~ "list_freed_twice.zig:20:54)" ]]
    [[ "$output" =~ "originally allocated in list_freed_twice.create" ]]
    [[ "$output" =~ "list_freed_twice.zig:5:36)" ]]
    [[ "$output" =~ "called from list_freed_twice.main" ]]
    [[ "$output" =~ "list_freed_twice.zig:16:24)" ]]
}

@test "no error when a loop looks for the last global node" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_nulls/last_node.zig"
    [ "$status" -eq 0 ]
}

@test "detects unwrapping a null field of a global" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_nulls/unwrap_field.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "optional unwrap of known null in unwrap_field.main" ]]
    [[ "$output" =~ "unwrap_field.zig:5:31)" ]]
    [[ "$output" =~ "optional set to null in" ]]
    [[ "$output" =~ "unwrap_field.zig:2:1)" ]]
}

@test "detects unwrapping a null element of a global array" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_nulls/unwrap_element.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "optional unwrap of known null in unwrap_element.main" ]]
    [[ "$output" =~ "unwrap_element.zig:5:19)" ]]
    [[ "$output" =~ "optional set to null in" ]]
    [[ "$output" =~ "unwrap_element.zig:2:1)" ]]
}

@test "detects unwrapping a null field of a global tuple" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_nulls/unwrap_tuple_field.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "optional unwrap of known null in unwrap_tuple_field.main" ]]
    [[ "$output" =~ "unwrap_tuple_field.zig:4:18)" ]]
    [[ "$output" =~ "optional set to null in" ]]
    [[ "$output" =~ "unwrap_tuple_field.zig:1:1)" ]]
}

@test "detects unwrapping a null inside of another optional of a global" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_nulls/unwrap_inner_optional.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "optional unwrap of known null in unwrap_inner_optional.main" ]]
    [[ "$output" =~ "unwrap_inner_optional.zig:5:24)" ]]
    [[ "$output" =~ "optional set to null in" ]]
    [[ "$output" =~ "unwrap_inner_optional.zig:2:1)" ]]
}

@test "detects unwrapping a null inside of a global error union" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_nulls/unwrap_in_error_union.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "optional unwrap of known null 'value' in unwrap_in_error_union.main" ]]
    [[ "$output" =~ "unwrap_in_error_union.zig:5:16)" ]]
    [[ "$output" =~ "optional set to null in" ]]
    [[ "$output" =~ "unwrap_in_error_union.zig:1:1)" ]]
}

@test "no error when only some elements of a global array are null" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_nulls/mixed_elements.zig"
    [ "$status" -eq 0 ]
}

@test "no error when only the last element of a long global array has a value" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_nulls/long_mixed_elements.zig"
    [ "$status" -eq 0 ]
}

@test "no error when an optional in another one of a global has a value" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_nulls/nested_values.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a function replaces a null inside of a global" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_nulls/set_in_function.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a null inside of a global is replaced on first use" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_nulls/set_once.zig"
    [ "$status" -eq 0 ]
}

@test "no error when the caller frees what replaced a null inside of a global" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_nulls/freed_by_caller.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a loop replaces the nulls of a global array" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_nulls/filled_in_loop.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a loop replaces the nulls of a long global array" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_nulls/long_filled_in_loop.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a null inside of a global is replaced through a pointer" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_nulls/set_through_pointer.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a global has optionals of many types" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_nulls/many_types.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a loop starts from a global that points to the first node" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_nulls/head_loop.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a loop from a global pointer to the first node frees the items" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_nulls/head_free_each.zig"
    [ "$status" -eq 0 ]
}

@test "no error when a global array has optional elements that aren't tracked one by one" {
    run compile_and_run "$TEST_CASES/allocator_safety/global_nulls/untracked_elements.zig"
    [ "$status" -eq 0 ]
}
