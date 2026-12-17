#ifdef NDEBUG
#undef NDEBUG
#endif
#include "desktop_actions.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef __APPLE__
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#endif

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

static void action_codecs_reject_invalid_utf8(void) {
    const char replacement[] = "\xef\xbf\xbd";
    const char *const valid[] = {
        "{\"kind\":\"action.workspace.open-folder\",\"input\":\"/fixture/\xef\xbf\xbd\"}",
        ("{\"version\":1,\"action\":{\"kind\":\"action.workspace.open-folder\","
         "\"input\":\"/fixture/\xef\xbf\xbd\"}}"),
        "{\"shape\":\"string\",\"value\":\"/fixture/\xef\xbf\xbd\"}",
    };
    for (uint32_t kind = 0; kind < sizeof(valid) / sizeof(valid[0]); ++kind) {
        char wire[128];
        size_t length = strlen(valid[kind]);
        assert(length < sizeof wire);
        memcpy(wire, valid[kind], length + 1);
        DesktopActionsJson *owner =
            kind < 2 ? desktop_actions_action_normalize((const uint8_t *)wire, length, kind)
                     : desktop_actions_input_normalize((const uint8_t *)wire, length);
        char *canonical = take_json_text(owner, NULL);
        assert(strcmp(canonical, wire) == 0);
        free(canonical);

        char *text = strstr(wire, replacement);
        assert(text);
        *text = (char)0xff;
        owner = kind < 2 ? desktop_actions_action_normalize((const uint8_t *)wire, length, kind)
                         : desktop_actions_input_normalize((const uint8_t *)wire, length);
        DesktopActionsJsonView error = desktop_actions_json_view(owner);
        assert(error.code == 1 && error.has_version == 0 && error.data && error.length > 0);
        desktop_actions_json_destroy(owner);
    }
}

