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
);
$builder->link(objects => $object,
    lib_file => File::Spec->catfile($tmp, 'libjack.so.0'),
    module_name => 'fake_jack');

my $probe = <<'PERL';
use Audio::Nama::JackNative;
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
$Audio::Nama::jack = { jackd_running => 1, clients => { $ports[0] => {} } };
Audio::Nama::connect_jack_ports_list();
print "routing=ok\n";
PERL

local $ENV{LD_LIBRARY_PATH} = join ':', $tmp,
    grep { length } ($ENV{LD_LIBRARY_PATH} // '');
local $ENV{PERL_DL_NONLAZY} = 1;
local $ENV{NAMA_TEST_PORTS_FILE} = File::Spec->catfile($tmp, 'ports');
open my $ports_file, '>', $ENV{NAMA_TEST_PORTS_FILE} or die "Cannot write ports: $!";
print $ports_file "synth out:left\n";
close $ports_file;
delete local $ENV{NAMA_TEST_JACK_OPEN_FAIL};
open my $child, '-|', $^X, "-I$arch", "-I$lib", '-e', $probe
    or BAIL_OUT("Cannot launch XS probe: $!");
my $output = do { local $/; <$child> } // '';
close $child;
is($?, 0, 'native probe exits successfully');
like($output, qr/^connect=0$/m, 'literal port names with spaces connect');
like($output, qr/^duplicate=0$/m, 'persistent client accepts an existing connection');
like($output, qr/^missing=1$/m, 'connection errors are returned');
like($output, qr/^reopen=0$/m, 'close is repeatable and client can reopen');
like($output, qr/^shutdown=1$/m, 'shutdown prevents use of a dead client');
like($output, qr/^open_failure=1$/m, 'server open failure becomes a Perl exception');
like($output, qr/^retry=0$/m, 'a failed open does not prevent a later retry');
like($output, qr/^routing=ok$/m, 'Jack.p routes literal names through XS');
done_testing;
