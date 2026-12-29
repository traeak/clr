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