static uint8_t missing_directory(const void *context, const uint8_t *path, size_t length) {
    const char *expected = context;
    assert(strlen(expected) == length && memcmp(expected, path, length) == 0);
    return 0;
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

    const char *folder = "{\"identifier\":\"action.workspace.open-folder\","
                         "\"value\":\" /fixture/\\u4f8b \\n\",\"platform\":\"macos\"}";
    owner = desktop_actions_text_input_evaluate_with_directory_lookup(
        (const uint8_t *)folder, strlen(folder), "/fixture/\xe4\xbe\x8b", missing_directory);
    copy = take_json_text(owner, NULL);
    assert(strstr(copy, "directory-unavailable") && strstr(copy, "\"canConfirm\":false"));
    free(copy);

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

    DesktopActionsStringInputRange range =
        desktop_actions_string_input_range(padded, sizeof padded);
    const uint8_t text[] = {'c', 'a', 'f', 'e', 0xcc, 0x81, 0};
    assert(range.code == 0 && range.offset == 2 && range.length == sizeof text);
    assert(memcmp(padded + range.offset, text, range.length) == 0);
    range = desktop_actions_string_input_range(text, sizeof text);
    assert(range.code == 0 && range.offset == 0 && range.length == sizeof text);

    range = desktop_actions_string_input_range(NULL, 1);
    assert(range.code == 1 && range.offset == 0 && range.length == 0);
    range = desktop_actions_string_input_range(text, 0);
    assert(range.code == 1 && range.offset == 0 && range.length == 0);
    range = desktop_actions_string_input_range(invalid_utf8, sizeof invalid_utf8);
    assert(range.code == 1 && range.offset == 0 && range.length == 0);
    range = desktop_actions_string_input_range(blank, sizeof blank);
    assert(range.code == 1 && range.offset == 0 && range.length == 0);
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
    assert(desktop_actions_macos_perform_step(run, 1, NULL, NULL, NULL) == 1);
    assert(desktop_actions_run_record(run, 1, NULL, 0, 0.25, 1) == 1);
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
    assert(strstr(claimed_instruction, "\"prerequisites\":[\"synthetic-key-events\"]"));
    free(claimed_instruction);
    char *copy = take_json_text(owner, NULL);
    assert(strstr(copy, "\"status\":\"success\""));
    assert(strstr(copy, "\"requiredPermissions\":[\"accessibility\"]"));
    free(copy);

    const char *prerequisites[] = {"\"prerequisites\":[\"synthetic-key-events\"]",
                                   "\"prerequisites\":[]"};
    for (uint32_t target = 0; target < 2; target++) {
        run = desktop_actions_run_create((const uint8_t *)request, strlen(request), target, 0);
        assert(run);
        instruction = desktop_actions_run_next(run);
        expect_invalid_input(desktop_actions_run_next(run));
        desktop_actions_run_destroy(run);
        char *current_instruction = take_json_text(instruction, NULL);
        assert(strstr(current_instruction, prerequisites[target]));
        if (target == 0) {
            assert(strstr(current_instruction,
                          "\"kind\":\"macos-editing-key\",\"letter\":99,\"shift\":false"));
        } else {
            assert(strstr(current_instruction,
                          "\"kind\":\"key-event\",\"keyCode\":67,\"modifiers\":8"));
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
    assert(strstr(primary,
                  "\"prerequisites\":[\"accessibility\",\"start-system-events\",\"automation\"]"));
    free(primary);
    assert(desktop_actions_run_record(run, 1, (const uint8_t *)denied, strlen(denied), 0, 0) == 0);
    char *fallback = take_json_text(desktop_actions_run_next(run), NULL);
    assert(strstr(fallback, "\"kind\":\"key-event\""));
    assert(strstr(fallback, "\"prerequisites\":[\"accessibility\"]"));
    free(fallback);
    desktop_actions_run_destroy(run);

    const char *steps = "[]";
    DesktopActionsActionRun *empty =
        desktop_actions_run_create((const uint8_t *)steps, strlen(steps), 1, 1);
    assert(empty);
    desktop_actions_run_destroy(empty);
}

static void expect_terminal_macos_step(DesktopActionsMacosRunStep step,
                                       DesktopActionsMacosDispatch dispatch) {
    assert(step.dispatch == dispatch && step.id == 0 && step.step == NULL);
    for (size_t index = 0; index < sizeof(step.prerequisites) / sizeof(step.prerequisites[0]);
         ++index) {
        assert(step.prerequisites[index] == DESKTOP_ACTIONS_MACOS_PREREQUISITE_NONE);
    }
}

static void typed_macos_run(void) {
    expect_terminal_macos_step(desktop_actions_macos_run_next(NULL, 0),
                               DESKTOP_ACTIONS_MACOS_DISPATCH_INVALID);

    const char *mixed = "{\"kind\":\"action.system.show-desktop\"}";
    const char *denied = "{\"status\":\"failure\",\"error\":{\"code\":\"permission-denied\","
                         "\"diagnosticMessage\":\"Denied\",\"permission\":\"accessibility\"}}";
    const char *success = "{\"status\":\"success\"}";
    DesktopActionsActionRun *run =
        desktop_actions_run_create((const uint8_t *)mixed, strlen(mixed), 0, 0);
    assert(run);
    expect_terminal_macos_step(desktop_actions_macos_run_next(run, 2),
                               DESKTOP_ACTIONS_MACOS_DISPATCH_INVALID);

    DesktopActionsMacosRunStep primary = desktop_actions_macos_run_next(run, 0);
    assert(primary.id == 1 && primary.dispatch == DESKTOP_ACTIONS_MACOS_DISPATCH_SUBPROCESS);
    assert(primary.step == NULL);
    assert(primary.prerequisites[0] == DESKTOP_ACTIONS_MACOS_PREREQUISITE_ACCESSIBILITY);
    assert(primary.prerequisites[1] == DESKTOP_ACTIONS_MACOS_PREREQUISITE_START_SYSTEM_EVENTS);
    assert(primary.prerequisites[2] == DESKTOP_ACTIONS_MACOS_PREREQUISITE_AUTOMATION);
    expect_invalid_input(desktop_actions_run_next(run));
    assert(desktop_actions_run_record(run, primary.id, (const uint8_t *)denied, strlen(denied), 0,
                                     0) == 0);

    DesktopActionsMacosRunStep fallback = desktop_actions_macos_run_next(run, 1);
    assert(fallback.id == 2 && fallback.dispatch == DESKTOP_ACTIONS_MACOS_DISPATCH_NATIVE);
    assert(fallback.prerequisites[0] == DESKTOP_ACTIONS_MACOS_PREREQUISITE_ACCESSIBILITY);
    assert(fallback.prerequisites[1] == DESKTOP_ACTIONS_MACOS_PREREQUISITE_NONE);
    assert(fallback.prerequisites[2] == DESKTOP_ACTIONS_MACOS_PREREQUISITE_NONE);
    expect_terminal_macos_step(desktop_actions_macos_run_next(run, 0),
                               DESKTOP_ACTIONS_MACOS_DISPATCH_INVALID);
    assert(desktop_actions_run_record(run, fallback.id, (const uint8_t *)success, strlen(success),
                                     0, 0) == 0);
    expect_terminal_macos_step(desktop_actions_macos_run_next(run, 1),
                               DESKTOP_ACTIONS_MACOS_DISPATCH_FINISHED);
    desktop_actions_run_destroy(run);
    char *detail = take_json_text(fallback.step, NULL);
    assert(strncmp(detail, "{\"method\":", strlen("{\"method\":")) == 0);
    assert(strstr(detail, "\"kind\":\"key-event\"") && strstr(detail, "\"isFallback\":true"));
    free(detail);

    const char *invalid = "{\"kind\":\"not-an-action\"}";
    run = desktop_actions_run_create((const uint8_t *)invalid, strlen(invalid), 0, 0);
    assert(run);
    DesktopActionsMacosRunStep host = desktop_actions_macos_run_next(run, 0);
    assert(host.id == 1 && host.dispatch == DESKTOP_ACTIONS_MACOS_DISPATCH_HOST);
    desktop_actions_run_destroy(run);
    detail = take_json_text(host.step, NULL);
    assert(strstr(detail, "\"kind\":\"invalid-input\""));
    free(detail);

    const char *copy = "{\"kind\":\"action.editing.copy\"}";
    for (uint32_t target = 0; target < 2; ++target) {
        run = desktop_actions_run_create((const uint8_t *)copy, strlen(copy), target, 0);
        assert(run);
        if (target == 1) {
            expect_terminal_macos_step(desktop_actions_macos_run_next(run, 0),
                                       DESKTOP_ACTIONS_MACOS_DISPATCH_INVALID);
        }
        char *legacy = take_json_text(desktop_actions_run_next(run), NULL);
        assert(strstr(legacy, "\"id\":1"));
        free(legacy);
        expect_terminal_macos_step(desktop_actions_macos_run_next(run, 0),
                                   DESKTOP_ACTIONS_MACOS_DISPATCH_INVALID);
        desktop_actions_run_destroy(run);
    }
}

static void managed_macos_progression(void) {
    const char request[] = "{\"kind\":\"action.system.show-desktop\"}";
    const char success[] = "{\"status\":\"success\"}";
    const DesktopActionsMacosDispatch invalid = DESKTOP_ACTIONS_MACOS_DISPATCH_INVALID;
    expect_terminal_macos_step(
        desktop_actions_macos_run_advance(NULL, 0, DESKTOP_ACTIONS_MACOS_ADVANCE_BEGIN), invalid);

    DesktopActionsActionRun *run =
        desktop_actions_run_create((const uint8_t *)request, sizeof(request) - 1, 0, 0);
    assert(run);
    expect_terminal_macos_step(
        desktop_actions_macos_run_advance(run, 1, DESKTOP_ACTIONS_MACOS_ADVANCE_BEGIN), invalid);
    expect_terminal_macos_step(
        desktop_actions_macos_run_advance(run, 0, DESKTOP_ACTIONS_MACOS_ADVANCE_COMMIT), invalid);

    DesktopActionsMacosRunStep primary =
        desktop_actions_macos_run_advance(run, 0, DESKTOP_ACTIONS_MACOS_ADVANCE_BEGIN);
    assert(primary.id == 1 && primary.dispatch == DESKTOP_ACTIONS_MACOS_DISPATCH_SUBPROCESS);
    assert(primary.step == NULL);
    assert(primary.prerequisites[0] == DESKTOP_ACTIONS_MACOS_PREREQUISITE_ACCESSIBILITY);
    assert(primary.prerequisites[1] == DESKTOP_ACTIONS_MACOS_PREREQUISITE_START_SYSTEM_EVENTS);
    assert(primary.prerequisites[2] == DESKTOP_ACTIONS_MACOS_PREREQUISITE_AUTOMATION);
    expect_invalid_input(desktop_actions_run_next(run));
    expect_terminal_macos_step(desktop_actions_macos_run_next(run, 0), invalid);
    assert(desktop_actions_run_record(run, primary.id, (const uint8_t *)success,
                                     sizeof(success) - 1, 0.0, 1) == 1);
    expect_terminal_macos_step(
        desktop_actions_macos_run_advance(run, primary.id, DESKTOP_ACTIONS_MACOS_ADVANCE_COMMIT),
        invalid);
    expect_terminal_macos_step(
        desktop_actions_macos_run_advance(run, primary.id, UINT32_MAX), invalid);
    expect_invalid_input(desktop_actions_run_report(run));

    DesktopActionsMacosRunStep fallback = desktop_actions_macos_run_advance(
        run, primary.id, DESKTOP_ACTIONS_MACOS_ADVANCE_DENIED_AUTOMATION);
    assert(fallback.id == 2 && fallback.dispatch == DESKTOP_ACTIONS_MACOS_DISPATCH_NATIVE);
    assert(fallback.step == NULL);
    assert(fallback.prerequisites[0] == DESKTOP_ACTIONS_MACOS_PREREQUISITE_ACCESSIBILITY);
    assert(fallback.prerequisites[1] == DESKTOP_ACTIONS_MACOS_PREREQUISITE_NONE);
    assert(fallback.prerequisites[2] == DESKTOP_ACTIONS_MACOS_PREREQUISITE_NONE);
    expect_terminal_macos_step(
        desktop_actions_macos_run_advance(run, primary.id,
                                          DESKTOP_ACTIONS_MACOS_ADVANCE_DISPATCH_FAILED),
        invalid);
    expect_terminal_macos_step(
        desktop_actions_macos_run_advance(run, fallback.id,
                                          DESKTOP_ACTIONS_MACOS_ADVANCE_DENIED_AUTOMATION),
        invalid);
    expect_terminal_macos_step(
        desktop_actions_macos_run_advance(run, fallback.id,
                                          DESKTOP_ACTIONS_MACOS_ADVANCE_DISPATCH_FAILED),
        DESKTOP_ACTIONS_MACOS_DISPATCH_FINISHED);
    expect_terminal_macos_step(
        desktop_actions_macos_run_advance(run, fallback.id,
                                          DESKTOP_ACTIONS_MACOS_ADVANCE_DISPATCH_FAILED),
        invalid);

    char *report = take_json_text(desktop_actions_run_report(run), NULL);
    const char *attempt = strstr(report, "\"attempts\":[");
    assert(attempt && strstr(attempt, "\"requiredPermissions\":[\"accessibility\",\"automation\"],"
                                      "\"isFallback\":false,\"result\":{\"status\":\"failure\","
                                      "\"error\":{\"code\":\"permission-denied\","
                                      "\"diagnosticMessage\":\"Permission denied: automation\","
                                      "\"permission\":\"automation\"}}"));
    assert(strstr(attempt, "\"requiredPermissions\":[\"accessibility\"],\"isFallback\":true,"
                           "\"result\":{\"status\":\"failure\",\"error\":{\"code\":\"internal-error\","
                           "\"diagnosticMessage\":\"Native action dispatch failed.\"}}"));
    assert(strstr(report, "\"finalResult\":{\"status\":\"failure\",\"error\":{"
                          "\"code\":\"internal-error\","
                          "\"diagnosticMessage\":\"Native action dispatch failed.\"}}"));
    assert(strstr(report, "\"notifyAutomationDenied\":true"));
    assert(!strstr(report, "\"automationErrorNumber\":"));
    free(report);
    desktop_actions_run_destroy(run);

    for (uint32_t platform = 0; platform < 2; ++platform) {
        run = desktop_actions_run_create((const uint8_t *)request, sizeof(request) - 1, platform, 0);
        assert(run);
        if (platform == 1) {
            expect_terminal_macos_step(
                desktop_actions_macos_run_advance(run, 0, DESKTOP_ACTIONS_MACOS_ADVANCE_BEGIN),
                invalid);
        }
        free(take_json_text(desktop_actions_run_next(run), NULL));
        expect_terminal_macos_step(
            desktop_actions_macos_run_advance(run, 0, DESKTOP_ACTIONS_MACOS_ADVANCE_BEGIN), invalid);
        assert(desktop_actions_run_record(run, 1, (const uint8_t *)success, sizeof(success) - 1,
                                         0.0, 1) == 0);
        expect_terminal_macos_step(
            desktop_actions_macos_run_advance(run, 0, DESKTOP_ACTIONS_MACOS_ADVANCE_BEGIN), invalid);
        desktop_actions_run_destroy(run);
    }
}

static void managed_macos_classification(void) {
    const struct {
        const char *method;
        DesktopActionsMacosDispatch dispatch;
        DesktopActionsMacosPrerequisite prerequisites[2];
        uint32_t outcome;
        const char *error;
    } cases[] = {
        {"{\"kind\":\"macos-editing-key\",\"letter\":99,\"shift\":false}",
         DESKTOP_ACTIONS_MACOS_DISPATCH_EDITING,
         {DESKTOP_ACTIONS_MACOS_PREREQUISITE_SYNTHETIC_KEY_EVENTS},
         DESKTOP_ACTIONS_MACOS_ADVANCE_DENIED_ACCESSIBILITY,
         "\"code\":\"permission-denied\",\"diagnosticMessage\":\"Permission denied: accessibility\","
         "\"permission\":\"accessibility\""},
        {"{\"kind\":\"screen-capture\",\"arguments\":[]}", DESKTOP_ACTIONS_MACOS_DISPATCH_SUBPROCESS,
         {DESKTOP_ACTIONS_MACOS_PREREQUISITE_SCREEN_RECORDING},
         DESKTOP_ACTIONS_MACOS_ADVANCE_DENIED_SCREEN_RECORDING,
         "\"code\":\"permission-denied\",\"diagnosticMessage\":\"Permission denied: screen-recording\","
         "\"permission\":\"screen-recording\""},
        {"{\"kind\":\"apple-script\",\"source\":\"return 1\",\"launchesSystemEvents\":true,"
         "\"usesAccessibility\":false}",
         DESKTOP_ACTIONS_MACOS_DISPATCH_SUBPROCESS,
         {DESKTOP_ACTIONS_MACOS_PREREQUISITE_START_SYSTEM_EVENTS,
          DESKTOP_ACTIONS_MACOS_PREREQUISITE_AUTOMATION},
         DESKTOP_ACTIONS_MACOS_ADVANCE_SYSTEM_EVENTS_UNAVAILABLE,
         "\"code\":\"internal-error\",\"diagnosticMessage\":\"System Events is not running.\""},
        {"{\"kind\":\"invalid-input\",\"message\":\"Malformed action\"}",
         DESKTOP_ACTIONS_MACOS_DISPATCH_HOST, {DESKTOP_ACTIONS_MACOS_PREREQUISITE_NONE},
         DESKTOP_ACTIONS_MACOS_ADVANCE_COMMIT,
         "\"code\":\"invalid-input\",\"diagnosticMessage\":\"Malformed action\""},
        {"{\"kind\":\"lock-session\"}", DESKTOP_ACTIONS_MACOS_DISPATCH_HOST,
         {DESKTOP_ACTIONS_MACOS_PREREQUISITE_NONE}, DESKTOP_ACTIONS_MACOS_ADVANCE_COMMIT,
         "\"code\":\"unsupported-action\",\"diagnosticMessage\":\"This instruction requires Windows.\""},
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        char steps[160];
        int length = snprintf(steps, sizeof(steps), "[{\"method\":%s}]", cases[i].method);
        assert(length > 0 && (size_t)length < sizeof(steps));
        DesktopActionsActionRun *run =
            desktop_actions_run_create((const uint8_t *)steps, (size_t)length, 0, 1);
        assert(run);
        DesktopActionsMacosRunStep step =
            desktop_actions_macos_run_advance(run, 0, DESKTOP_ACTIONS_MACOS_ADVANCE_BEGIN);
        assert(step.id == 1 && step.dispatch == cases[i].dispatch && step.step == NULL);
        assert(step.prerequisites[0] == cases[i].prerequisites[0]);
        assert(step.prerequisites[1] == cases[i].prerequisites[1]);
        assert(step.prerequisites[2] == DESKTOP_ACTIONS_MACOS_PREREQUISITE_NONE);
        expect_invalid_input(desktop_actions_run_report(run));
        expect_terminal_macos_step(desktop_actions_macos_run_advance(run, step.id, cases[i].outcome),
                                   DESKTOP_ACTIONS_MACOS_DISPATCH_FINISHED);
        char *report = take_json_text(desktop_actions_run_report(run), NULL);
        assert(strstr(report, cases[i].error));
        assert(strstr(report, "\"notifyAutomationDenied\":false"));
        free(report);
        desktop_actions_run_destroy(run);
    }

    // Approval can be withdrawn while a host instruction is outstanding.
    const char malformed[] = "{";
    DesktopActionsActionRun *run =
        desktop_actions_run_create((const uint8_t *)malformed, sizeof(malformed) - 1, 0, 0);
    assert(run);
    DesktopActionsMacosRunStep step =
        desktop_actions_macos_run_advance(run, 0, DESKTOP_ACTIONS_MACOS_ADVANCE_BEGIN);
    assert(step.id == 1 && step.dispatch == DESKTOP_ACTIONS_MACOS_DISPATCH_HOST && !step.step);
    expect_invalid_input(desktop_actions_run_report(run));
    desktop_actions_run_destroy(run);
}

struct CancelledKeyboardDispatch {
    DesktopActionsActionRun *run;
    const char *message;
    unsigned *checks;
    unsigned diagnostics;
};

static uint8_t cancel_keyboard_dispatch(const void *context) {
    const struct CancelledKeyboardDispatch *dispatch = context;
    ++*dispatch->checks;
    expect_invalid_input(desktop_actions_run_next(dispatch->run));
    assert(desktop_actions_run_record(dispatch->run, 1, NULL, 0, 0.0, 0) == 1);
    expect_terminal_macos_step(
        desktop_actions_macos_run_advance(dispatch->run, 1, DESKTOP_ACTIONS_MACOS_ADVANCE_COMMIT),
        DESKTOP_ACTIONS_MACOS_DISPATCH_INVALID);
    return 0;
}

static void keyboard_dispatch_diagnostic(void *context, uint32_t warning,
                                         const uint8_t *message, size_t length) {
    struct CancelledKeyboardDispatch *dispatch = context;
    assert(warning == 0 && length == strlen(dispatch->message));
    assert(memcmp(message, dispatch->message, length) == 0);
    ++dispatch->diagnostics;
}

static void keyboard_dispatch_contract(void) {
    const struct {
        const char *input;
        uint32_t platform;
        uint32_t kind;
        const char *method;
        const char *posting_failure;
    } cases[] = {
        {"{\"kind\":\"action.editing.redo\"}", 0, 0,
         "\"kind\":\"macos-editing-key\",\"letter\":122,\"shift\":true",
         "Failed to post key stroke event"},
        {"{\"kind\":\"action.keyboard.shortcut\",\"input\":\"ctrl+page-down\"}", 0, 0,
         "\"kind\":\"key-event\",\"keyCode\":121,\"modifiers\":8", "Failed to post key stroke event"},
        {"{\"kind\":\"action.keyboard.shortcut\",\"input\":\"ctrl+page-down\"}", 1, 0,
         "\"kind\":\"windows-physical-key\",\"usage\":78,\"modifiers\":8", NULL},
        {"{\"kind\":\"action.media.play-pause\"}", 0, 0, "\"kind\":\"system-key\",\"code\":16",
         "Failed to post system key event"},
        {"{\"kind\":\"action.media.play-pause\"}", 1, 0, "\"kind\":\"system-key\",\"code\":179", NULL},
        {"[{\"method\":{\"kind\":\"keyboard-shortcut\",\"value\":\"cmd+shift+z\"}"
         "}]",
         0, 1, "\"kind\":\"key-event\",\"keyCode\":6,\"modifiers\":3", "Failed to post key stroke event"},
    };
    for (size_t index = 0; index < sizeof(cases) / sizeof(cases[0]); ++index) {
        const char *input = cases[index].input;
        DesktopActionsActionRun *run = desktop_actions_run_create(
            (const uint8_t *)input, strlen(input), cases[index].platform, cases[index].kind);
        assert(run);
        assert(desktop_actions_macos_perform_step(run, 1, NULL, NULL, NULL) == 1);
        char *instruction = take_json_text(desktop_actions_run_next(run), NULL);
        assert(strstr(instruction, cases[index].method));
        free(instruction);

        unsigned checks = 0;
        struct CancelledKeyboardDispatch dispatch = {run, cases[index].posting_failure, &checks, 0};
        assert(desktop_actions_macos_perform_step(run, 2, &dispatch, cancel_keyboard_dispatch,
                                                  NULL) == 1);
        assert(desktop_actions_macos_perform_step(run, 1, NULL, NULL, NULL) == 1);
        assert(checks == 0 && dispatch.diagnostics == 0);
#ifdef __APPLE__
        if (cases[index].platform == 0) {
            assert(desktop_actions_macos_perform_step(run, 1, &dispatch, cancel_keyboard_dispatch,
                                                      keyboard_dispatch_diagnostic) == 0);
            assert(checks == 1 && dispatch.diagnostics == 1);
            assert(desktop_actions_macos_perform_step(run, 1, &dispatch, cancel_keyboard_dispatch,
                                                      keyboard_dispatch_diagnostic) == 1);
            assert(checks == 1 && dispatch.diagnostics == 1);
            const char *success = "{\"status\":\"success\"}";
            assert(desktop_actions_run_record(run, 1, (const uint8_t *)success, strlen(success),
                                               0.0, 0) == 1);
            assert(desktop_actions_run_record(run, 2, NULL, 0, 0.0, 1) == 1);
            assert(desktop_actions_run_record(run, 1, NULL, 0, -1.0, 1) == 1);
            assert(desktop_actions_run_record(run, 1, NULL, 0, 0.25, 1) == 0);
            char *report = take_json_text(desktop_actions_run_report(run), NULL);
            assert(strstr(report, "\"code\":\"internal-error\""));
            assert(strstr(report, dispatch.message));
            free(report);
        } else {
            assert(desktop_actions_macos_perform_step(run, 1, &dispatch, cancel_keyboard_dispatch,
                                                      keyboard_dispatch_diagnostic) == 1);
            assert(checks == 0 && dispatch.diagnostics == 0);
        }
#else
        const uint32_t expected = cases[index].platform == 0 ? 2 : 1;
        dispatch.message = "This instruction requires macOS.";
        assert(desktop_actions_macos_perform_step(run, 1, &dispatch, cancel_keyboard_dispatch,
                                                  keyboard_dispatch_diagnostic) == expected);
        assert(checks == 0 && dispatch.diagnostics == (expected == 2 ? 1u : 0u));
#endif
        desktop_actions_run_destroy(run);
    }
}

#ifdef __APPLE__
static void managed_macos_native_duration(void) {
    const char input[] = "{\"kind\":\"action.editing.copy\"}";
    DesktopActionsActionRun *run =
        desktop_actions_run_create((const uint8_t *)input, sizeof(input) - 1, 0, 0);
    assert(run);
    DesktopActionsMacosRunStep step =
        desktop_actions_macos_run_advance(run, 0, DESKTOP_ACTIONS_MACOS_ADVANCE_BEGIN);
    assert(step.id == 1 && step.dispatch == DESKTOP_ACTIONS_MACOS_DISPATCH_EDITING);
    assert(step.step == NULL);
    const struct timespec wait = {.tv_nsec = 20000000};
    assert(nanosleep(&wait, NULL) == 0);
    unsigned checks = 0;
    struct CancelledKeyboardDispatch dispatch = {
        .run = run, .message = "Failed to post key stroke event", .checks = &checks};
    assert(desktop_actions_macos_perform_step(run, step.id, &dispatch, cancel_keyboard_dispatch,
                                              keyboard_dispatch_diagnostic) == 0);
    assert(checks == 1 && dispatch.diagnostics == 1);
    assert(desktop_actions_run_record(run, step.id, NULL, 0, 0.0, 1) == 1);
    expect_terminal_macos_step(
        desktop_actions_macos_run_advance(run, step.id, DESKTOP_ACTIONS_MACOS_ADVANCE_DISPATCH_FAILED),
        DESKTOP_ACTIONS_MACOS_DISPATCH_INVALID);
    expect_terminal_macos_step(
        desktop_actions_macos_run_advance(run, step.id, DESKTOP_ACTIONS_MACOS_ADVANCE_COMMIT),
        DESKTOP_ACTIONS_MACOS_DISPATCH_FINISHED);

    char *report = take_json_text(desktop_actions_run_report(run), NULL);
    assert(strstr(report, "\"code\":\"internal-error\"") && strstr(report, dispatch.message));
    const char *duration = strstr(report, "\"durationSeconds\":");
    assert(duration && strtod(duration + sizeof("\"durationSeconds\":") - 1, NULL) >= 0.01);
    free(report);
    desktop_actions_run_destroy(run);
}

static const char missing_display[] = "Window screen not found: displayIdentifier(18446744073709551615)";

static void missing_display_diagnostic(void *context, uint32_t warning, const uint8_t *message,
                                       size_t length) {
    unsigned *diagnostics = context;
    assert(++*diagnostics == 1);
    assert(warning == 0 && length == sizeof(missing_display) - 1);
    assert(memcmp(message, missing_display, length) == 0);
}

static void window_placement_failure_contract(void) {
    // macOS display IDs are 32-bit. This placement fails before capturing a window.
    const char steps[] =
        "[{\"method\":{\"kind\":\"window-placement\",\"request\":{\"placement\":{\"kind\":\"fill\"},"
        "\"screen\":{\"kind\":\"display-identifier\",\"displayIdentifier\":18446744073709551615}}}},"
        "{\"method\":{\"kind\":\"key-event\",\"keyCode\":0,\"modifiers\":0},\"isFallback\":true}]";
    DesktopActionsActionRun *run =
        desktop_actions_run_create((const uint8_t *)steps, strlen(steps), 0, 1);
    assert(run);
    DesktopActionsMacosRunStep primary = desktop_actions_macos_run_next(run, 0);
    assert(primary.id == 1 && primary.dispatch == DESKTOP_ACTIONS_MACOS_DISPATCH_MAIN_THREAD);
    assert(primary.prerequisites[0] == DESKTOP_ACTIONS_MACOS_PREREQUISITE_ACCESSIBILITY);
    unsigned diagnostics = 0;
    assert(desktop_actions_macos_perform_step(run, primary.id, &diagnostics, NULL,
                                              missing_display_diagnostic) == 0);
    assert(diagnostics == 1);
    assert(desktop_actions_run_record(run, primary.id, NULL, 0, 0.25, 1) == 0);

    DesktopActionsMacosRunStep fallback = desktop_actions_macos_run_next(run, 1);
    assert(fallback.id == 2 && fallback.dispatch == DESKTOP_ACTIONS_MACOS_DISPATCH_NATIVE);
    assert(fallback.prerequisites[0] == DESKTOP_ACTIONS_MACOS_PREREQUISITE_ACCESSIBILITY);
    char *detail = take_json_text(fallback.step, NULL);
    assert(strstr(detail, "\"method\":{\"kind\":\"key-event\",\"keyCode\":0,\"modifiers\":0}"));
    assert(strstr(detail, "\"isFallback\":true"));
    free(detail);
    // Simulate the successful key dispatch without posting an event.
    const char success[] = "{\"status\":\"success\"}";
    assert(desktop_actions_run_record(run, fallback.id, (const uint8_t *)success, strlen(success),
                                     0.5, 1) == 0);
    expect_terminal_macos_step(desktop_actions_macos_run_next(run, 0),
                               DESKTOP_ACTIONS_MACOS_DISPATCH_FINISHED);
    char *report = take_json_text(desktop_actions_run_report(run), NULL);
    assert(strstr(report, "\"finalResult\":{\"status\":\"success\"}"));
    const char *failed = strstr(report, "\"isFallback\":false,\"result\":{\"status\":\"failure\",");
    assert(failed && strstr(failed, "\"code\":\"not-found\"") && strstr(failed, missing_display));
    assert(strstr(failed, "\"durationSeconds\":0.25},{\"requiredPermissions\":[\"accessibility\"],"
                          "\"isFallback\":true,\"result\":{\"status\":\"success\"},"
                          "\"durationSeconds\":0.5}]"));
    free(report);
    desktop_actions_run_destroy(run);
}
#endif

struct LaunchDispatch {
    DesktopActionsActionRun *run;
    unsigned releases;
    unsigned completions;
    uint8_t proceed;
    const char *message;
    uint32_t warning;
};

static uint8_t check_launch(const void *context) {
    return ((const struct LaunchDispatch *)context)->proceed;
}

static void release_launch(void *context) {
    ++((struct LaunchDispatch *)context)->releases;
}

static void complete_failed_launch(void *context, uint32_t warning, const uint8_t *message,
                                   size_t length) {
    struct LaunchDispatch *dispatch = context;
    assert(++dispatch->completions == 1);
    assert(warning == dispatch->warning && length == strlen(dispatch->message));
    assert(memcmp(message, dispatch->message, length) == 0);
    // Completion runs after staging and outside the run lock.
    assert(desktop_actions_run_record(dispatch->run, 1, NULL, 0, 0.25, 1) == 0);
}

static void application_launch_contract(void) {
    const char input[] = "[{\"method\":{\"kind\":\"launch-application\",\"value\":\"/\"}}]";
    DesktopActionsActionRun *run =
        desktop_actions_run_create((const uint8_t *)input, strlen(input), 0, 1);
    assert(run);
    struct LaunchDispatch dispatch = {
        .run = run, .message = "Application path must point to an .app bundle", .warning = 1,
    };
    assert(desktop_actions_macos_begin_application_launch(run, 1, &dispatch, check_launch,
                                                         complete_failed_launch, release_launch) == 1);
    assert(dispatch.releases == 1 && dispatch.completions == 0);
    free(take_json_text(desktop_actions_run_next(run), NULL));
    assert(desktop_actions_macos_perform_step(run, 1, NULL, check_launch, NULL) == 1);
#ifdef __APPLE__
    assert(desktop_actions_macos_begin_application_launch(run, 1, &dispatch, check_launch,
                                                         complete_failed_launch, release_launch) == 3);
    assert(dispatch.releases == 2 && dispatch.completions == 0);
    dispatch.proceed = 1;
    assert(desktop_actions_macos_begin_application_launch(run, 1, &dispatch, check_launch,
                                                         complete_failed_launch, release_launch) == 0);
    assert(dispatch.releases == 3 && dispatch.completions == 1);
    char *report = take_json_text(desktop_actions_run_report(run), NULL);
    assert(strstr(report, "\"code\":\"invalid-input\""));
    assert(strstr(report, "\"durationSeconds\":0.25"));
    free(report);
#else
    assert(desktop_actions_macos_begin_application_launch(run, 1, &dispatch, check_launch,
                                                         complete_failed_launch, release_launch) == 2);
    assert(dispatch.releases == 2 && dispatch.completions == 0);
#endif
    desktop_actions_run_destroy(run);
}

#ifdef __APPLE__
static void application_launch_resolution_failures(void) {
    char directory[] = "/tmp/desktop-actions-launch-XXXXXX";
    assert(mkdtemp(directory));
    char empty_bundle[sizeof(directory) + sizeof("/empty.app")];
    int length = snprintf(empty_bundle, sizeof(empty_bundle), "%s/empty.app", directory);
    assert(length > 0 && (size_t)length < sizeof(empty_bundle));
    assert(mkdir(empty_bundle, 0700) == 0);
    const struct {
        const char *bundle;
        const char *code;
        const char *message;
    } cases[] = {
        {"missing.app", "not-found", "Application path does not exist"},
        {"empty.app", "open-failed", "Failed to launch application at path"},
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        char input[160];
        length = snprintf(input, sizeof(input),
                          "[{\"method\":{\"kind\":\"launch-application\",\"value\":\"%s/%s\"}}]",
                          directory, cases[i].bundle);
        assert(length > 0 && (size_t)length < sizeof(input));
        DesktopActionsActionRun *run =
            desktop_actions_run_create((const uint8_t *)input, (size_t)length, 0, 1);
        assert(run);
        DesktopActionsMacosRunStep step = desktop_actions_macos_run_next(run, 0);
        assert(step.id == 1 && step.dispatch == DESKTOP_ACTIONS_MACOS_DISPATCH_APPLICATION_LAUNCH);
        struct LaunchDispatch dispatch = {.run = run, .proceed = 1, .message = cases[i].message};
        // Missing and empty bundles fail validation before opening is submitted.
        assert(desktop_actions_macos_begin_application_launch(
                   run, step.id, &dispatch, check_launch, complete_failed_launch, release_launch) == 0);
        assert(dispatch.releases == 1 && dispatch.completions == 1);
        expect_terminal_macos_step(desktop_actions_macos_run_next(run, 0),
                                   DESKTOP_ACTIONS_MACOS_DISPATCH_FINISHED);
        char failure[160];
        length = snprintf(failure, sizeof(failure),
                          "{\"status\":\"failure\",\"error\":{\"code\":\"%s\",\"diagnosticMessage\":\"%s\"}}",
                          cases[i].code, cases[i].message);
        assert(length > 0 && (size_t)length < sizeof(failure));
        char *report = take_json_text(desktop_actions_run_report(run), NULL);
        const char *final = strstr(report, "\"finalResult\":");
        const char *attempt = strstr(report, "\"result\":");
        assert(final && strncmp(final + strlen("\"finalResult\":"), failure, (size_t)length) == 0);
        assert(attempt && strncmp(attempt + strlen("\"result\":"), failure, (size_t)length) == 0);
        assert(strstr(attempt, "\"durationSeconds\":0.25}]"));
        assert(!strstr(attempt + 1, "\"result\":"));
        assert(!strstr(report, directory));
        free(report);
        desktop_actions_run_destroy(run);
    }
    assert(rmdir(empty_bundle) == 0);
    assert(rmdir(directory) == 0);
}
#endif

static void complete_system_events_launch(void *context) {
    ++((struct LaunchDispatch *)context)->completions;
}

static void system_events_launch_contract(void) {
    struct LaunchDispatch dispatch = {0};
    assert(desktop_actions_macos_begin_system_events_launch(
               &dispatch, check_launch, complete_system_events_launch, NULL) == 1);
    assert(dispatch.releases == 0 && dispatch.completions == 0);
    assert(desktop_actions_macos_begin_system_events_launch(
               &dispatch, check_launch, NULL, release_launch) == 1);
    assert(dispatch.releases == 1 && dispatch.completions == 0);
#ifdef __APPLE__
    const uint32_t cancelled_or_unavailable = 3;
#else
    const uint32_t cancelled_or_unavailable = 2;
#endif
    assert(desktop_actions_macos_begin_system_events_launch(
               &dispatch, check_launch, complete_system_events_launch, release_launch) ==
           cancelled_or_unavailable);
    assert(dispatch.releases == 2 && dispatch.completions == 0);
}

static void complete_system_events_readiness(void *context, uint8_t running) {
    assert(running == 0);
    ++((struct LaunchDispatch *)context)->completions;
}

static void system_events_readiness_contract(void) {
    struct LaunchDispatch dispatch = {0};
    assert(desktop_actions_macos_begin_system_events_readiness(
               &dispatch, complete_system_events_readiness, NULL) == 0);
    assert(dispatch.releases == 0 && dispatch.completions == 0);
    assert(desktop_actions_macos_begin_system_events_readiness(
               &dispatch, NULL, release_launch) == 0);
    assert(dispatch.releases == 1 && dispatch.completions == 0);
#ifndef __APPLE__
    assert(desktop_actions_macos_begin_system_events_readiness(
               &dispatch, complete_system_events_readiness, release_launch) == 0);
    assert(dispatch.releases == 2 && dispatch.completions == 0);
#endif
    desktop_actions_macos_cancel_system_events_readiness(0);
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
    assert(strstr(copy, "\"diagnosticMessage\":\"Native operation failed\""));
    assert(strstr(copy, "\"nativeCode\":87"));
    owner = desktop_actions_result_normalize((const uint8_t *)copy, length, 0);
    assert(desktop_actions_json_view(owner).code == 0);
    desktop_actions_json_destroy(owner);
    free(copy);

    const char *script_denial =
        "{\"appleScriptFailure\":{\"appleScriptErrorNumber\":-1743,\"message\":\"fixture\"}}";
    owner = desktop_actions_error_create((const uint8_t *)script_denial, strlen(script_denial));
    copy = take_json_text(owner, NULL);
    assert(strstr(copy, "\"code\":\"permission-denied\""));
    assert(strstr(copy, "\"permission\":\"automation\""));
    assert(strstr(copy, "\"appleScriptErrorNumber\":-1743"));
    assert(!strstr(copy, "fixture"));
    free(copy);
    const char *bad_script_errors[] = {
        "{\"appleScriptFailure\":{},\"appleScriptFailure\":{}}",
        "{\"appleScriptFailure\":{\"appleScriptErrorNumber\":7,\"appleScriptErrorNumber\":8}}",
        "{\"appleScriptFailure\":{\"appleScriptErrorNumber\":null}}",
        "{\"appleScriptFailure\":{\"permission\":\"automation\"}}",
        "{\"appleScriptFailure\":{},\"code\":\"internal-error\",\"diagnosticMessage\":\"fixture\"}",
    };
    for (size_t i = 0; i < sizeof(bad_script_errors) / sizeof(bad_script_errors[0]); ++i) {
        const char *bad = bad_script_errors[i];
        owner = desktop_actions_error_create((const uint8_t *)bad, strlen(bad));
        assert(desktop_actions_json_view(owner).code == 1);
        desktop_actions_json_destroy(owner);
    }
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

static void result_codecs_reject_invalid_utf8(void) {
    const char replacement[] = "\xef\xbf\xbd";
    const char error[] = "{\"code\":\"invalid-input\",\"diagnosticMessage\":\"Caf\xef\xbf\xbd\"}";
    char result[128];
    int written = snprintf(result, sizeof(result), "{\"status\":\"failure\",\"error\":%s}", error);
    assert(written > 0 && (size_t)written < sizeof(result));
    char attempt[256];
    written = snprintf(attempt, sizeof(attempt),
                       "{\"requiredPermissions\":[],\"isFallback\":false,\"result\":%s}", result);
    assert(written > 0 && (size_t)written < sizeof(attempt));
    char report[512];
    written =
        snprintf(report, sizeof(report), "{\"finalResult\":%s,\"attempts\":[%s]}", result, attempt);
    assert(written > 0 && (size_t)written < sizeof(report));

    const char *const valid[] = {error, result, attempt, report};
    for (uint32_t kind = 0; kind < sizeof(valid) / sizeof(valid[0]); ++kind) {
        size_t length = strlen(valid[kind]);
        char *canonical = take_json_text(
            desktop_actions_result_normalize((const uint8_t *)valid[kind], length, kind), NULL);
        assert(strstr(canonical, replacement));
        free(canonical);

        char malformed[sizeof(report)];
        memcpy(malformed, valid[kind], length + 1);
        char *diagnostic = strstr(malformed, replacement);
        assert(diagnostic);
        *diagnostic = (char)0xff;
        DesktopActionsJson *owner =
            desktop_actions_result_normalize((const uint8_t *)malformed, length, kind);
        assert(desktop_actions_json_view(owner).code == 1);
        desktop_actions_json_destroy(owner);
    }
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

static void subprocess_control(void) {
    const char *request =
        "{\"executable\":\"/usr/bin/false\",\"arguments\":[],\"capture\":\"none\","
        "\"maximumOutputBytes\":0}";
    desktop_actions_macos_subprocess_cancel(NULL);
    desktop_actions_macos_subprocess_destroy(NULL);
    expect_invalid_input(
        desktop_actions_macos_subprocess_run(NULL, (const uint8_t *)request, strlen(request)));
    DesktopActionsSubprocess *control = desktop_actions_macos_subprocess_create();
#ifdef __APPLE__
    assert(control);
    const char *relative =
        "{\"executable\":\"false\",\"arguments\":[],\"capture\":\"none\",\"maximumOutputBytes\":0}";
    expect_invalid_input(desktop_actions_macos_subprocess_run(
        control, (const uint8_t *)relative, strlen(relative)));
    desktop_actions_macos_subprocess_cancel(control);
    char *copy = take_json_text(
        desktop_actions_macos_subprocess_run(control, (const uint8_t *)request, strlen(request)),
        NULL);
    assert(strcmp(copy, "{\"status\":\"cancelled\"}") == 0);
    free(copy);
    expect_invalid_input(
        desktop_actions_macos_subprocess_run(control, (const uint8_t *)request, strlen(request)));
    desktop_actions_macos_subprocess_destroy(control);
#else
    assert(control == NULL);
#endif
}

static void subprocess_step_contract(void) {
    const char *steps = "[{\"method\":{\"kind\":\"screen-capture\",\"arguments\":[]}}]";
    DesktopActionsActionRun *run =
        desktop_actions_run_create((const uint8_t *)steps, strlen(steps), 0, 1);
    assert(run);
    assert(desktop_actions_macos_perform_subprocess_step(run, 1, NULL, NULL, NULL) == 1);
    char *instruction = take_json_text(desktop_actions_run_next(run), NULL);
    assert(strstr(instruction, "\"kind\":\"screen-capture\",\"arguments\":[]"));
    free(instruction);
    assert(desktop_actions_macos_perform_step(run, 1, NULL, NULL, NULL) == 1);
    assert(desktop_actions_macos_perform_subprocess_step(run, 2, NULL, NULL, NULL) == 1);
#ifdef __APPLE__
    assert(desktop_actions_macos_perform_subprocess_step(run, 1, NULL, NULL, NULL) == 0);
    assert(desktop_actions_macos_perform_subprocess_step(run, 1, NULL, NULL, NULL) == 1);
    assert(desktop_actions_run_record(run, 1, NULL, 0, 0.25, 1) == 0);
    char *report = take_json_text(desktop_actions_run_report(run), NULL);
    assert(strstr(report, "\"code\":\"screen-capture-failed\""));
    assert(strstr(report, "\"diagnosticMessage\":\"Screen capture failed\""));
    free(report);
#else
    assert(desktop_actions_macos_perform_subprocess_step(run, 1, NULL, NULL, NULL) == 2);
    assert(desktop_actions_macos_perform_subprocess_step(run, 1, NULL, NULL, NULL) == 2);
#endif
    desktop_actions_run_destroy(run);
}

int main(void) {
    ordered_sequences();
    _Static_assert(DESKTOP_ACTIONS_ABI_VERSION == 25u, "The generated header must declare ABI 25");
    _Static_assert(sizeof(DesktopActionsMacosRunStep) == 32 &&
                       offsetof(DesktopActionsMacosRunStep, prerequisites) == 12 &&
                       offsetof(DesktopActionsMacosRunStep, step) == 24,
                   "The typed macOS step layout must agree with Rust");
    assert(desktop_actions_abi_version() == DESKTOP_ACTIONS_ABI_VERSION);
    assert(sizeof(DesktopActionsJsonView) == 32 && offsetof(DesktopActionsJsonView, data) == 16);
    DesktopActionsJson *catalog = desktop_actions_catalog();
    DesktopActionsJsonView view = desktop_actions_json_view(catalog);
    assert(view.code == 0 && view.length > 0 && view.data[0] == '[');
    desktop_actions_json_destroy(catalog);
    canonical_json();
    action_codecs_reject_invalid_utf8();
    text_input();
    input_metadata();
    planning();
    semantic_editing_contract();
    action_run_ownership();
    typed_macos_run();
    managed_macos_progression();
    managed_macos_classification();
    keyboard_dispatch_contract();
#ifdef __APPLE__
    managed_macos_native_duration();
    window_placement_failure_contract();
    application_launch_resolution_failures();
#endif
    application_launch_contract();
    system_events_launch_contract();
    system_events_readiness_contract();
    result_codecs();
    result_codecs_reject_invalid_utf8();
    subprocess_control();
    subprocess_step_contract();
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

    id = desktop_actions_execution_reserve(pool, 13, 1);
    assert(id != 0 && desktop_actions_execution_deadline(pool, id) == 0);
    assert(desktop_actions_execution_active(pool, id) == 1);
    assert(desktop_actions_execution_timeout(pool, id, 24) == 0);
    assert(desktop_actions_execution_cancel(pool, id, 24) == 2);
    assert(desktop_actions_execution_active(pool, id) == 0);
    assert(desktop_actions_execution_reserve(pool, 24, 0) == 0);
    assert(desktop_actions_execution_cancel(pool, id, 24) == 0);
    assert(desktop_actions_execution_finish(pool, id, 24) == 0);
    id = desktop_actions_execution_reserve(pool, 24, 0);
    assert(id != 0 && desktop_actions_execution_finish(pool, id, 25) == 1);
    desktop_actions_execution_destroy(pool);
    desktop_actions_execution_destroy(NULL);
    return 0;
}
