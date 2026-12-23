# gui handling

use Path::Tiny qw(path);

sub tk_start_clip {
	start_clip() unless $gui->{prompt_dialog} or $setup->{cache_track_args};
	Tk->break;
}

sub tk_end_clip {
	end_clip() unless $gui->{prompt_dialog} or $setup->{cache_track_args};
	Tk->break;
}

# Share clip commands and their confirmation prompts with the terminal UI.
sub tk_clip_action ($action) {
	return if $gui->{prompt_dialog};
	throw('Wait for clip rendering to finish.'), return if $setup->{cache_track_args};
	if ($action eq 'write') {
		return write_clips();
	}
	throw('Stop the transport before creating clip tracks.'), return if $this_engine->started;
	my $track = $this_track;
	throw('Select a track with an audio file.'), return unless $track;
	if ($action eq 'join') {
		tk_prompt('Joined track name?', undef, sub ($name) {
			return unless defined $name and $name =~ /\S/;
			local $this_track = $track;
			return unless join_clips($name);
			request_setup();
			reconfigure_engine();
			$ui->refresh;
		});
	} elsif ($action eq 'separate') {
		local $this_track = $track;
		return unless separate_clips();
		request_setup();
		reconfigure_engine();
		$ui->refresh;
	}
}

sub clip_gui {
	my $frame = $gui->{time_frame}->Frame->pack(-side => 'bottom', -fill => 'both');
	$frame->Label(-text => 'CLIPS', -width => 12)->pack(-side => 'left');
	for my $item (
		['Start (F1)', \&tk_start_clip],
		['End (F2)', \&tk_end_clip],
		['Join', sub { tk_clip_action('join') }],
		['Separate', sub { tk_clip_action('separate') }],
		['Write', sub { tk_clip_action('write') }],
	) {
		$frame->Button(-text => $item->[0], -command => $item->[1])->pack(-side => 'left');
	}
}

# With a callback, return immediately; legacy callers may wait for a result.
sub tk_prompt ($message, $default, $on_done = undef) {
	die "A prompt is already open" if $gui->{prompt_dialog};
	my $parent = $gui->{main_window};
	my $focus = $parent->focusCurrent;
	my $dialog = $parent->Toplevel(-title => 'Nama');
	$gui->{prompt_dialog} = $dialog;
	$dialog->transient($parent);
	$dialog->Label(-text => $message)->pack(-anchor => 'w');
	my $entry;
	unless (defined $default) {
		$entry = $dialog->Entry(-width => 40)->pack(-fill => 'x');
	}
	my ($answer, $done);
	my $finish = sub ($value) {
		return if $done;
		$answer = $value;
		$done = 1;
		delete $gui->{prompt_dialog};
		$dialog->grabRelease;
		$dialog->destroy;
		$focus->focus if $focus and Tk::Exists($focus);
		$on_done->($answer) if $on_done;
	};
	my $buttons = $dialog->Frame->pack(-fill => 'x');
	my $accept = sub { $finish->(defined $default ? $default : $entry->get) };
	if (defined $default) {
		for my $choice (['Yes', 1], ['No', 0]) {
			my ($label, $value) = @$choice;
			my $button = $buttons->Button(-text => $label,
				-command => sub { $finish->($value) })->pack(-side => 'left');
			$entry = $button if $value == $default;
		}
		$dialog->bind('<Key-y>' => sub { $finish->(1); Tk->break });
		$dialog->bind('<Key-Y>' => sub { $finish->(1); Tk->break });
		$dialog->bind('<Key-n>' => sub { $finish->(0); Tk->break });
		$dialog->bind('<Key-N>' => sub { $finish->(0); Tk->break });
	} else {
		$buttons->Button(-text => 'OK', -command => $accept)->pack(-side => 'left');
		$buttons->Button(-text => 'Cancel',
			-command => sub { $finish->(undef) })->pack(-side => 'left');
	}
	my $cancel = sub { $finish->(defined $default ? 0 : undef) };
	$dialog->protocol('WM_DELETE_WINDOW' => $cancel);
	# Keep dialog typing out of the Tk-to-Tickit bridge's 'all' binding.
	$dialog->bind('<KeyPress>' => sub { Tk->break });
	$dialog->bind('<Return>' => sub { $accept->(); Tk->break });
	$dialog->bind('<Escape>' => sub { $cancel->(); Tk->break });
	# Handle Escape before the focused widget's class bindings.
	$entry->bind('<Escape>' => sub { $cancel->(); Tk->break });
	$dialog->afterIdle(sub {
		return unless Tk::Exists($dialog);
		$dialog->grab;
		$entry->focus;
	});
	return if $on_done;
	Tk::DoOneEvent(0) until $done;
	return $answer;
}

sub tk_space_transport {
	my ($window) = @_;
	my $widget = $window->XEvent->W;

	return if grep { $widget->isa($_) }
		qw(Tk::Entry Tk::Text Tk::Button Tk::Menubutton Tk::Menu);

	toggle_transport();
	Tk->break;
}

sub tk_control_space_transport {
	toggle_transport();
	Tk->break;
}

sub tk_waveform_seek {
	my ($canvas) = @_;
	return unless $this_engine->valid_setup;
	return if ::ChainSetup::really_recording();
	my $pps = $config->{waveform_pixels_per_second};
	return unless $pps > 0;

	# canvasx includes the horizontal scroll offset.
	my $timeline_position = $canvas->canvasx($canvas->XEvent->x) / $pps;
	my $position = adjusted_playback_position_from_timeline_position(
		$timeline_position);
	my $length = $setup->{audio_length};
	$position = $length if $length > 0 and $position > $length;
	set_position($position);
	update_indicator_at(timeline_position_from_adjusted_time($position));
	Tk->break;
}

sub tk_save_and_quit {
	$gui->{quit_requested} = 1;
	Tk->break;
}

# in the $gui variable, keys with leading _underscore
# indicate variables
#
# $gui->{_project_name}  # scalar/array/hash var
# $gui->{main_window}             # Tk objects (widgets, frames, etc.)

