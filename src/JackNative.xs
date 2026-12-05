#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"
#include <errno.h>
#include <stdatomic.h>
#include <jack/jack.h>

#if ATOMIC_INT_LOCK_FREE != 2
#error "JACK shutdown notification requires lock-free atomic int operations"
#endif

/* Only the shutdown callback runs outside Perl's main thread. Its state has
 * static lifetime, so no callback can refer to freed application storage. */
static jack_client_t *connection_client = NULL;
static atomic_int server_gone = 0;

static void
mark_server_gone(void *arg)
{
    (void)arg;
    atomic_store(&server_gone, 1);
}

MODULE = Audio::Nama::JackNative    PACKAGE = Audio::Nama::JackNative

int
connect_ports(source, destination)
    const char *source
    const char *destination
  PREINIT:
    jack_status_t status = 0;
    int result;
  CODE:
    if (atomic_load(&server_gone))
        croak("JACK connection client has shut down; close it before reconnecting");
    if (connection_client == NULL) {
        connection_client = jack_client_open("nama-connect", JackNoStartServer, &status);
        if (connection_client == NULL)
            croak("Cannot open JACK connection client (status 0x%x)", (unsigned int)status);
        jack_on_shutdown(connection_client, mark_server_gone, NULL);
    }
    result = jack_connect(connection_client, source, destination);
    RETVAL = result == EEXIST ? 0 : result;
  OUTPUT:
    RETVAL

void
close_client()
  CODE:
    if (connection_client != NULL) {
        jack_client_close(connection_client);
        connection_client = NULL;
    }
    atomic_store(&server_gone, 0);
