package ::JackNative;
[% qx(cat ./perl_version) %]
use XSLoader ();

# Loaded lazily by Jack.p, only when making native JACK connections.
XSLoader::load(__PACKAGE__);

END { close_client() if defined &close_client }

1;
