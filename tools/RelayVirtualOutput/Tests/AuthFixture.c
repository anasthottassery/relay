#include <unistd.h>
#include <stdlib.h>
#ifndef RELAY_AUTH_FIXTURE_VARIANT
#define RELAY_AUTH_FIXTURE_VARIANT 1
#endif
int main(void) {
    // Two separately signed fixtures share an identifier but differ in code hash.
    const char marker = (char)('0' + RELAY_AUTH_FIXTURE_VARIANT);
    alarm(10);
    if (write(STDOUT_FILENO, &marker, 1) != 1) return EXIT_FAILURE;
    for (;;) pause();
}
