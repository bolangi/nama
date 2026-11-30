package ::TrackWaveform;
[% qx(cat ./perl_version) %]
our $VERSION = 1.0;
use Role::Tiny;

sub waveform ($self) {
	::Waveform->new( 	project => $self->project, 
						wav     => $self->current_wav,
						start   => $self->startpoint,
						end     => $self->endpoint,
						track	=> $self,
	);
}


1 # obligatory
	
__END__
