use v5.34;
use warnings;
use Test::More;
use FindBin;
use File::Spec;
use Text::Balanced qw(extract_codeblock);

# Save in src/ (or t/). An optional source path permits standalone checks:
# prove -v src/25_buffer_settings.t
# perl 25_buffer_settings.t /path/to/src/ChainSetup.p
# Exercise the real routines without loading Nama's UI or audio engines.
my $source_file = shift @ARGV // File::Spec->catfile(
    $FindBin::Bin, '..', 'src', 'ChainSetup.p');
open my $fh, '<', $source_file or BAIL_OUT("Cannot read $source_file: $!");
my $source = do { local $/; <$fh> };
close $fh;

our ($g, $jack, $config, $editing);
sub edit_mode { $editing }
sub has_vertex { $g->has_vertex($_[0]) }

{
    package Local::BufferGraph;
    sub new { my $class = shift; bless { map { $_ => 1 } @_ }, $class }
    sub has_vertex { exists $_[0]{$_[1]} }
}

for my $name (qw(has_jack_io require_realtime_edit buffer_settings)) {
    $source =~ /\bsub\s+\Q$name\E\b[^\{]*\{/g
        or BAIL_OUT("Missing $name in $source_file; install the buffering changes first");
    my $start = pos($source) - 1;
    my ($body) = extract_codeblock(substr($source, $start), '{}');
    defined $body or BAIL_OUT("Cannot extract $name");
    # Also support an explicitly supplied generated module.
    $body =~ s/Audio\x3a\x3aNama(?=\x3a\x3a)//g;
    eval "sub $name $body";
    BAIL_OUT("Cannot compile $name: $@") if $@;
    pos($source) = 0;
}

sub reset_case {
    my (%args) = @_;
    $g = Local::BufferGraph->new(@{ $args{vertices} // [] });
    $jack = { jackd_running => $args{jack} // 0 };
    $editing = $args{editing} // 0;
    $config = {
        edit_realtime => $args{edit_realtime} // 0,
        engine_buffersize => { realtime => 256, nonrealtime => 1024 },
        ecasound_globals => {
            realtime => '-z:db,100000 -z:nointbuf',
            nonrealtime => '-z:nodb -z:intbuf',
        },
    };
    $config->{realtime_profile} = $args{profile} if exists $args{profile};
}

my $rt = ['-b', 256, '-z:db,100000 -z:nointbuf'];
my $nonrt = ['-b', 1024, '-z:nodb -z:intbuf'];
my $db = ['-z:db,100000'];

subtest 'JACK I/O detection' => sub {
    for my $type (qw(jack_client jack_manual jack_ports_list jack_multi soundcard)) {
        for my $direction (qw(in out)) {
            my $vertex = "${type}_${direction}";
            for my $running (0, 1) {
                reset_case(vertices => [$vertex], jack => $running);
                is(!!has_jack_io(), !!$running, "$vertex, jackd=$running");
            }
        }
    }
    for my $vertices ([], [qw(wav_in wav_out)], ['vocal_out'], ['jack_client']) {
        reset_case(vertices => $vertices, jack => 1);
        ok(not(has_jack_io()), 'no JACK endpoint: ' . join(', ', @$vertices));
    }
    reset_case(jack => 1);
    $g = undef;
    ok(not(has_jack_io()), 'missing graph is harmless');
};

subtest 'edit requires both configuration and active edit mode' => sub {
    for my $enabled (0, 1) {
        for my $active (0, 1) {
            reset_case(edit_realtime => $enabled, editing => $active);
            is(!!require_realtime_edit(), !!($enabled and $active),
                "edit_realtime=$enabled, edit mode=$active");
        }
    }
};

subtest 'JACK overrides every profile and the edit override' => sub {
    for my $profile (undef, qw(auto realtime nonrealtime)) {
        for my $edit (0, 1) {
            reset_case(profile => $profile, edit_realtime => $edit,
                editing => $edit, jack => 1, vertices => ['jack_ports_list_out']);
            is_deeply([buffer_settings()], $db,
                'JACK, profile=' . ($profile // 'unset') . ", edit=$edit");
        }
    }
    # No external-client cache or connected-port data is supplied.
    for my $type (qw(jack_client jack_manual jack_ports_list jack_multi soundcard)) {
        for my $direction (qw(in out)) {
            reset_case(profile => 'nonrealtime', jack => 1,
                vertices => ["${type}_${direction}"]);
            is_deeply([buffer_settings()], $db, "$type $direction uses only double buffering");
        }
    }
};

subtest 'non-JACK profile and edit combinations' => sub {
    for my $profile (undef, qw(auto realtime nonrealtime)) {
        for my $enabled (0, 1) {
            for my $active (0, 1) {
                for my $vertices ([], ['soundcard_in'], ['soundcard_out']) {
                    reset_case(profile => $profile, edit_realtime => $enabled,
                        editing => $active, vertices => $vertices);
                    my $expected;
                    if ($enabled and $active) { $expected = $rt }
                    elsif (($profile // '') eq 'auto') { $expected = [] }
                    elsif (($profile // '') eq 'realtime' and @$vertices) { $expected = $rt }
                    else { $expected = $nonrt }
                    is_deeply([buffer_settings()], $expected,
                        'profile=' . ($profile // 'unset') . ", enabled=$enabled, active=$active, "
                            . (@$vertices ? $vertices->[0] : 'file-only'));
                }
            }
        }
    }
};

subtest 'running JACK without JACK I/O does not override file rendering' => sub {
    for my $profile (qw(auto realtime nonrealtime)) {
        reset_case(profile => $profile, jack => 1, vertices => [qw(wav_in wav_out)]);
        is_deeply([buffer_settings()], $profile eq 'auto' ? [] : $nonrt, $profile);
    }
    reset_case(profile => 'auto', jack => 1, editing => 1, edit_realtime => 1);
    is_deeply([buffer_settings()], $rt, 'file-only edit override still applies');
};

subtest 'legacy default keys, including mixed old and new settings' => sub {
    for my $profile (qw(realtime nonrealtime)) {
        for my $old_buffer (0, 1) {
            for my $old_globals (0, 1) {
                reset_case(profile => $profile, vertices => ['soundcard_out']);
                $config->{engine_buffersize}{$profile} = {
                    default => $config->{engine_buffersize}{$profile}
                } if $old_buffer;
                $config->{ecasound_globals}{$profile} = {
                    default => $config->{ecasound_globals}{$profile}
                } if $old_globals;
                is_deeply([buffer_settings()], $profile eq 'realtime' ? $rt : $nonrt,
                    "$profile: old buffer=$old_buffer, old globals=$old_globals");
            }
        }
    }
};

subtest 'auto returns an empty list when appended to chain globals' => sub {
    reset_case(profile => 'auto');
    my @globals = ('-z:mixmode,sum');
    push @globals, buffer_settings();
    is_deeply(\@globals, ['-z:mixmode,sum'], 'no empty string or undef is appended');
};

done_testing;
