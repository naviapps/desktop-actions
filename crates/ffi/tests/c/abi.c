#ifdef NDEBUG
#undef NDEBUG
#endif
#include "desktop_actions.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static char *take_json_text(DesktopActionsJson *owner, size_t *length) {
    DesktopActionsJsonView view = desktop_actions_json_view(owner);
    assert(view.code == 0 && view.data && view.length > 0);
    char *copy = malloc(view.length + 1);
    assert(copy);
    memcpy(copy, view.data, view.length);
    copy[view.length] = 0;
    if (length) {
        *length = view.length;
    }
    desktop_actions_json_destroy(owner);
    return copy;
}

static void expect_invalid_input(DesktopActionsJson *owner) {
    const char expected[] = "Invalid C input.";
    DesktopActionsJsonView view = desktop_actions_json_view(owner);
    assert(view.code == 1 && view.has_version == 0 && view.version == 0);
    assert(view.data && view.length == sizeof(expected) - 1);
    assert(memcmp(view.data, expected, view.length) == 0);
    desktop_actions_json_destroy(owner);
}

static void canonical_json(void) {
    const char *request =
        "{\"kind\":\"action.workspace.open-url\",\"input\":\"  https://example.com  \"}";
    for (unsigned i = 0; i < 1000; ++i) {
        DesktopActionsJson *owner =
            desktop_actions_action_normalize((const uint8_t *)request, strlen(request), 0);
        // Only the owned copy remains valid after the native owner is destroyed.
        size_t length;
        char *copy = take_json_text(owner, &length);
        DesktopActionsJson *second =
            desktop_actions_action_normalize((const uint8_t *)copy, length, 0);
        assert(desktop_actions_json_view(second).code == 0);
        desktop_actions_json_destroy(second);
        free(copy);
    }
    expect_invalid_input(desktop_actions_action_normalize(NULL, 0, 0));
    expect_invalid_input(
        desktop_actions_action_normalize((const uint8_t *)request, strlen(request), 99));
    const char *future = "{\"version\":999}";
    DesktopActionsJson *bad =
        desktop_actions_action_normalize((const uint8_t *)future, strlen(future), 1);
    DesktopActionsJsonView v = desktop_actions_json_view(bad);
    assert(v.code == 2 && v.has_version == 1 && v.version == 999);
    desktop_actions_json_destroy(bad);
    assert(desktop_actions_json_view(NULL).code != 0);
    desktop_actions_json_destroy(NULL);
}

static void text_input(void) {
    const char *request = "{\"identifier\":\"action.workspace.run-shortcut\",\"value\":\"MORNING\","
                          "\"platform\":\"macos\",\"shortcuts\":[\"Morning\",\"morning\"]}";
    DesktopActionsJson *owner =
        desktop_actions_text_input_evaluate((const uint8_t *)request, strlen(request));
    char *copy = take_json_text(owner, NULL);
    assert(strstr(copy, "ambiguous-shortcut") && strstr(copy, "\"canConfirm\":false"));
    free(copy);
    expect_invalid_input(desktop_actions_text_input_evaluate(NULL, 0));
    const char *invalid =
        "{\"identifier\":\"action.editing.copy\",\"value\":\"draft\",\"platform\":\"macos\"}";
    expect_invalid_input(
        desktop_actions_text_input_evaluate((const uint8_t *)invalid, strlen(invalid)));

    const uint8_t padded[] = {
        0xc2, 0xa0, 'c', 'a', 'f', 'e', 0xcc, 0x81, 0, '\n', 0xe2, 0x80, 0x89,
    };
    owner = desktop_actions_string_input_normalize(padded, sizeof padded);
    copy = take_json_text(owner, NULL);
    assert(strcmp(copy, "\"cafe\xcc\x81\\u0000\"") == 0);
    free(copy);
    expect_invalid_input(desktop_actions_string_input_normalize(NULL, 1));
    const uint8_t invalid_utf8[] = {0xff};
    expect_invalid_input(desktop_actions_string_input_normalize(invalid_utf8, sizeof invalid_utf8));
    const uint8_t blank[] = {0xc2, 0xa0};
    owner = desktop_actions_string_input_normalize(blank, sizeof blank);
    const DesktopActionsJsonView view = desktop_actions_json_view(owner);
    const char blank_error[] = "String input must not be empty.";
    assert(view.code == 1 && view.length == sizeof blank_error - 1);
    assert(memcmp(view.data, blank_error, view.length) == 0);
    desktop_actions_json_destroy(owner);
}

