package ::JackNative;
[% qx(cat ./perl_version) %]
use XSLoader ();

# Loaded lazily by Jack.p for native connections and event monitoring.
XSLoader::load(__PACKAGE__);

END { close_client() if defined &close_client }

1;
