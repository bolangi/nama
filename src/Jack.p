# ------- Jack port connect routines -------
package ::;
[% qx(cat ./perl_version) %]
use Path::Tiny qw(path);
no warnings 'uninitialized';

# general functions

my ($jack_monitor_timer, $monitor_buffer_size, $monitor_sample_rate);

sub start_jack_monitor {
	return if $jack_monitor_timer;
	return if $config->{opts}->{A} or $config->{opts}->{J};
	my $started = eval {
		require ::JackNative;
		::JackNative::start_monitor();
	};
	if ($@) {
		::notify("JACK monitoring unavailable: $@");
		return;
	}
	return unless $started; # JACK is not running; never start it automatically.
	$monitor_buffer_size = $monitor_sample_rate = undef;
	$jack_monitor_timer = ::Util::timer(0, 1, \&poll_jack_monitor);
	# Establish the initial settings without reporting them as changes.
	poll_jack_monitor();
}

sub poll_jack_monitor {
	my ($xruns, $size, $rate, $shutdown) = ::JackNative::take_events();
	::notify("JACK: xruns detected (approximately $xruns since the previous check).") if $xruns;
	if ($size) {
		::notify("JACK buffer size changed to $size frames.")
			if defined $monitor_buffer_size and $size != $monitor_buffer_size;
		$monitor_buffer_size = $size;
		$jack->{periodsize} = $size;
	}
	if ($rate) {
		::notify("JACK sample rate changed to $rate Hz.")
			if defined $monitor_sample_rate and $rate != $monitor_sample_rate;
		$monitor_sample_rate = $rate;
	}
	if ($shutdown) {
		::notify('JACK monitoring client shut down (server stopped or client disconnected).');
		stop_jack_monitor();
	}
}

sub stop_jack_monitor {
	if ($jack_monitor_timer) {
		$jack_monitor_timer->stop;
		$text->{loop}->remove($jack_monitor_timer);
		undef $jack_monitor_timer;
	}
	::JackNative::close_client() if defined &::JackNative::close_client;
	$monitor_buffer_size = $monitor_sample_rate = undef;
}

sub jack_running {
	return $jack->{jackd_running} // 0 if $config->{opts}->{J};
	return 0 if $config->{opts}->{A};
	require ::JackNative;
	::JackNative::is_running();
}

sub jack_port_names {
	return grep { /:/ } keys $jack->{clients}->%* if $config->{opts}->{J};
	require ::JackNative;
	map { $_->{name} } ::JackNative::ports()->@*;
}

sub store_native_jack_ports {
	my ($ports, $directions) = @_;
	for my $port (@$ports) {
		next if $port->{type} eq '8 bit raw midi';
		for my $name ($port->{name}, $port->{aliases}->@*) {
			my ($client, $short_name) = client_port($name);
			next unless defined $client;
			if ($directions and length $port->{direction}) {
				push $jack->{clients}->{$name}->{$port->{direction}}->@*, $name;
				push $jack->{clients}->{$client}->{$port->{direction}}->@*, $name;
			}
			$jack->{clients}->{$client}->{$short_name}->{latency} = $port->{latency};
		}
	}
}

sub update_jack_client_list {
	state $warn_count;
	return if $config->{opts}->{J} or $config->{opts}->{A};
	#logsub((caller(0))[3]);
	# cache current JACK status
	
	# skip if Ecasound is busy
	return if $this_engine->started();

	if( $jack->{jackd_running} = jack_running() ){
		start_jack_monitor();
		# reset our clients data 
		$jack->{clients} = {};

		parse_ports_list();

		my ($bufsize, $sample_rate) = ::JackNative::settings();
		$jack->{periodsize} = $bufsize;
		$project->{name} 
			and $sample_rate != $project->{sample_rate} 
			and ($warn_count == 1 or $warn_count % 8 == 0) # warn less often
		    and ::throw(qq(
JACK audio daemon sample rate is $sample_rate but sample rate for project "$project->{name}" is $project->{sample_rate}.
Please fix this problem before continuing (maybe restart jackd with --rate $project->{sample_rate}?))),
			::terminal_print(prompt());
		$warn_count++;
	} else {  }
}

sub client_port {
	my $name = shift;
$name =~ /(.+?):([^:]+)$/;
=begin comment

	$name =~ /
				(?<client>.+?)	# anything, non-greedy 
	:							# a colon
				(?<port>[^:]+$) # non-colon stuff to end
	/x;

	@+{qw(client port)}

=end comment

=cut
$1, $2
}

sub jack_client_array {

	# returns array of ports if client and direction exist
	
	my ($name, $direction)  = @_;
	$jack->{clients}->{$name}{$direction} // []
}

# Compatibility entry point: latency queries no longer need the jacks binding.
sub jacks_get_port_latency { parse_port_latency() }

