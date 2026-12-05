use v5.34;
use warnings;
use Test::More;
use FindBin;
use File::Spec;
use File::Temp qw(tempdir);
use ExtUtils::CBuilder;

# Exercise the built XS extension against a test library in a separate process.
# No JACK server, audio hardware, or changes to the user's connections are needed.
plan skip_all => 'JACK test library currently supports Linux only' unless $^O eq 'linux';
my $root = File::Spec->rel2abs(File::Spec->catdir($FindBin::Bin, '..'));
my $arch = File::Spec->catdir($root, 'blib', 'arch');
my $lib = File::Spec->catdir($root, 'blib', 'lib');
plan skip_all => 'Build the XS extension first' unless -d File::Spec->catdir(
    $arch, 'auto', 'Audio', 'Nama', 'JackNative');

my $tmp = tempdir(CLEANUP => 1);
my $builder = ExtUtils::CBuilder->new(quiet => 1);
my $object = $builder->compile(
    source => File::Spec->catfile($root, 't', 'data', 'fake_jack_connect.c'),
    object_file => File::Spec->catfile($tmp, 'fake_jack.o'),
    extra_compiler_flags => '-pthread',
);
$builder->link(objects => $object,
    lib_file => File::Spec->catfile($tmp, 'libjack.so.0'),
    module_name => 'fake_jack', extra_linker_flags => '-pthread');

my $probe = <<'PERL';
use Audio::Nama::JackNative;
use Scalar::Util qw(refaddr);
BEGIN { print 'native_independent=', (exists $INC{'Audio/Nama/Globals.pm'} ? 0 : 1), "\n"; }
my $connect = \&Audio::Nama::JackNative::connect_ports;
my $close = \&Audio::Nama::JackNative::close_client;
my @ports = ('synth out:left', 'ecasound:track in_in_1');
print 'connect=', $connect->(@ports), "\n";
print 'duplicate=', $connect->(@ports), "\n";
print 'missing=', ($connect->('missing', $ports[1]) != 0), "\n";
$close->(); $close->();
print 'reopen=', $connect->(@ports), "\n";
$connect->('shutdown', $ports[1]);
eval { $connect->(@ports) };
print 'shutdown=', ($@ =~ /has shut down/ ? 1 : 0), "\n";
$close->();
{
    local $ENV{NAMA_TEST_JACK_OPEN_FAIL} = 1;
    eval { $connect->(@ports) };
    print 'open_failure=', ($@ =~ /Cannot open JACK connection client/ ? 1 : 0), "\n";
}
print 'retry=', $connect->(@ports), "\n";

# Also exercise Jack.p's actual routing callback with literal names.
{
    package Audio::Nama;
    use Audio::Nama::Globals qw(:all);
    use Audio::Nama::JackNative qw(:all);
    sub logpkg { }
    sub sleeper { }
    sub project_root { '.' }
    sub join_path { $_[-1] }
    sub throw { die @_ }
}
{
    package Local::JackTrack;
    sub source_type { 'jack_ports_list' }
    sub send_type { '' }
    sub effective_rec { 1 }
    sub name { 'track in' }
    sub source_id { $ENV{NAMA_TEST_PORTS_FILE} }
    sub source_channels { 1 }
    package Audio::Nama::ChainSetup;
    sub engine_tracks { bless {}, 'Local::JackTrack' }
}
require Audio::Nama::Jack;
$Audio::Nama::config = { ecasound_jack_client_name => 'ecasound' };
$Audio::Nama::jack = { clients => { $ports[0] => {} } };
Audio::Nama::connect_jack_ports_list();
print "routing=ok\n";

# Native callbacks and snapshots, including concurrent xrun delivery.
my $start = \&Audio::Nama::JackNative::start_monitor;
my $events = \&Audio::Nama::JackNative::take_events;
print 'monitor_start=', $start->(), ',', $start->(), "\n";
print 'monitor_initial=', join(',', $events->()), "\n";
$connect->('xruns', $ports[1]);
$connect->('settings', $ports[1]);
print 'monitor_events=', join(',', $events->()), "\n";
print 'monitor_drained=', join(',', $events->()), "\n";
$connect->('threaded_xruns', $ports[1]) == 0 or die 'Cannot start xrun thread';
my $total = 0;
for (1..1000) {
    my ($count) = $events->();
    $total += $count;
}
$connect->('join_xruns', $ports[1]);
my ($remaining) = $events->();
print 'monitor_concurrent=', $total + $remaining, "\n";
$connect->('shutdown', $ports[1]);
print 'monitor_shutdown=', join(',', $events->()), "\n";
print 'monitor_shutdown_drained=', join(',', $events->()), "\n";
print 'monitor_dead=', $start->(), "\n";
$close->();
{
    local $ENV{NAMA_TEST_JACK_OPEN_FAIL} = 1;
    print 'monitor_no_server=', $start->(), "\n";
}
for my $failure ('CALLBACK', 'ACTIVATE') {
    local $ENV{"NAMA_TEST_JACK_${failure}_FAIL"} = 1;
    eval { $start->() };
    print "monitor_${failure}_failure=", ($@ ? 1 : 0), "\n";
}
print 'monitor_retry=', $start->(), "\n";
$close->();

