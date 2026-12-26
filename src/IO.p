package ::;
our (%tn, $jack, $config);

# ---------- IO -----------

# 
# IO objects for writing Ecasound chain setup file
#
# Object values can come from three sources:
# 
# 1. As arguments to the constructor new() while walking the
#    routing graph:
#      + assigned by dispatch: chain_id, loop_id, track, etc.
#      + override by graph node (higher priority)
#      + override by graph edge (highest priority)
# 2. (sub)class methods called as $object->method_name
#      + defined as _method_name (access via AUTOLOAD, overrideable by constructor)
#      + defined as method_name  (not overrideable)
# 3. AUTOLOAD
#      + any other method calls are passed to the the associated track
#      + illegal track method call generate an exception

package ::IO;
[% qx(cat ./perl_version) %]
use Carp qw(croak);
use Data::Dumper::Concise;
our $VERSION = 1.0;

# provide following vars to all packages
our ($config, $jack, %tn);
our (%by_name); # index for $by_name{trackname}->{input} = $object
use ::Globals qw($config $jack %tn PLAY);
use Try::Tiny qw(try catch);

sub initialize { %by_name = () }

# we will use the following to map from graph node names
# to IO class names

our %io_class = qw(
	null_in					::IO::from_null
	null_out				::IO::to_null
	soundcard_in 			::IO::from_soundcard
	soundcard_out 			::IO::to_soundcard
	soundcard_device_in 	::IO::from_alsa_soundcard_device
	soundcard_device_out 	::IO::to_alsa_soundcard_device
	wav_in 					::IO::from_wav
	wav_out 				::IO::to_wav
	loop_source				::IO::from_loop
	loop_sink				::IO::to_loop
	jack_manual_in			::IO::from_jack_port
	jack_manual_out			::IO::to_jack_port
	jack_ports_list_in		::IO::from_jack_port
	jack_ports_list_out		::IO::to_jack_port
	jack_multi_in			::IO::from_jack_multi
	jack_multi_out			::IO::to_jack_multi
	jack_client_in			::IO::from_jack_multi
	jack_client_out			::IO::to_jack_multi
	bus_in					::IO::from_bus
	);
    #bus_out					::IO::to_bus # 

### class descriptions

# === CLASS ::IO::from_jack_port ===
#
# is triggered by source_type codes: 
#
#  + jack_manual_in 
#  + jack_ports_list_in
#
# For track 'piano', the class creates an input similar to:
#
# -i:jack,,piano_in 
#
# which receives input from JACK node: 
#
#  + Nama:piano_in,
# 
# If piano is stereo, the actual ports will be:
#
#  + Nama:piano_in_1
#  + Nama:piano_in_2

# (CLASS ::IO::to_jack_port is similar)

### class definition

our $AUTOLOAD;

# add underscore to field names so that regular method
# access will go through AUTOLOAD

# we add an underscore to each key 

use ::Object qw([%join " ",map{$_."_" }split " ", qx(./strip_all ./io_fields)%]);

sub new {
	my $class = shift;
	my %vals = @_;
	my @args = map{$_."_", $vals{$_}} keys %vals; # add underscore to key 

	# note that we won't check for illegal fields
	# so we can pass any value and allow AUTOLOAD to 
	# check the hash for it.
	
	my $self = bless {@args}, $class;

	my $direction = $self->direction; # input or output

	# join IO objects to graph
	my $name;
	try{ $name  = $self->name }
	catch {};  # we do nothing

	{ no warnings 'uninitialized';
	::logpkg('debug',"I belong to track $name\n",
		sub{::Dumper($self)} );
	}
	
	if($name){
		$by_name{$name}->{$direction} = $self;
	}
	$self
}

# latency stubs
sub capture_latency ($self) {
	return unless $self->client;
	::jack_port_latency('input', $self->client);
}
sub playback_latency ($self) {
	return unless $self->client;
	::jack_port_latency('output', $self->client);
}

# we need at least stubs for subclasses' methods 
# for AUTOLOAD to be happy - so we include

sub client {}

#### JACK related methods

# inherited by all, the methods defined below are called in 
# these classes: 
# 
#		to_jack_multi, 
#		from_jack_multi 
#		to_jack_client
#		from_jack_client
#
# They have no function in other classes.


