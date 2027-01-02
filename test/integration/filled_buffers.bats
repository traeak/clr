#!/usr/bin/env bats

load test_helper

# Functions that fill a buffer, unless it is empty or other memory is used instead

@test "no error after a function that leaves an empty buffer alone" {
    run compile_and_run "$TEST_CASES/undefined/filled_buffers/empty_local.zig"
    [ "$status" -eq 0 ]
}

@test "no error after a function that leaves an empty buffer on the heap alone" {
    run compile_and_run "$TEST_CASES/undefined/filled_buffers/empty_heap.zig"
    [ "$status" -eq 0 ]
}

@test "detects use of undefined memory after an empty part of a buffer was filled" {
    run compile_and_run "$TEST_CASES/undefined/filled_buffers/empty_part.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in empty_part.main" ]]
    [[ "$output" =~ "empty_part.zig:20:" ]]
    [[ "$output" =~ "empty_part.zig:18:4)" ]]
}

@test "detects use of undefined memory after a function that leaves a buffer with elements alone" {
    run compile_and_run "$TEST_CASES/undefined/filled_buffers/other_length.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in other_length.main" ]]
    [[ "$output" =~ "other_length.zig:18:" ]]
    [[ "$output" =~ "other_length.zig:16:4)" ]]
}

@test "no error for a result that is a filled buffer or other memory" {
    run compile_library_and_run "$TEST_CASES/undefined/filled_buffers/filled_or_other.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "1 exported function: 1 without errors" ]]
}

@test "no error for results in a loop that are a filled buffer or other memory" {
    run compile_library_and_run "$TEST_CASES/undefined/filled_buffers/filled_or_other_twice.zig"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "1 exported function: 1 without errors" ]]
}

@test "detects use of undefined memory of a buffer that only one path filled" {
    run compile_library_and_run "$TEST_CASES/undefined/filled_buffers/filled_or_other_direct.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in filled_or_other_direct.load" ]]
    [[ "$output" =~ "filled_or_other_direct.zig:10:25)" ]]
    [[ "$output" =~ "filled_or_other_direct.zig:8:" ]]
}

@test "detects use of undefined memory of a buffer that was filled, returned and set to undefined" {
    run compile_library_and_run "$TEST_CASES/undefined/filled_buffers/filled_or_other_reset.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in filled_or_other_reset.load" ]]
    [[ "$output" =~ "filled_or_other_reset.zig:11:" ]]
    [[ "$output" =~ "filled_or_other_reset.zig:8:4)" ]]
}

@test "detects use of undefined memory of a result that is an unfilled buffer or other memory" {
    run compile_library_and_run "$TEST_CASES/undefined/filled_buffers/unfilled_or_other.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in unfilled_or_other.load" ]]
    [[ "$output" =~ "unfilled_or_other.zig:9:" ]]
    [[ "$output" =~ "unfilled_or_other.zig:7:" ]]
}

@test "no error after a function that only leaves a buffer undefined if it returns false" {
    run compile_and_run "$TEST_CASES/undefined/filled_buffers/result_checked.zig"
    [ "$status" -eq 0 ]
}

@test "detects use of undefined memory after a function whose result is ignored" {
    run compile_and_run "$TEST_CASES/undefined/filled_buffers/result_ignored.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in result_ignored.main" ]]
    [[ "$output" =~ "result_ignored.zig:16:" ]]
    [[ "$output" =~ "result_ignored.zig:14:4)" ]]
}

@test "detects use of undefined memory after a function whose result is checked the wrong way" {
    run compile_and_run "$TEST_CASES/undefined/filled_buffers/result_inverted.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in result_inverted.main" ]]
    [[ "$output" =~ "result_inverted.zig:16:" ]]
    [[ "$output" =~ "result_inverted.zig:14:4)" ]]
}

@test "detects use of undefined memory after a function that returns true without filling the buffer" {
    run compile_and_run "$TEST_CASES/undefined/filled_buffers/result_wrong.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in result_wrong.main" ]]
    [[ "$output" =~ "result_wrong.zig:16:" ]]
    [[ "$output" =~ "result_wrong.zig:14:4)" ]]
}

@test "detects use of undefined memory after a function whose buffer is set to undefined afterwards" {
    run compile_and_run "$TEST_CASES/undefined/filled_buffers/result_reset.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in result_reset.main" ]]
    [[ "$output" =~ "result_reset.zig:17:" ]]
    [[ "$output" =~ "result_reset.zig:16:4)" ]]
}

@test "detects use of undefined memory after a function whose result is only checked for another buffer" {
    run compile_and_run "$TEST_CASES/undefined/filled_buffers/result_of_other.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in result_of_other.main" ]]
    [[ "$output" =~ "result_of_other.zig:18:" ]]
    [[ "$output" =~ "result_of_other.zig:15:4)" ]]
}

@test "detects use of undefined memory after a check that another condition can skip" {
    run compile_and_run "$TEST_CASES/undefined/filled_buffers/result_or_condition.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in result_or_condition.main" ]]
    [[ "$output" =~ "result_or_condition.zig:16:" ]]
    [[ "$output" =~ "result_or_condition.zig:14:" ]]
}

@test "detects use of undefined memory after a check that ends if the buffer was filled" {
    run compile_and_run "$TEST_CASES/undefined/filled_buffers/result_or_inverted.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in result_or_inverted.main" ]]
    [[ "$output" =~ "result_or_inverted.zig:16:" ]]
    [[ "$output" =~ "result_or_inverted.zig:14:" ]]
}

@test "detects use of undefined memory after a check in an earlier run of a loop" {
    run compile_and_run "$TEST_CASES/undefined/filled_buffers/result_in_loop.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in result_in_loop.main" ]]
    [[ "$output" =~ "result_in_loop.zig:21:" ]]
    [[ "$output" =~ "result_in_loop.zig:15:" ]]
}

@test "detects use of undefined memory after a check whether a shortened slice is empty" {
    run compile_and_run "$TEST_CASES/undefined/filled_buffers/empty_shortened.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in empty_shortened.main" ]]
    [[ "$output" =~ "empty_shortened.zig:24:" ]]
    [[ "$output" =~ "empty_shortened.zig:19:" ]]
}

@test "detects use of undefined memory after a check whether a part of the heap buffer is empty" {
    run compile_and_run "$TEST_CASES/undefined/filled_buffers/empty_heap_part.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "undefined" ]]
    [[ "$output" =~ "in empty_heap_part.main" ]]
    [[ "$output" =~ "empty_heap_part.zig:22:" ]]
    [[ "$output" =~ "empty_heap_part.zig:19:" ]]
}

@test "detects use of undefined memory of a buffer that was filled, returned and set to undefined with @memset" {
    run compile_library_and_run "$TEST_CASES/undefined/filled_buffers/filled_or_other_memset.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use of value that may be undefined in filled_or_other_memset.load" ]]
    [[ "$output" =~ "filled_or_other_memset.zig:11:" ]]
    [[ "$output" =~ "filled_or_other_memset.zig:8:4)" ]]
}

@test "detects use of undefined memory of a buffer that was filled, returned and overwritten with undefined memory" {
    run compile_library_and_run "$TEST_CASES/undefined/filled_buffers/filled_or_other_memcpy.zig"
    [ "$status" -ne 0 ]
    [[ "$output" =~ "use of value that may be undefined in filled_or_other_memcpy.load" ]]
    [[ "$output" =~ "filled_or_other_memcpy.zig:13:" ]]
    [[ "$output" =~ "filled_or_other_memcpy.zig:8:4)" ]]
}
