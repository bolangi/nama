#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"
#include <errno.h>
#include <string.h>
#include <stdatomic.h>
#include <jack/jack.h>

#if ATOMIC_INT_LOCK_FREE != 2
#error "JACK shutdown notification requires lock-free atomic int operations"
#endif

/* JACK callbacks only touch lock-free atomics. Perl reads them on its main
 * thread. Static storage remains valid until jack_client_close has finished. */
static jack_client_t *connection_client = NULL;
static atomic_int server_gone = 0;
static atomic_int shutdown_pending = 0;
static atomic_uint xruns = 0;
static atomic_uint buffer_size = 0;
static atomic_uint sample_rate = 0;
static int monitor_active = 0;

static void
mark_server_gone(void *arg)
{
    (void)arg;
    atomic_store(&server_gone, 1);
    atomic_store(&shutdown_pending, 1);
}

static int
record_xrun(void *arg)
{
    (void)arg;
    atomic_fetch_add(&xruns, 1);
    return 0;
}

static int
record_buffer_size(jack_nframes_t size, void *arg)
{
    (void)arg;
    atomic_store(&buffer_size, size);
    return 0;
}

static int
record_sample_rate(jack_nframes_t rate, void *arg)
{
    (void)arg;
    atomic_store(&sample_rate, rate);
    return 0;
}

static int
open_connection_client(jack_status_t *status)
{
    if (connection_client == NULL) {
        connection_client = jack_client_open("nama-connect", JackNoStartServer, status);
        if (connection_client == NULL)
            return 0;
        jack_on_shutdown(connection_client, mark_server_gone, NULL);
    }
    return 1;
}

static void
close_connection_client(void)
{
    if (connection_client != NULL) {
        jack_client_close(connection_client);
        connection_client = NULL;
    }
    monitor_active = 0;
    atomic_store(&server_gone, 0);
    atomic_store(&shutdown_pending, 0);
    atomic_store(&xruns, 0);
    atomic_store(&buffer_size, 0);
    atomic_store(&sample_rate, 0);
}

static void
ignore_probe_error(const char *message)
{
    (void)message;
}

static void
require_connection_client(void)
{
    jack_status_t status = 0;
    if (atomic_load(&server_gone))
        croak("JACK connection client has shut down; close it before reconnecting");
    if (!open_connection_client(&status))
        croak("Cannot open JACK connection client (status 0x%x)", (unsigned int)status);
}

static SV *
port_latency(jack_port_t *port, jack_latency_callback_mode_t mode)
{
    jack_latency_range_t range;
    HV *result = newHV();
    jack_port_get_latency_range(port, mode, &range);
    hv_stores(result, "min", newSVuv(range.min));
    hv_stores(result, "max", newSVuv(range.max));
    return newRV_noinc((SV *)result);
}

static SV *
port_snapshot(void)
{
    const char **names, **connections;
    char *aliases[2];
    int i, j, count, flags;
    jack_port_t *port;
    HV *info, *latency;
    AV *result = newAV(), *alias_list, *connection_list;

    names = jack_get_ports(connection_client, NULL, NULL, 0);
    if (names == NULL)
        return newRV_noinc((SV *)result);
    Newx(aliases[0], jack_port_name_size(), char);
    Newx(aliases[1], jack_port_name_size(), char);
    for (i = 0; names[i] != NULL; i++) {
        port = jack_port_by_name(connection_client, names[i]);
        if (port == NULL) /* A client can disappear during enumeration. */
            continue;
        info = newHV();
        hv_stores(info, "name", newSVpv(names[i], 0));
        hv_stores(info, "type", newSVpv(jack_port_type(port), 0));
        flags = jack_port_flags(port);
        hv_stores(info, "direction", newSVpv(
            flags & JackPortIsInput ? "input" : flags & JackPortIsOutput ? "output" : "", 0));
        alias_list = newAV();
        count = jack_port_get_aliases(port, aliases);
        for (j = 0; j < count && j < 2; j++)
            av_push(alias_list, newSVpv(aliases[j], 0));
        hv_stores(info, "aliases", newRV_noinc((SV *)alias_list));

        connection_list = newAV();
        connections = jack_port_get_all_connections(connection_client, port);
        if (connections != NULL) {
            for (j = 0; connections[j] != NULL; j++)
                av_push(connection_list, newSVpv(connections[j], 0));
            jack_free(connections);
        }
        hv_stores(info, "connections", newRV_noinc((SV *)connection_list));
        latency = newHV();
        hv_stores(latency, "capture", port_latency(port, JackCaptureLatency));
        hv_stores(latency, "playback", port_latency(port, JackPlaybackLatency));
        hv_stores(info, "latency", newRV_noinc((SV *)latency));
        av_push(result, newRV_noinc((SV *)info));
    }
    Safefree(aliases[0]);
    Safefree(aliases[1]);
    jack_free(names);
    return newRV_noinc((SV *)result);
}

