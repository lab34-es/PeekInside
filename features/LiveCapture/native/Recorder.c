#include "Recorder.h"
#include <Security/Authorization.h>
#include <Security/AuthorizationTags.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

// No shell text, filenames or event arguments are supplied by the UI. The
// supervisor watches the native authorization channel for disconnects. It
// never evaluates input or reads commands from the parent.
static char tool[] = "/bin/zsh";
static char supervisor[] =
    "unsetopt bgnice\n"
    "zmodload zsh/zselect || exit 1\n"
    "/usr/bin/eslogger \"$@\" </dev/null 2>&1 &\n"
    "logger=$!\n"
    "while kill -0 \"$logger\" 2>/dev/null; do\n"
    "    if zselect -t 25 0; then\n"
    "        kill -TERM \"$logger\" 2>/dev/null\n"
    "        break\n"
    "    fi\n"
    "done\n"
    "wait \"$logger\"\n"
    "result=$?\n"
    "if (( result != 0 )); then print -r -- \"PEEKINSIDE_RECORDER_EXIT=$result\"; fi\n";

static char *events[] = {
    "exec", "fork", "exit", "signal",
    "create", "write", "rename", "unlink", "truncate", "link", "chdir", "setmode", "setowner",
    "open", "close"
};
static const int counts[] = {4, 13, 15};

const char *PeekInsideRecorderSupervisor(void) { return supervisor; }

const char *PeekInsideRecorderEvent(int scope, int index) {
    if (scope < 0 || scope >= 3 || index < 0 || index >= counts[scope]) return NULL;
    return events[index];
}

int32_t PeekInsideStartRecorder(int scope, int *descriptor) {
    if (!descriptor || scope < 0 || scope >= 3) return errAuthorizationInvalidSet;
    *descriptor = -1;
    char *args[5 + sizeof(events) / sizeof(*events) + 1] = {
        "-f", "-p", "-c", supervisor, "capture"
    };
    for (int i = 0; i < counts[scope]; ++i) args[5 + i] = events[i];

    AuthorizationRef authorization = NULL;
    OSStatus status = AuthorizationCreate(NULL, kAuthorizationEmptyEnvironment,
                                         kAuthorizationFlagDefaults, &authorization);
    if (status != errAuthorizationSuccess) return status;

    char prompt[] = "Start a live capture with /usr/bin/eslogger. Recording ends when you stop or quit PeekInside.";
    AuthorizationItem right = { kAuthorizationRightExecute, strlen(tool), tool, 0 };
    AuthorizationItem text = { kAuthorizationEnvironmentPrompt, strlen(prompt), prompt, 0 };
    AuthorizationRights rights = { 1, &right };
    AuthorizationEnvironment environment = { 1, &text };
    status = AuthorizationCopyRights(authorization, &rights, &environment,
                                      kAuthorizationFlagInteractionAllowed |
                                      kAuthorizationFlagExtendRights |
                                      kAuthorizationFlagPreAuthorize, NULL);
    FILE *channel = NULL;
    if (status == errAuthorizationSuccess) {
        // This legacy API supplies an authenticated, bidirectional channel for
        // a single user-initiated launch. We install no persistent root service.
        status = AuthorizationExecuteWithPrivileges(authorization, tool,
                                                     kAuthorizationFlagDefaults, args, &channel);
    }
    AuthorizationFree(authorization, kAuthorizationFlagDefaults);
    if (status == errAuthorizationSuccess) {
        if (!channel) return errAuthorizationInternal;
        *descriptor = fcntl(fileno(channel), F_DUPFD_CLOEXEC, 3);
        if (*descriptor < 0) status = errAuthorizationInternal;
    }
    if (channel) fclose(channel);
    return status;
}
