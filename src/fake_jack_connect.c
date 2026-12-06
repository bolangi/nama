/* Test-only JACK ABI substitute. Used in a child process, never in Nama. */
#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>

typedef struct { int connected; } jack_client_t;
static jack_client_t client;
static int opened;
static void (*shutdown_callback)(void *);
static void *shutdown_arg;
static int (*xrun_callback)(void *);
static int (*buffer_callback)(unsigned int, void *);
static int (*rate_callback)(unsigned int, void *);
static int activated;
static pthread_t xrun_thread;
static int thread_started;
static int new_ports;
static unsigned int current_buffer = 256, current_rate = 48000;

static void default_error(const char *message) { (void)message; }
void (*jack_error_callback)(const char *) = default_error;
void jack_set_error_function(void (*callback)(const char *))
{
    jack_error_callback = callback ? callback : default_error;
}

typedef struct {
    const char *name, *type;
    int flags;
} jack_port_t;
typedef struct { unsigned int min, max; } jack_latency_range_t;
static jack_port_t ports[] = {
    { "synth out:left", "32 bit float mono audio", 2 },
    { "ecasound:track in_in_1", "32 bit float mono audio", 1 },
    { "midi:out", "8 bit raw midi", 2 },
    { "unconnected:out", "32 bit float mono audio", 2 },
    { "ecasound:extra", "32 bit float mono audio", 2 },
    { "other:extra", "32 bit float mono audio", 2 }
};

static void *send_xruns(void *arg)
{
    unsigned int i;
    (void)arg;
    for (i = 0; i < 100000; i++)
        xrun_callback(NULL);
    return NULL;
}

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
    current_buffer = 256;
    current_rate = 48000;
    new_ports = 0;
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
    if (!strcmp(source, "xruns")) {
        int i;
        for (i = 0; i < 7; i++)
            xrun_callback(NULL);
        return 0;
    }
    if (!strcmp(source, "settings")) {
        current_buffer = 512;
        current_rate = 44100;
        buffer_callback(512, NULL);
        rate_callback(44100, NULL);
        return 0;
    }
    if (!strcmp(source, "new_ports")) {
        new_ports = 1;
        return 0;
    }
    if (!strcmp(source, "threaded_xruns")) {
        int result = pthread_create(&xrun_thread, NULL, send_xruns, NULL);
        if (result == 0)
            thread_started = 1;
        return result;
    }
    if (!strcmp(source, "join_xruns")) {
        if (thread_started) {
            pthread_join(xrun_thread, NULL);
            thread_started = 0;
        }
        return 0;
    }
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
    if (thread_started) {
        pthread_join(xrun_thread, NULL);
        thread_started = 0;
    }
    opened = 0;
    activated = 0;
    return 0;
}

unsigned int jack_get_buffer_size(jack_client_t *c)
{
    (void)c;
    return current_buffer;
}

unsigned int jack_get_sample_rate(jack_client_t *c)
{
    (void)c;
    return current_rate;
}

int jack_set_xrun_callback(jack_client_t *c, int (*callback)(void *), void *arg)
{
    (void)c;
    (void)arg;
    xrun_callback = callback;
    return getenv("NAMA_TEST_JACK_CALLBACK_FAIL") ? 1 : 0;
}

int jack_set_buffer_size_callback(jack_client_t *c, int (*callback)(unsigned int, void *), void *arg)
{
    (void)c;
    (void)arg;
    buffer_callback = callback;
    return 0;
}

int jack_set_sample_rate_callback(jack_client_t *c, int (*callback)(unsigned int, void *), void *arg)
{
    (void)c;
    (void)arg;
    rate_callback = callback;
    return 0;
}

int jack_activate(jack_client_t *c)
{
    (void)c;
    if (getenv("NAMA_TEST_JACK_ACTIVATE_FAIL") || activated)
        return 1;
    activated = 1;
    return 0;
}

const char **jack_get_ports(jack_client_t *c, const char *name_pattern,
                           const char *type_pattern, unsigned long flags)
{
    const char **names;
    int i, count = new_ports ? 6 : 4;
    (void)c; (void)name_pattern; (void)type_pattern; (void)flags;
    if (getenv("NAMA_TEST_JACK_NO_PORTS"))
        return NULL;
    names = calloc(count + 2, sizeof(*names));
    for (i = 0; i < count; i++)
        names[i] = ports[i].name;
    names[count] = "vanished:out";
    return names;
}

jack_port_t *jack_port_by_name(jack_client_t *c, const char *name)
{
    int i;
    (void)c;
    for (i = 0; i < 6; i++)
        if (!strcmp(name, ports[i].name))
            return &ports[i];
    return NULL;
}

const char *jack_port_type(const jack_port_t *p) { return p->type; }
int jack_port_flags(const jack_port_t *p) { return p->flags; }
int jack_port_name_size(void) { return 256; }

int jack_port_get_aliases(const jack_port_t *p, char * const aliases[2])
{
    if (p != &ports[0])
        return 0;
    strcpy(aliases[0], "alsa_pcm:capture_1");
    strcpy(aliases[1], "friendly:synth out");
    return 2;
}

const char **jack_port_get_all_connections(const jack_client_t *c, const jack_port_t *p)
{
    const char **names;
    (void)c;
    if (p != &ports[0] && p != &ports[1])
        return NULL;
    names = calloc(2, sizeof(*names));
    names[0] = p == &ports[0] ? ports[1].name : ports[0].name;
    return names;
}

void jack_port_get_latency_range(jack_port_t *p, int mode, jack_latency_range_t *range)
{
    range->min = p == &ports[0] && mode == 0 ? 128 : 0;
    range->max = p == &ports[0] && mode == 0 ? 256 : 0;
}

void jack_free(void *pointer) { free(pointer); }
