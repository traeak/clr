#!/usr/bin/env bats

load test_helper

# Values that refer to each other, so that following their pointers leads back to the start

@test "no error for a ring on the heap" {
    run compile_and_run "$TEST_CASES/rings/accepts_heap.zig"
    [ "$status" -eq 0 ]
}

@test "no error for a doubly linked list with a sentinel" {
    run compile_and_run "$TEST_CASES/rings/accepts_sentinel.zig"
    [ "$status" -eq 0 ]
}

@test "no error for a value that refers to itself" {
    run compile_and_run "$TEST_CASES/rings/accepts_self.zig"
    [ "$status" -eq 0 ]
}

@test "no error for std.DoublyLinkedList" {
    run compile_and_run "$TEST_CASES/rings/accepts_doubly_linked_list.zig"
    [ "$status" -eq 0 ]
}

@test "detects a leak of one value in a ring" {
    run compile_and_run "$TEST_CASES/rings/leak.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "memory leak in leak.main" ]]
    [[ "$output" =~ "leak.zig:13:4)" ]]
    [[ "$output" =~ "allocated in leak.main" ]]
    [[ "$output" =~ "leak.zig:6:30)" ]]
}

@test "detects use of an undefined field in a ring" {
    run compile_and_run "$TEST_CASES/rings/undefined_value.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use of undefined value found in undefined_value.main" ]]
    [[ "$output" =~ "undefined_value.zig:13:15)" ]]
    [[ "$output" =~ "undefined value assigned to 'a' in undefined_value.main" ]]
    [[ "$output" =~ "undefined_value.zig:9:4)" ]]
}

@test "detects use after free through the other value of a ring" {
    run compile_and_run "$TEST_CASES/rings/use_after_free.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use after free in use_after_free.main" ]]
    [[ "$output" =~ "use_after_free.zig:13:" ]]
    [[ "$output" =~ "freed in use_after_free.main" ]]
    [[ "$output" =~ "use_after_free.zig:12:" ]]
    [[ "$output" =~ "allocated in use_after_free.main" ]]
    [[ "$output" =~ "use_after_free.zig:6:" ]]
}
