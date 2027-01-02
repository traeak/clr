#!/usr/bin/env bats

load test_helper

# Functions that C code can call. CLR sees no caller, so it assumes what they are called with.

@test "detects a leak in an exported function" {
    run compile_library_and_run "$TEST_CASES/exported/leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in leak.leaky" ]]
    [[ "$output" =~ "leak.zig:4:" ]]
    [[ "$output" =~ "allocated in leak.leaky" ]]
    [[ "$output" =~ "leak.zig:3:" ]]
}

@test "detects an argument that is used without a null check" {
    run compile_library_and_run "$TEST_CASES/exported/optional_arg.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "unchecked optional unwrap in optional_arg.get" ]]
    [[ "$output" =~ "optional_arg.zig:3:" ]]
}

@test "detects freeing an argument twice" {
    run compile_library_and_run "$TEST_CASES/exported/double_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in double_free.destroyTwice" ]]
    [[ "$output" =~ "double_free.zig:5:" ]]
    [[ "$output" =~ "double_free.zig:4:" ]]
}

@test "detects a use of an argument after it is freed" {
    run compile_library_and_run "$TEST_CASES/exported/use_after_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in use_after_free.readFreed" ]]
    [[ "$output" =~ "use_after_free.zig:5:" ]]
    [[ "$output" =~ "use_after_free.zig:4:" ]]
}

@test "detects a missing null check behind a global" {
    run compile_library_and_run "$TEST_CASES/exported/global_optional.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "unchecked optional unwrap in global_optional.getNext" ]]
    [[ "$output" =~ "global_optional.zig:7:22)" ]]
    [[ "$output" =~ "optional unwrap of known null"[^$'\n']*" in global_optional.getCleared ("[^$'\n']*"global_optional.zig:11:" ]]
    [[ "$output" =~ "optional set to null in global_optional.getCleared ("[^$'\n']*"global_optional.zig:10:" ]]
    [[ "$output" =~ "unchecked optional unwrap in global_optional.read" ]]
    [[ "$output" =~ "global_optional.zig:14:" ]]
    [[ "$output" =~ "4 exported functions: 1 without errors, 3 with an error" ]]
}

@test "no error if an exported function unwraps a global" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_global_unwraps.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "15 exported functions: 15 without errors" ]]
}

@test "detects an undefined variable in an exported function" {
    run compile_library_and_run "$TEST_CASES/exported/undefined_local.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in undefined_local.pick" ]]
    [[ "$output" =~ "undefined_local.zig:4:" ]]
}

@test "detects errors in several exported functions" {
    run compile_library_and_run "$TEST_CASES/exported/several.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in several.first" ]]
    [[ "$output" =~ "several.zig:4:" ]]
    [[ "$output" =~ "unchecked optional unwrap in several.second" ]]
    [[ "$output" =~ "several.zig:10:" ]]
    [[ "$output" =~ "3 exported functions: 1 without errors, 2 with an error" ]]
}

@test "detects a leak in a function exported with a builtin" {
    run compile_library_and_run "$TEST_CASES/exported/by_builtin.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in by_builtin.hidden" ]]
    [[ "$output" =~ "by_builtin.zig:4:" ]]
}

@test "detects an error in an exported function of a program with main" {
    run compile_and_run "$TEST_CASES/exported/with_main.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in with_main.leaky" ]]
    [[ "$output" =~ "with_main.zig:4:" ]]
}

@test "detects a missing null check in a list from C" {
    run compile_library_and_run "$TEST_CASES/exported/list_field.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "unchecked optional unwrap in list_field.sum" ]]
    [[ "$output" =~ "list_field.zig:5:" ]]
}

@test "detects a leak next to an allocation that a global keeps" {
    run compile_library_and_run "$TEST_CASES/exported/global_leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in global_leak.keepAndLose" ]]
    [[ "$output" =~ "global_leak.zig:7:" ]]
    [[ "$output" =~ "global_leak.zig:6:" ]]
}

@test "no error if an exported function uses its arguments" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_args.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "7 exported functions: 7 without errors" ]]
}

@test "no error if an exported function measures a string" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_string.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "1 exported function: 1 without errors" ]]
}

@test "no error if an exported function frees its argument" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_destroy.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "4 exported functions: 4 without errors" ]]
}

@test "no error if an allocation is stored for later calls" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_stored.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "5 exported functions: 5 without errors" ]]
}

@test "no error if globals were set by another function" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_globals.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "3 exported functions: 3 without errors" ]]
}

@test "no error if an exported function reads constants" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_constants.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "1 exported function: 1 without errors" ]]
}

@test "no error if an exported function walks a list" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_list.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "4 exported functions: 4 without errors" ]]
}

@test "no error if an exported function reads a union" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_unions.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "3 exported functions: 3 without errors" ]]
}

@test "no error if an exported function calls a callback" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_callback.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "2 exported functions: 2 without errors" ]]
}

@test "no error if an opaque argument is cast" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_opaque.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "1 exported function: 1 without errors" ]]
}

@test "no error if an exported function ends the program" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_exit.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "1 exported function: 1 without errors" ]]
}