sub init_gui {

	logsub((caller(0))[3]);
	my $display_waveform = ::Waveform::waveforms_enabled();

	init_palettefields(); # keys only


	### 	Tk root window 

	# Tk main window
	$gui->{main_window} = MainWindow->new;
	get_saved_colors();
	$gui->{main_window}->optionAdd('*font', '{Liberation Sans} 11');
	$gui->{main_window}->optionAdd('*BorderWidth' => 1);
	$gui->{main_window}->title("Ecasound/Nama");
	$gui->{main_window}->deiconify;

	# The 'all' bind tag also covers effect dialogs and other Toplevels.
	$gui->{main_window}->bind('all', '<F1>' => \&tk_start_clip);
	$gui->{main_window}->bind('all', '<F2>' => \&tk_end_clip);
    $gui->{main_window}->bind('all', '<F3>' => sub {
        mark_play_start() unless $gui->{prompt_dialog}; Tk->break;
    });
    $gui->{main_window}->bind('all', '<F4>' => sub {
        mark_edit_record() unless $gui->{prompt_dialog}; Tk->break;
    });
    $gui->{main_window}->bind('all', '<Escape>' => sub {
        if (edit_marking_active() and not $gui->{prompt_dialog}) {
            cancel_edit_marking(); Tk->break;
        }
    });

	### init effect window

	$gui->{effects_window} = $gui->{main_window}->Toplevel;
	$gui->{effects_window}->title("Effect Window");
	$gui->{effects_window}->deiconify;
#	$gui->{effects_window}->withdraw;


	### init waveform window

	if ($display_waveform)
	{
		$gui->{waveform_window} = $gui->{main_window}->Toplevel;
		$gui->{waveform_window}->title("Waveform Window");
		$gui->{waveform_window}->deiconify;
		$gui->{waveform_window}->bind('<Control-Key-c>' => \&cleanup_exit );
		$gui->{waveform_window}->bind('<Control-Key-space>' => \&tk_control_space_transport);
	}

	### Exit via Ctrl-C 

	$gui->{main_window}->bind('<Control-Key-c>' => \&cleanup_exit );
	$gui->{effects_window}->bind('<Control-Key-c>' => \&cleanup_exit );

	$gui->{main_window}->bind('<Control-Key-q>' => \&tk_save_and_quit);
	$gui->{effects_window}->bind('<Control-Key-q>' => \&tk_save_and_quit);
	$gui->{waveform_window}->bind('<Control-Key-q>' => \&tk_save_and_quit)
		if $gui->{waveform_window};

    ## Press SPACE to start/stop transport outside text fields and buttons/menus

	$gui->{main_window}->bind('<Key-space>' => \&tk_space_transport);
	$gui->{effects_window}->bind('<Key-space>' => \&tk_space_transport);
	$gui->{waveform_window}->bind('<Key-space>' => \&tk_space_transport)
		if $gui->{waveform_window};

	## Keep the existing Ctrl-SPACE transport bindings

	$gui->{main_window}->bind('<Control-Key-space>' => \&tk_control_space_transport);
	$gui->{effects_window}->bind('<Control-Key-space>' => \&tk_control_space_transport);
	
	if ($gui->{waveform_window})
	{
		$gui->{waveform_canvas} = $gui->{waveform_window}->Scrolled('Canvas')->pack;
		# CanvasBind binds the widget; Canvas::bind binds canvas items.
		$gui->{waveform_canvas}->Subwidget('scrolled')->CanvasBind(
			'<Button-1>' => \&tk_waveform_seek);
		configure_waveform_window();
	}


	$gui->{fx_canvas} = $gui->{effects_window}->Scrolled('Canvas')->pack( -fill => 'both', -expand => 1, -anchor => 'nw');
	configure_effects_window();

	$gui->{fx_frame} = $gui->{fx_canvas}->Frame;

	my $id = $gui->{fx_canvas}->createWindow(30, 30, -window => $gui->{fx_frame}, -anchor => 'nw');
	$gui->{fx_frame}->bind('<Configure>' => \&configure_effects_window);

	$gui->{project_head} = $gui->{main_window}->Label->pack(-fill => 'both');

	my $transport_area = $gui->{main_window}->Frame->pack(-side => 'bottom', -fill => 'x');
	my $transport_controls = $transport_area->Frame->pack(-side => 'left', -anchor => 'n');
	$gui->{time_frame} = $transport_controls->Frame(
	#	-borderwidth => 20,
	#	-relief => 'groove',
	)->pack(
		-side => 'bottom', 
		-fill => 'both',
	);
	$gui->{mark_frame} = $gui->{time_frame}->Frame->pack(
		-side => 'bottom', 
		-fill => 'both');
	$gui->{seek_frame} = $gui->{time_frame}->Frame->pack(
		-side => 'bottom', 
		-fill => 'both');
	$gui->{transport_frame} = $transport_controls->Frame->pack(-side => 'bottom', -fill => 'x');
	$gui->{bus_filter_frame} = $transport_area->Frame->pack(
		-side => 'right', -anchor => 'n', -fill => 'x', -expand => 1, -padx => 12);
	$gui->{_display_bus} = '';
	refresh_gui_bus_buttons();
	# $oid_frame = $gui->{main_window}->Frame->pack(-side => 'bottom', -fill => 'both');
	$gui->{clock_frame} = $gui->{main_window}->Frame->pack(-side => 'bottom', -fill => 'both');
	#$gui->{group_frame} = $gui->{main_window}->Frame->pack(-side => 'bottom', -fill => 'both');
	$gui->{track_canvas}= $gui->{main_window}->Scrolled('Canvas')->pack(-side => 'bottom', -fill => 'both');
	configure_track_canvas();
	$gui->{track_frame} = $gui->{track_canvas}->Frame; # ->pack(-fill => 'both');
	#$gui->{track_frame} = $gui->{main_window}->Frame;
 	my $id2 = $gui->{track_canvas}->createWindow(0,0,
		-window => $gui->{track_frame}, 
		-anchor => 'nw');
 	#$gui->{group_label} = $gui->{group_frame}->Menubutton(-text => "GROUP",
 #										-tearoff => 0,
 #										-width => 13)->pack(-side => 'left');
		
	$gui->{add_frame} = $gui->{main_window}->Frame->pack(-side => 'bottom', -fill => 'both');
	$gui->{perl_frame} = $gui->{main_window}->Frame->pack(-side => 'bottom', -fill => 'both');
	$gui->{iam_frame} = $gui->{main_window}->Frame->pack(-side => 'bottom', -fill => 'both');
	$gui->{load_frame} = $gui->{main_window}->Frame->pack(-side => 'bottom', -fill => 'both');
	# Keep project controls at the top; spare height belongs to the track canvas.
	$gui->{load_frame}->packConfigure(-side => 'top', -after => $gui->{project_head}, -fill => 'x');
	$gui->{add_frame}->packConfigure(-side => 'top', -after => $gui->{load_frame}, -fill => 'x');
	$gui->{track_canvas}->packConfigure(
		-side => 'top', -after => $gui->{add_frame}, -fill => 'both', -expand => 1);
#	my $blank = $gui->{main_window}->Label->pack(-side => 'left');



	$gui->{project_label} = $gui->{load_frame}->Label(
		-text => "    Project name: "
	)->pack(-side => 'left');
	$gui->{project_entry} = $gui->{load_frame}->Entry(
		-textvariable => \$gui->{_project_name},
		-width => 25
	)->pack(-side => 'left');

	$gui->{load_project} = $gui->{load_frame}->Button->pack(-side => 'left');;
	$gui->{new_project} = $gui->{load_frame}->Button->pack(-side => 'left');;
	$gui->{quit} = $gui->{load_frame}->Button->pack(-side => 'left');
	$gui->{add_track}->{label} = $gui->{add_frame}->Label(
		-text => "New track name: ")->pack(-side => 'left');
	$gui->{add_track}->{text_entry} = $gui->{add_frame}->Entry(
		-textvariable => \$gui->{_track_name}, 
		-width => 12
	)->pack(-side => 'left');
	$gui->{add_track}->{rec_label} = $gui->{add_frame}->Label(
		-text => "Input channel or client:"
	)->pack(-side => 'left');
	$gui->{add_track}->{rec_text} = $gui->{add_frame}->Entry(
		-textvariable => \$gui->{_chr}, 
		-width => 10
	)->pack(-side => 'left');
	$gui->{add_track}->{add_mono} = $gui->{add_frame}->Button->pack(-side => 'left');;
	$gui->{add_track}->{add_stereo}  = $gui->{add_frame}->Button->pack(-side => 'left');;

	$gui->{load_project}->configure(
		-text => 'Load',
		-command => sub {
			return unless load_project_with_checks($gui->{_project_name});
			$ui->length_display(-text => colonize(0));
			reconfigure_engine();
			$ui->refresh;
		});
	$gui->{new_project}->configure( 
		-text => 'Create',
		-command => sub {
			return unless create_project($gui->{_project_name});
			$ui->length_display(-text => colonize(0));
			reconfigure_engine();
			$ui->refresh;
		});
	$gui->{quit}->configure(-text => "Quit",
		-command => \&tk_save_and_quit);
my @color_items = map { [ 'command' => $_, 
							-command  => colorset('mw', $_ ) ]
						} $gui->{_palette_fields}->@*;
	$gui->{add_track}->{add_mono}->configure( 
			-text => 'Add Mono Track',
			-command => sub { 
					return if $gui->{_track_name} =~ /^\s*$/;	
			add_track(remove_spaces($gui->{_track_name})) }
	);
	$gui->{add_track}->{add_stereo}->configure( 
			-text => 'Add Stereo Track',
			-command => sub { 
								return if $gui->{_track_name} =~ /^\s*$/;	
								add_track(remove_spaces($gui->{_track_name}));
								nama_cmd('stereo');
	});

	my @labels = 
		qw(Track Name Version Status Source Destination Volume Mute Unity Pan Center Effects);
	my @widgets;
	map{ push @widgets, $gui->{track_frame}->Label(-text => $_)  } @labels;
	$widgets[0]->grid(@widgets[1..$#widgets]);


}
sub gui_track_visible ($track) {
	return if $track->hide;
	my $bus = $gui->{_display_bus} // '';
	!length($bus) || $track->group eq $bus;
}

sub gui_waveform_tracks {
	grep { gui_track_visible($_) && $_->rec_status eq PLAY } ::audio_tracks();
}

sub refresh_gui_bus_buttons {
	my $frame = $gui->{bus_filter_frame} or return;
	my %system_bus = map { $_ => 1 }
		qw(Mastering Insert Cooked Temp Null Midi Aux);
	my @buses = ('Main', sort grep { $_ ne 'Main' and not $system_bus{$_} } keys %bn);
	$gui->{_display_bus} = '' unless grep { $_ eq ($gui->{_display_bus} // '') } @buses;
	my $signature = join "\0", @buses;
	return if (defined $gui->{_bus_buttons_signature}
		and $gui->{_bus_buttons_signature} eq $signature);
	$gui->{_bus_buttons_signature} = $signature;
	$_->destroy for $frame->children;
	my $index = 0;
	for my $bus ('', @buses) {
		$frame->Radiobutton(
			-text => length($bus) ? $bus : 'ALL',
			-value => $bus,
			-variable => \$gui->{_display_bus},
			-command => sub { $ui->refresh },
		)->grid(-row => int($index / 6), -column => $index % 6, -sticky => 'w');
		$index++;
	}
}

sub refresh_gui_track_visibility {
	refresh_gui_bus_buttons();
	my @numbers = sort { $a <=> $b } keys $gui->{tracks}->%*;
	my @visible = grep { $ti{$_} && gui_track_visible($ti{$_}) } @numbers;
	my $signature = join ':', join(',', @numbers), join(',', @visible);
	return if defined $gui->{_track_visibility_signature}
		&& $gui->{_track_visibility_signature} eq $signature;
	$gui->{_track_visibility_signature} = $signature;
	# Retain controls and effect parameters while removing their layout.
	for my $n (@numbers) {
		$_->gridForget for $gui->{tracks}->{$n}->{row_widgets}->@*;
		$gui->{tracks}->{$n}->{effects}->$*->packForget;
	}
	my $row = 1;
	for my $n (@visible) {
		my @widgets = $gui->{tracks}->{$n}->{row_widgets}->@*;
		for my $column (0 .. $#widgets) {
			$widgets[$column]->grid(-row => $row, -column => $column);
		}
		$row++;
		$gui->{tracks}->{$n}->{effects}->$*->pack(-fill => 'both');
	}
	configure_effects_window();
	close_effect_dialog() if $gui->{effect_picker}
		&& !grep { $_ == $gui->{effect_picker}->{track_number} } @visible;
}

sub configure_waveform_window {
	my ($width, $height) = @_;
	return unless $config->{display_waveform} && $gui->{waveform_canvas};

	$gui->{waveform_canvas}->configure(
		-scrollregion =>[0,0,$width//$config->{waveform_canvas_x},$height//$config->{waveform_canvas_y}],
		-width => $width//$config->{waveform_canvas_x},
		-height => $height//$config->{waveform_canvas_y},
		);
	refresh_waveform_marks();

}
sub configure_effects_window {
	my $canvas = $gui->{fx_canvas} or return;
	my @bounds;
	if ($gui->{fx_frame} and $gui->{fx_frame}->packSlaves) {
		@bounds = $canvas->bbox('all');
	}
	$canvas->configure(
		-scrollregion => [0, 0, $bounds[2] // 0, $bounds[3] // 0],
		-width => 1200,
		-height => 700,	
		);
}
sub configure_track_canvas {
 	$gui->{track_canvas}->configure(
 		-scrollregion =>[2,2,400,9600],
 		-width => 400,
 		-height => 400,	
 		);
}
sub wwgeometry { wh($gui->{waveform_canvas}) }
sub wh {
	my $widget = shift;
	$widget->update;
	my ($width,$height,$sign1,$xpos,$sign2,$ypos) 
		= $widget->geometry =~ /(\d+)x(\d+)([+-])(\d+)([+-])(\d+)/;
	$width,$height
}

sub transport_gui {
	my $ui = shift;
	logsub((caller(0))[3]);

	$gui->{engine_label} = $gui->{transport_frame}->Label(
		-text => 'TRANSPORT',
		-width => 12,
		)->pack(-side => 'left');;
	$gui->{engine_start} = $gui->{transport_frame}->Button->pack(-side => 'left');
	$gui->{engine_stop} = $gui->{transport_frame}->Button->pack(-side => 'left');

	$gui->{engine_stop}->configure(-text => "Stop",
	-command => sub { 
					stop_transport();
				}
		);
	$gui->{engine_start}->configure(
		-text => "Start",
		-command => sub { 
		return if $this_engine->started;
		my $color = engine_mode_color();
		$ui->project_label_configure(-background => $color);
		start_transport();
				});

#preview_button();
#mastering_button();

}
sub time_gui {
	my $ui = shift;
	logsub((caller(0))[3]);

	my $time_label = $gui->{clock_frame}->Label(
		-text => 'TIME', 
		-width => 12);
	#print "bg: $gui->{_nama_palette}->{ClockBackground}, fg:$gui->{_nama_palette}->{ClockForeground}\n";
	$gui->{clock} = $gui->{clock_frame}->Label(
		-text => '0:00', 
		-width => 8,
		-background => $gui->{_nama_palette}->{ClockBackground},
		-foreground => $gui->{_nama_palette}->{ClockForeground},
		);
	my $length_label = $gui->{clock_frame}->Label(
		-text => 'LENGTH',
		-width => 10,
		);
	$gui->{setup_length} = $gui->{clock_frame}->Label(
	#	-width => 8,
		);

	for my $w ($time_label, $gui->{clock}, $length_label, $gui->{setup_length}) {
		$w->pack(-side => 'left');	
	}

	$gui->{mark_frame} = $gui->{time_frame}->Frame->pack(
		-side => 'bottom', 
		-fill => 'both');
	$gui->{seek_frame} = $gui->{time_frame}->Frame->pack(
		-side => 'bottom', 
		-fill => 'both');
	# jump

	my $jump_label = $gui->{seek_frame}->Label(-text => q(JUMP), -width => 12);
	my @pluses = (1, 5, 10, 30, 60);
	my @minuses = map{ - $_ } reverse @pluses;
	my @fw = map{ my $d = $_; $gui->{seek_frame}->Button(
			-text => $d,
			-command => sub { jump($d * $gui->{_seek_unit} ) },
			)
		}  @pluses ;
	my @rew = map{ my $d = $_; $gui->{seek_frame}->Button(
			-text => $d,
			-command => sub { jump($d * $gui->{_seek_unit} ) },
			)
		}  @minuses ;
	my $beg = $gui->{seek_frame}->Button(
			-text => 'Beg',
			-command => \&jump_to_start,
			);
	my $end = $gui->{seek_frame}->Button(
			-text => 'End',
			-command => \&jump_to_end,
			);

	$gui->{seek_unit} = $gui->{seek_frame}->Button( 
			-text => 'Sec',
			);
		for my $w($jump_label, @rew, $beg, $gui->{seek_unit}, $end, @fw){
			$w->pack(-side => 'left')
		}

	$gui->{seek_unit}->configure (-command => sub { &toggle_unit; &show_unit });

	# Marks
	
	my $mark_label = $gui->{mark_frame}->Label(
		-text => q(MARK), 
		-width => 12,
		)->pack(-side => 'left');
		
	my $drop_mark = $gui->{mark_frame}->Button(
		-text => 'Place',
		-command => \&drop_mark,
		)->pack(-side => 'left');	
		
	$gui->{mark_remove} = $gui->{mark_frame}->Button(
		-text => 'Remove',
		-command => \&arm_mark_toggle,
	)->pack(-side => 'left');	

	clip_gui();
}
sub toggle_unit {
	if ($gui->{_seek_unit} == 1){
		$gui->{_seek_unit} = 60;
		
	} else{ $gui->{_seek_unit} = 1; }
}
sub show_unit { $gui->{seek_unit}->configure(
	-text => ($gui->{_seek_unit} == 1 ? 'Sec' : 'Min') 
)}

sub paint_button {
	my $ui = shift;
	my ($button, $color) = @_;
	$button->configure(-background => $color,
						-activebackground => $color);
}

sub engine_mode_color {
		if ( user_rec_tracks()  ){ 
				$gui->{_nama_palette}->{RecBackground} # live recording 
		} elsif ( ::ChainSetup::really_recording() ){ 
				$gui->{_nama_palette}->{Mixdown}	# mixdown only 
		} elsif ( user_play_tracks() ){  
				$gui->{_nama_palette}->{Play}; 	# just playback
		} else { $gui->{_old_bg} } 
}
sub user_rec_tracks { some_user_tracks(REC) }
sub user_play_tracks { some_user_tracks(PLAY) }

sub some_user_tracks {
	my $which = shift;
	my @user_tracks = ::audio_tracks();
	splice @user_tracks, 0, 2; # drop Main and Mixdown tracks
	return unless @user_tracks;
	my @selected_user_tracks = grep { $_->rec_status eq $which } @user_tracks;
	return unless @selected_user_tracks;
	map{ $_->n } @selected_user_tracks;
}

sub flash_ready {

	my $color = engine_mode_color();
	logpkg('debug', "flash color: $color");
	$ui->length_display(-background => $color);
	$ui->project_label_configure(-background => $color) unless $mode->{preview};
	# TODO update for preview mode
 	start_event(heartbeat =>  timer(5, 0, \&reset_engine_mode_color_display));
}
sub reset_engine_mode_color_display { $ui->project_label_configure(
	-background => $gui->{_nama_palette}->{OffBackground} )
}
sub set_engine_mode_color_display { $ui->project_label_configure(-background => engine_mode_color()) }
sub group_gui {  
	my $ui = shift;
	my $group = $bn{Main}; 
	my $dummy = $gui->{track_frame}->Label(-text => ' '); 
	$gui->{group_label} = 	$gui->{track_frame}->Label(
			-text => "G R O U P",
			-foreground => $gui->{_nama_palette}->{GroupForeground},
			-background => $gui->{_nama_palette}->{GroupBackground},

 );
	$gui->{group_version} = $gui->{track_frame}->Menubutton( 
		-text => q( ), 
		-tearoff => 0,
		-foreground => $gui->{_nama_palette}->{GroupForeground},
		-background => $gui->{_nama_palette}->{GroupBackground},
);
	$gui->{group_rw} = $gui->{track_frame}->Menubutton( 
		-text    => $group->rw,
	 	-tearoff => 0,
		-foreground => $gui->{_nama_palette}->{GroupForeground},
		-background => $gui->{_nama_palette}->{GroupBackground},
);


		
		$gui->{group_rw}->AddItems([
			'command' => MON,
			-background => $gui->{_old_bg},
			-command => sub { 
				return if $this_engine->started();
				$tn{Main}->set_rw(MON);
				::reconfigure_engine();
				$gui->{group_rw}->configure(-text => $tn{Main}->rw);
				$ui->refresh;
				}
			],[
			'command' => OFF,
			-background => $gui->{_old_bg},
			-command => sub { 
				return if $this_engine->started();
				$tn{Main}->set_rw(OFF);
				::reconfigure_engine();
				$gui->{group_rw}->configure(-text => $tn{Main}->rw);
				$ui->refresh;
				}
			]);
			$dummy->grid($gui->{group_label}, $gui->{group_version}, $gui->{group_rw});
			#$ui->global_version_buttons;

}
sub global_version_buttons {
	my $version = $gui->{group_version};
	$version and map { $_->destroy } $version->children;
		
	logpkg('debug', "making global version buttons range: " ,
		join ' ',1..$bn{Main}->last);

			$version->radiobutton( 

				-label => (''),
				-value => 0,
				-command => sub { 
					$bn{Main}->set(version => 0); 
					$version->configure(-text => " ");
					::reconfigure_engine();
					refresh();
					}
			);

 	for my $v (1..$bn{Main}->last) { 

	# the highest version number of all tracks in the
	# $bn{Main} group
	
	my @user_track_indices = grep { $_ > 2 } map {$_->n} ::audio_tracks();
	
		next unless grep{  grep{ $v == $_ } $ti{$_}->versions->@* }
			@user_track_indices;
		

			$version->radiobutton( 

				-label => ($v ? $v : ''),
				-value => $v,
				-command => sub { 
					$bn{Main}->set(version => $v); 
					$version->configure(-text => $v);
					::reconfigure_engine();
					refresh();
					}

			);
 	}
}
# Use the command grammar so GUI input follows the same routing rules.
sub apply_track_io_argument {
	my ($track, $direction, $argument) = @_;
	return unless $direction eq 'source' or $direction eq 'send';
	return unless $track and $ti{$track->n} and $ti{$track->n} eq $track;
	return if $this_engine->started;
	$argument =~ s/^\s+|\s+$//g;
	return unless length $argument;
	local $this_track = $track;
	nama_cmd("$direction $argument");
	::reconfigure_engine();
	$ui->refresh_track($track->n);
}

sub open_track_io_dialog {
	my ($n, $direction) = @_;
	return if $this_engine->started;
	my $track = $ti{$n} or return;
	my $window = $gui->{main_window}->Toplevel;
	$window->transient($gui->{main_window});
	$window->title(ucfirst($direction) . ' - ' . $track->name);
	$window->Label(
		-text => "Enter $direction (e.g. soundcard channel, JACK client name)",
	)->pack(-anchor => 'w', -padx => 8, -pady => 4);
	my $entry = $window->Entry(-width => 60)->pack(
		-fill => 'x', -padx => 8);
	my $apply = sub {
		my $argument = $entry->get;
		return unless $argument =~ /\S/;
		apply_track_io_argument($track, $direction, $argument);
		$window->destroy;
	};
	my $buttons = $window->Frame->pack(-fill => 'x', -pady => 8);
	$buttons->Button(-text => 'OK', -command => $apply)
		->pack(-side => 'left', -padx => 8);
	$buttons->Button(-text => 'Cancel', -command => sub { $window->destroy })
		->pack(-side => 'right', -padx => 8);
	$entry->bind('<Return>' => sub { $apply->(); Tk->break });
	$window->bind('<Escape>' => sub { $window->destroy; Tk->break });
	$window->deiconify;
	$window->raise;
	$entry->focus;
}

sub track_gui { 
	logsub((caller(0))[3]);
	my $ui = shift;
	my $n = shift;
	return if defined $gui->{tracks}->{$n};
	return if $ti{$n}->hide;
	
	logpkg('debug', "found index: $n");
	my @rw_items = @_ ? @_ : (
			[ 'command' => "REC",
				-command  => sub { 
					return if $this_engine->started();
					$ti{$n}->set_rw("REC");
					::reconfigure_engine();
					$ui->refresh;
			}],
			[ 'command' => "PLAY",
				-command  => sub { 
					return if $this_engine->started();
					$ti{$n}->set_rw("PLAY");
					::reconfigure_engine();
					$ui->refresh;
			}],
			[ 'command' => "MON",
				-command  => sub { 
					return if $this_engine->started();
					$ti{$n}->set_rw("MON");
					::reconfigure_engine();
					$ui->refresh;
			}],
			[ 'command' => "OFF", 
				-command  => sub { 
					return if $this_engine->started();
					$ti{$n}->set_rw("OFF");
					::reconfigure_engine();
					$ui->refresh;
			}],
		);
	my ($number, $name, $version, $rw, $ch_r, $ch_m, $vol, $mute, $solo, $unity, $pan, $center);
	$number = $gui->{track_frame}->Label(-text => $n,
									-justify => 'left');
	my $stub = " ";
	$stub .= $ti{$n}->version;
	$name = $gui->{track_frame}->Label(
			-text => $ti{$n}->name,
			-justify => 'left');
	$version = $gui->{track_frame}->Menubutton( 
					-text => $stub,
					# -relief => 'sunken',
					-tearoff => 0);
	my @versions = '';
	#push @versions, $ti{$n}->versions->@* if $ti{$n}->versions->@*;
	my $ref = ref $ti{$n}->versions ;
		$ref =~ /ARRAY/ and 
		push (@versions, $ti{$n}->versions->@*) or
		croak "chain $n, found unexpectedly $ref\n";;
	my $indicator;
	for my $v (@versions) {
					$version->radiobutton(
						-label => $v,
						-value => $v,
						-variable => \$indicator,
						-command => 
		sub { 
			$ti{$n}->set_version(length($v) ? $v : 0);
			return if $ti{$n}->rec;
			::reconfigure_engine();
			$ui->refresh;
			}
					);
	}

	$ch_r = $gui->{track_frame}->Button(
		-command => sub { open_track_io_dialog($n, 'source') },
	);
	$ch_m = $gui->{track_frame}->Button(
		-command => sub { open_track_io_dialog($n, 'send') },
	);
	$rw = $gui->{track_frame}->Menubutton(
		-text => $ti{$n}->rw,
		-tearoff => 0,
		# -relief => 'groove',
	);
	map{$rw->AddItems($_)} @rw_items; 

 
	my $p_num = 0; # needed when using parameter controllers
	# Volume
	
	if ( ::need_vol_pan($ti{$n}->name, "vol") ){

		my $vol_id = $ti{$n}->vol_id;

		logpkg('debug', "vol effect_id: $vol_id");
		my %p = ( 	parent => \$gui->{track_frame},
				chain  => $n,
				type => 'ea',
				id => $vol_id,
				p_num		=> $p_num,
				length => 300, 
				);


		 logpkg('debug',sub{my %q = %p; delete $q{parent};
		 "=============\n%p\n" . json_out(\%q)});

		$vol = make_scale( \%p );
		# Mute

		$mute = $gui->{track_frame}->Button(
			-command => sub { 
				my $FX = fxn($vol_id);
				if (	$FX->params->[0] != $config->{mute_level}->{$FX->type} 
					and $FX->params->[0] != $config->{fade_out_level}->{$FX->type} 
				) {  # non-zero volume
					$ti{$n}->mute;
					$mute->configure(-background => $gui->{_nama_palette}->{Mute});
				}
				else {
					$ti{$n}->unmute;
					$mute->configure(-background => $gui->{_nama_palette}->{OffBackground})
				}
			}	
		  );

		# Unity

		$unity = $gui->{track_frame}->Button(
				-command => sub { 
					$ti{$n}->unity;
				}
		  );
	} else {

		$vol = $gui->{track_frame}->Label;
		$mute = $gui->{track_frame}->Label;
		$unity = $gui->{track_frame}->Label;

	}

	if ( ::need_vol_pan($ti{$n}->name, "pan") ){
	  
		# Pan
		
		my $pan_id = $ti{$n}->pan_id;
		
		logpkg('debug', "pan effect_id: $pan_id");
		$p_num = 0;           # first parameter
		my %q = ( 	parent => \$gui->{track_frame},
				chain  => $n,
				type => 'epp',
				id => $pan_id,
				p_num		=> $p_num,
				);
		# logpkg('debug',sub{ my %q = %p; delete $q{parent}; print "x=============\n%p\n",json_out(\%q) });
		$pan = make_scale( \%q );

		# Center

		$center = $gui->{track_frame}->Button(
			-command => sub { 
				$ti{$n}->pan_set(50);
			}
		  );
	} else { 

		$pan = $gui->{track_frame}->Label;
		$center = $gui->{track_frame}->Label;
	}
	
	my $effects = $gui->{fx_frame}->Frame->pack(-fill => 'both');;

	# effects, held by track_widget->n->effects is the frame for
	# all effects of the track

	$gui->{tracks}->{$n}->@{qw(name version rw ch_r ch_m mute effects)} 
		= ($name,  $version, $rw, $ch_r, $ch_m, $mute, \$effects);#a ref to the object
	#logpkg('debug', "=============$gui->{tracks}\n",sub{json_out($gui->{tracks})});
	my $independent_effects_frame 
		= ($gui->{tracks}->{$n}->{effects}->$*)->Frame->pack(-fill => 'x');


	my $controllers_frame 
		= ($gui->{tracks}->{$n}->{effects}->$*)->Frame->pack(-fill => 'x');
	
	# parents are the independent effects
	# children are controllers for various paramters

	$gui->{tracks}->{$n}->{parents} = $independent_effects_frame;

	$gui->{tracks}->{$n}->{children} = $controllers_frame;
	
	$independent_effects_frame
		->Label(-text => uc $ti{$n}->name )->pack(-side => 'left');

	my @add_effect = (effect_button($n));

	$number->grid($name, $version, $rw, $ch_r, $ch_m, $vol, $mute, $unity, $pan, $center, @add_effect);
	$gui->{tracks}->{$n}->{row_widgets} = [
		$number, $name, $version, $rw, $ch_r, $ch_m, $vol, $mute,
		$unity, $pan, $center, @add_effect,
	];

	$gui->{tracks_remove}->{$n} = [
		grep{ $_ } (
			$number, 
			$name, 
			$version, 
			$rw, 
			$ch_r, 
			$ch_m, 
			$vol,
			$mute, 
			$unity, 
			$pan, 
			$center, 
			@add_effect,
			$effects,
		)
	];

	restore_track_effects_gui($n);
	$ui->refresh_track($n);
	delete $gui->{_track_visibility_signature};
	refresh_gui_track_visibility();

}

sub restore_track_effects_gui ($n) {
	my $track = $ti{$n};
	# Volume and pan already have controls in the track window.
	my %special = map { $_ => 1 }
		grep { defined } ($track->vol_id, $track->pan_id, $track->latency_op);
	for my $id (($track->ops // [])->@*) {
		next if $special{$id} or $gui->{fx}->{$id};
		my $FX = fxn($id) or next;
		$ui->add_effect_gui({ chain => $n, type => $FX->type,
			id => $id, parent => $FX->parent_id, self => $FX });
	}
}

sub remove_track_gui {
 	my $ui = shift;
 	my $n = shift;
	logsub((caller(0))[3]);
	close_effect_dialog() if $gui->{effect_picker}
		and $gui->{effect_picker}->{track_number} == $n;
	return unless $gui->{tracks_remove}->{$n};
 	map {$_->destroy  } $gui->{tracks_remove}->{$n}->@*;
	delete $gui->{tracks_remove}->{$n};
	delete $gui->{tracks}->{$n};
	refresh_gui_track_visibility();
}

sub paint_mute_buttons {
	map{ $gui->{tracks}->{$_}{mute}->configure(
			-background 		=> $gui->{_nama_palette}->{Mute},

			)} grep { $ti{$_}->old_vol_level}# muted tracks
				map { $_->n } ::audio_tracks();  # track numbers
}

sub create_master_and_mix_tracks { 
	logsub((caller(0))[3]);


	my @rw_items = (
			[ 'command' => "MON",
				-command  => sub { 
						return if $this_engine->started();
						$tn{Main}->set_rw("MON");
						::reconfigure_engine();
						$ui->refresh;
			}],
			[ 'command' => "OFF", 
				-command  => sub { 
						return if $this_engine->started();
						$tn{Main}->set_rw("OFF");
						::reconfigure_engine();
						$ui->refresh;
			}],
		);

	$ui->track_gui( $tn{Main}->n, @rw_items );

	$ui->track_gui( $tn{Mixdown}->n); 

	#$ui->group_gui('Main');
}

sub update_version_button {
	my $ui = shift;
	my ($n, $v) = @_;
	carp ("no version provided \n") if ! $v;
	my $w = $gui->{tracks}->{$n}->{version};
					$w->radiobutton(
						-label => $v,
						-value => $v,
						-command => 
		sub { $gui->{tracks}->{$n}->{version}->configure(-text=>$v) 
				unless $ti{$n}->rec }
					);
}

sub add_effect_gui {
		logsub((caller(0))[3]);
		my $ui = shift;
		my %p 			= shift()->%*;
		my ($n,$code,$id,$parent,$parameter,$FX) =
			@p{qw(chain type id parent parameter self)};
		my $i = $fx_cache->{full_label_to_index}->{$code};

		logpkg('debug', sub{json_out(\%p)});

		logpkg('debug', "id: $id, parent: $parent");
		# $id is determined by effect_init, which will return the
		# existing id if supplied

		# check display format, may be 'scale' 'field' or 'hidden'
		
		my $display_type = $FX->display; # individual setting
		defined $display_type or $display_type = $fx_cache->{registry}->[$i]->{display}; # template
		logpkg('debug', "display type: $display_type");

		return if $display_type eq q(hidden);

		my $frame ;
		if ( ! $parent ){ # independent effect
			$frame = $gui->{tracks}->{$n}->{parents}->Frame->pack(
				-side => 'left', 
				-anchor => 'nw',)
		} else {                 # controller
			$frame = $gui->{tracks}->{$n}->{children}->Frame->pack(
				-side => 'top', 
				-anchor => 'nw')
		}

		$gui->{fx}->{$id} = $frame; 
		# we need a separate frame so title can be long

		# here add menu items for Add Controller, and Remove

		
		my $parentage = $FX->parent ? $FX->parent->fxname . " - " : "";
		logpkg('debug', "parentage: $parentage");
		my $eff = $frame->Menubutton(
			-text => $parentage. $fx_cache->{registry}->[$i]->{name}, -tearoff => 0,);

		$eff->AddItems([
			'command' => "Remove",
			-command => sub { remove_effect($id) }
		]);
		$eff->grid();
		my @labels;
		my @sliders;

		# make widgets

		for my $p (0..$fx_cache->{registry}->[$i]->{count} - 1 ) {
		my @items;
		#logpkg('debug', "p_first: $p_first, p_last: $p_last");
		for my $j ($fx_cache->{split}->{ctrl}{a}..$fx_cache->{split}->{ctrl}{z}) {   
			push @items, 				
				[ 'command' => $fx_cache->{registry}->[$j]->{name},
					-command => sub { add_effect({
							parent 	=> $id,
							chain 	=> $n,
							params 	=> [ $p  + 1 ],
							type 	=> $fx_cache->{registry}->[$j]->{code} })  }
				];

		}
		push @labels, $frame->Menubutton(
				-text => $fx_cache->{registry}->[$i]->{params}->[$p]->{name},
				-menuitems => [@items],
				-tearoff => 0,
		);
			logpkg('debug', "parameter name: ",
				$fx_cache->{registry}->[$i]->{params}->[$p]->{name});
			my $v =  # for argument vector 
			{	parent => \$frame,
				id => $id, 
				p_num  => $p,
				self => $FX,
			};
			push @sliders,make_scale($v);
		}

		if (@sliders) {

			$sliders[0]->grid(@sliders[1..$#sliders]);
			 $labels[0]->grid(@labels[1..$#labels]);
		}
}


sub project_label_configure{ 
	my $ui = shift;
	$gui->{project_head}->configure( @_ ) }

sub length_display{ 
	my $ui = shift;
	my %args = @_;
	$gui->{setup_length}->configure(@_);
	# connect_transport updates -text after caching the new cs-get-length.
	# Colour changes alone do not require a ruler redraw.
	generate_timeline(widget => $gui->{waveform_canvas}, y_pos => 600)
		if exists $args{-text} and $gui->{waveform_canvas};
};

sub clock_config { 
	my $ui = shift;
	$gui->{clock}->configure( @_ )}

sub manifest { $gui->{effects_window}->deiconify() }

sub destroy_widgets {
	close_effect_dialog();
	for my $n (keys $gui->{tracks}->%*) {
		$_->destroy for $gui->{tracks_remove}->{$n}->@*;
	}
	$gui->{tracks} = {};
	$gui->{tracks_remove} = {};
	$gui->{_display_bus} = '';
	delete $gui->{_track_visibility_signature};
	$gui->{marks}->%* and map{ $_->destroy } values $gui->{marks}->%*;
	$gui->{marks} = {};
}
sub remove_effect_gui { 
	my $ui = shift;
	logsub((caller(0))[3]);
	my $id = shift;
	my $FX = fxn($id);
	my $n = $FX->chain;
	logpkg('debug', "id: $id, chain: $n");

	logpkg('debug', "i have widgets for these ids: ", join " ",keys $gui->{fx}->%*);
	logpkg('debug', "preparing to destroy: $id");
	return unless defined $gui->{fx}->{$id};
	$gui->{fx}->{$id}->destroy();
	delete $gui->{fx}->{$id}; 

}

sub effect_button {
	my ($n) = @_;
	$gui->{track_frame}->Button(
		-text => 'Add Effect',
		-state => $ti{$n}->forbid_user_ops ? 'disabled' : 'normal',
		-command => sub { open_effect_dialog($n) },
	);
}

sub matching_effects {
	my ($query) = @_;
	$query //= '';
	$query =~ s/^\s+|\s+$//g;
	my $ladspa_id = $query =~ /^\d+$/ ? $query : undef;
	return () if length($query) < 4 and !defined $ladspa_id;
	$query = lc $query;
	my $registry = $fx_cache->{registry} // [];
	my $ctrl = $fx_cache->{split}->{ctrl} // {};
	my @matches;
	for my $i (0 .. $#$registry) {
		my $effect = $registry->[$i];
		next unless ref $effect eq 'HASH' and defined $effect->{code};
		# Controllers belong to an effect parameter, not directly to a track.
		next if ($effect->{plugin_type} // '') eq 'ctrl';
		next if defined $ctrl->{a} and defined $ctrl->{z}
			and $i >= $ctrl->{a} and $i <= $ctrl->{z};
		if (defined $ladspa_id) {
			my $id = $fx_cache->{ladspa_label_to_unique_id}->{$effect->{code}};
			next unless ($effect->{plugin_type} // '') eq 'ladspa'
				and defined $id and $id eq $ladspa_id;
		} else {
			next if index(lc($effect->{name} // ''), $query) < 0
				and index(lc($effect->{code}), $query) < 0;
		}
		push @matches, $effect;
	}
	sort {
		lc($a->{name} // '') cmp lc($b->{name} // '')
			|| $a->{code} cmp $b->{code}
	} @matches;
}

sub close_effect_dialog {
	my $effect_dialog = delete $gui->{effect_picker} or return;
	$effect_dialog->{window}->destroy if Tk::Exists($effect_dialog->{window});
}

sub refresh_effect_dialog {
	my ($effect_dialog, $query) = @_;
	my $list = $effect_dialog->{list};
	$list->delete(0, 'end');
	$effect_dialog->{matches} = [matching_effects($query)];
	$effect_dialog->{add}->configure(-state => 'disabled');
	$query =~ s/^\s+|\s+$//g;
	if (length($query) < 4 and $query !~ /^\d+$/) {
		$effect_dialog->{list_frame}->packForget;
		$effect_dialog->{status}->configure(-text => 'Enter search string or LADSPA ID'); 
		return;
	}
	my @matches = $effect_dialog->{matches}->@*;
	if (!@matches) {
		$effect_dialog->{list_frame}->packForget;
		$effect_dialog->{status}->configure(-text => 'No matching effects.');
		return;
	}
	$list->insert('end', map {
		($_->{name} // $_->{code}) . '  [' . $_->{code} . ']'
	} @matches);
	$effect_dialog->{list_frame}->pack(
		-before => $effect_dialog->{buttons}, -fill => 'both', -expand => 1);
	$effect_dialog->{status}->configure(-text => scalar(@matches) . ' matching effects');
	$list->selectionSet(0);
	$list->activate(0);
	$effect_dialog->{add}->configure(-state => 'normal');
}

sub add_selected_effect {
	my ($effect_dialog) = @_;
	my $n = $effect_dialog->{track_number};
	# A nonmodal effect_dialog must never add to a replacement track/project.
	if (!$ti{$n} or $ti{$n} ne $effect_dialog->{track}) {
		close_effect_dialog();
		return;
	}
	return if $ti{$n}->forbid_user_ops;
	my @selection = $effect_dialog->{list}->curselection;
	return unless @selection;
	my $effect = $effect_dialog->{matches}->[$selection[0]] or return;
	my $ok = eval { add_effect({chain => $n, type => $effect->{code}}); 1 };
	if (!$ok) {
		my $error = $@ || 'Unable to add effect.';
		$effect_dialog->{status}->configure(-text => $error);
		return;
	}
	close_effect_dialog();
	$gui->{effects_window}->deiconify;
}

sub open_effect_dialog {
	my ($n) = @_;
	return unless $ti{$n};
	return if $ti{$n}->forbid_user_ops;
	my $effect_dialog = $gui->{effect_picker};
	if (!$effect_dialog or !Tk::Exists($effect_dialog->{window})) {
		$effect_dialog = $gui->{effect_picker} = {};
		my $window = $effect_dialog->{window} = $gui->{main_window}->Toplevel;
		$window->transient($gui->{main_window});
		$window->protocol('WM_DELETE_WINDOW' => \&close_effect_dialog);
		$window->bind('<Escape>' => sub { close_effect_dialog(); Tk->break });
		$window->bind('<Control-Key-q>' => \&tk_save_and_quit);
		$window->bind('<Control-Key-c>' => \&cleanup_exit);
		$window->Label(-text => 'Search effect name or code:')->pack(
			-anchor => 'w', -padx => 8, -pady => 4);
		my $entry = $effect_dialog->{entry} = $window->Entry(-width => 60)->pack(
			-fill => 'x', -padx => 8);
		$effect_dialog->{status} = $window->Label(
			-text => 'Enter at least four characters.', -anchor => 'w',
		)->pack(-fill => 'x', -padx => 8, -pady => 4);
		$effect_dialog->{list_frame} = $window->Frame;
		$effect_dialog->{list} = $effect_dialog->{list_frame}->Scrolled('Listbox',
			-scrollbars => 'osoe', -width => 70, -height => 12,
			-selectmode => 'browse', -exportselection => 0,
		)->pack(-fill => 'both', -expand => 1, -padx => 8);
		$effect_dialog->{buttons} = $window->Frame->pack(-fill => 'x', -pady => 8);
		$effect_dialog->{add} = $effect_dialog->{buttons}->Button(
			-text => 'Add', -state => 'disabled',
			-command => sub { add_selected_effect($effect_dialog) },
		)->pack(-side => 'left', -padx => 8);
		$effect_dialog->{buttons}->Button(
			-text => 'Cancel', -command => \&close_effect_dialog,
		)->pack(-side => 'right', -padx => 8);
		# Perl/Tk passes the proposed text to the validation callback.
		# This catches insertion, paste and deletion without changing the entry.
		$entry->configure(-validate => 'key', -validatecommand => sub {
			my ($proposed) = @_;
			refresh_effect_dialog($effect_dialog, $proposed);
			1;
		});
		$entry->bind('<Down>' => sub {
			$effect_dialog->{list}->focus if $effect_dialog->{matches}->@*;
			Tk->break;
		});
		$entry->bind('<Return>' => sub {
			add_selected_effect($effect_dialog);
			Tk->break;
		});
		$effect_dialog->{list}->bind('<Return>' => sub {
			add_selected_effect($effect_dialog);
			Tk->break;
		});
		$effect_dialog->{list}->bind('<Double-Button-1>' => sub {
			add_selected_effect($effect_dialog);
			Tk->break;
		});
	}
	$effect_dialog->{track_number} = $n;
	$effect_dialog->{track} = $ti{$n};
	$effect_dialog->{window}->title('Add Effect - ' . $ti{$n}->name);
	$effect_dialog->{entry}->delete(0, 'end');
	refresh_effect_dialog($effect_dialog, '');
	$effect_dialog->{window}->deiconify;
	$effect_dialog->{window}->raise;
	$effect_dialog->{entry}->focus;
}

sub make_scale {
	
	logsub((caller(0))[3]);
	my $ref = shift;
	my %p = $ref->%*;
# 	%p contains following:
# 	id   => operator id
# 	parent => parent widget, i.e. the frame
# 	p_num      => parameter number, starting at 0
# 	length       => length widget # optional 
	my $id = $p{id};
	my $FX = fxn($id) // $p{self};
	my $n = $FX->chain;
	my $code = $FX->type;
	my $p  = $p{p_num};
	my $i  = $fx_cache->{full_label_to_index}->{$code};

	logpkg('debug', "id: $id code: $code");
	

	# check display format, may be text-field or hidden,

	logpkg('debug',"i: $i code: $fx_cache->{registry}->[$i]->{code} display: $fx_cache->{registry}->[$i]->{display}");
	my $display_type = $FX->display;
	defined $display_type or $display_type = $fx_cache->{registry}->[$i]->{display};
	logpkg('debug', "display type: $display_type");
	return if $display_type eq q(hidden);


	logpkg('debug', "to: ", $fx_cache->{registry}->[$i]->{params}->[$p]->{end}) ;
	logpkg('debug', "p: $p code: $code");
	logpkg('debug', "is_log_scale: ".is_log_scale($i,$p));

	# set display type to individually specified value if it exists
	# otherwise to the default for the controller class


	
	my $param = $fx_cache->{registry}->[$i]->{params}->[$p];
	# An unbounded parameter has no honest slider range.
	$display_type = 'field' if $display_type eq 'scale'
		and (not defined $param->{begin} or not defined $param->{end});

	if ($display_type eq 'scale') {
		my $frame = ($p{parent}->$*)->Frame;
		my ($from, $to) = @{$param}{qw(begin end)};
		my $logarithmic = is_log_scale($i, $p);
		# Round adjusted values below; integer/toggle hints use whole steps.
		my $step = ($param->{hint} // '') =~ /integer|toggled/i ? 1 : 0;
		my $variable = \$FX->{params}->[$p];
		my $value_display = $frame->Label(
			-text => scale_display_value($param, $FX->params->[$p]), -width => 7);
		my $last_position;
		if ($logarithmic) {
			# A positive floor is a slider choice, not a plugin bound/default.
			my $floor = $from > 0 ? $from : ($to > 0.0001 ? 0.0001 : $to / 1000);
			($from, $to) = (log($floor), log($to));
			$step = 0; # Tk continuous resolution; do not round logarithms.
			my $value = $FX->params->[$p];
			$value = $floor unless defined $value and $value > $floor;
			$last_position = log($value);
			$last_position = $to if $last_position > $to;
			$FX->{params_log}->[$p] = $last_position;
			$variable = \$FX->{params_log}->[$p];
		}
		my $controller = $frame->Scale(
			-variable => $variable,
			-orient => 'horizontal',
			-from => $from, -to => $to, -resolution => $step,
			# Keep slider coordinates precise, especially logarithmic positions.
			-digits => 17, -showvalue => 0,
			-width => 12,
			-length => $p{length} ? $p{length} : 100,
			-command => sub {
				if ($logarithmic) {
					my $position = $FX->{params_log}->[$p];
					# Initializing a slider must not replace an exact zero or
					# an out-of-range value with the slider's visual endpoint.
					return if abs($position - $last_position) < 1e-12;
					$last_position = $position;
					$FX->params->[$p] = exp($position);
				}
				# Round in plugin units, after converting logarithmic positions.
				$FX->params->[$p] = 0 + sprintf('%.3g', $FX->params->[$p])
					unless $step;
				# Rounding near an endpoint must stay within the plugin bounds.
				$FX->params->[$p] = $param->{begin}
					if $FX->params->[$p] < $param->{begin};
				$FX->params->[$p] = $param->{end}
					if $FX->params->[$p] > $param->{end};
				$value_display->configure(
					-text => scale_display_value($param, $FX->params->[$p]));
				::update_ecasound_effect($id, $p, $FX->params->[$p]);
			},
			-state => $FX->is_read_only($p) ? 'disabled' : 'normal',
		);
		$value_display->grid($controller);
		return $frame;
	}

	elsif ($display_type eq q(field) ){ 

	 	# then return field type controller widget

		return ($p{parent}->$*)->Entry(
			-textvariable =>\$FX->params->[$p],
			-width => 6,
	#		-command => sub { ::update_ecasound_effect($id, $p, $FX->params->[$p]) },
			# doesn't work with Entry widget
			);	

	}
	else { croak "missing or unexpected display type: $display_type" }

}

# Match the precision used for manual slider adjustments.
sub scale_display_value ($param, $value) {
	return '' unless defined $value;
	return int($value) if ($param->{hint} // '') =~ /integer|toggled/i;
	sprintf('%.3g', $value)
}

sub is_log_scale {
	my ($i, $p) = @_;
	my $param = $fx_cache->{registry}->[$i]->{params}->[$p];
	# Negative ranges and discrete controls cannot use this log mapping.
	($param->{hint} // '') =~ /logarithm/
		and ($param->{hint} // '') !~ /integer|toggled/i
		and defined $param->{begin} and $param->{begin} >= 0
		and defined $param->{end} and $param->{end} > $param->{begin}
}
sub resolution {
	my ($i, $p) = @_;
	my $res = $fx_cache->{registry}->[$i]->{params}->[$p]->{resolution};
	return $res if $res;
	my $end = $fx_cache->{registry}->[$i]->{params}->[$p]->{end};
	my $beg = $fx_cache->{registry}->[$i]->{params}->[$p]->{begin};
	return 1 if abs($end - $beg) > 30;
	return abs($end - $beg)/100
}

sub arm_mark_toggle { 
	if ($gui->{_markers_armed}) {
		$gui->{_markers_armed} = 0;
		$gui->{mark_remove}->configure( -background => $gui->{_nama_palette}->{OffBackground});
	 } else{
		$gui->{_markers_armed} = 1;
		$gui->{mark_remove}->configure( -background => $gui->{_nama_palette}->{MarkArmed});
	}
}
sub marker ($ui, $mark) { $ui->refresh_marks }

sub refresh_marks ($ui) {
	# Constructors also run before the GUI is ready, and during restore.
	if (my $frame = $gui->{mark_frame}) {
		if (Tk::Exists($frame)) {
			for my $button (values %{ $gui->{marks} // {} }) {
				$button->destroy if Tk::Exists($button);
			}
			$gui->{marks} = {};
			for my $mark (::Mark::all()) {
				my $time = $mark->time;
				next unless defined $time;
				$gui->{marks}{$mark} = $frame->Button(
					-text => join(' ', colonize(int $time), $mark->name // ''),
					-background => $gui->{_nama_palette}->{OffBackground},
					-command => sub { ::mark($mark) },
				)->pack(-side => 'left');
			}
		}
	}
	refresh_waveform_marks();
}

sub restore_time_marks ($ui) {
	$ui->refresh_marks;
	$gui->{seek_unit}->configure(-text => $gui->{_seek_unit} == 1 ? 'Sec' : 'Min')
		if $gui->{seek_unit};
}

sub refresh_waveform_marks {
	my $canvas = $gui->{waveform_canvas} or return;
	return unless Tk::Exists($canvas);
	$canvas->delete('waveform-marks');
	return unless $config->{display_waveform};
	my $pps = $config->{waveform_pixels_per_second};
	return unless defined $pps and $pps > 0;
	my $height = $config->{waveform_canvas_y};
	# Spread coincident lines in timeline order: ends, ordinary marks, starts.
	# Leave isolated lines exactly at their project-time position.
	my %at_time;
	for my $mark (::Mark::all()) {
		my $time = $mark->time;
		next unless defined $time and $time >= 0;
		push $at_time{$time}->@*, $mark;
	}
	my %offset;
	my $rank = sub ($mark) {
		return 1 unless $mark isa '::ClipMark';
		return $mark->clip_start ? 2 : 0;
	};
	for my $group (values %at_time) {
		my @ordered = sort { $rank->($a) <=> $rank->($b)
			|| $a->name cmp $b->name } $group->@*;
		for my $i (0 .. $#ordered) {
			# Two-pixel lines touch without covering one another. At zero,
			# shift the whole group right to keep every line visible.
			my $left = $ordered[0]->time * $pps - $#ordered;
			my $shift = $left < 1 && @ordered > 1 ? 1 - $left : 0;
			$offset{$ordered[$i]} = 2 * $i - $#ordered + $shift;
		}
	}
	my $label_height = $canvas->fontMetrics(
		$canvas->itemcget($canvas->createText(0, 0, -text => '',
			-tags => 'waveform-mark-font'), '-font'), '-linespace');
	$canvas->delete('waveform-mark-font');
	for my $mark (::Mark::all()) {
		my $time = $mark->time;
		next unless defined $time and $time >= 0;
		my ($color, $label) = ('blue', $mark->name // '');
		if ($mark isa '::ClipMark') {
			$color = $mark->clip_start ? 'green' : 'black';
			$label = $mark->clip_name;
		}
		# Waveform and cursor use project time, not offset-run engine time.
		my $x = $time * $pps + $offset{$mark};
		my $label_y = 4 + (($mark isa '::ClipMark' && $mark->clip_end)
			? $label_height + 2 : 0);
		$canvas->createLine($x, 0, $x, $height,
			-fill => $color, -width => 2, -tags => 'waveform-marks');
		$canvas->createText($x + 4, $label_y,
			-text => $label, -fill => $color, -anchor => 'nw',
			-tags => 'waveform-marks');
	}
	# Scrolled->raise is a window operation; use the underlying Canvas.
	$canvas->Subwidget('scrolled')->raise('playback-indicator');
}

sub destroy_marker {
	my $ui = shift;
	my $mark = shift;
	my $button = delete $gui->{marks}->{$mark};
	$button->destroy if $button;
}

sub setup_playback_indicator {
	my $ui = shift;
	stop_event('update_cursor');
	update_indicator();
	start_event(update_cursor => timer(0, 0.1, \&update_indicator));
} 	

sub update_indicator {
    update_indicator_at(::current_timeline_position());
}
sub update_indicator_at {
    my $pos = shift;
	my $xpos = int( $pos * $config->{waveform_pixels_per_second} );
	my @indicator = $gui->{waveform_canvas}->find('withtag', 'playback-indicator');
	if (@indicator) {
		$gui->{waveform_canvas}->coords(
			$indicator[0], $xpos, 0, $xpos, $config->{waveform_canvas_y});
	}
	else {
		$gui->{waveform_canvas}->createLine(
			$xpos,0,
			$xpos,$config->{waveform_canvas_y},
			-fill => '#ffff00', # bright yellow
			-width => 1,
			-tags => 'playback-indicator'
		);
	}

	$gui->{waveform_canvas}->Subwidget('scrolled')->raise('playback-indicator');

	my $scrollregion = $gui->{waveform_canvas}->cget('-scrollregion');
	my @scrollregion = ref $scrollregion eq 'ARRAY'
		? @$scrollregion
		: split(' ', $scrollregion);
	my $scroll_width = $scrollregion[2] - $scrollregion[0];
	return unless $scroll_width > 0;

	my ($left_fraction, $right_fraction) = $gui->{waveform_canvas}->xview;
	my $left = $scrollregion[0] + $left_fraction * $scroll_width;
	my $right = $scrollregion[0] + $right_fraction * $scroll_width;
	return if $xpos >= $left && $xpos <= $right;

	my $viewport_width = $right - $left;
	my $new_left = $xpos < $left ? $xpos : $xpos - $viewport_width;
	my $new_fraction = ($new_left - $scrollregion[0]) / $scroll_width;
	$new_fraction = 0 if $new_fraction < 0;
	$new_fraction = 1 if $new_fraction > 1;
	$gui->{waveform_canvas}->xviewMoveto($new_fraction);
}

sub get_saved_colors {
	logsub((caller(0))[3]);

	# aliases
	
	$gui->{_old_bg} = $gui->{_palette}{mw}{background};
	$gui->{_old_abg} = $gui->{_palette}{mw}{activeBackground};
	$gui->{_old_bg} //= '#d915cc1bc3cf';
	#print "pb: $gui->{_palette}{mw}{background}\n";


	my $pal = $file->gui_palette;
	$pal .= '.json' unless $pal =~ /\.json$/;
	logpkg('debug',"pal $pal");
	$pal = -f $pal 
			? path($pal)->slurp_utf8
			: get_data_section('default_palette_json');
	my $ref = decode($pal, 'json');
	#say "palette file",json_out($ref);

	assign_singletons({ data => $ref });
	
	$gui->{_old_abg} = $gui->{_palette}->{mw}{activeBackground};
	$gui->{_old_abg} = $gui->{project_head}->cget('-activebackground') unless $gui->{_old_abg};
	#print "1palette: \n", json_out( $gui->{_palette} );
	#print "\n1namapalette: \n", json_out($gui->{_nama_palette});
	my %setformat;
	map{ $setformat{$_} = $gui->{_palette}->{mw}{$_} if $gui->{_palette}->{mw}{$_}  } 
		keys $gui->{_palette}->{mw}->%*;	
	#print "\nsetformat: \n", json_out(\%setformat);
	$gui->{main_window}->setPalette( %setformat );
}
sub colorset {
	my ($widgetid, $field) = @_;
	sub { 
			my $widget = $widgetid eq 'mw' ? $gui->{main_window} : $gui->{$widgetid};
			#print "ancestor: $widgetid\n";
			my $new_color = colorchooser($field,$widget->cget("-$field"));
			if( defined $new_color ){
				
				# install color in palette listing
				$gui->{_palette}->{$widgetid}{$field} = $new_color;

				# set the color
				my @fields =  ($field => $new_color);
				push (@fields, 'background', $widget->cget('-background'))
					unless $field eq 'background';
				#print "fields: @fields\n";
				$widget->setPalette( @fields );
			}
 	};
}

sub namaset {
	my ($field) = @_;
	sub { 	
			#print "f: $field np: $gui->{_nama_palette}->{$field}\n";
			my $color = colorchooser($field,$gui->{_nama_palette}->{$field});
			if ($color){ 
				# install color in palette listing
				$gui->{_nama_palette}->{$field} = $color;

				# set those objects who are not
				# handled by refresh
	*rec = \$gui->{_nama_palette}->{RecBackground};
	*mon = \$gui->{_nama_palette}->{MonBackground};
	*off = \$gui->{_nama_palette}->{OffBackground};

				$gui->{clock}->configure(
					-background => $gui->{_nama_palette}->{ClockBackground},
					-foreground => $gui->{_nama_palette}->{ClockForeground},
				);
				$gui->{group_label}->configure(
					-background => $gui->{_nama_palette}->{GroupBackground},
					-foreground => $gui->{_nama_palette}->{GroupForeground},
				);
				refresh();
			}
	}

}

sub colorchooser { 
	logsub((caller(0))[3]);
	my ($field, $initialcolor) = @_;
	logpkg('debug', "field: $field, initial color: $initialcolor");
	my $new_color = $gui->{main_window}->chooseColor(
							-title => $field,
							-initialcolor => $initialcolor,
							);
	#print "new color: $new_color\n";
	$new_color;
}
sub init_palettefields {
	$gui->{_palette_fields}->@* = qw[ 
		foreground
		background
		activeForeground
		activeBackground
		selectForeground
		selectBackground
		selectColor
		highlightColor
		highlightBackground
		disabledForeground
		insertBackground
		troughColor
	];

	$gui->{_nama_fields}->@* = qw [
		RecForeground
		RecBackground
		MonForeground
		MonBackground
		OffForeground
		OffBackground
		ClockForeground
		ClockBackground
		Capture
		Play
		Mixdown
		GroupForeground
		GroupBackground
		SendForeground
		SendBackground
		SourceForeground
		SourceBackground
		Mute
		MarkArmed
	];
}

sub save_palette {
 	serialize (
 		file => $file->gui_palette,
		format => 'json',
 		vars => [ qw( $gui->{_palette} $gui->{_nama_palette} ) ],
 		class => '::')
}

### end