static void input_metadata(void) {
    const char *parameter =
        "{\"name\":\" url \",\"description\":\" URL \",\"exampleInput\":{\"shape\":\"string\","
        "\"value\":\" example \"}}";
    const char *expected =
        "{\"name\":\"url\",\"description\":\"URL\",\"exampleInput\":{\"shape\":\"string\","
        "\"value\":\"example\"}}";
    DesktopActionsJson *owner =
        desktop_actions_input_metadata_normalize((const uint8_t *)parameter, strlen(parameter), 0);
    DesktopActionsJsonView view = desktop_actions_json_view(owner);
    assert(view.code == 0 && view.data && view.length == strlen(expected));
    assert(memcmp(view.data, expected, view.length) == 0);
    desktop_actions_json_destroy(owner);
    expect_invalid_input(
        desktop_actions_input_metadata_normalize((const uint8_t *)parameter, strlen(parameter), 9));
}

static void planning(void) {
    const char *request = "{\"kind\":\"action.editing.copy\"}";
    DesktopActionsJson *owner =
        desktop_actions_inspect((const uint8_t *)request, strlen(request), 0,
                                DESKTOP_ACTIONS_INSPECT_ACTION_PLAN);
    char *copy = take_json_text(owner, NULL);
    assert(strstr(copy, "\"kind\":\"macos-editing-key\"") && strstr(copy, "accessibility-key-event"));
    free(copy);
    const char *bad = "[{\"method\":{\"kind\":\"hide-frontmost-application\",\"extra\":1}}]";
    owner = desktop_actions_inspect((const uint8_t *)bad, strlen(bad), 0,
                                    DESKTOP_ACTIONS_INSPECT_STEPS_METADATA);
    assert(desktop_actions_json_view(owner).code == 1);
    desktop_actions_json_destroy(owner);
    expect_invalid_input(
        desktop_actions_inspect((const uint8_t *)request, strlen(request), 99,
                                DESKTOP_ACTIONS_INSPECT_ACTION_PLAN));
    const char *identifier = "action.window.placement";
    owner = desktop_actions_inspect((const uint8_t *)identifier, strlen(identifier), 0,
                                    DESKTOP_ACTIONS_INSPECT_KIND_PLAN);
    copy = take_json_text(owner, NULL);
    assert(strstr(copy, "\"isExecutable\":true") && strstr(copy, "accessibility-windowing"));
    free(copy);
    const uint8_t invalid_utf8[] = {0xff};
    expect_invalid_input(desktop_actions_inspect(invalid_utf8, sizeof invalid_utf8, 0,
                                                 DESKTOP_ACTIONS_INSPECT_KIND_PLAN));
    owner = desktop_actions_inspect((const uint8_t *)identifier, strlen(identifier), 0,
                                    DESKTOP_ACTIONS_INSPECT_KIND_METADATA);
    copy = take_json_text(owner, NULL);
    assert(strstr(copy, "\"isExecutable\":true") && strstr(copy, "accessibility-windowing"));
    assert(!strstr(copy, "steps"));
    free(copy);
    owner = desktop_actions_inspect((const uint8_t *)request, strlen(request), 0,
                                    DESKTOP_ACTIONS_INSPECT_ACTION_METADATA);
    copy = take_json_text(owner, NULL);
    assert(strstr(copy, "\"isExecutable\":true") && strstr(copy, "accessibility-key-event"));
    assert(!strstr(copy, "steps"));
    free(copy);
    expect_invalid_input(desktop_actions_inspect(invalid_utf8, sizeof invalid_utf8, 0,
                                                 DESKTOP_ACTIONS_INSPECT_KIND_METADATA));
    expect_invalid_input(desktop_actions_inspect((const uint8_t *)request, strlen(request), 0, 99));
    assert(desktop_actions_action_is_executable((const uint8_t *)request, strlen(request), 0) == 1);
    assert(desktop_actions_action_is_executable((const uint8_t *)request, strlen(request), 99) == 0);
    assert(desktop_actions_action_is_executable(invalid_utf8, sizeof invalid_utf8, 0) == 0);
    const char *unsupported = "{\"kind\":\"action.workspace.run-shortcut\",\"input\":\"Morning\"}";
    assert(desktop_actions_action_is_executable((const uint8_t *)unsupported, strlen(unsupported),
                                                1) == 0);
}