@test "detects every form of a missing null check" {
    run compile_library_and_run "$TEST_CASES/exported/unchecked_forms.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "unchecked optional unwrap"[^$'\n']*" in unchecked_forms.getPtr ("[^$'\n']*"unchecked_forms.zig:5:" ]]
    [[ "$output" =~ "unchecked optional unwrap"[^$'\n']*" in unchecked_forms.getValue ("[^$'\n']*"unchecked_forms.zig:8:" ]]
    [[ "$output" =~ "unchecked optional unwrap"[^$'\n']*" in unchecked_forms.getField ("[^$'\n']*"unchecked_forms.zig:11:" ]]
    [[ "$output" =~ "unchecked optional unwrap"[^$'\n']*" in unchecked_forms.getField2 ("[^$'\n']*"unchecked_forms.zig:14:" ]]
    [[ "$output" =~ "unchecked optional unwrap"[^$'\n']*" in unchecked_forms.getGlobal ("[^$'\n']*"unchecked_forms.zig:17:22)" ]]
    [[ "$output" =~ "unchecked optional unwrap"[^$'\n']*" in unchecked_forms.getNumber ("[^$'\n']*"unchecked_forms.zig:20:" ]]
    [[ "$output" =~ "unchecked optional unwrap"[^$'\n']*" in unchecked_forms.getNegated ("[^$'\n']*"unchecked_forms.zig:24:" ]]
    [[ "$output" =~ "unchecked optional unwrap"[^$'\n']*" in unchecked_forms.getAfterLog ("[^$'\n']*"unchecked_forms.zig:28:" ]]
    [[ "$output" =~ "unchecked optional unwrap"[^$'\n']*" in unchecked_forms.getInBranch ("[^$'\n']*"unchecked_forms.zig:31:" ]]
    [[ "$output" =~ "9 exported functions: 0 without errors, 9 with an error" ]]
}

@test "no error if an optional is checked by hand" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_checked_forms.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "16 exported functions: 16 without errors" ]]
}

@test "no error if an exported function calls C code" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_c_calls.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "5 exported functions: 5 without errors" ]]
}

@test "detects mistakes with what C code returns" {
    run compile_library_and_run "$TEST_CASES/exported/c_calls.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "unchecked optional unwrap"[^$'\n']*" in c_calls.close ("[^$'\n']*"c_calls.zig:8:" ]]
    [[ "$output" =~ "use of undefined value found in c_calls.unset ("[^$'\n']*"c_calls.zig:14:" ]]
    [[ "$output" =~ "undefined value assigned to 'value' in c_calls.unset ("[^$'\n']*"c_calls.zig:11:" ]]
    [[ "$output" =~ "2 exported functions: 0 without errors, 2 with an error" ]]
}

@test "no error if an exported function uses variables of C code" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_extern_variables.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "5 exported functions: 5 without errors" ]]
}

@test "detects a missing null check behind a variable of C code" {
    run compile_library_and_run "$TEST_CASES/exported/extern_variable.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "unchecked optional unwrap in extern_variable.nextId" ]]
    [[ "$output" =~ "extern_variable.zig:4:22)" ]]
}

@test "no error if an exported function searches text with the library" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_library.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "2 exported functions: 2 without errors" ]]
}

@test "no error if an exported function follows a long chain of C pointers" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_linked_pointers.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "7 exported functions: 7 without errors" ]]
}

@test "no error if an exported function indexes constant C pointers" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_c_text.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "2 exported functions: 2 without errors" ]]
}

@test "no error if only the body of an exported function mentions a list" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_opaque_node.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "1 exported function: 1 without errors" ]]
}

@test "no error if an exported function gets memory of C code on some paths" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_c_memory_in_branches.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "8 exported functions: 8 without errors" ]]
}

@test "no error if exported functions add to and remove from a list of C memory" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_list_removal.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "2 exported functions: 2 without errors" ]]
}

@test "checks exported functions of a library with large globals in time" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_large_globals.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "2 exported functions: 2 without errors" ]]
}

@test "no error if exported functions call themselves" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_recursion.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "6 exported functions: 6 without errors" ]]
}

@test "detects errors in exported functions that call themselves" {
    run compile_library_and_run "$TEST_CASES/exported/recursion.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "double free in recursion.destroyTwice" ]]
    [[ "$output" =~ "recursion.zig:8:" ]]
    [[ "$output" =~ "memory leak in recursion.lose" ]]
    [[ "$output" =~ "recursion.zig:15:" ]]
    [[ "$output" =~ "2 exported functions: 0 without errors, 2 with an error" ]]
}

@test "no error if globals refer to each other in a ring" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_ring.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "2 exported functions: 2 without errors" ]]
}

@test "no error if memory from C code holds structs of several types" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_block_of_structs.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "1 exported function: 1 without errors" ]]
}

@test "no error if items move between linked lists" {
    run compile_library_and_run "$TEST_CASES/exported/accepts_linked_items.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "1 exported function: 1 without errors" ]]
}

@test "no error for a function that ends with a switch where no case returns" {
    run compile_library_and_run "$TEST_CASES/exported/never_returns/every_case.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "1 exported function: 1 without errors" ]]
}

@test "no error for a program with a function that ends with a switch where no case returns" {
    run compile_and_run "$TEST_CASES/exported/never_returns/every_case_main.zig"
    [ "$status" -eq 0 ]
}
