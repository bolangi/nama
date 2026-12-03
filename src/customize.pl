### customize.pl - user code

# validate the syntax by typing:
#
#     perl -c customize.pl

use v5.34;
use Audio::Nama::Globals qw($this_track); # qw(:all) is broadest

my @user_customization = (

commands => 
	{

		# display text
		
		# usage: greet <name> <adjective>
		
		greet => sub { 
				my ($name,$adjective) = @_;
				::notify("Hello $name! You look $adjective today!!");
		},

		# don't check if JACK is running
		
		disable_jack_polling => sub{ stop_event('poll_jack')},

		# give the current track audiofile version, 
		# such as synth_1.wav, its own track

		promote_current_version => sub {
				my $v = $this_track->playback_version;
				promote_version_to_track($this_track, $v);
		},

	},

);

