# ------ Config subroutines ------

# To create a new config var:
#
# add the mapping, e.g. "$mix_to_disk_format $config->{mix_to_disk_format}"
# (without quotes) to file var_config

# these subs are in the main namespace

package ::;

[% qx(cat ./perl_version) %]
no warnings 'uninitialized';
use Path::Tiny qw(path);

use ::Globals qw(:all);

# exclusive to this module
our ( 
	%subst,			# substitutions		
);

## configuration file

sub global_config {

	# return text of config file, in the following order
	# or priority:
	#
	# 1. the file designated by the -f command line argument
	# 2. .namarc in the current project directory, i.e. ~/nama/untitled/.namarc
	# 3. .namarc in the home directory, i.e. ~/.namarc
	# 4. .namarc in the project root directory, i.e. ~/nama/.namarc
	if( $config->{opts}->{f} ){
		::notify("reading config file $config->{opts}->{f}\n");
		return path($config->{opts}->{f})->slurp_utf8;
	}
	my @search_path = (project_dir(), $ENV{HOME}, project_root() );
	my $c = 0;
		map{ 
				if (-d $_) {
					my $config_path = join_path($_, config_file());
					if( -f $config_path or -l $config_path){ 
						::notify("Found config file: $config_path");
						my $yml = path($config_path)->slurp_utf8;
						return $yml;
					}
				}
			} ( @search_path) 
}

# sub global_config {
# 	path(join_path($ENV{HOME}, config_file()))->slurp_utf8;
# }