static void action_run_ownership(void) {
    const char *request = "{\"kind\":\"action.editing.copy\"}";
    DesktopActionsActionRun *run =
        desktop_actions_run_create((const uint8_t *)request, strlen(request), 0, 0);
    assert(run);
    DesktopActionsJson *instruction = desktop_actions_run_next(run);
    assert(desktop_actions_json_view(instruction).code == 0);
    /* Keyboard steps cannot be dispatched by the focused-window adapter. */
    expect_invalid_input(desktop_actions_macos_perform_focused_window(run, 1));
    const char *success = "{\"status\":\"success\"}";
    assert(desktop_actions_run_record(run, 1, (const uint8_t *)success, strlen(success), 0.25, 1) ==
           0);
    DesktopActionsJson *terminal = desktop_actions_run_next(run);
    DesktopActionsJsonView view = desktop_actions_json_view(terminal);
    assert(view.code == 0 && view.data && view.length == 4 && memcmp(view.data, "null", 4) == 0);
    desktop_actions_json_destroy(terminal);
    DesktopActionsJson *owner = desktop_actions_run_report(run);
    desktop_actions_run_destroy(run);
    desktop_actions_run_destroy(NULL);
    char *claimed_instruction = take_json_text(instruction, NULL);
    assert(strstr(claimed_instruction,
                  "\"kind\":\"macos-editing-key\",\"letter\":99,\"shift\":false"));
    assert(strstr(claimed_instruction, "\"requiredPermissions\":[\"accessibility\"]"));
    assert(strstr(claimed_instruction, "\"macosSyntheticKeyEventsOnly\":true"));
    free(claimed_instruction);
    char *copy = take_json_text(owner, NULL);
    assert(strstr(copy, "\"status\":\"success\""));
    free(copy);

    const char *permissions[] = {"\"requiredPermissions\":[\"accessibility\"]",
                                 "\"requiredPermissions\":[]"};
    for (uint32_t target = 0; target < 2; target++) {
        run = desktop_actions_run_create((const uint8_t *)request, strlen(request), target, 0);
        assert(run);
        instruction = desktop_actions_run_next(run);
        expect_invalid_input(desktop_actions_run_next(run));
        desktop_actions_run_destroy(run);
        char *current_instruction = take_json_text(instruction, NULL);
        assert(strstr(current_instruction, permissions[target]));
        if (target == 0) {
            assert(strstr(current_instruction,
                          "\"kind\":\"macos-editing-key\",\"letter\":99,\"shift\":false"));
            assert(strstr(current_instruction, "\"macosSyntheticKeyEventsOnly\":true"));
        } else {
            assert(strstr(current_instruction,
                          "\"kind\":\"key-event\",\"keyCode\":67,\"modifiers\":8"));
            assert(strstr(current_instruction, "\"macosSyntheticKeyEventsOnly\":false"));
        }
        free(current_instruction);
    }

    const char *mixed = "{\"kind\":\"action.system.show-desktop\"}";
    run = desktop_actions_run_create((const uint8_t *)mixed, strlen(mixed), 0, 0);
    assert(run);
    const char *denied = "{\"status\":\"failure\",\"error\":{\"code\":\"permission-denied\","
                         "\"diagnosticMessage\":\"Denied\",\"permission\":\"accessibility\"}}";
    char *primary = take_json_text(desktop_actions_run_next(run), NULL);
    assert(strstr(primary, "\"kind\":\"apple-script\""));
    assert(strstr(primary, "\"macosSyntheticKeyEventsOnly\":false"));
    free(primary);
    assert(desktop_actions_run_record(run, 1, (const uint8_t *)denied, strlen(denied), 0, 0) == 0);
    char *fallback = take_json_text(desktop_actions_run_next(run), NULL);
    assert(strstr(fallback, "\"kind\":\"key-event\""));
    assert(strstr(fallback, "\"macosSyntheticKeyEventsOnly\":false"));
    free(fallback);
    desktop_actions_run_destroy(run);

    const char *steps = "[]";
    DesktopActionsActionRun *empty =
        desktop_actions_run_create((const uint8_t *)steps, strlen(steps), 1, 1);
    assert(empty);
    desktop_actions_run_destroy(empty);
}

