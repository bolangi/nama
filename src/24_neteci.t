[% qx(cat ./perl_version) %]
use Test::More;
use FindBin;
use Socket qw(AF_UNIX SOCK_STREAM PF_UNSPEC);
use Encode qw(encode);

# Exercise the production reader without loading Nama's UI/audio dependencies.
open my $fh, '<', "$FindBin::Bin/../lib/Audio/Nama/Engine.pm" or die $!;
my $source = do { local $/; <$fh> };
my ($reader) = $source =~ /(sub ecasound_iam \(\$self, \$cmd\).*?)(?=sub configure)/s;
die 'Cannot find NetECI reader' unless defined $reader;
eval 'package NetECITest; use Carp qw(croak); use Errno qw(EINTR);'
    . 'sub logit {} ' . $reader;
die $@ if $@;

sub frame ($body, $type = 's', $level = 256) {
    "$level " . length($body) . ($level == 256 ? " $type" : '')
        . "\r\n$body\r\n\r\n"
}
sub ::notify {}

sub peer ($responses, $fragment = 0) {
    socketpair(my $client, my $server, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die $!;
    my $pid = fork();
    die $! unless defined $pid;
    if (not $pid) {
        close $client;
        $SIG{PIPE} = 'IGNORE';
        for my $response (@$responses) {
            my $command = '';
            while ($command !~ /\r\n\z/) {
                exit 1 unless sysread($server, my $byte, 1);
                $command .= $byte;
            }
            while (length $response) {
                my $size = $fragment || length $response;
                $size = length $response if $size > length $response;
                my $written = syswrite($server, $response, $size);
                exit 1 unless $written;
                substr($response, 0, $written, '');
                select undef, undef, undef, 0.001 if $fragment;
            }
        }
        close $server;
        exit 0;
    }
    close $server;
    return (bless({socket => $client}, 'NetECITest'), $pid);
}

sub finish ($engine, $pid) {
    close $engine->{socket};
    waitpid($pid, 0);
    is($?, 0, 'peer completed');
}

local $SIG{ALRM} = sub { die "NetECI test timed out\n" };
alarm 20;

{
    my $body = "one\r\n\r\ntwo\n256 999 s\r\nthree";
    my ($engine, $pid) = peer([frame($body)], 1);
    is($engine->ecasound_iam('fragmented'), $body,
        'fragmented header, body and terminator; embedded CRLFs are payload');
    finish($engine, $pid);
}
{
    my $body = ('x' x 8192 . "\n") x 256;
    $body .= 'last plugin';
    my ($engine, $pid) = peer([frame($body), frame('next reply')]);
    is($engine->ecasound_iam('ladspa-register'), $body,
        'multi-megabyte reply is complete');
    is($engine->ecasound_iam('engine-status'), 'next reply',
        'long reply leaves next command aligned');
    finish($engine, $pid);
}
{
    my ($engine, $pid) = peer([
        frame('diagnostic', '', 16) . frame('0', 'i'),
        frame('', '-'), frame('bad command', 'e'), frame('running'),
    ]);
    is($engine->ecasound_iam('zero'), '0', 'skip diagnostic and preserve numeric zero');
    is($engine->ecasound_iam('void'), '', 'zero-byte return consumes its terminator');
    ok(not(defined $engine->ecasound_iam('bad')), 'ECI error returns undef');
    is($engine->ecasound_iam('engine-status'), 'running', 'error reply is fully consumed');
    finish($engine, $pid);
}
{
    my $body = encode('UTF-8', "plugin \x{03bb}\x{65e5}");
    my ($engine, $pid) = peer([frame($body), frame('ready')]);
    is($engine->ecasound_iam('unicode'), $body, 'length counts bytes, not characters');
    is($engine->ecasound_iam('next'), 'ready', 'non-ASCII payload leaves stream aligned');
    finish($engine, $pid);
}
for my $case (
    ["256 10 s\r\nshort", qr/closed before reply was complete/, 'truncated payload'],
    ["256 3 s\r\nabc\r\n", qr/closed before reply was complete/, 'truncated terminator'],
    ["256 3 s\r\nabcxxxx", qr/Invalid Ecasound reply terminator/, 'bad terminator'],
    ["not a header\r\n", qr/Invalid Ecasound reply header/, 'bad header'],
) {
    my ($engine, $pid) = peer([$case->[0]]);
    eval { $engine->ecasound_iam('test') };
    like($@, $case->[1], "$case->[2] is reported");
    finish($engine, $pid);
}

alarm 0;
done_testing;