sub parse_port_connections {
	unless (@_) {
		$jack->{connections} = {};
		return if $config->{opts}->{J};
		require ::JackNative;
		$jack->{connections} = {
			map { $_->{name} => $_->{connections} } ::JackNative::ports()->@*
		};
		return;
	}
	my $j = shift;
	return unless $j;

	# initialize
	$jack->{connections} = {}; 
	
	# convert to single lines
	$j =~ s/\n\s+/ /sg;

	my @lines = split "\n",$j;
	#say for @ports;

	for (@lines){
	
		my ($port, @connections) = split " ", $_;
		#say "$port @connections";
		$jack->{connections}->{$port} = \@connections;
		
	}
}
sub jack_port_to_nama {
	my $jack_port = shift;
	grep{ /$config->{ecasound_jack_client_name}/ and $jack->{is_own_port}->{$_} } $jack->{connections}->{$jack_port}->@*;
}
	
sub parse_port_latency {
	
	# Explicit text is retained for fixtures; live queries use libjack.
	unless (@_) {
		return if $config->{opts}->{J};
		require ::JackNative;
		store_native_jack_ports(::JackNative::ports(), 0);
		return;
	}
	my $j = shift;
	logpkg('debug', "latency input $j");
	
	state $port_latency_re = qr(


							# ecasound:in_1
							
							(?<client>[^:]+)  # non-colon
							:                 # colon
							(?<port>\S+?)     # non-space
							\s+

							# port latency = 2048 frames #  DEPRECATED

							\Qport latency = \E    
							\d+ # don't capture
							\Q frames\E
							\s+

							# port playback latency = [ 0 2048 ] frames

							\Qport playback latency = [ \E
							(?<playback_min>\d+)
							\s+
							(?<playback_max>\d+)
							\Q ] frames\E
							\s+

							# port capture latency = [ 0 2048 ] frames

							\Qport capture latency = [ \E
							(?<capture_min>\d+)
							\s+
							(?<capture_max>\d+)
							\Q ] frames\E

						)x;

	# convert to single lines

	$j =~ s/\n\s+/ /sg;
	
	my @ports = split "\n",$j;
	map
	{

		/$port_latency_re/;

		#logpkg('debug', Dumper %+);
		logpkg('debug', "client: ",$+{client});
		logpkg('debug', "port: ",$+{port});
		logpkg('debug', "capture min: ", $+{capture_min});
		logpkg('debug', "capture max: ",$+{capture_max});
		logpkg('debug', "playback min: ",$+{playback_min});
		logpkg('debug', "playback max: ",$+{playback_max});
		
		$jack->{clients}->{$+{client}}->{$+{port}}->{latency}->{capture}->{min}
			= $+{capture_min};
		$jack->{clients}->{$+{client}}->{$+{port}}->{latency}->{capture}->{max}
			= $+{capture_max};
		$jack->{clients}->{$+{client}}->{$+{port}}->{latency}->{playback}->{min}
			= $+{playback_min};
		$jack->{clients}->{$+{client}}->{$+{port}}->{latency}->{playback}->{max}
			= $+{playback_max};
		
	} @ports;
	
}


sub parse_ports_list {

	# Explicit text is retained for fixtures; live queries use libjack.
	logsub((caller(0))[3]);
	unless (@_) {
		return if $config->{opts}->{J};
		require ::JackNative;
		$jack->{clients} = {};
		store_native_jack_ports(::JackNative::ports(), 1);
		return;
	}
	my $j = shift;
	logpkg('debug', "input: $j");

	# convert to single lines

	$j =~ s/\n\s+/ /sg;

	# system:capture_1 alsa_pcm:capture_1 properties: output,physical,terminal,
	#fluidsynth:left properties: output,
	#fluidsynth:right properties: output,

	map{ 
		my ($direction) = /properties: (input|output)/;
		s/properties:.+//;
		my @port_aliases = /
			\s* 			# zero or more spaces
			([^:]+:[^:]+?) # non-colon string, colon, non-greedy non-colon string
			(?=[-+.\w]+:|\s+$) # zero-width port name or spaces to end-of-string
		/gx; 
		map { 
				s/ $//; # remove trailing space

				# make entries for 'system' and 'system:capture_1'
				push $jack->{clients}->{$_}->{$direction}->@*, $_;
				my ($client, $port) = /(.+?):(.+)/;
				push $jack->{clients}->{$client}->{$direction}->@*, $_; 

		 } @port_aliases;

	} 
	grep{ ! /^jack:/i } # skip spurious jackd diagnostic messages
	grep{ ! /8 bit raw midi/ }
	split "\n",$j;
}

# connect jack ports via jack-plumbing or jack_connect