static void keyboard_dispatch_contract(void) {
    const struct {
        const char *input;
        uint32_t platform;
        uint32_t kind;
        const char *method;
    } cases[] = {
        {"{\"kind\":\"action.editing.redo\"}", 0, 0,
         "\"kind\":\"macos-editing-key\",\"letter\":122,\"shift\":true"},
        {"{\"kind\":\"action.keyboard.shortcut\",\"input\":\"ctrl+page-down\"}", 0, 0,
         "\"kind\":\"key-event\",\"keyCode\":121,\"modifiers\":8"},
        {"{\"kind\":\"action.keyboard.shortcut\",\"input\":\"ctrl+page-down\"}", 1, 0,
         "\"kind\":\"windows-physical-key\",\"usage\":78,\"modifiers\":8"},
        {"[{\"method\":{\"kind\":\"keyboard-shortcut\",\"value\":\"cmd+shift+z\"}"
         "}]",
         0, 1, "\"kind\":\"key-event\",\"keyCode\":6,\"modifiers\":3"},
    };
    for (size_t index = 0; index < sizeof(cases) / sizeof(cases[0]); ++index) {
        const char *input = cases[index].input;
        DesktopActionsActionRun *run = desktop_actions_run_create(
            (const uint8_t *)input, strlen(input), cases[index].platform, cases[index].kind);
        assert(run);
        char *instruction = take_json_text(desktop_actions_run_next(run), NULL);
        assert(strstr(instruction, cases[index].method));
        free(instruction);
        desktop_actions_run_destroy(run);
    }
}

static void semantic_editing_contract(void) {
    const struct {
        const char *request;
        const char *method[2];
    } cases[] = {
        {"{\"kind\":\"action.editing.select-all\"}",
         {"\"letter\":97,\"shift\":false", "\"keyCode\":65,\"modifiers\":8"}},
        {"{\"kind\":\"action.editing.find-in-app\"}",
         {"\"letter\":102,\"shift\":false", "\"keyCode\":70,\"modifiers\":8"}},
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        const char *request = cases[i].request;
        char envelope[96];
        int length = snprintf(envelope, sizeof(envelope), "{\"version\":1,\"action\":%s}", request);
        assert(length > 0 && (size_t)length < sizeof(envelope));
        DesktopActionsJson *owner =
            desktop_actions_action_normalize((const uint8_t *)envelope, (size_t)length, 1);
        DesktopActionsJsonView view = desktop_actions_json_view(owner);
        assert(view.code == 0 && view.data && view.length == (size_t)length);
        assert(memcmp(view.data, envelope, view.length) == 0);
        desktop_actions_json_destroy(owner);

        for (uint32_t platform = 0; platform < 2; ++platform) {
            owner = desktop_actions_inspect((const uint8_t *)request, strlen(request), platform,
                                            DESKTOP_ACTIONS_INSPECT_ACTION_PLAN);
            char *copy = take_json_text(owner, NULL);
            assert(strstr(copy, cases[i].method[platform]));
            assert((strstr(copy, "accessibility-key-event") != NULL) == (platform == 0));
            free(copy);
        }
    }
}

