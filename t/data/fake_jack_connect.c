/* Test-only JACK ABI substitute. Used in a child process, never in Nama. */
#include <errno.h>
#include <stdlib.h>
#include <string.h>

typedef struct { int connected; } jack_client_t;
static jack_client_t client;
static int opened;
static void (*shutdown_callback)(void *);
static void *shutdown_arg;

jack_client_t *jack_client_open(const char *name, unsigned int options,
                              unsigned int *status, ...)
{
    if (getenv("NAMA_TEST_JACK_OPEN_FAIL") || opened ||
        strcmp(name, "nama-connect") || options != 1) {
        *status = 0x11;
        return NULL;
    }
    opened = 1;
    client.connected = 0;
    return &client;
}

void jack_on_shutdown(jack_client_t *c, void (*callback)(void *), void *arg)
{
    (void)c;
    shutdown_callback = callback;
    shutdown_arg = arg;
}

int jack_connect(jack_client_t *c, const char *source, const char *destination)
{
    if (!strcmp(source, "shutdown")) {
        shutdown_callback(shutdown_arg);
        return 0;
    }
    if (strcmp(source, "synth out:left") || strcmp(destination, "ecasound:track in_in_1"))
        return ENOENT;
    if (c->connected)
        return EEXIST;
    c->connected = 1;
    return 0;
}

int jack_client_close(jack_client_t *c)
{
    (void)c;
    opened = 0;
    return 0;
}
