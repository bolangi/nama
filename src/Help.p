# -------------------- Help ----------------------

package ::;
[% qx(cat ./perl_version) %]

{
no warnings 'uninitialized';
sub helpline {
	my ($cmd, $commands) = @_;
	$commands //= $text->{commands};
	my @out;
	push @out, "\nCommand: $cmd";
	push @out, "Shortcuts: $commands->{$cmd}->{short}"
			if $commands->{$cmd}->{short};
	push @out, "Category: $commands->{$cmd}->{type}";
	push @out, "Description: " . munge_help($commands->{$cmd}->{what});
	my $usage = "Usage: $cmd "; 
	$usage .= 		$commands->{$cmd}->{parameters}
				 if $commands->{$cmd}->{parameters} ne 'none' ;
	
	push @out, $usage;
	my $example =   $commands->{$cmd}->{example};
	if ($example){
		my $title .= 'Example:';
		my $eg = munge_help($example);
		# indent 4 spaces if multiline
		if ($eg =~ /\n/s){
			$eg =~ s(^)(    )g;
			$eg =~ s(\n)(\n    )g;
			$eg =~ s/\s*\n$//s;
			push @out, $title, $eg;
		}
		else {
			push @out, "$title $eg\n";
		}
	}
	# YAML block scalars and examples may carry trailing blank lines.
	# Each record starts and ends with one newline, so concatenated records
	# have exactly one blank line between them.
	@out = map { s/\s+\z//r } @out;
	join("\n", @out) . "\n";
		
}
	
sub munge_help ($text) {
	$text =~ s/(^\s*)!(\s*#)/$1 $2/mg;
	$text =~ s/(^\s*!)/#/mg;
	$text
}
}
sub helptopic ($i) {
	my $key = $help->{index}->{$i};
	format_help_topic($i, $key);
}

sub format_help_topic ($index, $key) {
	my $title = $help->{display}->[$index];
	my @output;
	push @output, "\n-- $help->{title}->[$index] --\n\n";
	push @output, $help->{topic}->{$key}, $/;
	@output
}

sub help ($name) {
	$name =~ s/-/_/g;  # help indices require underscores
	chomp $name;
	#print "seeking help for argument: $name\n";
	$text->{iam}->{$name} and notify(<<IAM);

$name is an Ecasound command.  See 'man ecasound-iam'.
IAM
	my @output;
	if ( $help->{topic}->{$name}){
		@output = helptopic($name);
	} elsif ( $name =~ /^(\d+)$/ ){
		@output = helptopic($name)
	} else {
		my %helped = (); 
		my @help = ();
		if ( $text->{commands}->{$name} ){
			push @help, helpline($name);
			$helped{$name}++
		}
		map
		{  
			my $cmd = $_ ;
			if ($cmd =~ /$name/ )
			{
				push @help, helpline($cmd) unless $helped{$cmd}
					or $cmd =~ /-/; # skip hyphenated command forms
									# which lack full help
				$helped{$cmd}++ ;
			}
			no warnings 'uninitialized';
			if ( ! $helped{$cmd} and
					grep{ /$name/ } split " ", $text->{commands}->{$cmd}->{short})
			{
				push @help, helpline($cmd) 
			}
		} keys $text->{commands}->%*;

		if ( @help ){ push @output, 
			qq("$name" matches the following commands:), @help;
		}
	}
	if (@output){
		map{ s/_/-/g } @output;
		::pager( @output ); 
	} else { throw("$name: no help found."); }
	
}
sub help_effect ($input) {
	my ($no_match, @output);
	my $id = $input;

	# e.g. help tap_reverb    
	#      help 2142
	#      help var_chipmunk # preset

	# convert digits to LADSPA label

	if ($id !~ /\D/){ $id = $fx_cache->{ladspa_id_to_label}->{$id} or $no_match++ } 

	# convert ladspa_label to el:ladspa_label
	# convert preset_name  to pn:preset_name
	
	if ($fx_cache->{full_label_to_index}->{$id}){} # we are ready

	elsif ( $fx_cache->{partial_label_to_full}->{$id} ) { $id = $fx_cache->{partial_label_to_full}->{$id} }
	else { $no_match++ }

	# one-line help for Ecasound and chain operators, controllers and presets
	
	if ($id !~ /^(lv2|el):/) {
		push @output, grep{ /$id/  } $fx_cache->{user_help}->@*;
	}

	# full help for LADSPA/LV2 plugins
	
	elsif ( $id =~ /el:/  ) { @output = $fx_cache->{ladspa_help}->{$id} }
	elsif ( $id =~ /elv2:/) { @output = $fx_cache->{lv2_help}->{$id}    }

	if( $no_match ){ throw("No effects were found matching: $input\n\n"); }
	else { ::pager(@output) }
}

sub find_effect {
	my @keys = @_;
	#print "keys: @keys\n";
	#my @output;
	my @matches = grep{ 
		my $_help = $_; 
		my $didnt_match;
		map{ $_help =~ /\Q$_\E/i or $didnt_match++ }  @keys;
		! $didnt_match; # select if no cases of non-matching
	} grep{$_} $fx_cache->{user_help}->@*;
	if ( @matches ){
	::pager( $text->{wrap}->paragraphs(@matches) , "\n" );
	} else { throw(join " ", "No effects were found matching:",@keys,"\n\n") }
}

sub parse_midi_help {
	$help->{midi_commands} = yaml_in(get_data_section('midi_commands_yml'));
	return;
}

sub help_midi ($name) {
	$name = lc $name;
	my $commands = $help->{midi_commands};
	if ($commands->{$name}) {
		::pager(helpline($name, $commands));
	} else {
		throw("$name: no MIDI command help found. Try find-midi keyword.");
	}
}

sub find_midi {
	my @keywords = @_;
	my $commands = $help->{midi_commands};
	my @matches;
	for my $name (sort keys $commands->%*) {
		my $description = $commands->{$name}->{what};
		my $search_text = "$name $description";
		next if grep { $search_text !~ /\Q$_\E/i } @keywords;
		$description =~ s/\s+/ /g;
		$description =~ s/\s+$//;
		push @matches, "$name: $description";
	}
	if (@matches) {
		::pager(join("\n\n", @matches) . "\n");
	} else {
		throw(join ' ', 'No MIDI commands were found matching:', @keywords);
	}
}

## Initialization


[% qx(cat ./help_topic.pl) %]

1;