MODULE = Audio::Nama::JackNative    PACKAGE = Audio::Nama::JackNative

int
connect_ports(source, destination)
    const char *source
    const char *destination
  PREINIT:
    int result;
  CODE:
    require_connection_client();
    result = jack_connect(connection_client, source, destination);
    RETVAL = result == EEXIST ? 0 : result;
  OUTPUT:
    RETVAL

int
is_running()
  PREINIT:
    jack_status_t status = 0;
    void (*saved_error)(const char *);
  CODE:
    RETVAL = 0;
    if (!atomic_load(&server_gone)) {
        if (connection_client != NULL) {
            RETVAL = 1;
        } else {
            /* Preserve jack_lsp's quiet absence check, then restore the caller's
             * error handler. Normal queries and connections retain diagnostics. */
            saved_error = jack_error_callback;
            jack_set_error_function(ignore_probe_error);
            RETVAL = open_connection_client(&status);
            jack_set_error_function(saved_error);
        }
    }
  OUTPUT:
    RETVAL

void
settings()
  PPCODE:
    require_connection_client();
    EXTEND(SP, 2);
    PUSHs(sv_2mortal(newSVuv(jack_get_buffer_size(connection_client))));
    PUSHs(sv_2mortal(newSVuv(jack_get_sample_rate(connection_client))));

SV *
ports()
  CODE:
    require_connection_client();
    RETVAL = port_snapshot();
  OUTPUT:
    RETVAL

void
close_client()
  CODE:
    close_connection_client();

int
start_monitor()
  PREINIT:
    jack_status_t status = 0;
  CODE:
    RETVAL = 0;
    if (!atomic_load(&server_gone) && open_connection_client(&status)) {
        if (!monitor_active) {
            atomic_store(&buffer_size, jack_get_buffer_size(connection_client));
            atomic_store(&sample_rate, jack_get_sample_rate(connection_client));
            if (jack_set_xrun_callback(connection_client, record_xrun, NULL) != 0 ||
                jack_set_buffer_size_callback(connection_client, record_buffer_size, NULL) != 0 ||
                jack_set_sample_rate_callback(connection_client, record_sample_rate, NULL) != 0) {
                close_connection_client();
                croak("Cannot register JACK monitoring callbacks");
            }
            if (jack_activate(connection_client) != 0) {
                close_connection_client();
                croak("Cannot activate JACK monitoring client");
            }
            monitor_active = 1;
        }
        RETVAL = 1;
    }
  OUTPUT:
    RETVAL

void
take_events()
  PPCODE:
    /* Sizes are snapshots; intermediate changes may be coalesced. The xrun
     * count measures callbacks received, not necessarily every hardware fault. */
    EXTEND(SP, 4);
    PUSHs(sv_2mortal(newSVuv(atomic_exchange(&xruns, 0))));
    PUSHs(sv_2mortal(newSVuv(atomic_load(&buffer_size))));
    PUSHs(sv_2mortal(newSVuv(atomic_load(&sample_rate))));
    PUSHs(sv_2mortal(newSViv(atomic_exchange(&shutdown_pending, 0))));
