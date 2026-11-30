package ::RtMidiTrackNullOut;

[% qx(cat ./perl_version) %]
sub new { bless {}, shift }
sub send_event {}
sub close_port {}
sub open_virtual_port {}

1;