sub target_id ($self) {
	$self->direction eq 'input' 
		? $self->source_id
		: $self->send_id;
}
sub target_type ($self) {
	$self->direction eq 'input' 
		? $self->source_type
		: $self->send_type;
}
sub target_channel ($self) {
	$self->target_id =~ /^(\d+)$/ ? $1 : 1
}
sub ports ($self) {
	my $client_direction = $self->direction eq 'input' ? 'output' : 'input';
	::IO::jack_multi_ports( $self->client,
							$client_direction,
							$self->target_channel,
							$self->channels,
							try{$self->name} 
	) if $self->client
}

sub ecs_string ($self) {
	my @parts;
	push @parts, '-f:'.$self->format if $self->format;
	push @parts, '-'.$self->io_prefix.':'.$self->device_id;
	join ' ',@parts;
}

## the format() method generates the correct Ecasound format string,
## (e.g. -f:f32_le,2,48000) if the _format_template() method
## returns a signal format template (e.g. f32_le,N,48000)

sub _format ($self) {
	::signal_format($self->format_template, $self->channels)
		if $self->format_template and $self->channels
}
# Direction selects the count to use for device ports and format strings.
sub _channels ($self) {
    $self->direction eq 'input' ? $self->source_channels : $self->output_channels;
}
sub _format_template {} # the leading underscore allows override
                        # by a method without the underscore

sub _ecs_extra {}		# allow override
sub direction { 
	(ref $_[0]) =~ /::from/ ? 'input' : 'output'  
}
sub io_prefix { substr $_[0]->direction, 0, 1 } # 'i' or 'o'

sub AUTOLOAD {
	my $self = shift;
	# get tail of method call
	my ($call) = $AUTOLOAD =~ /([^:]+)$/;
	my $result = q();
	my $field = "$call\_";
	my $method = "_$call";
	return $self->{$field} if exists $self->{$field};
	return $self->$method if $self->can($method);
	{ no warnings 'uninitialized'; 
	if ( my $track = $tn{$self->{track_}} ){
		return $track->$call if $track->can($call)
		# ->can is reliable here because Track has no AUTOLOAD
	}
	# XX Suppress exceptions on objects that don't have an
	# associated track 
	return undef if $call eq 'channel_ops';
	return undef if $call eq 'name' or $call eq 'surname';
	}
	my $msg = "Autoload fell through. Object type: ". (ref $self). " illegal method call: $call\n";
	::throw($msg,$self->dump);
	croak
}

sub DESTROY {}

sub _mono_to_stereo ($self) {
    # A mono source with a pan control needs a second channel.
    my $status = $self->effective_rw();
    return '-chcopy:1,2'
        if $self->track and $tn{$self->track}->pan_id
            and $status =~ /REC|MON|PLAY/ and $self->source_channels == 1;
    return '';
}
sub _playat_output ($track) {
	my $adjustment = $track->timeline_adjustment;
	my $timeline_position = $adjustment->adjusted_timeline_position;
	return unless $timeline_position;
		# or $track->latency_offset;
	join ',',"playat" , $timeline_position
		# + $track->latency_offset
}
sub _select_output ($track) {
	no warnings 'uninitialized';
	my $adjustment = $track->timeline_adjustment;
	my $adjusted_startpoint = $adjustment->adjusted_startpoint;
	my $adjusted_endpoint = $adjustment->adjusted_endpoint;
	my $hardware_latency = $config->hardware_latency();

	return unless $hardware_latency
		or defined $adjusted_startpoint and defined $adjusted_endpoint;

	# Hardware latency compensation advances the source selection;
	# it is separate from the timeline adjustment calculation.
	my $select_start = $adjusted_startpoint + $hardware_latency;
	my $select_duration;
	if ($adjusted_endpoint) {
		$select_duration = $adjusted_endpoint - $select_start;
	}
	else {
		$select_duration = $track->wav_length - $select_start
	}
	join ',',"select", $select_start, $select_duration
}
###  utility subroutines

sub get_class {
	my ($type,$direction) = @_;
	::Graph::is_a_loop($type) and 
		return $io_class{ $direction eq 'input' ?  "loop_source" : "loop_sink"};
	$io_class{$type} or croak "unrecognized IO type: $type"
}
sub soundcard_input_type_string {
	::jackd_running() ? 'jack_multi_in' : 'soundcard_device_in'
}
sub soundcard_output_type_string {
	::jackd_running() ? 'jack_multi_out' : 'soundcard_device_out'
}
sub soundcard_input_device_string {
	::jackd_running() ? 'system' : $config->{alsa_capture_device}
}
sub soundcard_output_device_string {
	::jackd_running() ? 'system' : $config->{alsa_playback_device}
}

sub jack_multi_route {
	my (@ports)  = @_;
	@ports or return;
	join q(,),q(jack_multi),
	map{quote_jack_port($_)} @ports
}