sub jack_plumbing_conf {
	join_path( $ENV{HOME} , '.jack-plumbing' )
}

sub initialize_jack_plumbing_conf {  }

{ my $fh;

my $jack_plumbing_code = sub 
	{
		my ($port1, $port2) = @_;
		my $debug++;
		my $config_line = '(connect ' . join(' ', map{ quote($_) } $port1, $port2) . ')';
		say $fh $config_line; # $fh in lexical scope
		logpkg('debug', $config_line);
	};
my $jack_connect_code = sub
	{
		my ($port1, $port2) = @_;
		require ::JackNative;
		logpkg('debug', "jack_connect $port1 $port2");
		my $result = ::JackNative::connect_ports($port1, $port2);
		$result == 0
		   or die "JACK connection $port1 -> $port2 failed (error $result)\n";

	};
sub connect_jack_ports_list {

	my @source_tracks = 
		grep{ $_->source_type eq 'jack_ports_list' and
				$_->effective_rec
			} ::ChainSetup::engine_tracks();

	my @send_tracks = 
		grep{ $_->send_type eq 'jack_ports_list' and ! $_->effective_off }
			::ChainSetup::engine_tracks();

	# we need JACK
	return if ! $jack->{jackd_running};

	# We need tracks to configure
	return if ! @source_tracks and ! @send_tracks;

	sleeper(0.3); # extra time for ecasound engine to register JACK ports

	if( $config->{use_jack_plumbing} )
	{

		open($fh, ">", jack_plumbing_conf())
			or die("can't open ".jack_plumbing_conf()." for write: $!");
		make_connections($jack_plumbing_code, \@source_tracks, 'in' );
		make_connections($jack_plumbing_code, \@send_tracks,   'out');
		close $fh; 

		# run jack-plumbing
		start_jack_plumbing();
		sleeper(3); # time for jack-plumbing to launch and poll
		kill_jack_plumbing();
	}
	else 
	{
		make_connections($jack_connect_code, \@source_tracks, 'in' );
		make_connections($jack_connect_code, \@send_tracks,   'out');
	}
}
}
sub quote { $_[0] =~ /^"/ ? $_[0] : qq("$_[0]")}

sub make_connections {
	my ($code, $tracks, $direction) = @_;
	my $ports_list = $direction eq 'in' ? 'source_id' : 'send_id';
	map{  
		my $track = $_; 
 		my $name = $track->name;
 		my $ecasound_port = $config->{ecasound_jack_client_name}.":$name\_$direction\_";
		my $file = join_path(project_root(), $track->$ports_list);
		throw($track->name, 
			": JACK ports file $file not found. No sources connected."), 
			return if ! -e -r $file;
		my $line_number = 0;
		my @lines = path($file)->lines_utf8;
		for my $external_port (@lines){   
			# $external_port is the source port name
			chomp $external_port;
			logpkg('debug', "port file $file, line $line_number, port $external_port");
			# setup shell command
			
			if(! $jack->{clients}->{$external_port}){
				throw($track->name, 
					qq(: port "$external_port" not found. Skipping.));
				next
			}
		
			# ecasound port index
			
			my $channels = $direction eq 'in'
                ? $track->source_channels : $track->output_channels;
            my $index = $channels == 1
				?  1 
				: $line_number % $channels + 1;

		# Native calls receive literal names, including any embedded spaces.
		# The jack-plumbing writer adds its own quotes.
		my @ports = ($external_port, $ecasound_port.$index);

			  $code->(
						$direction eq 'in'
							? @ports
							: reverse @ports
					);
			$line_number++;
		};
 	 } @$tracks
}
sub kill_jack_plumbing {
	qx(killall jack-plumbing >/dev/null 2>&1)
	unless $config->{opts}->{A} or $config->{opts}->{J};
}
sub start_jack_plumbing {
	
	if ( 	$config->{use_jack_plumbing}				# not disabled in namarc
			and ! ($config->{opts}->{J} or $config->{opts}->{A})	# we are not testing   

	){ system('jack-plumbing >/dev/null 2>&1 &') == 0 
			or die "can't run jack-plumbing: $?"
	}
}
sub port_mapping {
	my $jack_port = shift;
	my $own_port;
	#.....
	$own_port
}

sub register_other_ports { 
	return unless $jack->{jackd_running};
	$jack->{is_other_port} = { map { $_ => 1 } jack_port_names() };
}

sub register_own_ports { # distinct from other Nama instances 
	return unless $jack->{jackd_running};
	$jack->{is_own_port} = 
	{ 
		map { $_ => 1 }
		grep{ ! $jack->{is_other_port}->{$_} }
		grep { index($_, $config->{ecasound_jack_client_name}) == 0 }
		jack_port_names()
	} 
}


1;
__END__
	
