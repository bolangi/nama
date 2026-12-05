#! /usr/bin/env perl
use v5.34;
 
use Module::Build::Tiny 0.052 qw(Build_PL);

# Module::Build::Tiny saves these options for subsequent ./Build invocations.
for my $option (['cflags', 'extra_compiler_flags'], ['libs', 'extra_linker_flags']) {
    open my $fh, '-|', 'pkg-config', "--$option->[0]", 'jack'
        or die "Cannot run pkg-config: $!\n";
    my $flags = do { local $/; <$fh> } // '';
    close $fh or die "JACK development files are required (Debian: libjack-jackd2-dev).\n";
    chomp $flags;
    next unless length $flags;
    push @ARGV, "--$option->[1]=$flags";
}

Build_PL();