static void result_codecs(void) {
    const char *spec =
        "{\"code\":\"native-failed\",\"diagnosticMessage\":\"  \",\"nativeCode\":87}";
    DesktopActionsJson *owner = desktop_actions_error_create((const uint8_t *)spec, strlen(spec));
    size_t length;
    char *copy = take_json_text(owner, &length);
    owner = desktop_actions_result_normalize((const uint8_t *)copy, length, 0);
    assert(desktop_actions_json_view(owner).code == 0);
    desktop_actions_json_destroy(owner);
    free(copy);
    const char *duplicate = "{\"status\":\"success\",\"status\":\"success\"}";
    owner = desktop_actions_result_normalize((const uint8_t *)duplicate, strlen(duplicate), 1);
    assert(desktop_actions_json_view(owner).code == 1);
    desktop_actions_json_destroy(owner);
    owner = desktop_actions_execution_report_create((const uint8_t *)"[]", 2);
    assert(desktop_actions_json_view(owner).code == 0);
    desktop_actions_json_destroy(owner);
    expect_invalid_input(desktop_actions_result_normalize((const uint8_t *)"{}", 2, 99));
    expect_invalid_input(desktop_actions_result_normalize(NULL, 0, 0));
    expect_invalid_input(desktop_actions_error_create(NULL, SIZE_MAX));
    expect_invalid_input(desktop_actions_execution_report_create(NULL, SIZE_MAX));
}

static void windows_lifetime_without_effects(void) {
    const char *action = "{\"kind\":\"action.editing.copy\"}";
    assert(desktop_actions_windows_create_for_target((const uint8_t *)action, strlen(action),
                                                     NULL) == NULL);
    desktop_actions_windows_target_destroy(NULL);
#ifndef _WIN32
    assert(desktop_actions_windows_target_capture() == NULL);
#endif
    DesktopActionsWindowsRun *run =
        desktop_actions_windows_create((const uint8_t *)action, strlen(action));
    assert(run);
    desktop_actions_windows_cancel(run);
    DesktopActionsJson *owner = desktop_actions_windows_execute(run);
    DesktopActionsJsonView view = desktop_actions_json_view(owner);
    const char *cancelled = "{\"status\":\"cancelled\"}";
    assert(view.code == 0 && view.length == strlen(cancelled));
    assert(memcmp(view.data, cancelled, view.length) == 0);
    desktop_actions_json_destroy(owner);
    owner = desktop_actions_windows_execute(run);
    assert(desktop_actions_json_view(owner).code == 1);
    desktop_actions_json_destroy(owner);
    desktop_actions_windows_destroy(run);
    desktop_actions_windows_cancel(NULL);
    desktop_actions_windows_destroy(NULL);
    assert(desktop_actions_windows_create(NULL, 0) == NULL);
}

