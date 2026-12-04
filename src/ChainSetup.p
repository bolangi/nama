# ---------- ChainSetup-----------

package ::ChainSetup;
use ::Globals qw($file $config $jack $setup %tn $mode REC PLAY OFF);
use ::Log qw(logsub logpkg);
[% qx(cat ./perl_version) %]
our $VERSION = 1.0;
use Data::Dumper::Concise;
use Storable qw(dclone);
use ::Util qw(signal_format output_node);
use ::Assign qw(json_out);
no warnings 'uninitialized';

our (

	$g,  # routing graph object - 

		# based on project data 
		# the routing graph is generated,
		# then traversed over, and integrated
		# with track data to generate
		# ::IO objects. ::IO objects are iterated
		# over to generate 
		# the Ecasound chain setup text (c.f. chains command)

	@io, # IO objects corresponding to chain setup

	%is_ecasound_chain, # chains in final chain seutp

	# for sorting final result

	%inputs,
	%outputs,
	%post_input,
	%pre_output,

	# for final result
	
	@input_chains,	# list of input chain segments 
	@output_chains, # list of output chain segments
	@post_input,	# post-input chain operators
	@pre_output, 	# pre-output chain operators

	$chain_setup,	# final result as string
	$prune_report,	# tracks removed while resolving the routing graph
	);


sub remove_temporary_tracks {
	logsub((caller(0))[3]);
	map { logpkg('debug',"removing temporary track ",$_->group.'/'.$_->name); $_->remove  } 
		grep{ $_->group eq 'Temp' } ::audio_tracks();
}
sub initialize {

	remove_temporary_tracks(); # we will generate them again
	$setup->{audio_length} = 0;  
	@io = (); 			# IO object list
	::IO::initialize();
	$g = Graph->new(); 	
	%inputs = %outputs = %post_input = %pre_output = ();
	%is_ecasound_chain = ();
	@input_chains = @output_chains = @post_input = @pre_output = ();
	undef $chain_setup;
	clear_rw_status();
	::disable_length_timer();
	reset_aux_chain_counter();
	unlink $file->chain_setup;
	$g;
}
sub ecasound_chain_setup { $chain_setup } 
sub is_ecasound_chain { $is_ecasound_chain{$_[0]} }
sub prune_report { $prune_report }
sub clear_rw_status { undef $prune_report }
sub track_resolution {
	my $track = shift;
	return unless $prune_report;
	my $name = $track isa '::Track' ? $track->name : $track;
	my $resolution = $prune_report->{tracks}->{$name};
	$resolution ? dclone($resolution) : undef
}
sub effective_rw {
	my $track = shift;
	return unless $prune_report;
	my $name = $track isa '::Track' ? $track->name : $track;
	my $resolution = $prune_report->{tracks}->{$name};
	$resolution ? $resolution->{effective_rw} : OFF
}

sub candidate_factors {
	my $track = shift;
	my @factors;
	if ($track->source_type){
		my $source = $track->source_type;
		$source .= ' '.$track->source_id if defined $track->source_id;
		push @factors, "configured source: $source";
	}
	if ($track->play){
		my $version = $track->playback_version;
		push @factors, "playback version: $version";
		push @factors, $track->targets->{$version}
			? "playback file: ".$track->targets->{$version}
			: "playback file: unavailable";
		push @factors, "doodle mode suppresses playback" if $mode->doodle;
	}
	if ($track->source_type eq 'jack_client'){
		push @factors, $jack->{clients}->{$track->source_id}
			? "JACK source: available"
			: "JACK source: unavailable";
	}
	if ($track->can('target') and $track->target and $tn{$track->target}){
		push @factors, "status inherited from ".$track->target;
	}
	\@factors
}

sub candidate_off_reason {
	my $track = shift;
	return 'requested-off' if $track->off;
	if ($track->play){
		my $version = $track->playback_version;
		return 'no-playback-file' unless $track->targets->{$version};
		return 'doodle-mode' if $mode->doodle;
	}
	return 'missing-jack-client'
		if $track->source_type eq 'jack_client'
		and ! $jack->{clients}->{$track->source_id};
	return 'source-track-missing' if $track->missing_source_track;
	return 'source-track-off' if $track->disabled_source_track;
	return 'candidate-off'
}