sub read_config {

	# read and process the configuration file
	#
	# use the embedded default file if none other is present
	
	logsub((caller(0))[3]);
	
	my $config_file = shift;
	
	my $yml = $config_file // '';
	strip_all($yml);
	if ($yml !~ /\S/) {
		$yml = get_data_section("default_namarc") // '';
		strip_all($yml);
	}
	my $cfg = yaml_in($yml);
	croak "Missing, corrupt or empty config file\n"
		unless ref($cfg) eq 'HASH';
	my %cfg = %$cfg;
	logpkg('debug', "config file:", Dumper \%cfg);
	*subst = \$cfg{abbreviations}->%*; # alias
	walk_tree(\%cfg);
	walk_tree(\%cfg); # second pass completes substitutions
	assign( 
		data => \%cfg,
		vars => [ config_vars() ],
		class => '::',
		var_map => 1,
	);
	$config->{root_dir} = $config->{opts}->{d} if $config->{opts}->{d};
	$config->{root_dir} = expand_tilde($config->{root_dir});
	$config->{sample_rate} = $cfg{abbreviations}{frequency};

	$config->{use_git} and ! git_executable_found() and 
		::notify("Config file requests Git version control,
but the git executable could not be found.
Please check that the git executable directory is included
in your shell's \$PATH variable (currently $ENV{PATH}). 

Falling back to the file paradigm. :-(

Note that the command

  nama> save initial_mix 

creates initial_mix.json, not a tagged commit. 

  nama> get initial_mix

loads initial_mix.json");

	$config->{use_git} = $config->{use_git} && git_executable_found() ? 1 : 0;

}

sub git_executable_found { qx(which git) }

sub walk_tree {
	#logsub((caller(0))[3]);
	my $ref = shift;
	map { substitute($ref, $_) } 
		grep {$_ ne q(abbreviations)} 
			keys $ref->%*;
}
sub substitute{
	my ($parent, $key)  = @_;
	my $val = $parent->{$key};
	#logpkg('debug', qq(key: $key val: $val\n) );
	ref $val and walk_tree($val)
		or map{$parent->{$key} =~ s/$_/$subst{$_}/} keys %subst;
}
sub first_run {
	return if $config->{opts}->{f};
	my $config_file = '.namarc';
	my $config_path = "$ENV{HOME}/$config_file";
	logpkg('debug', "config path: $config_path" );
	if ( ! -e $config_path and ! -l $config_path  ) {

	# check for missing components

	my $missing;
	my @a = `which analyseplugin`;
	@a or ::notify( <<WARN
LADSPA helper program 'analyseplugin' not found
in $ENV{PATH}, your shell's list of executable 
directories. You will probably have more fun with the LADSPA
libraries and executables installed. http://ladspa.org
WARN
	) and  sleeper (0.6) and $missing++;
	my @b = `which ecasound`;
	@b or ::notify( <<WARN
Ecasound executable program 'ecasound' not found
in $ENV{PATH}, your shell's list of executable 
directories. This suite depends on the Ecasound
libraries and executables for all audio processing! 
WARN
	) and sleeper (0.6) and $missing++;
	if ( $missing ) {
	::terminal_print("You lack $missing main parts of this suite.\n"
		. "Do you want to continue? [N] ");
	$missing and 
	my $reply = <STDIN>;
	chomp $reply;
	::notify("Goodbye."), exit unless $reply =~ /y/i;
	}
::notify(<<HELLO);

Aloha. Welcome to Nama and Ecasound.

HELLO
	sleeper (0.6);
	::terminal_print("Configuration file $config_path not found.\n\n"
		. "May I create it for you? [yes] ");
	my $make_namarc = <STDIN>;
	sleep 1;
	::notify(<<PROJECT_ROOT);

Nama places all sound and control files under the
project root directory, by default $ENV{HOME}/nama.

PROJECT_ROOT
	::terminal_print("Would you like to create $ENV{HOME}/nama? [yes] ");
	my $reply = <STDIN>;
	chomp $reply;
	my $default_config = get_data_section("default_namarc");
	my $default_project_root = join_path($ENV{HOME}, 'nama');
	# Set the project root even when directory creation is declined.
	$default_config =~ s/^project_root.*$/project_root: $default_project_root/m;
	$config->{root_dir} = $default_project_root;
	if ($reply !~ /n/i){
		
		# create path nama/Untitled/.wav
		
		mkpath( join_path($default_project_root, qw(Untitled .wav)) );
		# needed for $file->user_customization() to resolve in next line
		path($file->user_customization())->spew_utf8(get_data_section('custom_pl'));
	} else {
		::notify(<<OTHER);
Please make sure to set the project_root directory in
.namarc, or on the command line using the -d option.

OTHER
	}
	if ($make_namarc !~ /n/i){
		$default_config = first_run_audio_config($default_config);
		path($config_path)->spew_utf8($default_config);
	}
	sleep 1;
	::notify("\n.... Done!\n\nPlease edit $config_path and restart Nama.");
	::notify("Exiting.");
	exit;	
	}
}
# First-run questions use ordinary STDIN before the terminal UI starts.
sub first_run_answer ($question, $default, $valid) {
    while (1) {
        ::terminal_print("$question [$default]: ");
        my $answer = <STDIN>;
        exit unless defined $answer; # leave the config unwritten on EOF
        $answer =~ s/^\s+|\s+$//g;
        $answer = $default unless length $answer;
        return $answer if $valid->($answer);
        ::notify("Please enter one of the choices shown.");
    }
}

sub first_run_audio_config ($text) {
    my $devices = first_run_alsa_devices();
    ::notify("ALSA devices below apply when JACK is not used.");
    for my $direction (qw(capture playback)) {
        my $choices = $devices->{$direction};
        next unless @$choices;
        ::notify(join "\n", "ALSA $direction devices:", "0: ALSA default",
            map { ($_ + 1) . ": " . $choices->[$_]{label} } 0 .. $#$choices);
        my $choice = first_run_answer("Select $direction device number", 0,
            sub { $_[0] =~ /\A\d+\z/ and $_[0] <= @$choices });
        next unless $choice;
        my $id = $choices->[$choice - 1]{id};
        my $name = "first_run_$direction";
		my $device_entry = <<~DEVICE;
		  $name:
		    ecasound_id: $id
		    input_format: 16-stereo
		    output_format: 16-stereo
		DEVICE
        $text =~ s/^devices:[^\n]*\n/$&$device_entry/m;
        $text =~ s/^(alsa_${direction}_device:)[^\n]*/$1 $name/m;
    }
    my $rate = first_run_answer('Default project sample rate in Hz', 48000,
        sub { $_[0] =~ /\A[1-9]\d*\z/ });
    $text =~ s/^(  frequency:)[^\n]*/$1 $rate/m;

    ::notify('24-bit recording allows lower recording levels while retaining more detail.');
    my $bits = first_run_answer('Bit depth (16/24)', 16,
        sub { $_[0] =~ /\A(?:16|24)\z/ });
    $text =~ s/^((?:raw|mix|cache)_to_disk_format:)\s*\S+/$1 s${bits}_le,N,frequency/mg;
    $text =~ s/^(    (?:input|output)_format:)\s*\d+-stereo/$1 $bits-stereo/mg;

    ::notify('WAV mixdowns are always kept. Choose additional encodings, separated by spaces.');
    my $encodings = first_run_answer(
        'Mixdown encodings (mp3 ogg aac alac opus flac, or none)', 'mp3',
        sub { $_[0] =~ /\A(?:none|(?:mp3|ogg|aac|alac|opus|flac)(?:\s+(?:mp3|ogg|aac|alac|opus|flac))*)\z/i });
    $encodings = lc $encodings;
    $encodings = $encodings eq 'none' ? "''" : join ' ', split ' ', $encodings;
    $text =~ s/^(mixdown_encodings:)[^\n]*/$1 $encodings/m;

    my $units = first_run_answer('Volume units (percent/dB)', 'percent',
        sub { $_[0] =~ /\A(?:percent|%|db)\z/i });
    my $operator = lc($units) eq 'db' ? 'eadb' : 'ea';
    $text =~ s/^(volume_control_operator:)\s*\S+/$1 $operator/m;
    return $text;
}

# Enumerate capture and playback PCM devices separately. Card IDs survive
# changes to the numeric card order; plughw permits format conversion.
sub first_run_alsa_devices ($root = '/proc/asound') {
    my $devices = { capture => [], playback => [] };
    my $pcm = path($root, 'pcm');
    return $devices unless -r $pcm;
    for my $line ($pcm->lines_utf8({chomp => 1})) {
        my ($card, $device, $label) = $line =~ /^(\d+)-(\d+):\s*(.*)/;
        next unless defined $card;
        ($card, $device) = (0 + $card, 0 + $device);
        my $id_file = path($root, "card$card", 'id');
        next unless -r $id_file;
        my $card_id = $id_file->slurp_utf8;
        $card_id =~ s/\s+$//;
        next unless $card_id =~ /\A[-A-Za-z0-9_]+\z/;
        for my $direction (qw(capture playback)) {
            next unless $label =~ /\b$direction\s+[1-9]\d*/;
            push $devices->{$direction}->@*, {
                id => "alsa,plughw:CARD=$card_id,DEV=$device",
                label => "$card_id, device $device: $label",
            };
        }
    }
    return $devices;
}

1;
__END__
