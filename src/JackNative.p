package ::JackNative;
[% qx(cat ./perl_version) %]
use XSLoader ();
use Exporter qw(import);

our @EXPORT_OK = qw(
    is_running connect_ports settings ports start_monitor take_events close_client
);
our %EXPORT_TAGS = (all => \@EXPORT_OK);

XSLoader::load(__PACKAGE__);

END { close_client() if defined &close_client }

1;
