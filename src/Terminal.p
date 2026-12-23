# ----------- Terminal related subroutines ---------

package ::;
[% qx(cat ./perl_version) %]
no warnings 'uninitialized';
use Carp;
use ::Globals qw(:singletons $this_bus $this_track $text);
use ::Log qw(logpkg logsub emit_output set_output_sink);
use ::StepSize qw(
	next_parameter_stepsize
	previous_parameter_stepsize
	next_time_stepsize
	previous_time_stepsize
	format_time_stepsize
);
use Data::Dumper::Concise;
use IO::Async::Signal;
use IO::Async::Timer::Periodic;
use Tickit::Utils qw(textwidth substrwidth);
use List::MoreUtils qw(first_index);
use File::Basename qw(fileparse);
use File::Temp qw(tempfile);
use Text::Tabs qw(expand);
$Text::Tabs::tabstop = 4;

#use DDP;



=begin comment

widget tree:

tickit
	term
rootwin
	vbox
		scroller
			item
			item
    entry

=end comment

=cut

{
my ($rootwin, $vbox, $tickit, $term, $scroller, $entry, $sigint);
my ($entry_item, $entrywin, $scrollerwin, $scroller_geom_ev);
my ($entry_widget_present, $terminal_view_lines, $terminal_page_floor_lines);
$text->{loop} = IO::Async::Loop->new;

sub initialize_terminal {
	$vbox =	Tickit::Widget::VBox->new; 
	$scroller = Tickit::Widget::Scroller->new;
	$text->{tickit}  = $tickit  = Tickit::Async->new( root => $vbox);

	# Nama owns the IO::Async loop.  Attach Tickit
	# explicitly so the text and graphical interfaces both
	# service the same loop rather than allowing
	# Tickit::Async to create one implicitly.

	$text->{loop}->add($tickit);
	$sigint = IO::Async::Signal->new(
		name       => 'INT',
		on_receipt => sub { cleanup_exit() },
	);
	$text->{loop}->add($sigint);
	$text->{term}    = $term    = $tickit->term;
	$text->{rootwin} = $rootwin = $tickit->rootwin;
	# The Entry window may be hidden while browsing scrollback. Catch text
	# before Tickit dispatches it to windows, then restore Entry and insert it.
	$term->bind_event(key => Tickit::BIND_FIRST(), sub ($, $, $key, @) {
		if ($key->type eq 'key' and $key->str eq 'C-z') {
			suspend();
			return 1;
		}
		resume_entry_from_scrollback($key);
	});
	my $lines = $term->lines;
	$vbox->add($scroller, valign => 'top', force_size => $lines - 1); 

	$entry_item = ::TerminalEntryItem->new(
		on_render => \&position_entry_widget,
	);
	$scroller->set_on_scrolled(sub { position_entry_widget() });
}

sub finish_terminal_startup {
	$vbox->set_window($rootwin) if $ui->isa('::Graphical');
	create_entry_widget();
	setup_key_bindings();
	$tickit->later(\&install_entry_item);
}

sub install_tk_tickit_bridge {
	can_load(modules => { '::TkTickitBridge' => undef })
		or croak 'Unable to load TkTickitBridge';
	$text->{tk_tickit_bridge} = ::TkTickitBridge->new(
		widget => $gui->{main_window},
		term   => $term,
	)->install;
}

sub create_entry_widget {

	my $prompt = prompt();
	my $do_command = sub { my ( $self, $line ) = @_; 
							add_scroller_item($line); 
							process_line(substr($line, $self->editable_from));
							show_prompt();
						}; 

	$text->{entry} = $entry = Tickit::Widget::Entry->new( 
		text          => $prompt,
		position      => length($prompt),
		editable_from => length($prompt),
		on_enter      => $do_command,
	);

	show_prompt();
}

sub install_entry_item {
	return if $entry_widget_present;

	unless ($scroller->window) {
		$tickit->later(\&install_entry_item);
		return;
	}

	$scroller->push($entry_item);
	$entry_widget_present = 1;
	set_output_sink(sub ($message) {
		$tickit->later(sub { add_scroller_item($message) });
	});
	$scroller->scroll_to_bottom;
	position_entry_widget();
}

sub display_fatal_error ($error) {
	die $error unless $term and $rootwin;
	# Startup may fail before the UI loop has attached and laid out the widgets.
	$vbox->set_window($rootwin) unless $vbox->window;
	$rootwin->flush;
	install_entry_item();
	# Shutdown cannot wait for the normal deferred output callback.
	set_output_sink(sub ($message) { add_scroller_item($message) });
	notify($error);
	$rootwin->flush; # Render now; cleanup_exit already flushes the terminal.
}

sub position_entry_widget {
	return unless $entry_widget_present;

	my $parent = $scroller->window or return;

	if (!defined $scrollerwin or "$scrollerwin" ne "$parent") {
		if (defined $scrollerwin and defined $scroller_geom_ev) {
			$scrollerwin->unbind_event_id($scroller_geom_ev);
		}
		if (defined $entrywin) {
			$entry->set_window(undef);
			$entrywin->close if $entrywin->can('close');
			undef $entrywin;
		}

		$scrollerwin = $parent;
		$scroller_geom_ev = $scrollerwin->bind_event(
			geomchange => sub { position_entry_widget() },
		);
	}

	my ($line, $offscreen) = $scroller->item2line($entry_item, 0, 1);
	if (!defined $line or defined $offscreen) {
		$entrywin->hide if defined $entrywin and $entrywin->is_visible;
		return;
	}

	if (!defined $entrywin) {
		$entrywin = $scrollerwin->make_float(
			$line, 0, 1, $scrollerwin->cols,
		);
		$entry->set_window($entrywin);
		$entry->take_focus;
		return;
	}

	my $was_visible = $entrywin->is_visible;
	$entrywin->change_geometry($line, 0, 1, $scrollerwin->cols);
	unless ($was_visible) {
		$entrywin->show;
		$entry->take_focus;
	}
}
sub reset_terminal_view {
	return unless $entry_widget_present and defined $entry_item;

	# Keep every item as scrollback, but show only the final entry line.  New
	# input and output expand this viewport until it again fills the terminal.
	$terminal_view_lines = 1;
	undef $terminal_page_floor_lines;
	$vbox->set_child_opts($scroller, force_size => $terminal_view_lines);
	$scroller->scroll_to_bottom;
	position_entry_widget();
	$entry->take_focus;
}

sub terminal_max_view_lines {
	$term->lines - 2;
}

sub scroll_to_bottom { $scroller->scroll_to_bottom if defined $scroller}

sub resume_entry_from_scrollback ($key) {
	return 0 unless $entry_widget_present and defined $entry;
	return 0 unless $key->type eq 'text' and $scroller->lines_below;

	$scroller->scroll_to_bottom;
	position_entry_widget();
	$entry->take_focus;
	$entry->on_text($key->str);
	return 1; # Already inserted; do not dispatch the same character again.
}

sub finish_terminal_page_resize {
	# VBox applies child geometry on its next layout pass.  Keep the live end
	# bottom-aligned so growth reveals older lines above and shrinkage removes
	# those same lines in reverse order.
	$tickit->later(sub {
		return unless $entry_widget_present;
		$scroller->scroll_to_bottom;
		position_entry_widget();
		$entry->take_focus;
	});
}

sub page_terminal_view ($direction) {
	my $page_lines = terminal_max_view_lines();

	# Move one full terminal screen per keypress.
	unless (defined $terminal_view_lines) {
		$scroller->scroll($direction * $page_lines);
		return;
	}

	if ($direction < 0 and $terminal_view_lines < terminal_max_view_lines()) {
		$terminal_page_floor_lines //= $terminal_view_lines;
		$terminal_view_lines += $page_lines;
		$terminal_view_lines = terminal_max_view_lines()
			if $terminal_view_lines > terminal_max_view_lines();
		$vbox->set_child_opts($scroller, force_size => $terminal_view_lines);
		finish_terminal_page_resize();
		return;
	}

	# At full height, continue through older history using native scrolling.
	# PageDown first returns to the live bottom, then reverses viewport growth.
	if ($direction > 0 and $scroller->lines_below) {
		$scroller->scroll($page_lines);
		return;
	}
	if ($direction > 0
		and defined $terminal_page_floor_lines
		and $terminal_view_lines > $terminal_page_floor_lines) {
		$terminal_view_lines -= $page_lines;
		$terminal_view_lines = $terminal_page_floor_lines
			if $terminal_view_lines < $terminal_page_floor_lines;
		$vbox->set_child_opts($scroller, force_size => $terminal_view_lines);
		finish_terminal_page_resize();
		return;
	}

	$scroller->scroll($direction * $page_lines);
}

sub grow_terminal_view ($item) {
	return unless defined $terminal_view_lines;

	my $width = $scroller->window ? $scroller->window->cols : $term->cols;
	my $added_lines = $item->height_for_width($width || 1);
	my $max_lines = $term->lines - 2;
	$terminal_view_lines += $added_lines;
	$terminal_view_lines = $max_lines if $terminal_view_lines >= $max_lines;
	$vbox->set_child_opts($scroller, force_size => $terminal_view_lines);
	undef $terminal_view_lines if $terminal_view_lines == $max_lines;
}

sub setup_key_bindings {

	my $completion_engine = Tickit::Widget::Entry::Plugin::Completion->apply(     $entry,
		gen_words => \&gen_words, 
		use_popup => 0, 
		ignore_case => 1); 

	my $toggle_transport = sub {
		if ( $config->{press_space_to_start}
				and $entry->position == $entry->editable_from
				) 
		{ toggle_transport() }
		else { $entry->on_text(' ') }
	};

	my $delete_to_end_of_line = sub {
		my ($widget) = @_;
		$widget->text_delete($widget->position, length($widget->text));
	};

	$text->{entry_bindings} = {

    ' '			=> $toggle_transport,
	'Up' 		=> \&previous_command, 
	'Down'		=> \&next_command, 
	'C-k'		=> $delete_to_end_of_line,
	'C-c'       => \&cleanup_exit,
	'C-l'       => \&reset_terminal_view,
	'PageUp'    => sub { page_terminal_view(-1) },
	'PageDown'  => sub { page_terminal_view(+1) },
	'C-z'		=> \&suspend,
	 user_hotkeys(),
    Escape => sub {
        if (edit_marking_active()) { cancel_edit_marking() }
        else {
            my %bindings = user_hotkeys();
            $bindings{Escape}->() if $bindings{Escape};
        }
    },
};

	$entry->bind_keys( $text->{entry_bindings}->%*	); 
	$entry->bind_keys(
		Tab => sub {
			$entry->text_splice($entry->position, 0, ' ')
				if command() =~ /^\s*(?:load|load-project|link|link-track)$/;
			my $completing_project =
				command() =~ /^\s*(?:load|load-project|link|link-track)\s+$/;
			$completion_engine->key_complete($completing_project);
		},
	);

}
sub user_hotkeys {
	my $mappings = $config->{hotkeys}->{user};
	return unless defined $mappings;
	no strict 'refs';
	map{ 
		my $key = $_;
		my $action = $mappings->{$_};
		$key => 
			$action =~ /\W/ # matches non-word character
				? eval "sub { $action }"
				: sub { &{$action}() }
	} keys $mappings->%*
	#map{ $_ => eval '\&'. $mappings->{$_} } keys $mappings->%*
}
	

sub disable_entry_bindings {
	$entry->bind_keys( map {$_, undef} keys $text->{entry_bindings}->%* );
	
}

sub suspend
{
	$term->pause;
	# Suspend the entire foreground job, including any audio-engine children.
	# Stopping only Nama leaves those children running, so the shell does not
	# regain control until the terminal sends a second stop signal.
	kill STOP => 0;
	$term->resume;

	# Commands run by the shell while Nama is stopped may have changed any part
	# of the terminal.  Tickit still has the old screen contents in its damage
	# model, so invalidate the whole window after fg instead of waiting for a
	# focus or resize event to happen to repaint it.
	$rootwin->expose;
}

sub set_entry_prompt ($target, $prompt, $input) {
	my $line = $prompt.$input;
	$target->set_text($line);
	$target->set_editable_from(length $prompt);
	$target->set_position(length $line);
}

sub show_prompt {
	set_entry_prompt($entry, prompt(), q());
}

sub terminal_print (@text) {
	my $output = join q(), map { defined $_ ? $_ : q() } @text;
	emit_output($output, \*STDOUT);
}

sub notify (@text) {
	my $output = join q(), map { defined $_ ? $_ : q() } @text;
	$output .= "\n" unless $output =~ /\n\z/;
	terminal_print($output);
}

sub terminal_warn (@text) {
	my $output = join q(), map { defined $_ ? $_ : q() } @text;
	emit_output($output, \*STDERR);
}
 
sub add_scroller_item (@text) {
	return unless defined $scroller;
	my $output = join q(), map { defined $_ ? $_ : q() } @text;
	$output =~ s/\n\z//;

	if ($entry_widget_present) {
		# Suppress pop's reverse scroll; restored when this block ends.
		local *Tickit::Widget::Scroller::scroll = sub {};
		$scroller->pop(1);
		$entry_widget_present = 0;
	}
		# Tickit's text measurement and rendering do not accept literal tabs.
		my $output_item = Tickit::Widget::Scroller::Item::Text->new(expand($output));
		$scroller->push($output_item);
		grow_terminal_view($output_item);
	if (defined $entry_item and $scroller->window) {
		$scroller->push($entry_item);
		$entry_widget_present = 1;
	}
	$scroller->scroll_to_bottom;
	position_entry_widget();
}

sub prompt_for_text ($message, $on_done = undef) {
	$ui->prompt_for_text($message, $on_done)
}

sub prompt_yn ($message, $default, $on_done = undef) {
	$ui->prompt_yn($message, $default, $on_done)
}

sub prompt_default_answer ($default) {
	return 1 if $default =~ /^(?:1|y|yes)$/i;
	return 0 if $default =~ /^(?:0|n|no)$/i;
	croak "prompt default must be yes or no";
}

sub terminal_prompt_for_text ($message, $on_done = undef) {
	my ($answer, $done);
	my $command_entry = $entry;
	my $prompt_length = length $message;
	my $prompt_entry = Tickit::Widget::Entry->new(
		text          => $message,
		position      => $prompt_length,
		editable_from => $prompt_length,
	);
	my $finish = sub ($cancelled) {
		return if $done;
		my $line = $prompt_entry->text;
		$answer = $cancelled ? undef : substr($line, $prompt_length);
		$done = 1;
		$prompt_entry->bind_keys(Enter => undef, Escape => undef);
		$prompt_entry->set_window(undef);
		$text->{entry} = $entry = $command_entry;
		$command_entry->set_window($entrywin);
		add_scroller_item($cancelled ? "$line^X" : $line);
		show_prompt();
		$command_entry->take_focus;
		$on_done->($answer) if $on_done;
	};
	$command_entry->set_window(undef);
	$text->{entry} = $entry = $prompt_entry;
	$prompt_entry->set_window($entrywin);
	$prompt_entry->bind_keys(
		Enter =>  sub { $finish->(0) },
		Escape => sub { $finish->(1) },
	);
	$prompt_entry->take_focus;
	return if $on_done;
	$text->{loop}->loop_once until $done;
	return $answer;
}

sub prompt {
	logsub((caller(0))[3]);
	join ' ', 'nama', git_branch_display(), bus_track_display(), ($mode->{command_mode} eq 'midi' ? 'M' : $mode->{command_mode} eq 'rtmidi' ? 'R' : ''). '> ';
}

sub terminal_prompt_yn ($message, $default, $on_done = undef) {
	my $default_answer = prompt_default_answer($default);
	my $choices = $default_answer ? '[y]/n' : 'y/[n]';
	my $answer;
	my $command_entry = $entry;
	set_entry_prompt($command_entry, "$message $choices", q());
	my $set_answer = sub ($value) {
		return if defined $answer;
		$answer = $value;
		$command_entry->bind_keys(
			y => undef, Y => undef, n => undef, N => undef,
			Enter => 'key_enter_line',
		);
		add_scroller_item("$message $choices ".($answer ? 'y' : 'n'));
		show_prompt();
		$command_entry->take_focus;
		$on_done->($answer) if $on_done;
	};
	$command_entry->bind_keys(
		y => sub { $set_answer->(1) },
		Y => sub { $set_answer->(1) },
		n => sub { $set_answer->(0) },
		N => sub { $set_answer->(0) },
		Enter => sub { $set_answer->($default_answer) },
	);
	$command_entry->take_focus;
	return if $on_done;
	$text->{loop}->loop_once while !defined $answer;
	return $answer;
}

sub next_command {
	$text->{command_index}++ unless $text->{command_index} == scalar $text->{command_history}->@*;
	print_command();
}
sub previous_command {
	$text->{command_index}-- unless $text->{command_index} == 0;
	print_command();
}
sub print_command {
	my $prompt = prompt();
	set_entry_prompt(
		$entry,
		$prompt,
		$text->{command_history}->[$text->{command_index}],
	);
}

 
sub command {
	substr( $entry->text, $entry->editable_from )
}


# bottom line status bar for hot key modes

{
my ($popup, $expose_ev, $key_ev, $status, $hotkeys_active, $status_timer);
sub enable_hotkeys {
	return unless defined $mode->{hotkeys};
	popup() unless defined $popup;
	set_popup_text(status_bar($mode->{hotkeys}));
	bind_hotkey_keys();
	$hotkeys_active = 1;
	$popup->take_focus;
	start_status_bar_clock();
}
sub disable_hotkeys {
	if (defined $popup and defined $key_ev) {
		$popup->unbind_event_id($key_ev);
		undef $key_ev;
	}
	$hotkeys_active = 0;
	$entry->take_focus;
}
sub toggle_hotkeys { $hotkeys_active ? disable_hotkeys() : enable_hotkeys() }
sub hotkeys_active { !!$hotkeys_active }

sub bind_hotkey_keys {
	return if defined $key_ev;
	$key_ev = $popup->bind_event(
		key => sub ( $rootwin, $, $info, @ ) { process_keystrokes($info) },
	);
}

sub popup {
	my ($top, $left, $lines, $cols) = ($text->{rootwin}->lines - 1, 0, 1, $text->{rootwin}->cols); 
	
   $text->{popup} = $popup = $rootwin->make_popup($top, $left, $lines, $cols);

	$popup->pen->chattrs({ bg => 'yellow', fg => 'black' });

	$status = status_bar($mode->{hotkeys});
	$popup->take_focus;

	# We use expose event to update text, because event
	# provides render buffer. 
	$expose_ev = $popup->bind_event( expose => sub ( $win, $, $info, @ ) {
    	 my $rb = $info->rb;
         $rb->goto(0, 0 );
         $rb->erase_to( $rootwin->cols );
         $rb->text_at( 0,0,$status, $popup->pen);
    });
	bind_hotkey_keys();
   $popup->take_focus;
   $popup->show;

}

{
my $i = 0;
sub process_keystrokes ($info) {
	$i++;
	my $str = $info->str;
    if ($str eq 'Escape' and edit_marking_active()) {
        cancel_edit_marking(); return 1;
    }
    my $hotkey_mode = $mode->{hotkeys};
	my $action = $config->{hotkeys}->{$hotkey_mode}->{$str};
	if (defined $action){
		no strict 'refs';
		$action =~ /\W/ 
			? eval $action
			: &$action();	
		set_popup_text(status_bar($mode->{hotkeys})) if $hotkeys_active;
	}
	else {
		# throw("$str: no binding found in $hotkey_mode hotkey mode.");
	}
	return 1
}
}

sub set_popup_text ($str) { 
		return if not defined $popup; 
		$status = $str; 
		$popup->expose 
}

sub refresh_status_bar {
	return unless defined $popup and $this_track;
	set_popup_text(status_bar($mode->{hotkeys}));
}

sub start_status_bar_clock {
	unless (defined $popup
		and ($mode->{hotkeys} // q()) =~ /\A(?:jump|bump)\z/
		and $this_engine->running()) {
		stop_status_bar_clock();
		return;
	}
	return if defined $status_timer;
	$status_timer = IO::Async::Timer::Periodic->new(
		interval => 0.1,
		on_tick => \&refresh_status_bar,
	);
	$text->{loop}->add($status_timer);
	$status_timer->start;
}

sub stop_status_bar_clock {
	if (defined $status_timer) {
		$status_timer->stop;
		$text->{loop}->remove($status_timer);
		undef $status_timer;
	}
}

sub close_hotkey_popup {
	stop_status_bar_clock();
	if (defined $popup) {
		$popup->unbind_event_id($expose_ev) if defined $expose_ev;
		$popup->unbind_event_id($key_ev) if defined $key_ev;
		$popup->close;
	}
	undef $popup;
	undef $expose_ev;
	undef $key_ev;
	undef $status;
	undef $text->{popup};
	$hotkeys_active = 0;
}

sub set_effect_mode { set_hotkey_mode('effect') }
sub set_jump_mode   { set_hotkey_mode('jump')   }
sub set_bump_mode   { set_hotkey_mode('bump')   }

sub set_hotkey_mode ($m) {
	$m =~ /^(bump|jump|effect)$/ or die("illegal hotkey mode: $m");
	$mode->{hotkeys} = $m;
	enable_hotkeys();
}
sub stepsize {
	my $hotkey_mode = $mode->{hotkeys};
	if ($hotkey_mode eq 'effect') {
		return $project->{stepsize}->{this_op_id()}->[this_param()]
			//= $config->{initial_param_stepsize};
	}
	if ($hotkey_mode eq 'jump' or $hotkey_mode eq 'bump') {
		return $project->{stepsize}->{$hotkey_mode}
			//= $config->{"initial_${hotkey_mode}_stepsize"};
	}
	croak "No stepsize for hotkey mode '$hotkey_mode'";
}

sub set_stepsize ($stepsize) {
	my $hotkey_mode = $mode->{hotkeys};
	if ($hotkey_mode eq 'effect') {
		$project->{stepsize}->{this_op_id()}->[this_param()] = $stepsize;
		return;
	}
	if ($hotkey_mode eq 'jump' or $hotkey_mode eq 'bump') {
		$project->{stepsize}->{$hotkey_mode} = $stepsize;
		return;
	}
	croak "No stepsize for hotkey mode '$hotkey_mode'";
}

sub enter_stepsize {
	unless (hotkeys_active()
		and ($mode->{hotkeys} // q()) =~ /\A(?:effect|jump|bump)\z/) {
		throw('No hotkey mode is active.');
		return;
	}
	disable_hotkeys();
	my $input = prompt_for_text('Enter step size: ');
	enable_hotkeys();
	return unless defined $input;

	my $remaining = $input;
	my $value = $text->{parser}->value(\$remaining);
	unless (defined $value and $remaining =~ /\A\s*\z/) {
		throw("Invalid step size '$input': expected a value.");
		return;
	}
	set_stepsize($value);
}


#bump,  loop and stop
#bump, set to mark and start. 

sub activate_effect_hotkeys { set_hotkey_mode('effect') }

sub next_stepsize ($count = 1) {
	my $current = stepsize();
	my $next = $mode->{hotkeys} eq 'effect'
		? next_parameter_stepsize($current, $count)
		: next_time_stepsize($current, $count);
	set_stepsize($next);
}

sub previous_stepsize ($count = 1) {
	my $current = stepsize();
	my $previous = $mode->{hotkeys} eq 'effect'
		? previous_parameter_stepsize($current, $count)
		: previous_time_stepsize($current, $count);
	set_stepsize($previous);
}

} # popup 

} # tickit UI
BEGIN { $SIG{__WARN__} = \&filter_spurious_warnings }
sub filter_spurious_warnings {
	return if $_[0] =~ /ScrollBox/;
	terminal_warn(@_) 
}

sub end_of_list_sound { system( $config->{hotkey_beep} ) }

sub previous_track {
	my ($track) = grep { !$_->hide and $_->n < $this_track->n }
		reverse all_tracks();
	end_of_list_sound(), return unless $track;
	$this_track = $track;
}
sub next_track {
	my ($track) = grep { !$_->hide and $_->n > $this_track->n }
		all_tracks();
	end_of_list_sound(), return unless $track;
	$this_track = $track;
}
sub previous_effect {
	my $op = $this_track->op;
	my $pos = $this_track->pos;
	end_of_list_sound(), return if $pos == 0;
	$pos--;
	set_current_op($this_track->ops->[$pos]);
}
sub next_effect {
	my $op = $this_track->op;
	my $pos = $this_track->pos;
	end_of_list_sound(),return if $pos == scalar $this_track->ops->@* - 1;
	$pos++;
	set_current_op($this_track->ops->[$pos]);
}
sub previous_param {
	my $param = $this_track->param;
	$param > 1  ? set_current_param($this_track->param - 1)
				: end_of_list_sound()
}
sub next_param {
	my $param = $this_track->param;
	$param < scalar fxn($this_track->op)->params->@*
		? $project->{current_param}->{$this_track->op}++ 
		: end_of_list_sound()
}

sub throw (@text) {
	logsub((caller(0))[3]);
	notify(@text)
}
sub pager {
	logsub((caller(0))[3]);
	my $output = join q(), map { defined $_ ? $_ : q() } @_;
	return unless length $output;
	# Retain every result in the scroller, including output viewed in less.
	notify($output);
	return if $ui isa '::Graphical'; # GUI output stays in the Tickit scroller.
	return unless $text->{term};

	my $width = $text->{term}->cols;
	my $lines = 0;
	# Count terminal rows, including wrapped and empty lines. Subtract one
	# before division so an exact-width line does not count an extra row.
	$lines += int(((length($_) || 1) - 1) / ($width || 1)) + 1
		for split /\n/, $output, -1;
	# Use the external pager only when output exceeds one screen.
	return if $lines <= $text->{term}->lines - 1;

	my ($fh, $filename) = tempfile(UNLINK => 1);
	print {$fh} $output;
	close $fh;

	$text->{term}->pause;
	system 'less', '-R', '--tabs=4', $filename;
	$text->{term}->resume;
	$text->{rootwin}->expose;
	$text->{term}->flush;
	$text->{entry}->take_focus;
}
1;
# command line processing routines

sub get_ecasound_iam_keywords {

	my %reserved = map{ $_,1 } qw(  forward
									fw
									getpos
									h
									help
									rewind
									quit
									q
									rw
									s
									setpos
									start
									stop
									t
									?	);
	
	$text->{iam}->%* = map{$_,1 } 
				grep{ ! $reserved{$_} } split /[\s,]/, ecasound_iam('int-cmd-list');
}
sub load_keywords {
	my @keywords = keys $text->{commands}->%*;
 	# complete hyphenated forms as well
 	my %hyphenated = map{my $h = $_; $h =~ s/_/-/g; $h => $_ }grep{ /_/ } @keywords;
	$text->{hyphenated_commands} = \%hyphenated;
	push @keywords, keys %hyphenated;
	push @keywords, keys $text->{shared_track_commands}->%*;
	# RtMidi uses the same conversion map, with its own completion list.
	my $rtmidi = rtmidi_commands();
	my @rtmidi_names = (keys %$rtmidi,
		map { split ' ', ($_->{short} // '') } values %$rtmidi);
	for my $name (grep { /_/ } @rtmidi_names) {
		(my $hyphenated = $name) =~ s/_/-/g;
		$text->{hyphenated_commands}->{$hyphenated} = $name;
	}
	push @keywords, keys $text->{iam}->%*;
	push @keywords, (keys $text->{midi_cmd}->%*) if $config->{use_midi};
	my %seen;
	# Silently ignore duplicate command names, which is the
	# case for *-register
	@keywords = grep { ! $seen{$_}++ } @keywords;
	$text->{keywords}    = [sort {$a cmp $b} @keywords ];
	$text->{autocomplete_keywords}->@* = grep { not /_/ } $text->{keywords}->@*;
	#$text->{executables} = executables(); # too many for our current algorithm
	$text->{project_list} = project_list();
	$text->{effects}     =  [sort {$a cmp $b} keys $fx_cache->{partial_label_to_full}->%*];
	my %seen_midi;
	$text->{midi_completion_keywords} = [
		sort
		grep { (length($_) >= 4 || ($text->{shared_track_commands}->{$_} && $text->{augmented_midish_command_list}->{$_})) && !$seen_midi{$_}++ }
		keys $text->{midi_command_names}->%*,
		keys $text->{augmented_midish_command_list}->%*
	];
}

sub project_list { 
	my $root = path(project_root());
	[ sort { $a cmp $b }
	 	map { $_-> basename } 
		grep { -d } 
		$root->children ]; 
}

sub gen_words {
	state $pwd = path(getcwd);
	my %args = @_;
	my $word = $args{word};
	my $entry = $args{entry};
	my $wordpos = $args{wordpos};
	my $plen = length $word;
	my $keywords = [];
	my $is_command;


	my ($command_mode) = effective_command_mode(command());

	if ($command_mode eq 'rtmidi')
	{
		my $commands = rtmidi_commands();
		my %seen;
		$keywords = [sort grep { !$seen{$_}++ } map { s/_/-/gr }
			keys %$commands,
			(map { split ' ', ($_->{short} // '') } values %$commands),
			keys $text->{rtmidi_shared_commands}->%*];
	}
	elsif ($command_mode eq 'midi')
	{
		$keywords = $text->{midi_completion_keywords};
	}
	elsif (command() =~ /^\s*(?:load|load-project|link|link-track) / )
	{
		$keywords = project_list();
	}

#	elsif (command() =~ /^! / )
#	{
#		$keywords = $text->{executables}
#	}

	### handle file paths - import command only

	elsif (command() =~ /do-script|imp(ort)?(-audio|-midi)? / ) # followed by a space
	{
	#notify("word: $word");

		## substitute environment variable 

		my ($var);
		if ( ($var) = $word =~ m[  \$ (\w+) $ ]x  and $ENV{$var}){
			#notify("var: $var");
			$pwd = path($ENV{$var});
			my $item = $pwd->stringify;
			if ($pwd->is_dir){
				$item =~ s(/*$)(/);
			}
			$entry->text_splice($wordpos, $plen, $item) ;
			return;
		}
		if ( $word eq '~' or $word =~ m(^~/) )
		{
			#say "got tilde";
			$word =~ s{~/?}{$ENV{HOME}/};
			$pwd = path($ENV{HOME});
			$entry->text_splice($wordpos, $plen, $word) ;
			return
		}
		my ($stub, $dir) =  fileparse($word);
		#notify("word: $word, dir: $dir, stub: $stub");

		$pwd = path($dir);

		if ( $word =~ m(/) )
		{
			@$keywords = sort { $a cmp $b } map { $_->stringify} $pwd->children;
			if ($stub =~ /\S/)
			{
				@$keywords = grep { m(  / $stub [^/]* $ )x } @$keywords;
			}
		}
		else {
			@$keywords = sort { $a cmp $b } map { $_->basename} $pwd->children;
			if ($stub =~ /\S/)
			{
				@$keywords = grep { /^$stub/ } @$keywords;
			}
		}
		map { path($_)->is_dir and s{$}{/} } @$keywords;
		#notify("found",scalar @$keywords , "files in this directory");
		#notify($_) for @$keywords; 
		
	}
	elsif ( command() =~ /^ \s* ! /x )
	{ 
	   	$keywords = $text->{executables};
	}
	elsif ( command() =~ / (afx) | (add.effect) /x )
	{ 
	   	$keywords = $text->{effects};
	}
	else { 
		$keywords = $text->{autocomplete_keywords} ;
		$is_command++;
	}

	#notify("found ".scalar @$keywords. " keywords");
	#notify($_) for @$keywords[0..10];
	my $first = undef;
	my $last = scalar @$keywords - 1;
	for (my $i = 0;      $i <= $last; $i++)  { $first = $i,     last if @$keywords[$i] =~ /^$word/i }
	return unless defined $first;
	for (my $i = $first; $i <= $last; $i++)  { $last  = $i - 1, last if @$keywords[$i] !~ /^$word/i }
	my @result = @$keywords[$first .. $last];
	return @result if @result == 1;

	# don't print if full paths;
	#unless (grep { m(/) } @result)
	#{
	 if (@result > 8) {
	 	notify("found", scalar @result, "matches");
	 	my $width = 2;
	 	for (@result) {
	 		$width = length($_) + 2 if length($_) + 2 > $width;
	 	}
	 	my $columns = int($text->{term}->cols / $width) || 1;
	 	my $rows = int((@result + $columns - 1) / $columns);
	 	for my $row (0 .. $rows - 1) {
	 		my @items = map $result[$row + $_ * $rows], 0 .. $columns - 1;
	 		pop @items while @items and not defined $items[-1];
	 		notify(join '', map { sprintf "%-*s", $width, $_ } @items);
	 	}
	 }
	 else {
	 	notify($_) for @result;
	 }
	 notify(' ');
	#}

	@result;
}
	
sub executables {
	# if starts with letter, return executables for that letter
	# if starts with ./ ../ ~/ / return the appropriate set of executables
	#my @path = "$ENV{HOME}/bin";
	my @path = split ':', $ENV{PATH};
	my @executables = ();
	for my $dir	(@path)
	{
		my $p = path($dir);
		push @executables, grep { -x $_ } map { $_->stringify} $p->children;
	}
	@executables = sort @executables;
	\@executables
}
# Name fields are [prefix, name, suffix]; only the name may be shortened.
sub format_status_fields (@fields) {
	@fields = map { ref $_ ? [@$_] : $_ } @fields;
	while (1) {
		my @parts = map { ref $_ ? join(q(), @$_) : $_ } @fields;
		my $line = join q( ), @parts;
		return $line if textwidth($line) <= 40;

		# The last feasible split needs the least padding on the first row.
		for my $split (reverse 1 .. $#parts) {
			my $left = join q( ), @parts[0 .. $split - 1];
			my $right = join q( ), @parts[$split .. $#parts];
			next if textwidth($left) >= 40 or textwidth($right) > 40;
			return $left . q( ) x (40 - textwidth($left)) . $right;
		}

		# Preserve labels and values; shorten the longest descriptive field.
		my @names = sort { textwidth($parts[$b]) <=> textwidth($parts[$a]) }
			grep { ref $fields[$_] and textwidth($fields[$_][1]) > 1 }
			0 .. $#fields;
		return 'Status values exceed two 40-cell rows' unless @names;
		my $name = \$fields[$names[0]][1];
		$$name = substrwidth($$name, 0, textwidth($$name) - 2) . "\x{2026}";
	}
}

sub status_bar {
	my $hotkey_mode = shift;
	my %bar = (effect => \&param_status_bar,
	           jump  => \&jump_status_bar,
	           bump  => \&jump_status_bar);
	return format_status_fields(
		($hotkey_mode eq 'effect' ? ([q(), $this_track->name, ' -']) : ()),
		$bar{$hotkey_mode}->(),
	);
}

sub param_status_bar {
	return 'effect: none selected' unless $this_track->op;
	my $effect = this_effect();
	return 'effect: not found' unless defined $effect;
	my @fields = (['effect ' . this_op_id() . ': ', $effect->fxname || '(unnamed)', q()]);
	return (@fields, 'no parameters') unless $effect->params->@*;
	my $param_pos = this_param() - 1;
	my $entry = $effect->about->{params}->[$param_pos];
	push @fields, [this_param() . '. ', $entry->{name} // 'Parameter',
		': ' . $effect->params->[$param_pos]];
	push @fields, $entry->{dir} eq 'output'
		? 'read-only' : 'Step: ' . ::Effect::param_stepsize();
	return @fields;
}

sub jump_status_bar {
	my $jump = $mode->{hotkeys} eq 'jump';
	my @fields = ('At ' . format_seconds_as_hms(::current_timeline_position()) . ',');
	push @fields, 'jump mode,' if $jump;
	if (defined $this_mark) {
		push @fields, [$jump ? 'mark ' : 'bumping mark ', $this_mark->name,
			q( ) . format_seconds_as_hms($this_mark->time) . ','];
	}
	else {
		push @fields, 'bump mode,' unless $jump;
		push @fields, 'no mark selected,';
	}
	push @fields, 'step ' . format_time_stepsize(stepsize());
	return @fields;
}
sub format_seconds_as_hms ($seconds) {
	my $tenths = int($seconds * 10 + 0.5);
	my $hours = int($tenths / 36000);
	my $minutes = int($tenths / 600) % 60;
	my $secs = int($tenths / 10) % 60;
	my $decimal = $tenths % 10;
	return $hours
		? sprintf('%d:%02d:%02d.%d', $hours, $minutes, $secs, $decimal)
		: sprintf('%d:%02d.%d', $minutes, $secs, $decimal);
}
sub clip_start_beep 	{ beep( $config->{beep}->{clip_start})}
sub clip_end_beep       { beep( $config->{beep}->{clip_end})}
sub command_error_beep 	{ beep( $config->{beep}->{command_error})}
sub end_of_list_beep    { beep( $config->{beep}->{end_of_list  })}

sub beep { 
	my $args = shift;
	my($freq, $duration, $vol_percent) = split ' ', $args;
	my $cmd;
	if ($config->{beep}->{command} eq 'beep') {
		$duration *= 1000; # convert to milliseconds 
		$duration //= 200;
		$cmd = "beep -f $freq -l $duration";
	} else {
		$vol_percent //= 10;
		my $output_device = ::IO::to_alsa_soundcard_device::device_id;
		$cmd = "ecasound -i:tone,sine,$freq,$duration -ea $vol_percent -o:$output_device 2>&1 > /dev/null";
	}
	system($cmd);
}
[% qx(cat ./perl_version) %]

# A Scroller item has no window of its own, so it cannot
# directly contain the command Entry widget.  This one-line
# item reserves the Entry's place in the Scroller; its
# render callback keeps a floating child window over that
# line.

package ::TerminalEntryItem;

sub new ($class, %args) {
	bless { on_render => $args{on_render} }, $class
}

sub height_for_width ($self, $width) { 1 }

sub render ($self, $rb, %args) {
	for my $line ($args{firstline} .. $args{lastline}) {
		$rb->goto($line, 0);
		$rb->erase_to($args{width});
	}
	$self->{on_render}->() if $self->{on_render};
}

1;
