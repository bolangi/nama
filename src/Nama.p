package ::;
our $VERSION = "2.001";
[% qx(cat ./perl_version) %]
#use Carp::Always;
no warnings qw(uninitialized syntax);

########## External dependencies ##########

use Carp qw(carp cluck confess croak);
use Cwd;
use Data::Section::Simple qw(get_data_section);
use Data::Dumper::Concise;
use File::Find::Rule;
use File::Path;
use File::Spec;
use File::Temp;
use Getopt::Long;
use Git::Repository;
use Graph;
use IO::Async::Timer::Periodic;
use IO::Async::Timer::Countdown;
use IO::Async::Loop;
use IO::Async::Loop::Select;
use IO::Socket; 
use IO::Select;
use IPC::Open3;
use Module::Load::Conditional qw(can_load); 
use Module::Load;
use Parse::RecDescent;
use Storable qw(thaw);
use Text::Diff;
use Text::Format;
use Tickit::Async;
use Tickit::Widgets qw(Static VBox);
use Tickit::Widget::Scroller;
#use Tickit::Widget::Scroller::Item::Text;
### We use our versions of these modules
use ::Entry;      # modified Tickit::Widget::Entry to bind printable keys
use ::Completion; # modified Tickit::Widget::Entry::Plugin::Completion for directory handling
use ::ScrollerItemText; # modified Tickit::Widget::Scroller::Item::Text to suppress warnings
use Try::Tiny;
use Path::Tiny;
# use File::HomeDir;# Assign.pm
# use List::Util;   # Fade.pm
# use List::MoreUtils; # Effects.pm
# use Time::HiRes; # automatically detected
# use Tk;           # loaded conditionally

########## Nama modules ###########
#
# Note that :: in the *.p source files is expanded by       # SKIP_PREPROC
# preprocessing to Audio::Nama in the generated *.pm files. # SKIP_PREPROC
# ::Assign becomes Audio::Nama::Assign                      # SKIP_PREPROC
#
# These modules import functions and variables
#

use ::Assign qw(:all);
use ::Globals qw(:all);
use ::JackNative qw(:all);
use ::Util qw(:all);

# Import the two user-interface classes

use ::Text;
use ::Graphical;

# They are descendents of a base class we define in the root namespace

our @ISA; # no ancestors
use ::Object qw(); # based on Object::Tiny

sub hello {"superclass hello"}

sub new { my $class = shift; return bless {@_}, $class }

# The singleton $ui belongs to either the ::Text or ::Graphical class
# depending on command line flags (-t or -g).
# This (along with the availability of Tk) 
# determines whether the GUI comes up. The Text UI
# is *always* available in the terminal that launched
# Nama.

# How is $ui->init_gui interpreted? If $ui belongs to class
# ::Text, Nama finds a no-op init_gui() stub in package ::Text
# and does nothing.

# If $ui belongs to class ::Graphical, Nama looks for
# init_gui() in package ::Graphical, finds nothing, so goes to
# look in the base class.  All graphical methods (found in
# Graphical_subs.pl) are defined in the root namespace so they can
# call Nama core methods without a package prefix.

######## Nama classes ########

use ::Track;
use ::Bus;    
use ::Sequence;
use ::Mark;
use ::IO;
use ::Insert;
use ::Fade;
use ::Edit;
use ::EffectChain;
use ::Lat;
use ::Engine;
use ::Waveform;

####### Nama Roles - loaded by another class

# use ::Wav;

####### Nama subroutines ######
#
# The following modules serve only to define and segregate subroutines. 
# They occupy the root namespace (except ::ChainSetup)
# and do not execute any code when use'd.

use ::AnalyseLV2;
use ::Initializations ();
use ::Options ();
use ::Config ();
use ::Custom ();
use ::Terminal ();
use ::Grammar ();
use ::Help ();

use ::Project ();
use ::Persistence ();
use ::Git;

use ::ChainSetup (); # separate namespace
use ::Graph ();
use ::Modes ();
use ::Mix ();
use ::Memoize ();

use ::StatusSnapshot ();
use ::EngineSetup ();
use ::EffectsRegistry ();
use ::Effect q(:all);
use ::MuteSoloFade ();
use ::Jack ();

use ::Regions ();
use ::CacheTrack ();
use ::Bunch ();
use ::Wavinfo ();
use ::Midi ();
use ::RtMidiTrack (); # GB
use ::RtMidiCommands (); # GB
use ::Latency ();
use ::Log qw(logit logpkg logsub initialize_logger initialize_output);
use ::TrackUtils ();

use ::Tempo ();

my $fatal_shutdown;
sub main {
	try { run_application() }
	catch {
		$fatal_shutdown = 1;
		my $error = "$_"; # Preserve the original exception if display fails.
		try { display_fatal_error($error) }
		catch { print STDERR $error };
		cleanup_exit();
	};
}