sub explain_track_status {
	my $track = shift;
	return "No track is selected.\n" unless $track;
	my $resolution = $track->resolve_rw_status;
	my $class = ref $track;
	$class =~ s/^:://; 				# SKIP_PREPROC
	$class =~ s/^Audio::Nama:://; 	# SKIP_PREPROC
	my @lines = ("Track ".$track->n.": ".$track->name." ($class)");
	if (! $resolution){
		push @lines,
			"Error: no audio routing graph resolution is available",
			"Effective rw: unresolved";
		return join("\n", @lines)."\n"
	}
	my %reason = (
		'requested-off'       => 'the track was requested OFF',
		'no-playback-file'     => 'no WAV file was available to play',
		'doodle-mode'          => 'doodle mode suppressed playback',
		'missing-jack-client'  => 'the configured JACK source was unavailable',
		'candidate-off'        => 'track-class rules resolved the candidate rw to OFF',
		'not-connected'        => 'the candidate was not connected to the routing graph',
		'out-of-bounds'         => 'the track was outside the active edit range',
		'no-source'             => 'the graph branch had no viable source',
		'no-sink'               => 'the graph branch had no viable sink',
	);
	push @lines,
		"Error: ".($reason{$resolution->{reason}} // 'none'),
		"Requested rw: ".$resolution->{requested},
		"Candidate rw: ".$resolution->{candidate_rw},
		"Effective rw: ".$resolution->{effective_rw},
		"Candidate graph: ".($resolution->{in_candidate_graph} ? 'yes' : 'no'),
		"Final graph: ".($resolution->{in_final_graph} ? 'yes' : 'no');
	my %seen;
	push @lines, grep { ! $seen{$_}++ } ($resolution->{factors} // [])->@*;
	join("\n", @lines)."\n"
}

sub engine_tracks { ::audio_tracks() } 
sub engine_wav_out_tracks {
	grep { $_->candidate_rec } engine_tracks();
}
# return file output entries, including Mixdown 
sub really_recording { 
	my @files = map{ /-o:(.+?\.wav)$/} grep{ /-o:/ and /\.wav$/} split "\n", $chain_setup;
	wantarray() ? @files : scalar @files;
}
	
sub show_io {
	my $output = json_out( \%inputs ). json_out( \%outputs ); 
	::pager( $output );
}

sub warn_missing_jack_clients {
	for my $track (::audio_tracks()){
		$track->send_type =~ /jack_client/ and not $jack->{clients}->{$track->send_id}
		 	and ::throw("Track ".$track->name. qq(: JACK client ").$track->send_id.qq(" not found. Skipping aux send));
		$track->source_type eq 'jack_client' and not $jack->{clients}->{$track->source_id}
			and ::throw("Track ".$track->name. qq(: JACK client ").$track->source_id.qq(" not found. Skipping source connection));
	}
}

sub generate_setup_try {
	logsub((caller(0))[3]);

	my $extra_setup_code = shift;

	warn_missing_jack_clients();

	# start with bus routing
	
	map{ $_->apply($g) } ::Bus::all();

	logpkg('debug',"Graph after bus routing:\n$g");
	
	# now various manual routing

	add_paths_for_aux_sends();
	logpkg('debug',"Graph after aux sends:\n$g");

	add_paths_from_Main();
	logpkg('debug',"Graph with paths from Main:\n$g");

	add_paths_for_mixdown_handling();
	logpkg('debug',"Graph with mixdown mods:\n$g");
	
	$extra_setup_code->($g) if $extra_setup_code;

	prune_graph();
	logpkg('debug',"Graph after pruning unterminated branches:\n$g");

	::Graph::expand_graph($g); 

	logpkg('debug',"Graph after adding loop devices:\n$g");

	::Graph::add_inserts($g);

	logpkg('debug',"Graph with inserts:\n$g");

	# Mix tracks to mono if Main is mono
	# (instead of just throwing away right channel)

	if ($g->has_vertex('Main') and $tn{Main}->input_channels == 1)
	{
		$g->set_vertex_attribute('Main', 'ecs_extra' => '-chmix:1')
	}
	#logpkg('info',sub{"Graph object dump:\n",Dumper($g)});

	# create IO lists %inputs and %outputs

	if ( process_routing_graph() ){
		write_chains(); 
		1
	} else { 
		::throw("No active audio tracks, nothing to do"); 
		0
	}
}

sub add_paths_for_aux_sends { # not including Main

	# currently this routing is track-oriented 

	# we could add this to the ::Bus base class
	# then suppress it in Mixdown and Main groups

	logsub((caller(0))[3]);

	map {  ::Graph::add_path_for_aux_send($g, $_ ) } 
	grep {  $_->group !~ /Mixdown|Null/
			and $_->send_type 
			and ! $_->candidate_off } ::audio_tracks();
}


sub add_paths_from_Main {
	logsub((caller(0))[3]);

	if ($mode->mastering){
		$g->add_path(qw[Main Eq Low Boost]);
		$g->add_path(qw[Eq Mid Boost]);
		$g->add_path(qw[Eq High Boost]);
	}
	else { 
		$g->add_path('Main', output_node($tn{Main}->send_type)) if $tn{Main}->candidate_mon
			and ! $tn{Mixdown}->candidate_rec

		# tests require this, why not generated by
		# add_paths_for_aux_sends() ??
	}

}
sub add_paths_for_mixdown_handling {
	logsub((caller(0))[3]);
	my $final_leg_origin = $mode->mastering ? 'Boost' : 'Main';

	if ($tn{Mixdown}->rec ){
		# don't monitor via soundcard
		$g->delete_edge('Main','soundcard_out');
		$g->delete_edge('Boost','soundcard_out');
		my @p = ($final_leg_origin, ,'Mixdown', 'wav_out');
		$g->add_path(@p);
		$g->set_vertex_attributes('Mixdown', {
		  	format_template		=> $config->{mix_to_disk_format},
		  	chain_id	=> "Mixdown" },
		); 
		# no effects will be applied because effects are on chain 2
												 
	# Mixdown handling - playback
	
	} elsif ($tn{Mixdown}->play and $tn{Mixdown}->playback_version()){ 
			my @e = ('wav_in','Mixdown',output_node($tn{Main}->send_type));
			$g->add_path(@e);
			$g->set_vertex_attributes('Mixdown', {
				send_type	=> $tn{Main}->send_type,
				send_id		=> $tn{Main}->send_id,
				chain			=> "Mixdown" }); 
		# no effects will be applied because effects are on chain 2
	}
}
sub prune_graph {
	logsub((caller(0))[3]);
	my @candidate_tracks = grep { ::Graph::is_a_track($_) } $g->vertices;
	my %in_candidate_graph = map { $_ => 1 } @candidate_tracks;
	my %report_track = map { $_ => 1 } @candidate_tracks;
	$report_track{$_->name} = 1
		for grep { $_->group ne 'Temp' } ::audio_tracks();
	my @report_tracks = sort keys %report_track;
	$prune_report = {
		removed => [],
		tracks => {
			map {
				my $track = $tn{$_};
				my $candidate = $track->candidate_rw;
				$_ => {
					requested => $track->rw,
					candidate_rw => $candidate,
					in_candidate_graph => $in_candidate_graph{$_} ? 1 : 0,
					factors => candidate_factors($track),
				}
			} @report_tracks
		},
	};
	::Graph::simplify_send_routing($g);
	logpkg('debug',"Graph after simplify_send_routing:\n$g");
	my @removed = ::edit_mode()
		? ::Graph::remove_out_of_bounds_tracks($g)
		: ();
	push $prune_report->{removed}->@*,
		map { +{ track => $_, reason => 'out-of-bounds' } } @removed;
	logpkg('debug',"Graph after remove_out_of_bounds_tracks:\n$g");
	@removed = ::Graph::recursively_remove_inputless_tracks($g);
	push $prune_report->{removed}->@*,
		map { +{ track => $_, reason => 'no-source' } } @removed;
	logpkg('debug',"Graph after recursively_remove_inputless_tracks:\n$g");
	@removed = ::Graph::recursively_remove_outputless_tracks($g);
	push $prune_report->{removed}->@*,
		map { +{ track => $_, reason => 'no-sink' } } @removed;
	logpkg('debug',"Graph after recursively_remove_outputless_tracks:\n$g");
	# A regular recording track has a sibling temporary vertex for its
	# route to wav_out. Resolve each surviving helper back to the logical
	# track whose monitoring vertex may have been removed as outputless.
	my %recording_path = map {
		my $helper = $tn{$_};
		$helper->can('target') && $helper->target
			&& $g->has_edge($_, 'wav_out')
			? ($helper->target => 1) : ()
	} grep { $tn{$_} } $g->vertices;
	for my $name (@report_tracks){
		my $resolution = $prune_report->{tracks}->{$name};
		$resolution->{recording_path} =
			$resolution->{candidate_rw} eq REC
			&& $recording_path{$name} ? 1 : 0;
		my ($removed) = grep { $_->{track} eq $name }
			$prune_report->{removed}->@*;
		$resolution->{in_final_graph} =
			($g->has_vertex($name) || $resolution->{recording_path}) ? 1 : 0;
		$resolution->{effective_rw} = $resolution->{in_final_graph}
			? $resolution->{candidate_rw} : OFF;
		if ($resolution->{candidate_rw} eq OFF){
			$resolution->{reason} = candidate_off_reason($tn{$name});
		}
		elsif (! $resolution->{in_candidate_graph}){
			$resolution->{reason} = 'not-connected';
		}
		elsif ($removed and ! $resolution->{recording_path}){
			$resolution->{reason} = $removed->{reason};
		}
		elsif (! $resolution->{in_final_graph}){
			$resolution->{reason} = 'not-connected';
		}
	}
	$prune_report
}
# object based dispatch from routing graph
	
sub process_routing_graph {
	logsub((caller(0))[3]);

	# generate a set of IO objects from edges
	@io = map{ dispatch($_) } $g->edges;
	
	logpkg('debug', sub{ join "\n",map $_->dump, @io });

	# sort chain_ids by attached input object
	# one line will show all with that one input
	# -a:3,5,6 -i:foo
	
	map { 
		$inputs{$_->ecs_string} //= [];
		push $inputs{$_->ecs_string}->@*, $_->chain_id;
		$post_input{$_->chain_id} .= $_->ecs_extra if $_->ecs_extra;
		$post_input{$_->chain_id} .= join ' ', map{ $_->ecasound_format } $_->channel_ops if $_->channel_ops 
	} 
	grep { $_->direction eq 'input' } @io;

	map { 
		$outputs{$_->ecs_string} //= [];
		push $outputs{$_->ecs_string}->@*, $_->chain_id;
		$pre_output{$_->chain_id} = $_->ecs_extra if $_->ecs_extra;
	} 
	grep { $_->direction eq 'output' } @io;


	no warnings 'numeric';
	my @in_keys = values %inputs;
	my @out_keys = values %outputs;
	use warnings 'numeric';
	%is_ecasound_chain = map{ $_, 1} map{ @$_ } values %inputs;

	# sort entries into an aesthetic order

	my %rinputs = reverse %inputs;	
	my %routputs = reverse %outputs;	
	@input_chains = sort map {'-a:'.join(',',sort by_chain @$_)." $rinputs{$_}"} @in_keys;
	@output_chains = sort map {'-a:'.join(',',sort by_chain @$_)." $routputs{$_}"} @out_keys;
	@post_input = sort by_index map{ "-a:$_ $post_input{$_}"} keys %post_input;
	@pre_output = sort by_index map{ "-a:$_ $pre_output{$_}"} keys %pre_output;
	@input_chains + @output_chains # to sense empty chain setup
}
{ my ($m,$n,$o,$p,$q,$r);
sub by_chain {
	($m,$n,$o) = $a =~ /(\D*)(\d+)(\D*)/ ;
	($p,$q,$r) = $b =~ /(\D*)(\d+)(\D*)/ ;
	if ($n != $q){ $n <=> $q }
	elsif ( $m ne $p){ $m cmp $p }
	else { $o cmp $r }
}
}
sub by_index {
	my ($i) = $a =~ /(\d+)/;
	my ($j) = $b =~ /(\d+)/;
	$i <=> $j
}

sub non_track_dispatch {

	# loop -> loop
	#	
	# assign chain_id to edge based on chain_id of left-side loop's
	# corresponding track:
	#	
	# hihat_out -- J7a -> Main_in
	#
	# soundcard_in -> wav_out (rec_file)
	#
	# currently handled using an anonymous track
	#
	# we expect edge attributes 
	# to have been provided for handling this. 

	# loop -> soundcard_out
	#
	# track7-soundcard_out as aux_send will have chain id S7
	# that will be transferred by expand_graph() to 
	# the new edge, loop-soundcard-out

	# we will issue two IO objects, one for the chain input
	# fragment, one for the chain output
	
	
	my $edge = shift;
	logpkg('debug',"non-track IO dispatch:",join ' -> ',@$edge);
	my $eattr = $g->get_edge_attributes(@$edge) // {};
	logpkg('debug',"found edge attributes: ",json_out($eattr)) if $eattr;

	my $vattr = $g->get_vertex_attributes($edge->[0]) // {};
	logpkg('debug',"found vertex attributes: ",json_out($vattr)) if $vattr;

	if ( ! $eattr->{chain_id} and ! $vattr->{chain_id} ){
		my $n = $eattr->{n} || $vattr->{n};
		$eattr->{chain_id} = jumper_count($n);
	}
	my @direction = qw(input output);
	map{ 
		my $direction = shift @direction;
		my $class = ::IO::get_class($_, $direction);
		my $attrib = {%$vattr, %$eattr};
		$attrib->{endpoint} //= $_ if ::Graph::is_a_loop($_); 
		logpkg('debug',"non-track: $_, class: $class, chain_id: $attrib->{chain_id},","device_id: $attrib->{device_id}");
		my $io = $class->new($attrib ? %$attrib : () ) ;
		$g->set_edge_attribute(@$edge, $direction, $io);
		$io;
	} @$edge;
}

{ 
### counter for jumper chains
#
#   sequence: J1 J1a J1b J1c, J2, J3, J4, J4d, J4e

my %used;
my $counter;
my $prefix = 'J';
reset_aux_chain_counter();
  
sub reset_aux_chain_counter {
	%used = ();
	$counter = 'a';
}
sub jumper_count {
	my $track_index = shift;
	my $try1 = $prefix . $track_index;
	$used{$try1}++, return $try1 unless $used{$try1};
	$try1 . $counter++;
}
}
sub dispatch { # creates an IO object from a graph edge
	my $edge = shift;
	return non_track_dispatch($edge) if not grep{ $tn{$_} } @$edge ;
	logpkg('debug','dispatch: ',join ' -> ',  @$edge);
	my($name, $endpoint, $direction) = decode_edge($edge);
	logpkg('debug',"name: $name, endpoint: $endpoint, direction: $direction");
	my $track = $tn{$name};
	my $class = ::IO::get_class( $endpoint, $direction );
		# we need the $direction because there can be 
		# edges to and from loop,Main_in
		
	my @args = (track => $name,
				endpoint => massaged_endpoint($track, $endpoint, $direction),
				chain_id => $tn{$name}->n, # default
				override($name, $edge));   # priority: edge > node
	#say "dispatch class: $class";
	my $io = $class->new(@args);

	$g->set_edge_attribute(@$edge, $direction => $io );
	$io
}
sub massaged_endpoint {
	my ($track, $endpoint, $direction) = @_;
	if ( $endpoint =~ /^(loop_in|loop_out)$/ ){
		my $final = ($direction eq 'input' ?  $track->source_id : $track->send_id );
		$final =~ s/^loop,//;
		$final		
	} else { $endpoint }
}
sub decode_edge {
	# assume track-endpoint or endpoint-track
	# return track, endpoint
	my ($a, $b) = $_[0]->@*;
	#say "a: $a, b: $b";
	my ($name, $endpoint) = $tn{$a} ? $_[0]->@* : reverse $_[0]->@* ;
	my $direction = $tn{$a} ? 'output' : 'input';
	($name, $endpoint, $direction)
}
sub override {
	# data from edges has priority over data from vertexes
	# we specify $name, because it could be left or right 
	# vertex
	logsub((caller(0))[3]);
	my ($name, $edge) = @_;
	(override_from_vertex($name), override_from_edge($edge))
}
	
sub override_from_vertex {
	my $name = shift;
		warn("undefined graph\n"), return () unless $g isa 'Graph';
		my $attr = $g->get_vertex_attributes($name);
		$attr ? %$attr : ();
}
sub override_from_edge {
	my $edge = shift;
		warn("undefined graph\n"), return () unless $g isa 'Graph';
		my $attr = $g->get_edge_attributes(@$edge);
		$attr ? %$attr : ();
}
	 						
sub has_jack_io {

	# Exposed ports only, not necessarily connections.
	# This is sufficient for ecasound to receive JACK
	# buffer settings. 

    return 0 unless $g and $jack->{jackd_running};

    my @types = qw(jack_client jack_manual jack_ports_list jack_multi soundcard);

    (grep { $g->has_vertex("${_}_in") or $g->has_vertex("${_}_out") } @types) ? 1 : 0;
}
sub require_realtime_edit { $config->{edit_realtime} and ::edit_mode() }

sub buffer_settings {

    # With JACK I/O and jackd running, enable disk double buffering
    # (-z:db). JACK determines the processing block size.
	# No other setting has effect.
     
	# Otherwise, namarc settings combined with other setup
	# attributes determine values for ecasound's three buffering
	# control options:
	#	
	# -b processing block size
	# -z:db double buffered disk I/O
	# -z:intbuf extra buffer for ALSA I/O.
    #
    # realtime_profile: auto
    #
    # Leave buffering decisions to Ecasound, unless the edit
    # override below applies.
    #
    # realtime_profile: realtime
    #
    # With soundcard I/O, use the realtime profile: a small
    # processing block size (-b), disk double buffering (-z:db),
    # and reduced ALSA device buffering (-z:nointbuf).
    #
	# However there is an exception for file-only rendering. 
	# In that case use the nonrealtime profile.
    #
    # realtime_profile: nonrealtime (default)
    #
    # Use a larger processing block (-b), disable disk double
    # buffering (-z:nodb), and enable ALSA device buffering
    # (-z:intbuf). 
    #
    # edit_realtime: 1, with edit mode active
	#	    
	# Force realtime profile. The small processing block size
	# (-b) improves fade alignment.  This profile applies to
	# file-only rendering as well.
	
    my $profile = $config->{realtime_profile} // 'nonrealtime';

	if (has_jack_io()) {
		return '-z:db,100000';
	}
	elsif (require_realtime_edit()) {
        $profile = 'realtime';
    }
    elsif ($profile eq 'realtime') {
        $profile = ($g->has_vertex('soundcard_in') or $g->has_vertex('soundcard_out'))
			? 'realtime' 
			: 'nonrealtime';
    }
    return () if $profile eq 'auto';

    my $buf = $config->{engine_buffersize}{$profile};
    my $glo = $config->{ecasound_globals}{$profile};

    # Backward compatibility for the old default key.
    my $buffersize = ref $buf ? $buf->{default} : $buf;
    my $globals    = ref $glo ? $glo->{default} : $glo;

    return "-b:$buffersize $globals";
}

sub write_chains {

	logsub((caller(0))[3]);

	## write general options
	
	my @globals;
	my $format = signal_format($config->{devices}->{jack}->{signal_format},2); # HARDCODED XXX
	push @globals, $config->{ecasound_globals}->{common};
	push @globals, "-f:$format", join(',', 	'-G:jack',
										$config->{ecasound_jack_client_name},
										$config->{jack_transport_mode}
							) if $jack->{jackd_running};

	push @globals, buffer_settings();
	my $globals = join " ", @globals;
	
	my $ecs_file = join "\n\n", 
					"# ecasound chainsetup file",
					"# general",
					$globals, 
					"# audio inputs",
					join("\n", @input_chains), "";
	$ecs_file .= join "\n\n", 
					"# post-input processing",
					join("\n", @post_input), "" if @post_input;				
	$ecs_file .= join "\n\n", 
					"# pre-output processing",
					join("\n", @pre_output), "" if @pre_output;
	$ecs_file .= join "\n\n", 
					"# audio outputs",
					join("\n", @output_chains), "";
	logpkg('debug',"Chain setup:\n",$ecs_file);
	open(my $fh, ">", $file->chain_setup) 
		or die("can't open chain setup file ".$file->chain_setup.": $!");
	print $fh $ecs_file;
	close $fh;
	$chain_setup = $ecs_file;

}
sub setup_requires_realtime {
	return 1 if $config->{edit_realtime} and ::edit_mode();

	my $prof = $config->{realtime_profile};
	if( $prof eq 'auto'){
		grep{ ! $_->is_mixer
				  and $_->is_user_track 
				  and ($_->candidate_rec or $_->candidate_mon)
			} ::audio_tracks() 
	} elsif ( $prof eq 'realtime') {
		my @fields = qw(soundcard jack_client jack_manual jack_ports_list);
		grep { has_vertex("$_\_in") } @fields 
			or grep { has_vertex("$_\_out") } @fields
	}
	elsif ( $prof eq 'nonrealtime' or !$prof){}
}

sub has_vertex { $g->has_vertex($_[0]) }

1;
__END__

=head1 NAME

=encoding UTF-8

::ChainSetup - routines for generating Ecasound chain setup

=head2 Overview

For the Ecasound engine to run, it must be configured into a
signal processing network. This configuration is called a
"chain setup".  It is a graph comprised of multiple signal
processing chains, each of which consists of exactly one
input and one output.

When user input requires a change of configuration, Nama
generates an new chain setup file. These files are
guaranteed to be consistent with the rules of Ecasound's
routing language. 

After initializing the data structures, Nama iterates over
project tracks and buses to create a first-stage graph,
including tracks based on their REC/MON/PLAY/OFF settings.

This graph is successively transformed as more routing
details are added, the graphic is simplified and
disqualified segments removed.

Finally each edge of the graph is processed
into a pair of IO objects--one for input and one for
output--that together constitute an Ecasound chain. With a
bit more processing, the configuration is written out 
as text in the chain setup file.


=head2 From track rw setting to effective status

The determination of whether a tracks is included in the
graph or not takes place in stages. The first stage is the
track's own rw setting, the requested status. The next step
is candidate status, candidate_rw, based on checks that can
be made before constructing the graph. Finally, as a result
of simplifying and pruning the graph, each track gets its
final status, effective_rw.  When 'REC but OFF' appears in
the show-tracks display, running the 'why' command on the
track will report the reason a track was removed from the
graph.

=head2 The Graph and its Transformations

Generating a chain setup starts with each bus iterating over
its member tracks, and connecting them to its mix track.
(See man ::Bus.)

For a single track belonging to Main (the default bus)
bus, the initial graph would be:

	soundcard_in -> sax -> Main -> soundcard_out

"soundcard_in" and "soundcard_out" will eventually be mapped
to the appropriate JACK or ALSA source, depending on whether
the JACK server is running. 

The Main track hosts the master fader, It serves to mix the
outputs of all tracks that are members of the Main bus, and
connect the output to a sound card or other destination.

If we've asked to record the input, we automatically get
this route:

	soundcard_in -> sax-rec-file -> wav_out

The track 'sax-rec-file' is a temporary clone of track 'sax'
and connects to all the same inputs.

A send to a soundcard channel (eg. `send 3`) perhaps for an
-in-ear monitor generates this additional route
that doesn't go through Main:

	sax -> soundcard_out

To complete the graph we insert a loop device (which adds
one buffer latency) where signals fan out or fan in.

	soundcard_in -> sax -> sax_out -> Main -> soundcard_out
                                  \ 
	                               -> soundcard_out

'sax_out' is a loop device downstream of the trax 'sax'.
'sax_in' is the corresponding upstream loop device.  (You
cannot use track names matching *_out or *_in.)

Inserts are created by replacing an edge either before
or after a track vertex with a network of auxiliary tracks and 
loop devices.  (See man ::Insert.)

Unterminated parts of the network are discarded. Then
redundant loop devices are removed from the graph to
minimize latency.

=head2 Dispatch

After routing is complete, Nama iterates over the graph's
edges, transforming them into pairs of IO objects that
become the inputs and outputs of Ecasound chains.

To create an Ecasound chain from 

	Main -> soundcard_out 

Nama uses attributes from the 'Main' track.
The track number serves as the chain_id,
and the track send settings determine the soundcard
channel or other destination. 

Some edges are without a track at either terminal. For
example this auxiliary send:

	sax_out -> soundcard_out

To enable dispatch, the associated track name, chain_id and
other data are noted as attributes on the graph vertices
which represent tracks, and graph edges, which represent
connections.  

Edge attributes override vertex attributes, which override
track attributes. This allows routing to be edited and
annotated to behaviors different from what the track wants.
When a temporary track is used for recording, for example

    sax-rec-file  -> wav_out

Here the 'sax-rec-file' vertex is assigned the 'chain_id'
attribute 'R3' overriding the default, which would be the
track index associated with auxiliary track 'sax-rec-file'. 
'R' signifies the chain is for recording, and '3' is the
index of the 'sax' track. Jumper tracks needed to
complete the graph get chain_id starting with 'J'. 