# Perl notification policy and the one-second timer, without loading a UI.
{
    package Audio::Nama;
    our @monitor_notices;
    sub notify { push @monitor_notices, $_[0] }
    sub reconfigure_engine { die 'Monitoring must not reconfigure Ecasound' }
    package Audio::Nama::Util;
    our ($ticks, $interval, $callback);
    sub timer {
        $ticks++;
        (undef, $interval, $callback) = @_;
        bless {}, 'Local::JackTimer';
    }
    package Local::JackTimer;
    our $stopped = 0;
    sub stop { $stopped++ }
    package Local::JackLoop;
    our $removed = 0;
    sub remove { $removed++ }
}
$Audio::Nama::text = { loop => bless({}, 'Local::JackLoop') };
Audio::Nama::start_jack_monitor();
Audio::Nama::start_jack_monitor();
print 'poll_interval=', $Audio::Nama::Util::interval, "\n";
print 'poll_initial_notices=', scalar(@Audio::Nama::monitor_notices), "\n";
$connect->('xruns', $ports[1]);
$connect->('settings', $ports[1]);
$Audio::Nama::Util::callback->();
$Audio::Nama::Util::callback->();
print 'poll_notices=', join('|', @Audio::Nama::monitor_notices), "\n";
print 'poll_notice_count=', scalar(@Audio::Nama::monitor_notices), "\n";
print 'poll_periodsize=', $Audio::Nama::jack->{periodsize}, "\n";
$connect->('shutdown', $ports[1]);
$Audio::Nama::Util::callback->();
print 'poll_shutdown=', $Audio::Nama::monitor_notices[-1], "\n";
print 'poll_stopped=', "$Local::JackTimer::stopped/$Local::JackLoop::removed", "\n";
$Audio::Nama::config->{opts}->{J} = 1;
Audio::Nama::start_jack_monitor();
print 'poll_fake_mode_timers=', $Audio::Nama::Util::ticks, "\n";

# Live-query paths use the same native client, with no JACK CLI programs.
$Audio::Nama::config->{opts}->{J} = 0;
print 'query_running=', Audio::Nama::JackNative::is_running(), "\n";
print 'query_settings=', join(',', Audio::Nama::JackNative::settings()), "\n";
my $snapshot = Audio::Nama::JackNative::ports();
print 'query_ports=', scalar(@$snapshot), "\n";
my $first = $snapshot->[0];
print 'query_first=', $first->{name}, '/', $first->{direction}, "\n";
print 'query_aliases=', join('|', $first->{aliases}->@*), "\n";
print 'query_connections=', join('|', $first->{connections}->@*), "\n";
print 'query_capture=', join(',', $first->{latency}->{capture}->@{qw(min max)}), "\n";
{
    local $ENV{NAMA_TEST_JACK_NO_PORTS} = 1;
    print 'query_empty=', scalar(Audio::Nama::JackNative::ports()->@*), "\n";
}
$start->();
$connect->('xruns', $ports[1]);
Audio::Nama::JackNative::settings();
my ($pending_xruns) = $events->();
print 'query_keeps_xruns=', $pending_xruns, "\n";
{
    package Audio::Nama;
    sub logsub { }
    sub terminal_print { }
    sub prompt { '' }
    package Local::JackEngine;
    sub started { 0 }
}
$Audio::Nama::this_engine = bless {}, 'Local::JackEngine';
$Audio::Nama::project = {};
Audio::Nama::update_jack_client_list();
print 'query_periodsize=', $Audio::Nama::jack->{periodsize}, "\n";
print 'query_client_ports=', join('|', $Audio::Nama::jack->{clients}->{'synth out'}->{output}->@*), "\n";
print 'query_client_alias=', join('|', $Audio::Nama::jack->{clients}->{alsa_pcm}->{output}->@*), "\n";
print 'query_midi_filtered=', (exists $Audio::Nama::jack->{clients}->{midi} ? 0 : 1), "\n";
Audio::Nama::parse_port_latency();
print 'query_cached_latency=', $Audio::Nama::jack->{clients}->{friendly}->{'synth out'}->{latency}->{capture}->{max}, "\n";
Audio::Nama::parse_port_connections();
print 'query_cached_connections=', join('|', $Audio::Nama::jack->{connections}->{$ports[0]}->@*), "\n";
Audio::Nama::register_other_ports();
$connect->('new_ports', $ports[1]);
Audio::Nama::register_own_ports();
print 'query_own_ports=', join('|', sort keys $Audio::Nama::jack->{is_own_port}->%*), "\n";
Audio::Nama::stop_jack_monitor();
{
    local $ENV{NAMA_TEST_JACK_OPEN_FAIL} = 1;
    print 'query_absent=', Audio::Nama::jackd_running(), "\n";
}
$Audio::Nama::config->{opts}->{J} = 1;
$Audio::Nama::jack->{periodsize} = 1024;
Audio::Nama::update_jack_client_list();
print 'query_fake_periodsize=', $Audio::Nama::jack->{periodsize}, "\n";
$Audio::Nama::jack->{clients} = {};
Audio::Nama::parse_ports_list("mock:capture_1\n   properties: output,physical,terminal,\n");
Audio::Nama::parse_port_latency("mock:capture_1\n port latency = 128 frames\n port playback latency = [ 0 0 ] frames\n port capture latency = [ 128 128 ] frames\n");
Audio::Nama::parse_port_connections("mock:capture_1\n   ecasound:in_1\n");
print 'query_fixture=', join('/',
    $Audio::Nama::jack->{clients}->{mock}->{output}->[0],
    $Audio::Nama::jack->{clients}->{mock}->{capture_1}->{latency}->{capture}->{max},
    $Audio::Nama::jack->{connections}->{'mock:capture_1'}->[0]), "\n";