sub run_application {
	bootstrap_environment() ;
	load_project(name => shift @ARGV,
				 create => delete $config->{opts}->{c}); 
				 		 # remove option for next project load
	nama_cmd($config->{execute_on_project_load});
	nama_cmd($config->{opts}->{X});
	reconfigure_engine();
	if (not $ti{3}){ # no user tracks
		::notify("Enter command to begin or type 'h' for help.");
		$this_track = $tn{Main};
	}
	show_prompt() unless $config->{opts}->{T};
	$ui->loop();
}

sub bootstrap_environment {
	definitions();
	initialize_output();
	process_command_line_options();
	read_config(global_config());  # from .namarc if we have one
	$config->{use_midi} = 0 unless exists $config->{devices}->{midi};
	# set sample rate is needed for prepare_static_effects_data() and initialize_project_data()
	$config->{sample_rate} = $config->{opts}->{z} if $config->{opts}->{z};
	initialize_user_interface();
	my $banner = get_data_section('banner');
	$banner =~ s/\$VERSION/$VERSION/g;
	::notify($banner);
	setup_grammar();
	initialize_services();
}
sub kill_and_reap {
	my @pids = @_;
	map{ my $pid = $_; 
		 map{ my $signal = $_; 
			  kill $signal, $pid; 
			  sleeper(0.2);
			} (15,9);
		 waitpid $pid, 1;
	} @pids;
}
	
my $cleanup_in_progress;
sub cleanup_exit {
	if ($cleanup_in_progress++) {
		CORE::exit(130);
	}

	logsub((caller(0))[3]);
	scroll_to_bottom();

	eval {
		close_hotkey_popup();

		if (defined $text->{term}) {
			$text->{term}->goto($text->{term}->lines - 1, 0);
			$text->{term}->setpen();
			$text->{term}->erasech($text->{term}->cols, 0);
			$text->{term}->flush;

			$text->{term}->teardown;
			$text->{term}->flush;
		}
	};

	# The terminal is restored before the potentially slow engine cleanup.
	# A second interrupt may now exit immediately.
	$SIG{INT} = sub { CORE::exit(130) };

	remove_riff_header_stubs();
	trigger_rec_cleanup_hooks() unless $fatal_shutdown;
	# for each process: 
	# - SIGINT (1st time)
	# - allow time to close down
	# - SIGINT (2nd time)
	# - allow time to close down
	# - SIGKILL
	#project_snapshot(); 
	::Engine::sync_action('kill_and_reap');
	exit;
}
END { say() }

=encoding UTF-8

=head1 NAME

Audio::Nama - multitrack recorder and digital audio workstation

=head1 SYNOPSIS

B<nama> [I<options>] [I<project-name>]

=head1 DESCRIPTION

A multitrack audio application for recording, effects
processing, editing, mixing, mastering and live performance.
Audio clips can be combined into sequences, or split into
separate audio files. Nama can also perform general-purpose
audio processing, such as 5.1 to stereo conversion. Nama
uses Ecasound as the audio processing engine. 

See C<man nama> for full documentation.

=head1 AUTHOR

Joel Roth, E<lt>joelz@pobox.comE<gt>

=head1 COPYRIGHT & LICENSE

Copyright (c) 2008-2026 Joel Roth.

Nama is free software; you can redistribute it and/or modify it under the
terms of the Artistic License 2.0. See the COPYING file in the distribution
or L<https://perlfoundation.org/artistic-license-20.html>.

Bundled modified Tickit-derived modules retain their original Perl licensing
terms. See THIRD_PARTY_NOTICES in the distribution.

=cut
1;
__DATA__
@@ commands_yml
[% qx(cat ./commands.yml ) %]
@@ grammar
[% qx(./strip_all  ./grammar_body.pl) %]
[% qx(./emit_command_headers headers) %]
[% qx(./emit_command_headers keywords ./rtmidi_commands.yml) %]
@@ ecasound_chain_operator_hints_yml
[% qx(cat ./ecasound_chain_operator_hints.yml) %];
@@ default_namarc
[% qx(cat ./namarc) %]
@@ custom_pl
[% qx(cat ./customize.pl) %]
@@ fake_jack_lsp
[% qx(cat ./fake_jack_lsp) %]
@@ fake_lv2_register
[% qx(cat ./fake_lv2_register) %]
@@ fake_jack_latency
[% qx(cat ./fake_jack_latency) %]
@@ default_palette_json
[% qx(cat ./palette.json) %]
@@ banner
[% qx(cat ./banner) %]
@@ rtmidi_commands_yml
[% qx(cat ./rtmidi_commands.yml) %]
@@ midi_commands_yml
[% qx(cat ./midi_commands.yml) %]
@@ aux_midi_commands
[% qx(cat ./midish_extra) %]
@@ test_tempo_map
[% qx(cat ./tempo_map) %]
