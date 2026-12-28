{
package ::Engine;
our $VERSION = 1.0;
[% qx(cat ./perl_version) %]
use Carp qw(croak);
our @ISA;
our %by_name;
our @ports = (57000..57050);
our %port = (
	fof => 57201,
	bus => 57202,
);
use ::Globals qw($this_engine);
use ::Log qw(logpkg);
use Role::Tiny::With;
with '::EcasoundSetup';
use ::Object qw( 
[% qx(./strip_all ./engine_fields ) %]
				 );

sub new {
	my $class = shift;	
	my %vals = @_;
	croak "undeclared field: @_" if grep{ ! $_is_field{$_} } keys %vals;
	::notify("$vals{name}: returning existing engine"),
		return $by_name{$vals{name}} if $by_name{$vals{name}};
	my $self = bless { name => 'default', %vals }, $class;
	#print "object class: $class, object type: ", ref $self, $/;
	$by_name{ $self->name } = $self;
	$self->initialize_ecasound();
	$this_engine = $self;
}
sub initialize_ecasound ($self) {
	$self->{pids} = [];
	$self->launch_ecasound_server;
}
sub launch_ecasound_server {}

sub kill_and_reap ($self) {
		::kill_and_reap( $self->{pids}->@* );
}
sub tracks ($self) {
	my @tracks = grep { $self->name eq $_->engine_group } ::all_tracks();
}
sub ecasound_iam {}

# the purpose of the following methods is to cache results
# from the engine, so we don't burden it with extra
# commands while the engine is running.

#sub started { $_[0]->{started} } # cached
sub started { $_[0]->running } # not cached
sub stopped { ! $_[0]->started } # cached
sub running { no warnings 'uninitialized'; $_[0]->ecasound_iam("engine-status") eq 'running' }

sub current_item {
	my ($self, $n, $field, $cmd, $reset_sub) = @_;
	no warnings 'uninitialized';
	logpkg('debug',"field: $field, n: $n, was: $self->{field} cmd: $cmd, reset sub: ", $reset_sub ? "yes" : "no");

	# caching behavior: 

	# do not execute if newly assigned value same as stored value

	return $self->{$field} if ! $n or $n > 0 and $self->{$field} == $n;

	# otherwise execute command and cache new value

	$self->ecasound_iam("$cmd $n");
	&$reset_sub if $reset_sub;
	$self->{$field} = $n;
}
sub current_chain {
	my ($self, $n) = @_;
	$self->current_item($n, 'current_chain', 'c-select', \&reset_ecasound_selections_cache);
}
sub reset_ecasound_selections_cache {
	my $self = shift;
	delete $self->{$_} for qw(	current_chain
								current_chain_operator
								current_chain_operator_parameter
								current_controller 
								current_controller_parameter);

}
sub reset_current_controller {
	my $self = shift;
	delete $self->{$_} for qw(current_controller current_controller_parameter)  
}
sub current_chain_operator {
	my ($self, $n) = @_;
	$self->current_item($n, 'current_chain_operator', 'cop-select', \&reset_ecasound_selections_cache)
}
sub current_chain_operator_parameter {
	my ($self, $n) = @_;
	$self->current_item($n, 'current_chain_operator_parameter', 'copp-select', \&reset_current_controller);
}
sub current_controller {
	my ($self, $n) = @_;
	$self->current_item($n, 'current_controller', 'ctrl-select', \&reset_current_controller);
}
sub current_controller_parameter {
	my ($self, $n) = @_;
	$self->current_item($n, 'current_controller_parameter', 'ctrlp-select');
}
sub valid_setup ($self) {
	$self->ecasound_iam('cs-selected') and 
	$self->ecasound_iam('cs-is-valid');
}

### class methods

sub engines { values %by_name }

sub sync_action {
	my ($method, @args) = @_;
	my @engines = engines();
	# Start companion engines before the audio render blocks this call.
	@engines = sort {
		($a->name eq $::config->{ecasound_engine_name})
			<=> ($b->name eq $::config->{ecasound_engine_name})
	} @engines if $method eq 'start' and ::mixing_only();
	$_->$method(@args) for @engines;
}
}