my @exports = qw(is_running connect_ports settings ports start_monitor take_events close_client);
{
    no strict 'refs';
    my $aliases = grep {
        defined &{"Audio::Nama::$_"} and
        refaddr(\&{"Audio::Nama::$_"}) == refaddr(\&{"Audio::Nama::JackNative::$_"})
    } @exports;
    print "native_imports=$aliases\n";
}
{
    local $ENV{NAMA_TEST_JACK_OPEN_FAIL} = 1;
    $Audio::Nama::config->{opts} = { J => 1, A => 0 };
    my $fake_jack = Audio::Nama::jackd_running();
    my $native_absent = Audio::Nama::JackNative::is_running();
    print "native_ignores_mock=$native_absent\n";
    $Audio::Nama::config->{opts} = { J => 0, A => 1 };
    my $fake_alsa = Audio::Nama::jackd_running();
    $Audio::Nama::config->{opts} = { J => 0, A => 0 };
    my $absent = Audio::Nama::jackd_running();
    print "status_modes=$fake_jack,$fake_alsa,$absent\n";
}
my $live_status = Audio::Nama::jackd_running();
$connect->('shutdown', $ports[1]);
my $dead_status = Audio::Nama::jackd_running();
print "status_shutdown=$live_status,$dead_status\n";
Audio::Nama::close_client();
PERL

