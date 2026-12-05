# Build Instructions

You may clone Nama's git repository and install from source.
It is easier to browse or hack on Nama this way.
Functionality is separated into a number of files, and you
will see $::package_var instead of $Audio::Nama::package_var.

Native JACK connections require a C compiler, pkg-config, JACK development
headers and libraries, and Module::Build::Tiny 0.052 or later. On Debian,
install build-essential, pkg-config and libjack-jackd2-dev (or the development
package matching your JACK implementation).

## Procedure

For typical build and test:

		cpanm Text::Template App::ModuleBuildTiny
		git-clone git://gitlab.com/bolangi/nama.git
		cd nama/src
		./build
		./ui

To install the module:

		cd ..
		perl Build.PL
		./Build
		./Build install

## How it works

The build script creates the perl modules for the distribution under the
nama/lib directory using *.p, *.pl, *.t and other files in the nama/src
directory.

build looks into the *.p files for lines that look like:

        [% somefile.pl %]

This notation is analogous to the C-preprocessor #include directive:
somefile.pl gets included in the source at that point. Some of these
include lines are more complicated:

        [% qx(./strip_comments ./grammar_body) %]

Here the preprocessor runs the script strip_comments on grammar_body,
removing text that would choke the parser generator.

Build provides a few parameters to the preprocessing script preproc,
which uses the Text::Template to perform most of the required
substitutions.

To see the names of the files and scripts used to build the modules
type:
            ls *.p        
            grep '\[%' *  # shows all include directives
