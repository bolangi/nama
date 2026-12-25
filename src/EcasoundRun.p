package ::EcasoundRun;
use Role::Tiny;
[% qx(cat ./perl_version) %]
our $VERSION = 1.0;
sub start { 
	package ::;
	my $self = shift; 

	$self->valid_setup
		or throw("Audio engine is not configured. Cannot start."),return;

	return if $self->running();
	cancel_previous_start($self);
	if (mixing_only()) {
		my $length = ($setup->{runtime_limit} // $setup->{audio_length})
			+ ($setup->{extra_run_time} // 0);
		my $rendered = render_audio($length);
		disable_length_timer();
		stop_transport();
		rec_cleanup() if $rendered;
		set_position(0);
		return $rendered;
	}
	::notify("Starting at ". current_position()) unless $quiet;
	schedule_wraparound();
	my $was_muted = defined $tn{Main}->old_vol_level;
	mute();
	$self->{output_is_muted} = $tn{Main}
		if !$was_muted and defined $tn{Main}->old_vol_level;
	$self->start_command;
	$self->{started}++;
	$ui->setup_playback_indicator();
	bring_up_volume($self);
	start_event(display_engine_status => timer(0.05, 0, sub {
		my $status = $self->ecasound_iam('engine-status');
		if ($status eq 'running') {
			::notify(engine_status()) unless $quiet;
			start_heartbeat();
		} elsif ($status =~ /finished|error/) {
			heartbeat(); # also handles runs shorter than the status delay
		} else {
			::notify(engine_status()) unless $quiet;
			stop_heartbeat();
		}
	}));

	# limit engine run time in edit mode,
	# or if requested by user, set timer to specified time
	# defaulting to the result of cs-get-length
	limit_processing_time( ($setup->{runtime_limit} || $setup->{audio_length}) + $setup->{extra_run_time}) 
		if edit_mode()
		or defined $setup->{runtime_limit};
		# TODO and live processing
	$ui->set_engine_mode_color_display();
}
sub stop {
	package ::;
	my $self = shift;
	cancel_previous_start($self);
	if ($self->running())
	{
	# Since the playback position advances slightly during
	# the fade, we restore the position to exactly where the
	# stop command was issued.
	
	my $pos;
	$pos = $self->ecasound_iam('getpos') if ! ::ChainSetup::really_recording();
	my $was_muted = defined $tn{Main}->old_vol_level;
	mute();
	$self->stop_command;
	disable_length_timer();
	if ( ! $quiet ){
		sleeper(0.5);
		::notify(engine_status(current_position()));
	}
	unmute() unless $was_muted;
	stop_heartbeat();
	$ui->project_label_configure(-background => $gui->{_old_bg});

	# restore exact position transport stop command was issued
	
	set_position($pos) if $pos
	}
}
sub stop_command { $_[0]->ecasound_iam('stop-sync') }
sub start_command { $_[0]->ecasound_iam('start') }
### routines defined in the root namespace

package ::;
[% qx(cat ./perl_version) %]
use Carp;
no warnings 'uninitialized';
use ::Util qw(process_is_running);

sub mixing_only {
	my $i;
	my $am_mixing;
	for (::ChainSetup::really_recording()){
		$i++;
		$am_mixing++ if /Mixdown/;
	}
	$i == 1 and $am_mixing
}

# Ecasound's run command waits for completion. Disconnect before inspecting
# or encoding the WAV so its header and buffered audio have been flushed.
sub render_audio ($length) {
	ecasound_iam("cs-set-length $length");
	my $result = ecasound_iam('run');
	my $status = ecasound_iam('engine-status') // 'unknown';
	ecasound_iam('cs-disconnect');
	throw("Audio rendering did not finish (engine status: $status)."), return
		unless defined $result and $result eq ''
			and $status =~ /finished|not ready/;
	return 1;
}

sub sync_transport_position { }

sub midish_running { $setup->{midish_running} }
	
sub toggle_transport { $this_engine->running() ?  stop_transport() : start_transport() }

sub disconnect_transport {
	return if $this_engine->running;
	teardown_engine();
}
sub engine_status {
	my $pos = shift;
	"Engine is ". $this_engine->ecasound_iam("engine-status"). ( $pos ? " at $pos" : "" )
}
sub current_timeline_position {
	my $adjusted_time = $this_engine->ecasound_iam("getpos") // 0;
	timeline_position_from_adjusted_time($adjusted_time)
}
sub current_position {
	colonize(int(current_timeline_position()))
}
# Only undo a mute introduced by this transport start.
sub complete_unmute {
	my $engine = shift;
	stop_event('bring_up_volume');
	my $track = delete $engine->{output_is_muted};
	$track->unmute(1) if $track;
}
sub cancel_previous_start {
	my $engine = shift;
	stop_event('display_engine_status');
	complete_unmute($engine);
}
sub bring_up_volume {
	my $engine = shift;
	my $track = $engine->{output_is_muted} or return;
	my $volume = $track->volume_effect;
	my $to = $track->old_vol_level;
	my $seconds = $config->{engine_fade_length_on_start_stop};
	my $steps = $config->{hires_timer} ? ::Effect::fade_step_count($seconds) : 0;
	if (!$steps) {
		start_event(bring_up_volume => timer(0.06, 0, sub {
			complete_unmute($engine);
		}));
		return;
	}
	my $from = $volume->fade_out_level;
	my $step = 0;
	start_event(bring_up_volume => timer(0.06, $seconds / $steps, sub {
		# Step zero begins the fade at 0.06s; the final step is one fade later.
		$volume->_modify_effect(1, ::Effect::fade_level($from, $to, $step, $steps));
		complete_unmute($engine) if $step++ >= $steps;
	}));
}

sub start_heartbeat {
 	start_event(poll_engine => timer(0, 1, \&::heartbeat));
	start_status_bar_clock();
}
sub stop_heartbeat {
	stop_status_bar_clock();
	refresh_status_bar();
	cancel_previous_start($this_engine);
	# Normal stop/completion needs cleanup even before heartbeat begins.
	stop_event('update_cursor');
	stop_event('poll_engine');
	delete $project->{events}->{poll_engine};
	$ui->reset_engine_mode_color_display();
	rec_cleanup() 
}
sub heartbeat {

	#	print "heartbeat fired\n";

	my $here   = $this_engine->ecasound_iam("getpos");
	my $status = $this_engine->ecasound_iam('engine-status');
	if( $status =~ /finished|error/ ){
		::notify(engine_status(current_position()));
		stop_heartbeat(); 
		sleeper(0.2);
		delete $this_engine->{started};
		set_position(0);
	}
	#print join " ", $status, colonize($here), $/;
	my ($start, $end);
	$start  = ::Mark::adjusted_loop_start();
	$end    = ::Mark::adjusted_loop_end();
	schedule_wraparound() 
		if $mode->{loop_enable} 
		and defined $start 
		and defined $end 
		and ! ::ChainSetup::really_recording();

	update_clock_display();

}

sub update_clock_display { 
	$ui->clock_config(-text => current_position());
	refresh_status_bar();
}
sub schedule_wraparound {

	return unless $mode->{loop_enable};
	my $here   = $this_engine->ecasound_iam("getpos");
	my $start  = ::Mark::adjusted_loop_start();
	my $end    = ::Mark::adjusted_loop_end();
	return unless defined $start and defined $end;
	my $diff = $end - $here;
	logpkg('debug', "here: $here, start: $start, end: $end, diff: $diff");
	if ( $diff < 0 ){ # go at once
		set_position($start);
		cancel_wraparound();
	} elsif ( $diff < 3 ) { #schedule the move
		wraparound($diff, $start);
	}
}
sub cancel_wraparound {
	stop_event('wraparound');
}
sub limit_processing_time {
	my $length = shift;
	start_event(processing_time => timer($length, 0, sub { ::stop_transport(); ::terminal_print(prompt()) }));
}
sub disable_length_timer {
	stop_event('processing_time');
	undef $setup->{runtime_limit};
}
sub wraparound {
	my ($diff, $start) = @_;
	#print "diff: $diff, start: $start\n";
	stop_event('wraparound');
	start_event(wraparound => timer($diff,0, sub{set_position($start)}));
}
sub stop_do_start {
	my ($coderef, $delay) = @_;
	$this_engine->started() ?  _stop_do_start( $coderef, $delay)
					 : $coderef->()

}
sub _stop_do_start {
	my ($coderef, $delay) = @_;
		$this_engine->stop_command();
		my $result = $coderef->();
		sleeper($delay) if $delay;
		$this_engine->start_command();
		$result
}
sub restart_ecasound {
	::notify("killing ecasound processes @{$en{$::config->{ecasound_engine_name}}->{pids}}");
	kill_my_ecasound_processes();
	::notify(q(restarting Ecasound engine - your may need to use the "arm" command));
	initialize_ecasound_engine();
	request_setup();
	reconfigure_engine();
}
sub kill_my_ecasound_processes {
	my @signals = (15, 9);
	map{ kill $_, $en{$::config->{ecasound_engine_name}}->{pids}->@*; sleeper(1)} @signals;
}


1