local $ENV{LD_LIBRARY_PATH} = join ':', $tmp,
    grep { length } ($ENV{LD_LIBRARY_PATH} // '');
local $ENV{PERL_DL_NONLAZY} = 1;
local $ENV{NAMA_TEST_PORTS_FILE} = File::Spec->catfile($tmp, 'ports');
open my $ports_file, '>', $ENV{NAMA_TEST_PORTS_FILE} or die "Cannot write ports: $!";
print $ports_file "synth out:left\n";
close $ports_file;
delete local $ENV{NAMA_TEST_JACK_OPEN_FAIL};
delete local $ENV{NAMA_TEST_JACK_CALLBACK_FAIL};
delete local $ENV{NAMA_TEST_JACK_ACTIVATE_FAIL};
delete local $ENV{NAMA_TEST_JACK_NO_PORTS};
# The child must not need jack_lsp, jack_bufsize, jack_samplerate, or any
# other executable. Compilation above uses the parent's normal PATH.
local $ENV{PATH} = $tmp;
open my $child, '-|', $^X, "-I$arch", "-I$lib", '-e', $probe
    or BAIL_OUT("Cannot launch XS probe: $!");
my $output = do { local $/; <$child> } // '';
close $child;
is($?, 0, 'native probe exits successfully');
like($output, qr/^native_independent=1$/m, 'JackNative loads without Nama globals');
like($output, qr/^native_ignores_mock=0$/m, 'native status ignores Nama mock options');
like($output, qr/^connect=0$/m, 'literal port names with spaces connect');
like($output, qr/^duplicate=0$/m, 'persistent client accepts an existing connection');
like($output, qr/^missing=1$/m, 'connection errors are returned');
like($output, qr/^reopen=0$/m, 'close is repeatable and client can reopen');
like($output, qr/^shutdown=1$/m, 'shutdown prevents use of a dead client');
like($output, qr/^open_failure=1$/m, 'server open failure becomes a Perl exception');
like($output, qr/^retry=0$/m, 'a failed open does not prevent a later retry');
like($output, qr/^routing=ok$/m, 'Jack.p routes literal names through XS');
like($output, qr/^monitor_start=1,1$/m, 'monitor reuses client and starts only once');
like($output, qr/^monitor_initial=0,256,48000,0$/m, 'initial settings are available');
like($output, qr/^monitor_events=7,512,44100,0$/m, 'xrun, buffer, and rate callbacks are collected');
like($output, qr/^monitor_drained=0,512,44100,0$/m, 'xrun count drains while settings persist');
like($output, qr/^monitor_concurrent=100000$/m, 'concurrent callbacks lose no xrun increments');
like($output, qr/^monitor_shutdown=0,512,44100,1$/m, 'shutdown callback produces an event');
like($output, qr/^monitor_shutdown_drained=0,512,44100,0$/m, 'shutdown event is delivered once');
like($output, qr/^monitor_dead=0$/m, 'dead client is not reactivated');
like($output, qr/^monitor_no_server=0$/m, 'monitor stays optional when JACK is absent');
like($output, qr/^monitor_CALLBACK_failure=1$/m, 'callback registration failure is reported');
like($output, qr/^monitor_ACTIVATE_failure=1$/m, 'activation failure is reported');
like($output, qr/^monitor_retry=1$/m, 'failed setup closes the client so retry works');
like($output, qr/^poll_interval=1$/m, 'Nama checks once per second');
like($output, qr/^poll_initial_notices=0$/m, 'startup settings do not produce change notices');
like($output, qr/^poll_notices=JACK: xruns detected \(approximately 7 since the previous check\)\.\|JACK buffer size changed to 512 frames\.\|JACK sample rate changed to 44100 Hz\.$/m,
    'main thread reports approximate xruns and changed settings');
like($output, qr/^poll_notice_count=3$/m, 'unchanged settings and drained xruns stay quiet');
like($output, qr/^poll_periodsize=512$/m, 'Nama updates its cached JACK buffer size');
like($output, qr/^poll_shutdown=JACK monitoring client shut down/m, 'Nama reports shutdown');
like($output, qr/^poll_stopped=1\/1$/m, 'shutdown stops and removes the monitoring timer');
like($output, qr/^poll_fake_mode_timers=1$/m, 'duplicate starts and test mode create no extra timers');
like($output, qr/^query_running=1$/m, 'native server check opens a reusable client');
like($output, qr/^query_settings=256,48000$/m, 'buffer size and sample rate come from libjack');
like($output, qr/^query_ports=4$/m, 'port enumeration skips ports removed during lookup');
like($output, qr/^query_first=synth out:left\/output$/m, 'native enumeration preserves names and directions');
like($output, qr/^query_aliases=alsa_pcm:capture_1\|friendly:synth out$/m, 'both port aliases are preserved');
like($output, qr/^query_connections=ecasound:track in_in_1$/m, 'connection names preserve spaces');
like($output, qr/^query_capture=128,256$/m, 'native capture latency range is returned');
like($output, qr/^query_empty=0$/m, 'empty port list is supported');
like($output, qr/^query_keeps_xruns=7$/m, 'settings queries do not consume xrun events');
like($output, qr/^query_periodsize=256$/m, 'engine configuration gets JACK buffer size without a utility');
like($output, qr/^query_client_ports=synth out:left$/m, 'client port cache uses literal native names');
like($output, qr/^query_client_alias=alsa_pcm:capture_1$/m, 'alias clients remain available for routing');
like($output, qr/^query_midi_filtered=1$/m, 'audio routing cache excludes JACK MIDI ports');
like($output, qr/^query_cached_latency=256$/m, 'latency cache includes aliases');
like($output, qr/^query_cached_connections=ecasound:track in_in_1$/m, 'connection cache uses native queries');
like($output, qr/^query_own_ports=ecasound:extra$/m, 'new Ecasound ports are distinguished from existing ports');
like($output, qr/^query_absent=0$/m, 'absent JACK server returns false');
like($output, qr/^query_fake_periodsize=1024$/m, 'mock JACK settings are not replaced with live data');
like($output, qr/^query_fixture=mock:capture_1\/128\/ecasound:in_1$/m, 'explicit text fixtures remain supported');
like($output, qr/^native_imports=7$/m, 'Exporter imports all seven native API entry points into Nama');
like($output, qr/^status_modes=1,0,0$/m, 'status follows mock mode changes without cached state');
like($output, qr/^status_shutdown=1,0$/m, 'status reflects shutdown before the next timer check');
done_testing;