{
package ::NetEngine;
our $VERSION = 1.0;
[% qx(cat ./perl_version) %]
use autodie qw(open opendir);
use ::Log qw(logit);
use ::Globals qw(%en $config);
use Carp qw(carp croak);
use Try::Tiny;
use Errno qw(EINTR);
use IO::Async::Stream;
use POSIX ();
use Role::Tiny::With;
with '::EcasoundRun';
with '::EcasoundCleanup';

our @ISA = '::Engine';

sub init_ecasound_socket ($self) {
	my $port = $self->port;
	::notify("Creating socket on port $port.");
	$self->{socket} = IO::Socket::INET->new (
		PeerAddr => 'localhost', 
		PeerPort => $port, 
		Proto => 'tcp', 
	); 
	die "Could not create socket: $!\n" unless $self->{socket}; 
}
sub launch_ecasound_server ($self) {
	my $port = $self->port;

	my $existing = grep {
		/\b ecasound \b/x
		and /--server(\s|$)/
		and /--server-tcp-port=$port(\s|$)/
	} split /\n/, qx(ps -eo args=);
	if ($existing) {
		::notify("Found existing Ecasound server on port $port");
	}
	else {
		::notify("Starting Ecasound server on port $port");
		pipe(my $stderr_reader, my $stderr_writer)
			or croak "Cannot create Ecasound stderr pipe: $!";
		my $pid = fork;
		croak "Cannot fork Ecasound: $!" unless defined $pid;
		if (not $pid) {
			try {
				close $stderr_reader;
				open STDERR, '>&', $stderr_writer;
				close $stderr_writer;
				POSIX::setsid() >= 0 or die "Cannot detach Ecasound: $!\n";
				open STDIN, '<', '/dev/null';
				open STDOUT, '>', '/dev/null';
				exec 'ecasound', '-K', '-C', '--server', "--server-tcp-port=$port"
					or die "Cannot execute Ecasound: $!\n";
			}
			catch {
				print STDERR $_;
			};
    	POSIX::_exit(127);
		}
		$self->{pids} = [$pid];
		close $stderr_writer;
		# Use Nama's output path for both the terminal and optional logging.
		$::text->{loop}->add(IO::Async::Stream->new(
			read_handle => $stderr_reader,
			on_read => sub ($stream, $buffer, $eof) {
				while ($$buffer =~ s/\A([^\n]*\n)//) {
					::terminal_warn($1);
				}
				::terminal_warn($$buffer) if $eof and length $$buffer;
				$$buffer = '' if $eof;
				return 0;
			},
		));
	}
	sleep 1;
	$self->init_ecasound_socket();
}
sub ecasound_iam ($self, $cmd) {
	my $category = 'ECI';
	logit($category, 'debug', "Net-ECI sent: $cmd");
	$cmd =~ s/\s*$//s;
	my $command = "$cmd\r\n";
	my $sent = 0;
	while ($sent < length $command) {
		my $count = syswrite($self->{socket}, $command,
			length($command) - $sent, $sent);
		next if not defined $count and $! == EINTR;
		croak "Cannot send Ecasound command: $!" unless defined $count;
		croak 'Ecasound connection closed while sending command' unless $count;
		$sent += $count;
	}

	while (1) {
		# Read only the header here, leaving its byte-counted payload intact.
		my $header = '';
		$header .= $self->_read_ecasound_bytes(1) until $header =~ /\r\n\z/;
		my ($level, $length, $type) =
			$header =~ /\A(\d+) (\d+)(?: (\S+))?\r\n\z/;
		croak "Invalid Ecasound reply header: $header" unless defined $length;
		my $reply = $self->_read_ecasound_bytes($length);
		croak 'Invalid Ecasound reply terminator'
			unless $self->_read_ecasound_bytes(4) eq "\r\n\r\n";
		if ($level != 256) {
			logit($category, 'debug', "Net-ECI message ($level): $reply");
			next;
		}
		$reply =~ s/\s+$//;
		if (defined $type and $type eq 'e') {
			logit($category, 'debug', "ECI error! Command: $cmd. Reply: $reply");
			::notify("Ecasound error ($cmd): $reply");
			return;
		}
		logit($category, 'debug', "Net-ECI  got: $reply");
		return $reply;
	}
}

# TCP reads may split a reply anywhere, including inside its header.
sub _read_ecasound_bytes ($self, $length) {
	my $buffer = '';
	while (length($buffer) < $length) {
		my $count = sysread($self->{socket}, $buffer,
			$length - length($buffer), length($buffer));
		next if not defined $count and $! == EINTR;
		croak "Cannot read Ecasound reply: $!" unless defined $count;
		croak 'Ecasound connection closed before reply was complete' unless $count;
	}
	return $buffer;
}
sub configure {
	package ::;
	my $self = shift;
	my $force = shift;

	# don't disturb recording/mixing
	
	return if ::ChainSetup::really_recording() and $this_engine->running();
	
	# store a lists of wav-recording tracks for the rerecord
	# function
	
	if( $setup->{changed} ){ 
		logpkg('debug',"reconfigure requested");
		$setup->{_old_snapshot} = status_snapshot_string();
} 
	else {
		my $old = $setup->{_old_snapshot};
		my $current = $setup->{_old_snapshot} = status_snapshot_string();	
		if ( $current eq $old){
				logpkg('debug',"no change in setup");
				return;
		}
		logpkg('debug',"detected configuration change");
		logpkg('debug', diff(\$old, \$current));
	}
	$setup->{changed} = 0 ; # reset for next time

	{ local $quiet = 1; stop_transport() } # display diagnostics later

	my $setup_succeeded = $self->setup();

	# setup() resolves effective rw even when it finds an empty graph and
	# returns false. Display that completed resolution rather than the report
	# left behind by the preceding setup.
	nama_cmd('show_tracks') if ::ChainSetup::prune_report();

	if ( $setup_succeeded ){
		# Graph pruning has now resolved candidate rw. Run hooks only for
		# transitions that participate in the completed setup.
		trigger_rec_cleanup_hooks();
		trigger_rec_setup_hooks();
		$setup->{_old_effective_rw} = {
			map { $_->name => $_->effective_rw } rec_hookable_tracks()
		};

		reset_latency_compensation() if $config->{opts}->{Q};
		
		logpkg('debug',"I generated a new setup");
		
		{ local $quiet = 1; return unless connect_transport() } # don't display stopped message during reconfigure
		propagate_latency() if $config->{opts}->{Q} and jackd_running();
		show_status();

		if ( ::ChainSetup::really_recording() )
		{
			$project->{playback_position} = 0
		}
		else 
		{ 
			if ($project->{playback_position}) {
				my $adjusted_position = adjusted_playback_position_from_timeline_position(
					$project->{playback_position}
				);
				set_position($adjusted_position);
			}
		}
		transport_status();
		$ui->flash_ready;
		1
	}
}
} # end package
{
package ::LibEngine;
our $VERSION = 1.0;
[% qx(cat ./perl_version) %]
use ::Log qw(logit);
our @ISA = '::Engine';
use Role::Tiny::With;
with '::EcasoundRun';

sub launch_ecasound_server ($self) {
	::notify("Using Ecasound via Audio::Ecasound (libecasoundc)");
	$self->{audio_ecasound} = Audio::Ecasound->new();
}
sub ecasound_iam{
	#logsub((caller(0))[3]);
	my $self = shift;
	my $cmd = shift;
	my $category = ::munge_category(shift());
	
	logit($category,'debug',"LibEcasound-ECI sent: $cmd");

	my (@result) = $self->{audio_ecasound}->eci($cmd);
	logit($category, 'debug',"LibEcasound-ECI  got: @result") 
		if $result[0] and not $cmd =~ /register/ and not $cmd =~ /int-cmd-list/; 
	my $errmsg = $self->{audio_ecasound}->errmsg();
	if( $errmsg ){
		::throw("Ecasound error: $errmsg") if $cmd eq 'run' or $errmsg =~ /in engine-status/;
		$self->{audio_ecasound}->errmsg(''); 
		return if $cmd eq 'run';
	}
	"@result";
}
sub configure { ::NetEngine::configure(@_) }
} # end package
{ 
package ::MidiEngine;
[% qx(cat ./perl_version) %]
use SUPER;
use ::Globals qw($config %tn);
our $VERSION = 1.0;
our @ISA = '::Engine';

sub new {
	my $self = super(); 
	$self->{pids} = [ ::start_midish_process() ];
	$self
}
sub configure { }
sub setup { ::reconfigure_midi() }
sub stop { ::stop_midi_transport() }
sub cleanup { ::midi_rec_cleanup() }
sub start { ::start_midi_transport() }
sub rec_tracks { grep {$_->rec} $_[0]->user_tracks }
sub system_tracks { $tn{$config->{midi_record_buffer}}}
sub user_tracks { grep { $_->name ne $config->{midi_record_buffer} } $_[0]->tracks }
sub play_tracks { grep {$_->play} $_[0]->user_tracks }
sub is_active { $_[0]->rec_tracks or $_[0]->play_tracks }

sub has_track {
	my ($self, $name) = @_;
	return unless defined $name and length $name;
	my $tlist = ::midish_cmd('print [tlist]') // '';
	$tlist =~ s/[}{]//g;
	scalar grep { $_ eq $name } split ' ', $tlist;
}
sub mute_track {
	my ($self, $name) = @_;
	return unless $self->has_track($name);
	::midish_cmd("mute $name");
}
sub unmute_track {
	my ($self, $name) = @_;
	return unless $self->has_track($name);
	::midish_cmd("unmute $name");
}
		
} # end package 
1

__END__