sub jack_multi_ports {
	my ($client, $direction, $start, $width, $trackname)  = @_;
	no warnings 'uninitialized';
	::logpkg('debug',"trackname: $trackname, client $client, direction $direction, start: $start, width $width");

	# can we route to these channels?
	my $end   = $start + $width - 1;

	my $c = client_info($client, $direction);
	$c or return;
 	my $channel_count = scalar $c->{$direction}->@*;
	my $source_or_send = $direction eq 'input' ? 'send' : 'source';
  	die(qq(
Track $trackname: $source_or_send would cover channels $start - $end,
out of bounds for JACK client "$client" ($channel_count channels max).
Change $source_or_send setting, or set track OFF.)) 
	if $end > $channel_count and $config->{enforce_channel_bounds};
		return $c->{$direction}->@[$start-1..$end-1]
		 	if $c->{$direction};

}
#sub one_port { $jack->{clients}->{$client}->{$direction}->[$start-1] }

sub client_info {
	my ($client, $direction) = @_;
 	my $info = $jack->{clients}->{$client};
}

sub quote_jack_port {
	my $port = shift;
	defined $port or return;
	($port =~ /\s/ and $port !~ /^"/) ? qq("$port") : $port
}
sub rectified { # client name from number
	defined $_[0] or return;
	$_[0] =~ /^\d+$/ 
		? 'system'
		: $_[0]
}
### subclass definitions

### method names with a preceding underscore 
### can be overridded by the object constructor

{
package ::IO::from_null;
[% qx(cat ./perl_version) %]
our $VERSION = 1.0;
our @ISA = '::IO';
sub _device_id { 'null' }  
}

{
package ::IO::to_null;
[% qx(cat ./perl_version) %]
our $VERSION = 1.0;
our @ISA = '::IO';
sub _device_id { 'null' }
}

{
package ::IO::from_rtnull;
[% qx(cat ./perl_version) %]
our $VERSION = 1.0;
our @ISA = '::IO';
sub _device_id { 'rtnull' }  
}

{
package ::IO::to_rtnull;
[% qx(cat ./perl_version) %]
our $VERSION = 1.0;
our @ISA = '::IO';
sub _device_id { 'rtnull' }  
}

{
package ::IO::from_wav;
[% qx(cat ./perl_version) %]
our $VERSION = 1.0;
our @ISA = '::IO';
sub device_id ($self) {
	my @modifiers;
	push @modifiers, $self->playat_output if $self->playat_output;
	push @modifiers, $self->select_output if $self->select_output;
	push @modifiers, split " ", $self->modifiers if $self->modifiers;
	push @modifiers, 'sndfile'; # use libsndfile to cover all WAV formats
	push @modifiers, $self->full_path;
	join(q[,],@modifiers);
}
sub _format { $::setup->{wav_info}->{$_[0]->full_path}->{format} };
sub _source_channels ($self) { ::channels(::wav_format($self->full_path)) }
sub ecs_extra { $_[0]->mono_to_stereo}
sub client { 'system' if ::jackd_running() }
sub ports { 'system:capture_1' }
}
{
package ::IO::to_wav;
[% qx(cat ./perl_version) %]
our $VERSION = 1.0;
our @ISA = '::IO';
sub device_id { $_[0]->full_path }
sub _format_template { $config->{raw_to_disk_format} } 
}

{
package ::IO::from_loop;
[% qx(cat ./perl_version) %]
our $VERSION = 1.0;
our @ISA = '::IO';
sub new {
	my $class = shift;
	my %vals = @_;
	$class->SUPER::new( %vals, device_id => "loop,$vals{endpoint}");
}
sub _format ($self) {
	return if $::config->{opts}->{T}; # XX don't break tests
	::signal_format($self->format_template, $config->{loop_chain_channel_width});
}
sub _format_template { $config->{cache_to_disk_format} } 
}
{
package ::IO::to_loop;
[% qx(cat ./perl_version) %]
our $VERSION = 1.0;
our @ISA = '::IO::from_loop';
}

{
package ::IO::from_soundcard;
[% qx(cat ./perl_version) %]
our $VERSION = 1.0;
our @ISA = '::IO';
sub new {
	shift; # throw away class
	my $class = $io_class{::IO::soundcard_input_type_string()};
	$class->new(@_);
}
}
{
package ::IO::to_soundcard;
[% qx(cat ./perl_version) %]
our $VERSION = 1.0;
our @ISA = '::IO';
sub new {
	shift; # throw away class
	my $class = $io_class{::IO::soundcard_output_type_string()};
	$class->new(@_);
}
}
{
package ::IO::to_jack_multi;
[% qx(cat ./perl_version) %]
our $VERSION = 1.0;
our @ISA = '::IO';
sub client ($self) {
#  	say "to_jack_multi: target_id: ",$self->target_id;
#  	say "to_jack_multi: rectified target_id: ",::IO::rectified($self->target_id);
	::IO::rectified($self->target_id)
}
sub device_id ($self) {
	::IO::jack_multi_route($self->ports)
}

sub format_template { $config->{devices}->{jack}->{signal_format} }
}

{
package ::IO::from_jack_multi;
[% qx(cat ./perl_version) %]
our $VERSION = 1.0;
our @ISA = '::IO::to_jack_multi';
sub ecs_extra { $_[0]->mono_to_stereo }
}

{
package ::IO::to_jack_port;
[% qx(cat ./perl_version) %]
our $VERSION = 1.0;
our @ISA = '::IO';
sub format_template { $config->{devices}->{jack}->{signal_format} }
sub device_id { 'jack,,'.$_[0]->port_name.'_out' }
sub ports { $config->{ecasound_jack_client_name}. ":".$_[0]->port_name. '_out_1' } # at least this one port
}

{
package ::IO::from_jack_port;
[% qx(cat ./perl_version) %]
our $VERSION = 1.0;
our @ISA = '::IO::to_jack_port';
sub device_id { 'jack,,'.$_[0]->port_name.'_in' }
sub ecs_extra { $_[0]->mono_to_stereo }
sub ports { $config->{ecasound_jack_client_name}.":".$_[0]->port_name. '_in_1' } # at least this one port
}

{
package ::IO::to_jack_client;
[% qx(cat ./perl_version) %]
our $VERSION = 1.0;
our @ISA = '::IO';
sub device_id { "jack," . ::IO::quote_jack_port($_[0]->send_id); }
sub client { ::IO::rectified($_[0]->send_id) }
}

{
package ::IO::from_jack_client;
[% qx(cat ./perl_version) %]
our $VERSION = 1.0;
our @ISA = '::IO';
sub device_id { 'jack,'.  ::IO::quote_jack_port($_[0]->source_id); }
sub ecs_extra { $_[0]->mono_to_stereo}
sub client { ::IO::rectified($_[0]->source_id) }
}

{
package ::IO::from_alsa_soundcard_device;
[% qx(cat ./perl_version) %]
our $VERSION = 1.0;
our @ISA = '::IO';
sub ecs_extra { join ' ', $_[0]->rec_route, $_[0]->mono_to_stereo }
sub device_id { $config->{devices}->{$config->{alsa_capture_device}}->{ecasound_id} }
sub _format_template { $config->{devices}->{$config->{alsa_capture_device}}{input_format} }
sub input_channel { $_[0]->source_id }
sub rec_route {
	no warnings qw(uninitialized);
	my $self = shift;
	# needed only if input channel is greater than 1
	return '' if ! $self->input_channel or $self->input_channel == 1; 
	
	my $first = $self->input_channel;
	return '-chorder:' . join(',', $first .. $first + $self->source_channels - 1);
}
}
{
package ::IO::to_alsa_soundcard_device;
[% qx(cat ./perl_version) %]
our $VERSION = 1.0;
our @ISA = '::IO';
sub device_id { $config->{devices}->{$config->{alsa_playback_device}}{ecasound_id} }
sub _format_template { $config->{devices}->{$config->{alsa_playback_device}}{output_format} }
sub ecs_extra {route($_[0]->output_channels,$_[0]->output_channel) }
sub output_channel { $_[0]->send_id }
sub route2 {
	my ($from, $to, $width) = @_;
}
sub route {
	# routes signals (1..$width) to ($dest..$dest+$width-1 )
	
	my ($width, $dest) = @_;
	return '' if ! $dest or $dest == 1;
	# print "route: width: $width, destination: $dest\n\n";
	return ' -chorder:' . join(',', (0) x ($dest - 1), 1 .. $width);
}
}
{
package ::IO::from_bus;
[% qx(cat ./perl_version) %]
our $VERSION = 1.0;
our @ISA = '::IO';
sub new {
	my $class = shift;
	my %vals = @_;
	::notify("from_bus: ", ::Dumper \%vals);
	#$class->SUPER::new( %vals, device_id => "loop,$vals{endpoint}");
}
}
{
package ::IO::any;
[% qx(cat ./perl_version) %]
our $VERSION = 1.0;
our @ISA = '::IO';
}


1;
__END__
