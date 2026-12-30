#pragma once
#include <stdint.h>

// The only privileged operation is starting a predefined system event stream.
int32_t PeekInsideStartRecorder(int scope, int *descriptor);
const char *PeekInsideRecorderSupervisor(void);
const char *PeekInsideRecorderEvent(int scope, int index);