static void ordered_sequences(void) {
    assert(desktop_actions_sequence_create(2, 99) == NULL);
    assert(desktop_actions_sequence_next(NULL) == 0);
    assert(desktop_actions_sequence_record(NULL, 1, 1) != 0);
    assert(desktop_actions_sequence_summary(NULL).status == UINT32_MAX);
    desktop_actions_sequence_cancel(NULL);
    desktop_actions_sequence_destroy(NULL);
    DesktopActionsActionSequence *sequence = desktop_actions_sequence_create(2, 1);
    assert(sequence);
    assert(desktop_actions_sequence_record(sequence, 1, 1) != 0);
    assert(desktop_actions_sequence_next(sequence) == 1);
    assert(desktop_actions_sequence_next(sequence) == 0);
    assert(desktop_actions_sequence_record(sequence, 1, 99) != 0);
    assert(desktop_actions_sequence_record(sequence, 2, 1) != 0);
    assert(desktop_actions_sequence_record(sequence, 1, 2) == 0);
    assert(desktop_actions_sequence_next(sequence) == 2);
    assert(desktop_actions_sequence_record(sequence, 2, 1) == 0);
    DesktopActionsSequenceSummary summary = desktop_actions_sequence_summary(sequence);
    assert(summary.status == 1 && summary.recorded_count == 2 && !summary.all_actions_succeeded);
    desktop_actions_sequence_cancel(sequence);
    assert(desktop_actions_sequence_summary(sequence).status == 1);
    desktop_actions_sequence_destroy(sequence);
    sequence = desktop_actions_sequence_create(2, 1);
    assert(desktop_actions_sequence_next(sequence) == 1);
    assert(desktop_actions_sequence_record(sequence, 1, 5) == 0);
    assert(desktop_actions_sequence_next(sequence) == 0);
    assert(desktop_actions_sequence_summary(sequence).status == 4);
    desktop_actions_sequence_destroy(sequence);
}

int main(void) {
    ordered_sequences();
    assert(desktop_actions_abi_version() == DESKTOP_ACTIONS_ABI_VERSION);
    assert(sizeof(DesktopActionsKeyStroke) == 4 && sizeof(DesktopActionsKeyResult) == 8);
    assert(sizeof(DesktopActionsJsonView) == 32 && offsetof(DesktopActionsJsonView, data) == 16);
    DesktopActionsJson *catalog = desktop_actions_catalog();
    DesktopActionsJsonView view = desktop_actions_json_view(catalog);
    assert(view.code == 0 && view.length > 0 && view.data[0] == '[');
    desktop_actions_json_destroy(catalog);
    canonical_json();
    text_input();
    input_metadata();
    planning();
    semantic_editing_contract();
    action_run_ownership();
    keyboard_dispatch_contract();
    windows_lifetime_without_effects();
    result_codecs();
    const char *shortcut = "ctrl-page-down";
    DesktopActionsKeyResult key =
        desktop_actions_parse_shortcut((const uint8_t *)shortcut, strlen(shortcut));
    assert(key.code == 0 && key.stroke.usage == 0x4e && key.stroke.modifiers == 8);
    assert(desktop_actions_macos_key_code(key.stroke.usage) == 0x79);
    assert(desktop_actions_macos_key_code(0xffff) == -1);
    const char *media = "action.media.play-pause";
    assert(desktop_actions_system_key((const uint8_t *)media, strlen(media), 0) == 16);
    assert(desktop_actions_system_key((const uint8_t *)media, strlen(media), 1) == 0xb3);
    assert(desktop_actions_system_key((const uint8_t *)media, strlen(media), 99) == -1);
    assert(desktop_actions_system_key(NULL, 0, 0) == -1);
    assert(desktop_actions_execution_create(0, 10) == NULL);
    assert(desktop_actions_execution_create(1, 0) == NULL);
    DesktopActionsExecutionPool *pool = desktop_actions_execution_create(1, 10);
    assert(pool);
    uint64_t id = desktop_actions_execution_reserve(pool, 1, 0);
    assert(id != 0 && desktop_actions_execution_deadline(pool, id) == 11);
    assert(desktop_actions_execution_timeout(pool, id, 12) == 3);
    assert(desktop_actions_execution_reserve(pool, 12, 0) == 0);
    assert(desktop_actions_execution_finish(pool, id, 12) == 0);
    id = desktop_actions_execution_reserve(pool, 12, 0);
    assert(id != 0 && desktop_actions_execution_finish(pool, id, 13) == 1);
    assert(desktop_actions_execution_finish(pool, id, 12) == 0);
    desktop_actions_execution_destroy(pool);
    desktop_actions_execution_destroy(NULL);
    return 0;
}
